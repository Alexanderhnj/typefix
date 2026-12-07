import ApplicationServices
import Carbon.HIToolbox
import Cocoa
import TypefixEngine

/// What is in the focused text field right now: the text near the caret (or on screen) and where it is.
struct TextSnapshot {
    let generation: Int
    let pid: pid_t
    let bundleID: String?
    let element: AXUIElement
    /// Location of `text`'s first character in the field's full text (UTF-16).
    let offset: Int
    let text: String
    /// Selection in the field's full text; the word touching the caret is never checked.
    var selection: NSRange?
    /// The field's frame in Accessibility coordinates, used to clip underlines while scrolling.
    let frame: CGRect?
    var fieldKind: FieldKind = .text
    /// When the read started, and how long reading the field took (ms).
    var taken = Date()
    var readMs: Double = 0
    /// How many edits the monitor had seen when the field was read (see `TextMonitor.current`).
    var edits = 0

    var input: CheckInput {
        CheckInput(generation: generation, offset: offset, text: text,
                   selection: selection.map { CheckInput.openWord($0, offset: offset, text: text) }, fieldKind: fieldKind)
    }
}

/// Follows the focused text field of the frontmost app through Accessibility notifications. It only reads:
/// nothing here sends keys or changes text (that is `TextReplacer`, and only when the user clicks a fix).
final class TextMonitor: @unchecked Sendable {
    /// Called on the AX queue for every new snapshot.
    var onSnapshot: ((TextSnapshot) -> Void)?
    /// Called on the main thread when the field or app changes and old underlines must go.
    var onReset: (() -> Void)?
    /// Called on the main thread when a window moved, resized or scrolled and positions must be refreshed.
    var onGeometryChange: (() -> Void)?
    /// Called on the main thread when the focused field was emptied (a chat message was sent).
    var onEmptied: ((AXUIElement) -> Void)?
    /// Called on the main thread right after the text changed: caret position and change in length.
    var onEdit: ((Int, Int) -> Void)?

    let queue = DispatchQueue(label: "dk.typefix.ax", qos: .userInitiated)
    private var observer: AXObserver?
    private var appElement: AXUIElement?
    private var pid: pid_t = 0
    private var bundleID: String?
    private(set) var focused: AXUIElement?
    private var focusedKind = FieldKind.text
    private var generation = 0
    private var pending: DispatchWorkItem?
    private var excluded: Set<String> = []
    private var enabled = true
    private var lastCount: Int?
    private var lastSelection: NSRange?
    private var lastRawFocus: AXUIElement?
    private var elementObserved: AXUIElement?
    private var focusWork: DispatchWorkItem?
    private var poller: DispatchSourceTimer?
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    /// How long the last reads took in the app in front (ms). An app that answers slowly is read less often
    /// and less at a time, so Typefix never makes typing in it feel heavy.
    private var readTimes: [Double] = []
    private var slowApp = false
    static let slowReadMs = 60.0
    /// The last reading, to tell what changed since.
    private var lastRead: (element: AXUIElement, offset: Int, text: NSString, count: Int)?
    /// The edits seen in this field, newest last, so a reading can be brought up to date with what was typed
    /// while it was being checked.
    private var edits: [(seq: Int, start: Int, end: Int, delta: Int)] = []
    private(set) var editSeq = 0

