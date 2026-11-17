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
    let selection: NSRange?
    /// The field's frame in Accessibility coordinates, used to clip underlines while scrolling.
    let frame: CGRect?
    var fieldKind: FieldKind = .text
    /// When the read started, and how long reading the field took (ms).
    var taken = Date()
    var readMs: Double = 0

    var input: CheckInput {
        CheckInput(generation: generation, offset: offset, text: text, selection: selection, fieldKind: fieldKind)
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
                DispatchQueue.main.async { self.onReset?() }
            }
            if let last = lastCount, last != count, let caret = AX.selection(el) {
                let delta = count - last
                lastSelection = caret
                DispatchQueue.main.async { self.onEdit?(caret.location, delta) }
            }
            lastCount = count
        }
        scheduleSnapshot(after: 0.18)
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
        focused = el.flatMap { Self.isCheckable($0) ? $0 : nil }
        focusedKind = focused.map(Self.fieldKind) ?? .text
        observeFocusedElement()
        Log.debug("focus \(bundleID ?? "?") role=\(el.flatMap { AX.attribute($0, kAXRoleAttribute) as String? } ?? "none") checkable=\(focused != nil)")
        lastCount = focused.flatMap { AX.characterCount($0) }
        generation += 1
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
        var snap = TextSnapshot(generation: gen, pid: pid, bundleID: bundleID, element: el, offset: window.location,
                                text: text, selection: selection, frame: AX.frame(el), fieldKind: focusedKind)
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

    /// Screen rectangles (AppKit coordinates) for ranges in the field. Runs on the AX queue.
    /// Words covered by another app's window get nil, like words scrolled out of view.
    func rects(for ranges: [NSRange], in element: AXUIElement) -> [CGRect?] {
        let occlusion = AX.pid(element).map { Occlusion(target: $0) }
        return ranges.map { r in
            guard let rect = AX.bounds(element, for: r).flatMap({ $0.width > 0.5 ? $0 : nil })
                    ?? textRuns(element)?.bounds(for: r),
                  rect.width > 0.5, rect.height > 2, rect.height < 400,
                  occlusion?.isVisible(rect) ?? true
            else { return nil }
            return rect.flippedToCocoa
        }
    }

    /// Text pieces of a field without geometry of its own, kept until its text changes.
    private var runsCache: (element: AXUIElement, generation: Int, count: Int?, runs: AX.TextRuns?)?

    private func textRuns(_ element: AXUIElement) -> AX.TextRuns? {
        let count = AX.characterCount(element)
        if let c = runsCache, c.generation == generation, c.count == count, CFEqual(c.element, element) { return c.runs }
        let runs = AX.TextRuns(element)
        runsCache = (element, generation, count, runs)
        return runs
    }
}

private func axCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
                        _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    Unmanaged<TextMonitor>.fromOpaque(refcon).takeUnretainedValue().handle(notification as String)
}