    static let textRoles: Set<String> = [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole, "AXSearchField"]

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
            [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.watch(app)
        }
        if let app = NSWorkspace.shared.frontmostApplication { watch(app) }
    }

    func setEnabled(_ on: Bool, excluded: Set<String>) {
        queue.async {
            self.enabled = on
            self.excluded = excluded
            self.generation += 1
            DispatchQueue.main.async { self.onReset?() }
            if on { self.scheduleSnapshot(after: 0.05) }
        }
    }

    /// Re-reads the field soon (after a fix, an ignore, or a scroll).
    func refresh(after delay: Double = 0.05) { queue.async { self.scheduleSnapshot(after: delay) } }

    // MARK: following the frontmost app

    private func watch(_ app: NSRunningApplication) {
        let newPID = app.processIdentifier
        queue.async { [weak self] in
            guard let self, newPID != self.pid || self.observer == nil else { return }
            self.detach()
            self.pid = newPID
            self.bundleID = app.bundleIdentifier
            self.readTimes = []
            self.slowApp = false
            let element = AXUIElementCreateApplication(newPID)
            AXUIElementSetMessagingTimeout(element, 0.25)
            // Chromium and Electron apps (Chrome, Slack, VS Code...) only build their accessibility tree on request.
            AX.set(element, "AXManualAccessibility", kCFBooleanTrue)
            self.appElement = element
            self.startPolling()
            DispatchQueue.main.async { self.attachObserver(pid: newPID, element: element) }
            self.focusChanged()
        }
    }

    /// The observer's run-loop source lives on the main run loop; callbacks only schedule work on `queue`.
    /// An app that is still launching refuses registration, so it is retried for a few seconds.
    private func attachObserver(pid: pid_t, element: AXUIElement, attempt: Int = 0) {
        var obs: AXObserver?
        guard AXObserverCreate(pid, axCallback, &obs) == .success, let obs else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let results = [kAXFocusedUIElementChangedNotification, kAXValueChangedNotification,
                       kAXSelectedTextChangedNotification, kAXWindowMovedNotification, kAXWindowResizedNotification,
                       kAXFocusedWindowChangedNotification, kAXUIElementDestroyedNotification].map {
            AXObserverAddNotification(obs, element, $0 as CFString, refcon)
        }
        // the first three carry everything we need
        let ready = results.prefix(3).allSatisfy { $0 == .success || $0 == .notificationAlreadyRegistered }
        guard ready || attempt >= 15 else {
            Log.debug("observer not ready (\(results[0].rawValue)), retry \(attempt + 1)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self else { return }
                self.queue.async {
                    guard self.pid == pid else { return }
                    AX.set(element, "AXManualAccessibility", kCFBooleanTrue)
                    DispatchQueue.main.async { self.attachObserver(pid: pid, element: element, attempt: attempt + 1) }
                }
            }
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        queue.async {
            guard self.pid == pid else {
                DispatchQueue.main.async {
                    CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
                }
                return
            }
            self.observer = obs
            if attempt > 0 { self.focused = nil; self.lastRawFocus = nil; self.focusChanged() }
            else { self.observeFocusedElement() }
        }
    }

    private func detach() {
        if let obs = observer {
            DispatchQueue.main.async {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
            }
        }
        observer = nil
        appElement = nil
        focused = nil
        lastRawFocus = nil
        elementObserved = nil
        stopPolling()
        generation += 1
        pending?.cancel()
        resetField()
        DispatchQueue.main.async { self.onReset?() }
    }

    fileprivate func handle(_ notification: String) {
        queue.async {
            switch notification {
            case kAXFocusedUIElementChangedNotification, kAXFocusedWindowChangedNotification:
                self.focusChanged()
            case kAXUIElementDestroyedNotification:
                // closing a tab destroys hundreds of elements at once: check focus once afterwards
                self.focusWork?.cancel()
                let work = DispatchWorkItem { [weak self] in self?.focusChanged() }
                self.focusWork = work
                self.queue.asyncAfter(deadline: .now() + 0.08, execute: work)
            case kAXValueChangedNotification:
                self.valueChanged()
            case kAXSelectedTextChangedNotification:
                self.scheduleSnapshot(after: 0.12)
            case kAXWindowMovedNotification, kAXWindowResizedNotification:
                self.forgetPlaces()
                DispatchQueue.main.async { self.onGeometryChange?() }
            default: break
            }
        }
    }

    /// The text changed: shift the underlines at once, re-read shortly.
    private func valueChanged() {
        if let el = focused, let count = AX.characterCount(el) {
            // the field was emptied (a chat message was sent): what was known about the old text, such as
            // which words were already fixed at which place, says nothing about the next one
            if count == 0, let last = lastCount, last > 0 {
                generation += 1
                DispatchQueue.main.async { self.onEmptied?(el); self.onReset?() }
            }
            if let last = lastCount, last != count, let caret = AX.selection(el) {
                let delta = count - last
                let before = lastSelection
                lastSelection = caret
                if let before, before.length > 0, caret.length == 0, caret.location >= before.location,
                   caret.location - NSMaxRange(before) == delta {
                    // typed or pasted over a selection: it was taken out and the new text put in its place
                    noteEdit(caret: before.location, delta: -before.length)
                    noteEdit(caret: caret.location, delta: caret.location - before.location)
                } else {
                    noteEdit(caret: caret.location, delta: delta)
                }
            }
            lastCount = count
        }
        scheduleSnapshot(after: 0.18)
    }

    /// One edit, as the caret after it and the change in length: `delta` characters put in before the caret,
    /// or `-delta` taken out from the caret on.
    private func noteEdit(caret: Int, delta: Int) {
        guard delta != 0 else { return }
        let start = delta > 0 ? caret - delta : caret
        editSeq += 1
        edits.append((editSeq, start, delta > 0 ? caret : caret - delta, delta))
        if edits.count > 300 { edits.removeFirst(edits.count - 300) }
        forgetPlaces(from: start)
        DispatchQueue.main.async { self.onEdit?(caret, delta) }
    }

    // MARK: watching the focused field itself

    /// Some apps (Notes, Chromium and Electron apps) only tell observers of the field itself that its text
    /// changed, and some tell nobody. So the field is observed directly, and also checked twice a second:
    /// two cheap reads (length and caret), and only while a text field has focus.
    private func observeFocusedElement() {
        guard let obs = observer else { return }
        let names = [kAXValueChangedNotification, kAXSelectedTextChangedNotification] as [CFString]
        if let old = elementObserved { names.forEach { AXObserverRemoveNotification(obs, old, $0) } }
        elementObserved = nil
        guard let el = focused, pid != ownPID else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        names.forEach { AXObserverAddNotification(obs, el, $0, refcon) }
        elementObserved = el
    }

    private func startPolling() {
        guard poller == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let every = slowApp ? 1.2 : 0.45
        timer.schedule(deadline: .now() + every, repeating: every, leeway: .milliseconds(120))
        timer.setEventHandler { [weak self] in self?.poll() }
        timer.resume()
        poller = timer
    }

    private func stopPolling() {
        poller?.cancel()
        poller = nil
    }

    /// Twice a second while an app is in front: did focus move without a notification (Notes swaps its
    /// text view for each note; web pages move focus silently), and did the focused field's text change?
    private func poll() {
        guard enabled, appElement != nil else { return }
        if let b = bundleID, excluded.contains(b) { return }
        if let app = appElement, let now = AX.element(app, kAXFocusedUIElementAttribute),
           lastRawFocus.map({ !CFEqual(now, $0) }) ?? true {
            focusChanged()
            return
        }
        guard let el = focused else { return }
        if let count = AX.characterCount(el), count != lastCount {
            valueChanged()
            return
        }
        let sel = AX.selection(el)
        if sel != lastSelection {
            lastSelection = sel
            scheduleSnapshot(after: 0.05)
        }
    }

    private func focusChanged() {
        guard let app = appElement else { return }
        let el = AX.element(app, kAXFocusedUIElementAttribute)
        switch (el, lastRawFocus) {
        case (nil, nil): return
        case let (a?, b?) where CFEqual(a, b): return
        default: break
        }
        lastRawFocus = el
        focused = el.flatMap { Self.isCheckable($0) && !Self.isAddressBar($0, app: bundleID) ? $0 : nil }
        focusedKind = focused.map(Self.fieldKind) ?? .text
        observeFocusedElement()
        Log.debug("focus \(bundleID ?? "?") role=\(el.flatMap { AX.attribute($0, kAXRoleAttribute) as String? } ?? "none") checkable=\(focused != nil)")
        lastCount = focused.flatMap { AX.characterCount($0) }
        generation += 1
        resetField()
        DispatchQueue.main.async { self.onReset?() }
        scheduleSnapshot(after: 0.05)
    }

    /// Read once per focus: every attribute is a call to the other app.
    static func fieldKind(of el: AXUIElement) -> FieldKind {
        let role: String? = AX.attribute(el, kAXRoleAttribute)
        let subrole: String? = AX.attribute(el, kAXSubroleAttribute)
        if role == "AXSearchField" || role == kAXComboBoxRole || subrole == kAXSearchFieldSubrole { return .search }
        return FieldKind.from(labels: labels(of: el))
    }

    private static func labels(of el: AXUIElement) -> [String] {
        [kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXTitleAttribute, kAXIdentifierAttribute]
            .compactMap { AX.attribute(el, $0) as String? }
    }

    /// Editable text, never a password field.
    static func isCheckable(_ el: AXUIElement) -> Bool {
        let role: String? = AX.attribute(el, kAXRoleAttribute)
        let subrole: String? = AX.attribute(el, kAXSubroleAttribute)
        if subrole == kAXSecureTextFieldSubrole || role == "AXSecureTextField" { return false }
        guard AX.selection(el) != nil else { return false }
        if FieldKind.isPassword(labels: labels(of: el)) { return false }
        if let role, textRoles.contains(role) { return true }
        // Web content (contenteditable in Safari, Chrome, Electron)
        if AX.element(el, "AXEditableAncestor") != nil { return true }
        return AX.isSettable(el, kAXValueAttribute)
    }

    /// Web browsers. Their own text fields (the address bar, find on page) are part of the browser, not of a
    /// web page.
    static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly", "app.zen-browser.zen", "com.kagi.kagimacOS", "net.waterfox.waterfox", "org.torproject.torbrowser",
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.dev", "com.google.Chrome.canary",
        "org.chromium.Chromium", "com.brave.Browser", "com.brave.Browser.beta", "com.microsoft.edgemac",
        "company.thebrowser.Browser", "company.thebrowser.dia", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
        "com.operasoftware.OperaGX", "ai.perplexity.comet", "com.sigmaos.sigmaos.macos", "com.openai.atlas",
    ]

    /// A web or email address is typed here, so nothing in it is ever checked: a field that says so ("Address and
    /// search bar", "Search or enter website name"), and in a web browser every one-line field that is not part
    /// of a web page, whatever language the browser speaks.
    static func isAddressBar(_ el: AXUIElement, app bundleID: String?) -> Bool {
        if FieldKind.isAddress(labels: labels(of: el)) { return true }
        guard let bundleID, browsers.contains(bundleID) else { return false }
        let role: String? = AX.attribute(el, kAXRoleAttribute)
        guard role != kAXTextAreaRole else { return false }
        return !isInWebPage(el)
    }

    /// True when the element sits inside a web page (a web area), however deep.
    static func isInWebPage(_ el: AXUIElement) -> Bool {
        var current: AXUIElement? = el
        for _ in 0..<40 {
            guard let e = current else { return false }
            let role: String? = AX.attribute(e, kAXRoleAttribute)
            if role == "AXWebArea" { return true }
            if role == kAXWindowRole || role == kAXApplicationRole { return false }
            current = AX.element(e, kAXParentAttribute)
        }
        return false
    }

    // MARK: reading

    /// A read is due soon because a word was just finished. Typing on does not push it back.
    private var urgent = false

    /// Called from the key monitor (main thread) when a typed key finished a word: a space, punctuation or a
    /// new line. The word is read and checked at once instead of waiting for typing to pause, also in apps
    /// that do not report their text changes (those are otherwise only seen by the twice-a-second check).
    func wordFinished() {
        queue.async { self.scheduleSnapshot(after: Self.wordFinishedDelay, urgent: true) }
    }

    /// Time for the app to take the key in before the field is read.
    static let wordFinishedDelay = 0.03

    /// `urgent`: a word was just finished. Otherwise every change pushes the read back by `delay`, so a read
    /// waits for a pause in typing, but never past an urgent one already waiting.
    private func scheduleSnapshot(after delay: Double, urgent isUrgent: Bool = false) {
        if urgent, let pending, !pending.isCancelled { return }
        pending?.cancel()
        urgent = isUrgent
        let item = DispatchWorkItem { [weak self] in
            self?.urgent = false
            self?.takeSnapshot()
        }
        pending = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func takeSnapshot() {
        guard enabled, let el = focused else { return }
        if let b = bundleID, excluded.contains(b) { return }
        // the system is protecting what is typed (a password field, whatever the field says it is)
        if IsSecureEventInputEnabled() {
            Log.debug("secure input is on: not reading")
            DispatchQueue.main.async { self.onReset?() }
            return
        }
        generation += 1
        let gen = generation
        let started = Date()
        let selection = AX.selection(el)
        lastSelection = selection
        let count = AX.characterCount(el) ?? -1
        // emptied since the last look (a message sent in an app that does not report its changes)
        if count == 0, let last = lastCount, last > 0 { DispatchQueue.main.async { self.onEmptied?(el) } }
        if count >= 0 { lastCount = count }

        // What to read: the visible text if the field says what that is, else a window around the caret.
        var window: NSRange
        if let visible = AX.range(el, kAXVisibleCharacterRangeAttribute), visible.length > 0 {
            window = visible
        } else if count >= 0 {
            window = NSRange(location: 0, length: count)
        } else {
            window = NSRange(location: 0, length: 0)
        }
        let maxLength = slowApp ? 2000 : 6000
        if window.length > maxLength {
            let caret = selection?.location ?? window.location
            let start = max(window.location, min(caret - maxLength / 2, window.location + window.length - maxLength))
            window = NSRange(location: start, length: maxLength)
        }

        var text: String? = window.length > 0 ? AX.string(el, in: window) : nil
        if text == nil {
            // Some apps have no ranged read: take the whole value and cut the same window out of it.
            guard let value: String = AX.attribute(el, kAXValueAttribute) else { return }
            let ns = value as NSString
            if window.length == 0 || window.location + window.length > ns.length {
                window = NSRange(location: 0, length: min(ns.length, maxLength))
                if ns.length > maxLength, let caret = selection?.location {
                    window.location = max(0, min(caret - maxLength / 2, ns.length - maxLength))
                }
            }
            text = ns.substring(with: window)
        }
        guard let text, !text.isEmpty else { DispatchQueue.main.async { self.onReset?() }; return }
        Log.debug("snapshot gen=\(gen) offset=\(window.location) len=\((text as NSString).length) sel=\(selection.map { "\($0.location),\($0.length)" } ?? "-")")
        noteChanges(el, offset: window.location, text: text as NSString, count: count)
        var snap = TextSnapshot(generation: gen, pid: pid, bundleID: bundleID, element: el, offset: window.location,
                                text: text, selection: selection, frame: AX.frame(el), fieldKind: focusedKind)
        snap.edits = editSeq
        snap.taken = started
        snap.readMs = Date().timeIntervalSince(started) * 1000
        noteReadTime(snap.readMs)
        onSnapshot?(snap)
    }

    /// Keeps the last reads' times and switches slow mode on or off for the app in front.
    private func noteReadTime(_ ms: Double) {
        readTimes.append(ms)
        if readTimes.count > 8 { readTimes.removeFirst() }
        guard readTimes.count >= 5 else { return }
        let median = readTimes.sorted()[readTimes.count / 2]
        let slow = median > Self.slowReadMs
        guard slow != slowApp else { return }
        slowApp = slow
        Log.debug("\(bundleID ?? "?") reads in \(Int(median)) ms: \(slow ? "reading less" : "back to normal")")
        stopPolling()
        startPolling()
    }

    /// True while `snap` is still the newest reading of the field.
    func isCurrent(_ snap: TextSnapshot) -> Bool { snap.generation == generation }

    // MARK: the word at the caret (word help)

    /// The word word help is about, read fresh from the field: the selected word, or the word the caret is in or
    /// has just finished.
    struct CaretWord {
        let element: AXUIElement
        /// A stretch of the field around the word, and where it starts in the field (UTF-16).
        let text: String
        let offset: Int
        /// The word, in the field's full text.
        let range: NSRange
        /// The caret is right after the word with nothing selected: the word may not be finished yet.
        let atEnd: Bool
        /// The word was selected (double-clicked, or picked out by hand), not just touched by the caret.
        let selected: Bool
        /// Where the word is on screen (AppKit coordinates), or nil when the app will not say.
        let rect: CGRect?
        let fieldKind: FieldKind
    }

    /// Reads the word at the caret on the AX queue and hands it to `done` on the main thread (nil: no word there,
    /// no field, or a field Typefix does not read).
    func caretWord(_ done: @escaping @MainActor (CaretWord?) -> Void) {
        queue.async {
            let word = self.readCaretWord()
            DispatchQueue.main.async { MainActor.assumeIsolated { done(word) } }
        }
    }

    private func readCaretWord() -> CaretWord? {
        guard enabled, let el = focused, !IsSecureEventInputEnabled() else { return nil }
        if let b = bundleID, excluded.contains(b) { return nil }
        guard let sel = AX.selection(el) else { return nil }
        let count = AX.characterCount(el)
        let start = max(0, sel.location - 400)
        var end = sel.location + sel.length + 200
        if let count { end = min(end, count) }
        guard end > start else { return nil }
        var window = NSRange(location: start, length: end - start)
        var text = AX.string(el, in: window)
        if text == nil, let value: String = AX.attribute(el, kAXValueAttribute) {
            let ns = value as NSString
            window = NSIntersectionRange(window, NSRange(location: 0, length: ns.length))
            text = ns.substring(with: window)
        }
        guard let text, let local = Self.wordRange(in: text as NSString, selection: NSRange(location: sel.location - window.location, length: sel.length))
        else { return nil }
        let range = NSRange(location: window.location + local.location, length: local.length)
        let atEnd = sel.length == 0 && sel.location == NSMaxRange(range)
        let rect = rects(for: [range], in: el).first ?? nil
        return CaretWord(element: el, text: text, offset: window.location, range: range, atEnd: atEnd,
                         selected: sel.length > 0, rect: rect, fieldKind: focusedKind)
    }

    /// Letters, and the apostrophes and hyphens inside a word ("don't", "well-known").
    private static let wordInside = CharacterSet.letters.union(CharacterSet(charactersIn: "'\u{2019}-"))

    /// The word for word help in `text`, given the selection there: a selected word (one word, spaces around it
    /// trimmed), else the word the caret is in or right after ("walked|", "wal|ked", "walked |").
    static func wordRange(in text: NSString, selection sel: NSRange) -> NSRange? {
        func isWord(_ i: Int) -> Bool {
            i >= 0 && i < text.length && (Unicode.Scalar(text.character(at: i)).map(wordInside.contains) ?? false)
        }
        guard sel.location >= 0, NSMaxRange(sel) <= text.length else { return nil }
        var lo: Int, hi: Int
        if sel.length > 0 {
            lo = sel.location; hi = NSMaxRange(sel)
            while lo < hi, !isWord(lo) { lo += 1 }
            while hi > lo, !isWord(hi - 1) { hi -= 1 }
            guard hi > lo, (lo..<hi).allSatisfy(isWord), hi - lo <= 40 else { return nil }
        } else {
            var caret = sel.location
            // just after a word and a space: the word just finished
            if !isWord(caret - 1), !isWord(caret), caret > 0,
               let c = Unicode.Scalar(text.character(at: caret - 1)), c == " " {
                caret -= 1
            }
            lo = caret; hi = caret
            while isWord(lo - 1) { lo -= 1 }
            while isWord(hi) { hi += 1 }
        }
        // apostrophes and hyphens at the edges are quotes and dashes, not part of the word
        let edge = CharacterSet(charactersIn: "'\u{2019}-")
        while lo < hi, let c = Unicode.Scalar(text.character(at: lo)), edge.contains(c) { lo += 1 }
        while hi > lo, let c = Unicode.Scalar(text.character(at: hi - 1)), edge.contains(c) { hi -= 1 }
        guard hi > lo, hi - lo <= 40 else { return nil }
        return NSRange(location: lo, length: hi - lo)
    }

    // MARK: where the words are on screen

    /// A word's box as last measured (Accessibility coordinates). A box found through the field's text pieces
    /// keeps that piece (`anchor`) and where it was, so it can be checked with one call.
    private struct Measured { let rect: CGRect; let anchor: AXUIElement?; let anchorFrame: CGRect? }
    /// Boxes are kept until the text before the word changes, the field scrolls or the window moves. Without
    /// this every key asked the app again where every underlined word is: after a big paste, hundreds of calls
    /// per key, which also made the app itself slow to type in.
    private var measured: [NSRange: Measured] = [:]
    private var measuredIn: AXUIElement?
    private var lineHeight: CGFloat?
    /// Whether the field measures character ranges itself; nil until known. Chromium and Electron fields do not,
    /// and asking them first costs several calls for every word.
    private var fieldMeasures: Bool?
    private var fieldMisses = 0
    /// Measuring a word here is costly (text pieces, or an app slow to answer): while the user types, a word
    /// that moved is hidden until the next reading rather than measured again on every key.
    private var piecesUsed = false
    var costly: Bool { piecesUsed || slowApp }

    /// Where the caret is now, for a reading taken before the latest edits. Runs on the AX queue.
    func selection(since snap: TextSnapshot) -> NSRange? { editSeq == snap.edits ? snap.selection : lastSelection }

    /// The edit seen by this monitor since `seq` moved these ranges: where they are now, or nil for a range an
    /// edit touched. Runs on the AX queue.
    func current(_ ranges: [NSRange], since seq: Int) -> [NSRange?] {
        let later = edits.filter { $0.seq > seq }
        guard !later.isEmpty else { return ranges }
        guard let first = edits.first, first.seq <= seq + 1 else { return ranges.map { _ in nil } }
        return ranges.map { r in
            later.reduce(Optional(r)) { r, e in r.flatMap { EditShift.follow($0, start: e.start, end: e.end, delta: e.delta) } }
        }
    }

    /// Screen rectangles (AppKit coordinates) for ranges in the field. Runs on the AX queue. Words covered by
    /// another app's window get nil, like words scrolled out of view, and so does a box that cannot be a word's.
    /// `measure` false: only boxes already known are given (typing in a field where measuring is costly).
    func rects(for ranges: [NSRange], in element: AXUIElement, measure: Bool = true) -> [CGRect?] {
        if measuredIn.map({ !CFEqual($0, element) }) ?? true {
            resetPlaces()
            measuredIn = element
        }
        if measure { checkPlaces(element, ranges) }
        var frames: [(AXUIElement, CGRect?)] = []
        let raw: [CGRect?] = ranges.map { r in
            if let m = measured[r] { return m.rect }
            guard measure, let m = self.measure(r, in: element, frames: &frames) else { return nil }
            if measured.count > 800 { measured.removeAll() }
            measured[r] = m
            return m.rect
        }
        guard raw.contains(where: { $0 != nil }) else { return raw }
        let height = WordRects.lineHeight(raw.compactMap { $0 }, known: lineHeight)
        lineHeight = height
        let occlusion = AX.pid(element).map { Occlusion(target: $0) }
        return zip(ranges, raw).map { r, rect in
            guard let rect else { return nil }
            guard WordRects.plausible(rect, length: r.length, lineHeight: height) else {
                Log.debug("not a word's box: \(r.location),\(r.length) \(Int(rect.width))x\(Int(rect.height))")
                return nil
            }
            guard occlusion?.isVisible(rect) ?? true else { return nil }
            return rect.flippedToCocoa
        }
    }

    private func measure(_ r: NSRange, in element: AXUIElement, frames: inout [(AXUIElement, CGRect?)]) -> Measured? {
        if fieldMeasures != false, let rect = AX.bounds(element, for: r), rect.width > 0.5 {
            fieldMeasures = true
            return Measured(rect: rect, anchor: nil, anchorFrame: nil)
        }
        guard let (rect, anchor) = textRuns(element)?.locate(r) else { return nil }
        piecesUsed = true
        if fieldMeasures == nil {
            fieldMisses += 1
            if fieldMisses >= 3 { fieldMeasures = false }
        }
        let frame: CGRect?
        if let known = frames.first(where: { CFEqual($0.0, anchor) }) {
            frame = known.1
        } else {
            frame = AX.frame(anchor)
            frames.append((anchor, frame))
        }
        return Measured(rect: rect, anchor: anchor, anchorFrame: frame)
    }

    /// The field may have scrolled, or its lines moved, without the text changing: one known word (or the text
    /// piece it is in) is measured again, and if it moved every box is measured afresh.
    private func checkPlaces(_ element: AXUIElement, _ ranges: [NSRange]) {
        guard let r = ranges.first(where: { measured[$0] != nil }), let m = measured[r] else { return }
        let still: Bool
        if let anchor = m.anchor {
            // only where the piece starts: a paragraph that grows by a line has not moved
            let now = AX.frame(anchor)
            still = now.map { n in m.anchorFrame.map { abs(n.minX - $0.minX) < 1 && abs(n.minY - $0.minY) < 1 } ?? false } ?? false
        } else {
            let now = AX.bounds(element, for: r)
            still = now.map { n in abs(n.minX - m.rect.minX) < 1 && abs(n.minY - m.rect.minY) < 1 && abs(n.width - m.rect.width) < 1 } ?? false
        }
        if !still {
            Log.debug("words moved: measuring again")
            forgetPlaces()
        }
    }

    /// Every measured box goes (the field scrolled, the window moved). On the AX queue.
    private func forgetPlaces() { measured.removeAll() }

    /// From the main thread: the user scrolled.
    func placesMoved() { queue.async { self.forgetPlaces() } }

    /// The text changed from `location` on, so words from there on may have moved.
    private func forgetPlaces(from location: Int) {
        guard !measured.isEmpty else { return }
        measured = measured.filter { NSMaxRange($0.key) < location }
    }

    /// Another field: nothing about the old one's geometry holds.
    private func resetPlaces() {
        measured.removeAll()
        measuredIn = nil
        lineHeight = nil
        fieldMeasures = nil
        fieldMisses = 0
        piecesUsed = false
        runsCache = nil
    }

    /// Focus moved: forget the old field's geometry, readings and edits.
    private func resetField() {
        resetPlaces()
        lastRead = nil
        edits.removeAll()
    }

    /// Compares a reading with the last one, so boxes after a change nobody reported are measured again.
    private func noteChanges(_ element: AXUIElement, offset: Int, text: NSString, count: Int) {
        defer { lastRead = (element, offset, text, count) }
        guard let last = lastRead, CFEqual(last.element, element) else { return }
        if let at = TextChange.first(old: (last.offset, last.text), new: (offset, text), lengthChanged: last.count != count) {
            forgetPlaces(from: at)
            // the pieces hold their own text and may have been rebuilt, even when the length stayed the same
            runsCache = nil
        }
    }

    /// Text pieces of a field without geometry of its own, kept until its text changes.
    private var runsCache: (element: AXUIElement, count: Int?, runs: AX.TextRuns?)?

    private func textRuns(_ element: AXUIElement) -> AX.TextRuns? {
        let count = AX.characterCount(element)
        if let c = runsCache, c.count == count, CFEqual(c.element, element) { return c.runs }
        let runs = AX.TextRuns(element)
        runsCache = (element, count, runs)
        return runs
    }
}

private func axCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
                        _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    Unmanaged<TextMonitor>.fromOpaque(refcon).takeUnretainedValue().handle(notification as String)
}
