import ApplicationServices
import Cocoa
import Combine
import SwiftUI
import TypefixEngine

/// Wires text reading, checking, underlines and the fix card together.
@MainActor
final class Coordinator {
    let model: AppModel
    private let monitor = TextMonitor()
    private let checker = Checker()
    private let overlay = OverlayController()
    private let panel = SuggestionPanelController()
    /// The word card (⌃⌥W): spellings, or other words, for the word at the caret.
    private let wordCard = WordCardController()
    /// The field the word card's word is in.
    private var wordCardField: AXUIElement?
    /// The "Other words" button under a double-clicked word, and the word card it opened (to bring it the model's
    /// order when that comes after the click).
    private let wordPill = WordPillController()
    private var pillField: AXUIElement?
    private var pillCard: (range: NSRange, word: String, ticket: Int)?
    /// Counts double-clicks: a key, click, scroll or settings change since a double-click moves it on, so the
    /// button for that double-click is not shown when its words arrive late.
    private var pillRequest = 0
    /// Press and hold on a word: where the button went down, until it comes up, the pointer moves or a key is hit.
    private var press: (point: CGPoint, work: DispatchWorkItem)?
    /// The word card was opened by the press still going on: dragging on (to select or move text) closes it.
    private var pressOpenedCard = false
    private static let holdTime = 0.45, holdSlack: CGFloat = 4
    private var snapshot: TextSnapshot?
    private var findings: [Finding] = []
    private let ignored = LockedSet()
    private var seenWords: Set<String> = []
    private var seenFindings: Set<String> = []
    private var monitors: [Any] = []
    private var hoverCandidate: (id: String, since: Date)?
    private var hoverTimer: Timer?
    private var scrollWork: DispatchWorkItem?
    private var started = false

    // auto mode
    private var marks: [AutoMark] = []
    private var lastInsert = Date.distantPast
    private var lastEdit = Date.distantPast
    private var autoQueue: [String: Date] = [:]   // finding id -> when it became due
    /// "word@location" -> how often a fix was tried there and when last. A fix that did not go in (the caret was
    /// in the way, the app was busy) is tried again a little later, a few times; a word Typefix or the user
    /// settled is left alone for good.
    private var autoTried: [String: (count: Int, last: Date)] = [:]
    private static let autoAttempts = 3, autoRetryAfter: TimeInterval = 1.5
    private var autoTimer: Timer?
    /// Where Typefix changed a word in this field. The place follows the text as it is edited, and a word that
    /// stands there is never changed on its own again: when the writer goes back and changes a fixed word, by
    /// hand or with the app's own Undo, what they wrote stays.
    private struct FixedSpot {
        var range: NSRange
        let original: String, fixed: String
        var changed = false     // the writer edited the place after the fix
        var restored = false    // they put the typed word back, and that has been learned
    }
    private var fixedSpots: [FixedSpot] = []
    /// Text pasted into this field (or put in by another app, or by dictation): underlined like any other, but
    /// never changed on its own. Auto mode is for what the user types.
    private var pasted = TextSpans()
    private var lastPasteKey = Date.distantPast
    /// One measuring of the underlines at a time; edits made meanwhile are measured once it is done (true when
    /// all of those came from typing).
    private var repositioning = false
    private var repositionAgain: Bool?
    private var autoBusy = false
    private var lastTyped = Date.distantPast       // last key that typed text
    private var lastCorrection = Date.distantPast  // last delete, arrow, shortcut or click: the user is editing
    private lazy var learner = WordLearner(dictionary: model.dictionary)
    private var history = FixHistory<AXUIElement>()
    /// Hands the fixes the user picked to the engine whenever they change (here or in Settings).
    private var fixesWatch: AnyCancellable?
    private let hotKeys = HotKeys()

    init(model: AppModel) {
        self.model = model
    }

    func boot() {
        let report: @Sendable (EngineState) -> Void = { [weak self] state in
            Log.debug("engine \(state)")
            DispatchQueue.main.async {
                self?.model.engine = state
                if state == .dictionaryReady || state == .ready { self?.monitor.refresh() }
            }
        }
        checker.load(modelURL: model.models.installedURL, personal: model.dictionary.set, state: report)
        fixesWatch = model.dictionary.$learnedFixes.removeDuplicates().sink { [weak self] in self?.checker.setLearnedFixes($0) }
        model.models.onChange = { [weak self] url in self?.checker.setModel(url, state: report) }
        model.onChange = { [weak self] in self?.applySettings() }
        model.onTrusted = { [weak self] in self?.start() }
        // from the menu, which has just closed: the keyboard needs a moment to get back to the field
        model.onUndoFix = { [weak self] id in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self?.undoFix(id) }
        }
        model.onClearFixes = { [weak self] in self?.clearHistory() }
        hotKeys.onPress = { [weak self] action in
            switch action {
            case .fixNearest: self?.fixNearest()
            case .undoLast: self?.undoLast()
            case .fixSentence: self?.fixSentence()
            case .wordHelp: self?.wordHelp()
            }
        }
        if model.trusted { start() } else { model.watchTrust() }
        trackFrontApp()
    }

    /// Starts reading text; needs the Accessibility permission.
    func start() {
        guard !started, AXIsProcessTrusted() else { return }
        started = true
        wireMonitor()
        wirePanel()
        installEventMonitors()
        monitor.start()
        applySettings()
    }

    private func applySettings() {
        monitor.setEnabled(model.enabled, excluded: model.excluded)
        let options = CheckOptions(capitals: model.capitals, grammar: model.grammar,
                                   languages: LanguageChoice(main: model.mainLanguage, others: model.otherLanguages))
        if checker.optionsOn != options {
            checker.setOptions(options)
            monitor.refresh()
        }
        if !model.enabled { overlay.clear(); panel.hide(); wordCard.hide(); marks = [] }
        if !model.autoFix { autoQueue.removeAll() }
        let fixKeys: Set<HotKeys.Action> = [.fixNearest, .undoLast, .fixSentence]
        var keys: Set<HotKeys.Action> = []
        if model.enabled && model.shortcuts { keys.formUnion(fixKeys) }
        if model.enabled && model.wordHelp { keys.insert(.wordHelp) }
        hotKeys.setEnabled(keys)
        model.shortcutTaken = model.enabled && model.shortcuts && fixKeys.contains { !hotKeys.holds($0) }
        model.wordHelpTaken = model.enabled && model.wordHelp && !hotKeys.holds(.wordHelp)
        if !model.enabled || !model.wordHelp { wordCard.hide() }
        if !model.enabled || !model.wordHelp || !model.wordPill { dropPill() }
    }

    private func trackFrontApp() {
        let update: (NSRunningApplication?) -> Void = { [weak self] app in
            guard let self, let app, let id = app.bundleIdentifier, app.processIdentifier != getpid() else { return }
            self.model.frontApp = FrontApp(name: app.localizedName ?? id, bundleID: id, icon: app.icon)
        }
        update(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { update(app) }
        }
    }

    // MARK: text -> findings -> underlines

    private func wireMonitor() {
        monitor.onReset = { [weak self] in
            guard let self else { return }
            if self.model.learnWords, self.learner.finish() { self.checker.setPersonal(self.model.dictionary.set) }
            self.snapshot = nil
            self.findings = []
            self.marks = []
            self.autoQueue.removeAll()
            self.autoTried.removeAll()  // keyed by position, so it only means something within one field
            self.fixedSpots.removeAll()
            self.pasted.removeAll()
            self.overlay.clear(animated: true)
            self.panel.hide()
            self.wordCard.hide()
            self.dropPill()
        }
        monitor.onEmptied = { [weak self] element in self?.history.emptied(element) }
        monitor.onGeometryChange = { [weak self] in self?.reposition(typing: false) }
        monitor.onEdit = { [weak self] caret, delta in self?.edited(caret: caret, delta: delta) }
        let monitor = self.monitor, checker = self.checker, ignored = self.ignored
        // Looks up where each finding is on screen (AX queue), then draws (main).
        let place: @Sendable ([Finding], TextSnapshot, Bool) -> Void = { [weak self] found, snap, final in
            monitor.queue.async {
                guard monitor.isCurrent(snap) else { return }
                // what was typed while the text was checked moves the words after it, and drops a word it touched
                var snap = snap
                let fresh = monitor.editSeq == snap.edits
                snap.selection = monitor.selection(since: snap)
                var moved: [Finding] = []
                for (f, range) in zip(found, monitor.current(found.map(\.range), since: snap.edits)) {
                    guard let range else { continue }
                    var f = f
                    f.range = range
                    f.rect = .zero
                    moved.append(f)
                }
                // only the words nearest the caret are measured: after a big paste the rest wait their turn. A word
                // without a box is still fixed, it just has no underline.
                let caret = snap.selection?.location ?? snap.offset
                let near = moved.indices.sorted {
                    abs(moved[$0].range.location - caret) < abs(moved[$1].range.location - caret)
                }.prefix(Coordinator.measuredLimit)
                let rects = monitor.rects(for: near.map { moved[$0].range }, in: snap.element)
                for (i, rect) in zip(near, rects) { moved[i].rect = rect ?? .zero }
                let clip = snap.frame?.flippedToCocoa
                DispatchQueue.main.async { self?.show(moved, snap, clip: clip, final: final, fresh: fresh) }
            }
        }
        monitor.onSnapshot = { snap in
            checker.check(snap.input, ignored: ignored.values,
                          partial: { place($0, snap, false) }, done: { place($0, snap, true) })
        }
    }

    /// `fresh`: nothing was typed since the field was read, so `snap.text` is the field's text as it is now.
    private func show(_ placed: [Finding], _ snap: TextSnapshot, clip: CGRect?, final: Bool, fresh: Bool) {
        guard model.enabled else { return }
        var list = placed
        if !final {
            // a word the model has ranked keeps that ranking while it reads the sentence again with the words
            // typed since: the first result back is the dictionary's own guess, which is less sure
            list = list.map { f in
                guard !f.ranked, let old = findings.first(where: { $0.id == f.id && $0.ranked && $0.word == f.word && $0.range == f.range })
                else { return f }
                var kept = old
                kept.rect = f.rect
                return kept
            }
            // suspicious words wait for the LM; keep the ones already shown until its result arrives,
            // as long as the word is still there
            let ids = Set(list.map(\.id))
            let text = snap.text as NSString
            list += findings.filter { f in
                let local = NSRange(location: f.range.location - snap.offset, length: f.range.length)
                return f.flag == .suspicious && !ids.contains(f.id) && local.location >= 0
                    && local.location + local.length <= text.length && text.substring(with: local) == f.word
            }
        }
        // hints can be hidden; a context mix-up sure enough to fix automatically still is
        if !model.showSuspicious { list.removeAll { $0.flag == .suspicious && !($0.context && $0.autoFixable) } }
        snapshot = snap
        findings = list
        if final { model.recordCheck(ms: Date().timeIntervalSince(snap.taken) * 1000, readMs: snap.readMs) }
        if model.learnWords, final, learner.saw(list, text: snap.text) { checker.setPersonal(model.dictionary.set) }
        Log.debug("show final=\(final) \(list.map { "\($0.word)@\(Int($0.rect.minX)),\(Int($0.rect.minY))" })")
        overlay.update(list, clip: clip)
        if let open = panel.finding, let updated = list.first(where: { $0.id == open.id }) { panel.refresh(updated) }
        else if panel.isVisible && final && panel.mark == nil { panel.hide() }
        // ranked fixes (spelling after the AI's pick, capitals) go as soon as they are known; the slower
        // real-word check does not hold them up
        if final && fresh { learnRestoredWords(snap) }
        if model.autoFix { queueAutoFixes(list, snap) }

        // counters
        let words = Set(WordTokenizer.tokens(in: snap.text).filter { $0.kind == .word }
            .map { "\(snap.offset + $0.range.location):\($0.text)" })
        let newWords = words.subtracting(seenWords).count
        seenWords = words
        let newFinds = Set(list.map { "\($0.word)@\($0.range.location)" }).subtracting(seenFindings)
        seenFindings.formUnion(newFinds)
        if newWords > 0 || !newFinds.isEmpty { model.count(checked: newWords, caught: final ? newFinds.count : 0) }
    }

    /// How many underlines are measured after a reading, nearest the caret first.
    nonisolated static let measuredLimit = 60

    /// Window moved, resized or scrolled, or the text moved under the words: same words, new positions. `typing`:
    /// after a key, where a field that is costly to measure only keeps the boxes it knows (words that moved are
    /// hidden until the next reading).
    private func reposition(typing: Bool) {
        guard let snap = snapshot else { return }
        if repositioning {
            repositionAgain = (repositionAgain ?? true) && typing
            return
        }
        // words without a box (out of view, or past the nearest few) wait for the next reading
        let ranges = findings.filter { $0.rect.width > 0 }.map(\.range) + marks.map(\.range)
        guard !ranges.isEmpty else { return }
        repositioning = true
        let monitor = self.monitor
        monitor.queue.async {
            let rects = monitor.rects(for: ranges, in: snap.element, measure: !(typing && monitor.costly))
            let clip = AX.frame(snap.element)?.flippedToCocoa
            DispatchQueue.main.async {
                self.repositioning = false
                // the words are where they were when this was asked; a later edit asks again
                let places = Dictionary(zip(ranges, rects), uniquingKeysWith: { a, _ in a })
                for i in self.findings.indices {
                    if let rect = places[self.findings[i].range] { self.findings[i].rect = rect ?? .zero }
                }
                for i in self.marks.indices {
                    if let rect = places[self.marks[i].range] { self.marks[i].rect = rect ?? .zero }
                }
                self.overlay.update(self.findings, clip: clip, animated: false)
                self.overlay.updateMarks(self.marks)
                if let again = self.repositionAgain {
                    self.repositionAgain = nil
                    self.reposition(typing: again)
                }
            }
        }
    }

    /// Typing: words after the edit shift at once (no waiting for the next check), and a word that
    /// was edited loses its underline.
    private func edited(caret: Int, delta: Int) {
        if delta > 0 { lastInsert = Date() }
        lastEdit = Date()
        if let element = snapshot?.element { history.textChanged(in: element, caret: caret, delta: delta) }
        guard delta != 0 else { return }
        let start = delta > 0 ? caret - delta : caret
        let end = delta > 0 ? caret : caret - delta
        if !autoBusy { followFixedSpots(start: start, end: end, delta: delta) }
        pasted.edit(at: start, delta: delta)
        // more than a key's worth at once: a paste, dictation, or another app putting text in
        if delta > 0, !autoBusy,
           delta >= Self.pastedLength || (delta >= 2 && Date().timeIntervalSince(lastPasteKey) < 2) {
            pasted.add(NSRange(location: start, length: delta))
            Log.debug("pasted \(delta) characters at \(start)")
        }
        guard !findings.isEmpty || !marks.isEmpty else { return }
        findings = findings.compactMap { f in
            guard let r = EditShift.follow(f.range, start: start, end: end, delta: delta) else { return nil }
            var f = f
            f.range = r
            return f
        }
        marks = marks.compactMap { m in
            guard let r = EditShift.follow(m.range, start: start, end: end, delta: delta) else { return nil }
            var m = m
            m.range = r
            return m
        }
        if panel.finding.map({ open in !findings.contains { $0.id == open.id } }) ?? false { panel.hide() }
        if panel.mark.map({ open in !marks.contains { $0.id == open.id } }) ?? false { panel.hide() }
        reposition(typing: true)
    }

    /// Text put in at once that is this long cannot have been typed between two readings of the field.
    nonisolated static let pastedLength = 25

    /// Moves the fixed places along with an edit. An edit inside or right at a place makes it part of the place,
    /// so the place covers whatever the writer turns the word into.
    private func followFixedSpots(start: Int, end: Int, delta: Int) {
        for i in fixedSpots.indices {
            var r = fixedSpots[i].range
            if delta > 0 {
                if start < r.location { r.location += delta }
                // typing on at the end of the place only counts while it can still be the same word
                else if start < NSMaxRange(r) || (start == NSMaxRange(r) && r.length < Self.fixedSpotGrowth) {
                    r.length += delta
                    fixedSpots[i].changed = true
                }
            } else {
                if end <= r.location { r.location += delta }
                else if start < NSMaxRange(r) {
                    let cut = min(end, NSMaxRange(r)) - max(start, r.location)
                    r = NSRange(location: min(start, r.location), length: r.length - cut)
                    fixedSpots[i].changed = true
                }
            }
            fixedSpots[i].range = r
        }
    }

    private static let fixedSpotGrowth = 30, fixedSpotLimit = 300, fixedSpotSlack = 24

    /// True when the word stands at a place Typefix has fixed before.
    private func standsOnFixedSpot(_ range: NSRange) -> Bool {
        fixedSpots.contains { range.location <= NSMaxRange($0.range) && NSMaxRange(range) >= $0.range.location }
    }

    /// The writer put the typed word back by hand: the same as taking the fix back from its blue line, so the
    /// word is not fixed on its own anywhere else either.
    private func learnRestoredWords(_ snap: TextSnapshot) {
        let text = snap.text as NSString
        for i in fixedSpots.indices where !fixedSpots[i].restored {
            var spot = fixedSpots[i]
            var local = NSRange(location: spot.range.location - snap.offset, length: spot.range.length)
            guard local.location >= 0, NSMaxRange(local) <= text.length else { continue }
            if spot.changed {
                // the place holds as many words as the typed text had ("the the" is two): what was typed on after
                // them is new text, to be checked as usual
                let inside = text.substring(with: local) as NSString
                let words = spot.original.split(whereSeparator: \.isWhitespace).count
                var lead = inside.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted).location
                var gap = NSRange(location: NSNotFound, length: 0)
                for _ in 0..<max(1, words) where lead != NSNotFound && lead < inside.length {
                    gap = inside.rangeOfCharacter(from: .whitespacesAndNewlines, options: [],
                                                  range: NSRange(location: lead, length: inside.length - lead))
                    guard gap.location != NSNotFound else { break }
                    lead = inside.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted, options: [],
                                                   range: NSRange(location: gap.location, length: inside.length - gap.location)).location
                }
                if lead != NSNotFound {
                    if gap.location != NSNotFound {
                        fixedSpots[i].range.length = gap.location
                        spot = fixedSpots[i]
                        local.length = gap.location
                    }
                }
            } else {
                // a change made away from the caret (a pick from the card, an undo) is not followed exactly:
                // find the fixed word again when it has slid a little
                if text.substring(with: local) == spot.fixed { continue }
                // the typed word is back at the very place (put there in one go, so no edit was seen)
                let typed = NSRange(location: local.location, length: (spot.original as NSString).length)
                if NSMaxRange(typed) <= text.length, text.substring(with: typed).lowercased() == spot.original.lowercased(),
                   NSMaxRange(typed) == text.length
                    || !(Unicode.Scalar(text.character(at: NSMaxRange(typed))).map(CharacterSet.letters.contains) ?? false) {
                    fixedSpots[i].range.length = typed.length
                    fixedSpots[i].changed = true
                    spot = fixedSpots[i]
                    local = typed
                }
            }
            if !spot.changed {
                let from = max(0, local.location - Self.fixedSpotSlack)
                let around = NSRange(location: from, length: min(text.length, NSMaxRange(local) + Self.fixedSpotSlack) - from)
                let found = text.range(of: spot.fixed, options: [], range: around)
                if found.location != NSNotFound {
                    fixedSpots[i].range.location = found.location + snap.offset
                    continue
                }
                fixedSpots[i].changed = true  // the word was replaced in one go (a paste, the app's Undo)
            }
            guard text.substring(with: local).trimmingCharacters(in: .whitespaces).lowercased() == spot.original.lowercased()
            else { continue }
            fixedSpots[i].restored = true
            keepAsTyped(spot.original, insteadOf: spot.fixed)
        }
    }

    // MARK: hover card

    private func wirePanel() {
        panel.onPick = { [weak self] f, s in self?.apply(s, to: f) }
        panel.onAdd = { [weak self] f in
            guard let self else { return }
            self.model.dictionary.add(f.word)
            self.checker.setPersonal(self.model.dictionary.set)
            self.dismiss(word: f.word)
        }
        panel.onIgnore = { [weak self] f in
            guard let self else { return }
            self.ignored.insert(f.word.lowercased())
            self.dismiss(word: f.word)
        }
        panel.onUndo = { [weak self] m in self?.undo(m, keep: false) }
        panel.onKeepOriginal = { [weak self] m in self?.undo(m, keep: true) }
        wordCard.onPick = { [weak self] help, word in self?.applyWordHelp(help, word) }
        wordPill.onOpen = { [weak self] help, rect in self?.openPillCard(help, under: rect) }
    }

    fileprivate func dismiss(word: String) {
        panel.hide()
        overlay.remove(word: word)
        findings.removeAll { $0.word.lowercased() == word.lowercased() }
        monitor.refresh(after: 0.1)
    }

    private func apply(_ suggestion: String, to f: Finding) {
        guard let snap = snapshot else { return }
        learner.corrected(f.word)
        model.dictionary.allowAutoFix(f.word.lowercased(), fix: suggestion)  // they want this one fixed after all
        panel.hide()
        overlay.markFixed(f.id)
        findings.removeAll { $0.id == f.id }
        let element = snap.element
        let keysHere = lastKeyReachedField()
        monitor.queue.async {
            let ok = TextReplacer.replace(in: element, range: f.range, expected: f.word, with: suggestion,
                                          keysReachField: keysHere)
            DispatchQueue.main.async {
                Log.debug("replace \(f.word) -> \(suggestion): \(ok)")
                if ok {
                    self.lastEdit = Date()  // our own keys reached the field
                    self.model.count(fixed: 1)
                    self.record(original: f.word, fixed: suggestion, automatic: false, element: element,
                                location: f.range.location)
                    // a spelling fix they chose is remembered for next time; a mix-up like "there"/"their"
                    // depends on the sentence, so it is not
                    if f.flag == .unknown, !f.context, !f.capital, f.title == nil { self.learnPick(f.word, suggestion) }
                    self.keepTypo(f.word, gold: suggestion, at: f.range, in: snap, outcome: .picked)
                } else {
                    NSSound.beep()
                }
                self.monitor.refresh(after: 0.12)
            }
        }
    }

    // MARK: mouse and scroll

    private func installEventMonitors() {
        let moved: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.mouseMoved() } }
        let scrolled: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.scrolled() } }
        let clicked: (NSEvent) -> Void = { [weak self] e in
            MainActor.assumeIsolated {
                guard let self else { return }
                // a click anywhere but on the word card closes it (its own keys close it from the key tap)
                if e.type != .keyDown, self.wordCard.isVisible, !self.wordCard.frame.contains(NSEvent.mouseLocation) {
                    self.wordCard.hide()
                }
                // the "Other words" button goes at the next key, or a click anywhere else, also when it is still
                // on its way
                if e.type == .keyDown || !self.wordPill.isVisible || !self.wordPill.frame.contains(NSEvent.mouseLocation) {
                    self.dropPill()
                }
                guard self.panel.isVisible, !self.panel.frame.contains(NSEvent.mouseLocation) else { return }
                self.panel.hide()
            }
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: moved) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel, handler: scrolled) { monitors.append(m) }
        let pressed: (NSEvent) -> Void = { [weak self] e in
            // Typefix's own typed fixes are not the user typing
            if e.type == .keyDown, e.cgEvent?.getIntegerValueField(.eventSourceUserData) == KeyHold.ownMarker { return }
            if e.type == .keyDown { KeyClock.shared.pressed(at: e.timestamp) }
            let paste = e.type == .keyDown && e.modifierFlags.contains(.command)
                && (e.charactersIgnoringModifiers?.lowercased() == "v" || e.keyCode == 9)
            // option alone still types (on a Danish keyboard, @ is option-2)
            let editing = e.type != .keyDown || Self.editingKeys.contains(e.keyCode)
                || !e.modifierFlags.intersection([.command, .control]).isEmpty
            let finishesWord = e.type == .keyDown && !editing && Self.finishesWord(e)
            MainActor.assumeIsolated {
                guard let self else { return }
                if editing { self.lastCorrection = Date() } else { self.lastTyped = Date() }
                if paste { self.lastPasteKey = Date() }
                if finishesWord, self.model.enabled { self.monitor.wordFinished() }
            }
            clicked(e)
            MainActor.assumeIsolated {
                guard let self else { return }
                self.endPress()
                if e.type == .leftMouseDown, e.clickCount == 1,
                   e.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty { self.beginPress() }
            }
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown], handler: pressed) {
            monitors.append(m)
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .leftMouseDragged], handler: { [weak self] e in
            MainActor.assumeIsolated {
                guard let self, let press = self.press else { return }
                if e.type == .leftMouseDragged {
                    let p = NSEvent.mouseLocation
                    guard hypot(p.x - press.point.x, p.y - press.point.y) > Self.holdSlack else { return }
                    if self.pressOpenedCard { self.wordCard.hide() }
                }
                self.endPress()
            }
        }) { monitors.append(m) }
        // a double-click in a text field selects a word: offer other words for it
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp, handler: { [weak self] e in
            guard e.clickCount == 2 else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pillRequest += 1
                let request = self.pillRequest
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in self?.offerWordPill(request) }
            }
        }) { monitors.append(m) }
        // our own windows (the onboarding demo field)
        if let m = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .scrollWheel], handler: { e in
            if e.type == .scrollWheel { scrolled(e) } else { moved(e) }
            return e
        }) { monitors.append(m) }
    }

    private func mouseMoved() {
        let p = NSEvent.mouseLocation
        if panel.isVisible && panel.frame.insetBy(dx: 12, dy: 12).contains(p) {
            panel.cancelHide()
            return
        }
        guard let f = overlay.finding(at: p) else {
            if let m = overlay.mark(at: p) {
                hoverCandidate = nil
                hoverTimer?.invalidate()
                overlay.setHover(nil)
                overlay.setMarkHover(m.id)
                if panel.isVisible && panel.mark?.id == m.id { panel.cancelHide(); return }
                hoverTimer = Timer.scheduledTimer(withTimeInterval: panel.isVisible ? 0.08 : 0.22, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let now = self.overlay.mark(at: NSEvent.mouseLocation), now.id == m.id else { return }
                        Log.debug("mark card \(now.original)->\(now.fixed)")
                        self.panel.show(mark: now)
                    }
                }
                return
            }
            overlay.setMarkHover(panel.mark?.id)
            hoverCandidate = nil
            hoverTimer?.invalidate()
            overlay.setHover(panel.finding?.id)
            if panel.isVisible { panel.scheduleHide() }
            return
        }
        overlay.setMarkHover(nil)
        overlay.setHover(f.id)
        if panel.isVisible && panel.finding?.id == f.id { panel.cancelHide(); return }
        if hoverCandidate?.id != f.id {
            hoverCandidate = (f.id, Date())
            hoverTimer?.invalidate()
            hoverTimer = Timer.scheduledTimer(withTimeInterval: panel.isVisible ? 0.08 : 0.22, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let c = self.hoverCandidate,
                          let current = self.overlay.finding(at: NSEvent.mouseLocation), current.id == c.id else { return }
                    Log.debug("card \(current.word) \(current.suggestions)")
                    self.panel.show(current)
                }
            }
        }
    }

    private func scrolled() {
        monitor.placesMoved()
        // the word card and the button sit under their word, so they go with any scroll
        wordCard.hide()
        dropPill()
        guard !findings.isEmpty || !marks.isEmpty else { return }
        overlay.hideForScroll()
        panel.hide()
        scrollWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.monitor.refresh(after: 0) }
        scrollWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: work)
    }
}

/// A set shared between the main thread and the checking queue.
final class LockedSet: @unchecked Sendable {
    private var set: Set<String> = []
    private let lock = NSLock()
    var values: Set<String> { lock.lock(); defer { lock.unlock() }; return set }
    func insert(_ s: String) { lock.lock(); set.insert(s); lock.unlock() }
}

// MARK: auto mode

extension Coordinator {
    /// Seconds since the user last pressed a key anywhere (Typefix's own typed fixes do not count).
    nonisolated static var keyboardIdle: Double { KeyClock.shared.idle }

    /// Delete, forward delete, arrows, Home, End, Page Up/Down, Tab, Escape: the user is editing, not typing on.
    nonisolated static let editingKeys: Set<UInt16> = [51, 117, 123, 124, 125, 126, 115, 119, 116, 121, 48, 53]

    /// What ends a word as it is typed: a space, a new line, or punctuation.
    nonisolated static let wordEnds = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!?)]}\"…"))

    /// The key typed a character that ends a word. Return and Enter count too.
    nonisolated static func finishesWord(_ e: NSEvent) -> Bool {
        if e.keyCode == 36 || e.keyCode == 76 { return true }
        guard let last = e.characters?.unicodeScalars.last else { return false }
        return wordEnds.contains(last)
    }

    /// How long the keyboard must have been quiet before a fix goes in. Keys pressed while a fix is written are
    /// held back and follow it (`KeyHold`), so this only has to cover a key the app has not taken in yet.
    /// It follows the user's rhythm: a fast typist's short gaps are long enough, a slow typist gets more room.
    nonisolated static var autoIdle: Double {
        guard let gap = KeyClock.shared.typicalGap else { return 0.15 }
        return min(max(gap * 0.9, 0.08), 0.2)
    }

    /// The user is typing forward: the last key typed text, and they have not deleted, moved the caret
    /// or clicked for a moment. While they fix something themselves, auto mode waits.
    private var typingOn: Bool {
        lastTyped > lastCorrection && Date().timeIntervalSince(lastCorrection) >= 1.0
    }

    /// Auto mode only fixes words the user has just typed: finished (the caret is past them), close behind
    /// the caret, and only while typing is going on. Old typos elsewhere in the text keep their underline.
    fileprivate func queueAutoFixes(_ list: [Finding], _ snap: TextSnapshot) {
        guard let caret = snap.selection?.location, snap.selection?.length == 0,
              Date().timeIntervalSince(lastInsert) < 4 else { return }
        // this app is set to underline only
        if let app = snap.bundleID, model.underlineOnly.contains(app) { return }
        for f in list where f.autoFixable && f.ranked && (f.flag != .suspicious || f.context) && !f.suggestions.isEmpty {
            let end = f.range.location + f.range.length
            guard end < caret, caret - end <= 160 else { continue }
            guard !model.dictionary.leavesAlone(f.word, fix: f.suggestions.first) else { continue }
            // the user put back the word Typefix changed there: it stays as they typed it, here and from now on
            if let r = history.reverted(f.word, at: f.range.location, in: snap.element) {
                keepReverted(r)
                continue
            }
            guard mayTry(f) else { continue }
            guard !pasted.intersects(f.range) else { continue }
            // never undo our own fix: a word Typefix just changed stays as it is
            guard !marks.contains(where: { NSIntersectionRange($0.range, f.range).length > 0 }) else { continue }
            guard !standsOnFixedSpot(f.range) else { continue }
            if autoQueue[f.id] == nil { autoQueue[f.id] = Date() }
        }
        guard !autoQueue.isEmpty, autoTimer == nil else { return }
        autoTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autoTick() }
        }
    }

    /// Fixes the queued words as soon as the keyboard has been quiet for a moment, so a fix never lands
    /// in the middle of a keystroke. All words that are due go in one pass.
    private func autoTick() {
        autoQueue = autoQueue.filter { Date().timeIntervalSince($0.value) < 12 }
        guard !autoQueue.isEmpty, model.autoFix, model.enabled else {
            autoTimer?.invalidate()
            autoTimer = nil
            return
        }
        guard !autoBusy, typingOn, Self.keyboardIdle >= Self.autoIdle, NSEvent.pressedMouseButtons == 0 else { return }
        // only what is sure right now: a word waiting for the model again (the sentence grew) is not fixed on
        // the dictionary's guess, and stays queued until the model has answered
        let queued = findings.filter { autoQueue[$0.id] != nil && !$0.suggestions.isEmpty }
        let element = snapshot?.element
        let due = queued.filter { f in
            f.autoFixable && f.ranked && !standsOnFixedSpot(f.range) && !pasted.intersects(f.range)
                && !model.dictionary.leavesAlone(f.word, fix: f.suggestions.first)
                && !(element.map { history.reverted(f.word, at: f.range.location, in: $0) != nil } ?? false)
        }
        guard !due.isEmpty else {
            if queued.isEmpty { autoQueue.removeAll() }
            return
        }
        due.forEach { autoQueue.removeValue(forKey: $0.id) }
        // words that overlap (a repeated word and its neighbour) wait for the next pass
        var batch: [Finding] = []
        for f in due.sorted(by: { $0.range.location < $1.range.location })
        where !batch.contains(where: { NSIntersectionRange($0.range, f.range).length > 0 || NSMaxRange($0.range) == f.range.location }) {
            batch.append(f)
        }
        autoFix(batch, inPause: true)
    }

    private func triedKey(_ word: String, _ location: Int) -> String { "\(word)@\(location)" }

    /// A fix that failed is tried again after a moment, up to a few times.
    private func mayTry(_ f: Finding) -> Bool {
        guard let tried = autoTried[triedKey(f.word, f.range.location)] else { return true }
        return tried.count < Self.autoAttempts && Date().timeIntervalSince(tried.last) >= Self.autoRetryAfter
    }

    /// The word at this place is settled: never changed on its own again.
    private func settle(_ word: String, at location: Int) {
        autoTried[triedKey(word, location)] = (Self.autoAttempts, Date())
    }

    /// True when the user's last key press changed the watched field, so keys typed now land there too.
    private func lastKeyReachedField() -> Bool {
        let lastKey = Date().addingTimeInterval(-Self.keyboardIdle)
        return lastEdit >= lastKey.addingTimeInterval(-0.02) && Date().timeIntervalSince(lastEdit) < 120
    }

    /// Fixes words in the watched field, last word first so the earlier words keep their place. `inPause`: auto
    /// mode, which only writes while the user has stopped typing. The fix may have waited its turn behind a
    /// reading of the field; if typing started again meanwhile, nothing is touched now and the words go in the
    /// next pause, so a fix never lands between the user's keys.
    private func autoFix(_ list: [Finding], inPause: Bool = false) {
        guard let snap = snapshot, !list.isEmpty else { return }
        autoBusy = true
        for f in list {
            let key = triedKey(f.word, f.range.location)
            autoTried[key] = ((autoTried[key]?.count ?? 0) + 1, Date())
        }
        if let shown = panel.finding, list.contains(where: { $0.id == shown.id }) { panel.hide() }
        let element = snap.element
        let monitor = self.monitor
        let keysHere = lastKeyReachedField()
        let queued = Date()
        let pause = max(Self.autoIdle * 0.6, 0.05)
        monitor.queue.async {
            let started = Date()
            var done: [(Finding, String)] = []
            var attempted: Set<String> = []
            Log.debug("auto start, \(Int(Date().timeIntervalSince(queued) * 1000)) ms after queueing")
            // keys pressed during the fix wait and follow it, so they land where the caret was. The hold
            // lets keys go after a moment, so a long batch stops early and the rest follow in the next one.
            KeyHold.shared.during {
                for (n, f) in list.sorted(by: { $0.range.location > $1.range.location }).enumerated() {
                    guard let fix = f.suggestions.first else { continue }
                    if Date().timeIntervalSince(started) > 0.5 { break }
                    // the user typed again: before the first word, since this was asked for; after it, a key
                    // now held back. Either way the rest waits for the next pause.
                    if inPause, (n == 0 ? Self.keyboardIdle < pause : KeyHold.shared.heldKeys > 0) {
                        Log.debug("auto: typing again, waiting for the next pause")
                        break
                    }
                    attempted.insert(f.id)
                    let ok = TextReplacer.replace(in: element, range: f.range, expected: f.word, with: fix,
                                                  keysReachField: keysHere || !done.isEmpty, caretAfterWord: true,
                                                  retype: true,
                                                  canType: { KeyHold.shared.isHolding || Self.keyboardIdle >= 0.3 })
                    if ok { done.append((f, fix)) } else { break }  // something changed: stop, look again
                }
            }
            // where each fixed word ends up once the fixes before it changed length
            let placed = done.map { f, fix -> (Finding, String, NSRange) in
                let shift = done.filter { $0.0.range.location < f.range.location }
                    .reduce(0) { $0 + ($1.1 as NSString).length - $1.0.range.length }
                return (f, fix, NSRange(location: f.range.location + shift, length: (fix as NSString).length))
            }
            let rects = placed.isEmpty ? [] : monitor.rects(for: placed.map(\.2), in: element)
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            DispatchQueue.main.async {
                self.autoBusy = false
                for f in list where !attempted.contains(f.id) {
                    let key = self.triedKey(f.word, f.range.location)
                    if let tried = self.autoTried[key] {
                        if tried.count > 1 { self.autoTried[key] = (tried.count - 1, tried.last) } else { self.autoTried[key] = nil }
                    }
                    // not tried yet: it goes in the next pause, where it is now
                    if inPause, let now = self.findings.first(where: { $0.id == f.id }), now.word == f.word {
                        self.autoQueue[f.id] = self.autoQueue[f.id] ?? Date()
                    }
                }
                if inPause, !self.autoQueue.isEmpty, self.autoTimer == nil {
                    self.autoTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
                        MainActor.assumeIsolated { self?.autoTick() }
                    }
                }
                Log.debug("auto \(list.map { "\($0.word) -> \($0.suggestions.first ?? "")" }.joined(separator: ", ")): \(done.count)/\(list.count) \(ms) ms")
                guard !placed.isEmpty else {
                    self.monitor.refresh(after: 0.1)
                    // nothing else looks again while the user pauses, so look once the fix may be retried
                    DispatchQueue.main.asyncAfter(deadline: .now() + Self.autoRetryAfter + 0.05) { [weak self] in
                        self?.monitor.refresh(after: 0)
                    }
                    return
                }
                self.lastEdit = Date()  // our own keys reached the field
                // places after a fix slide by what the fix added or took away
                for (f, fix) in done {
                    let grew = (fix as NSString).length - f.range.length
                    for i in self.fixedSpots.indices where grew != 0 && self.fixedSpots[i].range.location > f.range.location {
                        self.fixedSpots[i].range.location += grew
                    }
                }
                for ((f, fix, range), rect) in zip(placed, rects) {
                    // neither the typo (should the user bring it back with Undo) nor the fix is changed again here
                    self.settle(f.word, at: f.range.location)
                    self.settle(fix, at: range.location)
                    self.fixedSpots.append(FixedSpot(range: range, original: f.word, fixed: fix))
                    if self.fixedSpots.count > Self.fixedSpotLimit { self.fixedSpots.removeFirst() }
                    self.findings.removeAll { $0.id == f.id }
                    self.learner.corrected(f.word)
                    let mark = AutoMark(id: UUID().uuidString, range: range, original: f.word, fixed: fix,
                                        rect: rect ?? f.rect, element: element, created: Date())
                    self.marks.append(mark)
                    self.record(id: mark.id, original: f.word, fixed: fix, automatic: true, element: element,
                                location: range.location)
                    self.overlay.autoFixed(findingID: f.id, from: f.rect, mark: mark)
                    self.expireMark(mark.id, after: Self.markLifetime)
                }
                self.model.count(fixed: placed.count)
                self.monitor.refresh(after: 0.12)
            }
        }
    }

    /// How long the blue line stays under an automatic fix (time to notice it and undo it), after which
    /// the fix is simply part of the text.
    static let markLifetime: TimeInterval = 5

    /// Fades the blue line out, waiting while its undo card is open.
    private func expireMark(_ id: String, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.marks.contains(where: { $0.id == id }) else { return }
            if self.panel.mark?.id == id { self.expireMark(id, after: 1.5); return }
            self.marks.removeAll { $0.id == id }
            self.overlay.removeMark(id)
        }
    }

    /// Puts the typed word back. `keep` also adds it to the personal dictionary.
    fileprivate func undo(_ m: AutoMark, keep: Bool) {
        panel.hide()
        marks.removeAll { $0.id == m.id }
        overlay.removeMark(m.id)
        keepAsTyped(m.original, insteadOf: m.fixed)
        if let snap = snapshot { keepTypo(m.fixed, gold: m.original, at: m.range, in: snap, outcome: .undone) }
        if keep {
            model.dictionary.add(m.original)
            checker.setPersonal(model.dictionary.set)
        }
        let monitor = self.monitor
        let keysHere = lastKeyReachedField()
        monitor.queue.async {
            let ok = KeyHold.shared.during {
                TextReplacer.replace(in: m.element, range: m.range, expected: m.fixed, with: m.original,
                                     keysReachField: keysHere)
            }
            DispatchQueue.main.async {
                Log.debug("undo \(m.fixed) -> \(m.original): \(ok)")
                if ok {
                    self.lastEdit = Date()
                    self.setHistoryState(.undone, of: m.id)
                } else {
                    NSSound.beep()
                }
                self.monitor.refresh(after: 0.12)
            }
        }
    }
}

// MARK: fix history and shortcuts

extension Coordinator {
    fileprivate func record(id: String = UUID().uuidString, original: String, fixed: String, automatic: Bool,
                            element: AXUIElement, location: Int) {
        history.add(id: id, original: original, fixed: fixed, automatic: automatic, field: element, location: location)
        publishHistory()
    }

    /// Only here and not on every keystroke's change of place, so typing never redraws the menu.
    private func publishHistory() {
        withAnimation(.snappy) { model.recentFixes = history.records }
    }

    private func setHistoryState(_ state: FixRecord<AXUIElement>.State, of id: String) {
        history.setState(state, of: id)
        publishHistory()
    }

    fileprivate func learnPick(_ typed: String, _ fix: String) { model.dictionary.picked(typed, fix) }

    /// With "Keep my typos" on: the sentence, the word and what was right go into the user's own test set,
    /// on this Mac only. `range` is where `word` stands in the field. For an undo, `word` is Typefix's wrong fix
    /// and `gold` the word the user typed: the row is kept with the typed word in it, as a word to leave alone.
    fileprivate func keepTypo(_ word: String, gold: String, at range: NSRange, in snap: TextSnapshot,
                              outcome: TypoLog.Outcome) {
        guard model.keepTypos, snap.fieldKind == .text else { return }
        let local = NSRange(location: range.location - snap.offset, length: range.length)
        guard local.location >= 0, NSMaxRange(local) <= (snap.text as NSString).length,
              (snap.text as NSString).substring(with: local) == word else { return }
        var text = snap.text, typo = word
        if outcome == .undone {
            text = (snap.text as NSString).replacingCharacters(in: local, with: gold)
            typo = gold
        }
        let placed = NSRange(location: local.location, length: (typo as NSString).length)
        guard let s = TypoLog.sentence(around: placed, in: text) else { return }
        DispatchQueue.global(qos: .utility).async {
            TypoLog.append(sentence: s.text, start: s.start, end: s.end, typo: typo, gold: gold, outcome: outcome)
        }
    }

    /// The user changed a fix back by hand or with the app's own Undo: the same as taking it back from its blue
    /// line, so the word is not changed on its own again.
    fileprivate func keepReverted(_ r: FixRecord<AXUIElement>) {
        Log.debug("changed back by the user: \(r.fixed) -> \(r.original), kept")
        setHistoryState(.undone, of: r.id)
        keepAsTyped(r.original, insteadOf: r.fixed)
    }

    /// The user wants the word they typed, not the fix. It is never changed that way on its own again, and a word no
    /// dictionary knows is learned on the spot, so it is not underlined either.
    fileprivate func keepAsTyped(_ original: String, insteadOf fix: String) {
        model.dictionary.neverFixAutomatically(original.lowercased())
        learner.restored(original)
        forgetPick(original, fix)
        checker.kept(original, insteadOf: fix) { [weak self] kept in
            guard let self else { return }
            switch kept {
            case .own:
                guard self.model.learnWords, self.model.dictionary.learnNow(original) else { return }
                Log.debug("learned \(original): put back instead of \(fix)")
                self.checker.setPersonal(self.model.dictionary.set)
                self.dismiss(word: original)
            case .real: self.model.dictionary.neverFixAutomatically(original, to: fix)
            case .other: break
            }
        }
    }

    /// The fix was taken back: it is not the one they want for that word.
    fileprivate func forgetPick(_ typed: String, _ fix: String) { model.dictionary.rejected(typed, fix) }

    fileprivate func clearHistory() {
        history.clear()
        publishHistory()
    }

    /// Puts the typed word back, from the history or the shortcut. An automatic fix the user took back is
    /// not made again, the same as undoing it from its blue line.
    fileprivate func undoFix(_ id: String) {
        guard let r = history.record(id), r.state == .applied else { return }
        if let mark = marks.first(where: { $0.id == id }) {
            undo(mark, keep: false)
            return
        }
        if r.automatic { keepAsTyped(r.original, insteadOf: r.fixed) } else { forgetPick(r.original, r.fixed) }
        panel.hide()
        let keysHere = lastKeyReachedField()
        monitor.queue.async {
            // the word may have moved. Fields that do not hand over their text only get the checked place.
            let range: NSRange?
            if let text: String = AX.attribute(r.field, kAXValueAttribute) {
                range = r.place(in: text)
            } else {
                range = r.location.map { NSRange(location: $0, length: (r.fixed as NSString).length) }
            }
            let ok = range.map { range in
                KeyHold.shared.during {
                    TextReplacer.replace(in: r.field, range: range, expected: r.fixed, with: r.original,
                                         keysReachField: keysHere)
                }
            } ?? false
            DispatchQueue.main.async {
                Log.debug("undo from history \(r.fixed) -> \(r.original): \(ok)")
                if ok, let range {
                    self.lastEdit = Date()
                    self.settle(r.original, at: range.location)  // a manual pick is not fixed again here
                    self.setHistoryState(.undone, of: id)
                } else {
                    NSSound.beep()
                    if range == nil { self.setHistoryState(.gone, of: id) }
                }
                self.monitor.refresh(after: 0.12)
            }
        }
    }

    /// The shortcut: fixes the underlined word nearest the caret with its first suggestion.
    fileprivate func fixNearest() {
        guard let snap = snapshot, !findings.isEmpty else {
            NSSound.beep()
            return
        }
        monitor.queue.async {
            let selection = AX.selection(snap.element) ?? snap.selection
            DispatchQueue.main.async {
                let caret = selection.map { $0.location + $0.length } ?? Int.max
                guard let f = self.findings.nearest(toCaret: caret), let fix = f.suggestions.first else {
                    NSSound.beep()
                    return
                }
                self.apply(fix, to: f)
            }
        }
    }

    /// The shortcut: fixes every underlined word in the sentence before the caret at once, each with its first
    /// suggestion, as automatic fixes (with their blue line, so each can be put back). "Did you mean" hints
    /// are left alone unless the sentence check is sure.
    fileprivate func fixSentence() {
        guard let snap = snapshot, !autoBusy, !findings.isEmpty else {
            NSSound.beep()
            return
        }
        monitor.queue.async {
            let selection = AX.selection(snap.element) ?? snap.selection
            DispatchQueue.main.async {
                let ns = snap.text as NSString
                guard let sel = selection, sel.length == 0 else { NSSound.beep(); return }
                let caret = sel.location - snap.offset
                guard caret >= 0, caret <= ns.length else { NSSound.beep(); return }
                let stops: Set<unichar> = Set(".!?\n".utf16)
                // the caret may sit just after the sentence's own stop and a space: that sentence is meant
                var back = caret
                while back > 0, ns.character(at: back - 1) == 0x20 { back -= 1 }
                if back > 0, stops.contains(ns.character(at: back - 1)) { back -= 1 }
                var start = back
                while start > 0, !stops.contains(ns.character(at: start - 1)) { start -= 1 }
                let sentence = NSRange(location: snap.offset + start, length: caret - start)
                var batch: [Finding] = []
                for f in self.findings.sorted(by: { $0.range.location < $1.range.location })
                where NSIntersectionRange(f.range, sentence).length == f.range.length && !f.suggestions.isEmpty
                    && (f.flag != .suspicious || f.context)
                    && !batch.contains(where: { NSIntersectionRange($0.range, f.range).length > 0 || NSMaxRange($0.range) == f.range.location }) {
                    batch.append(f)
                }
                guard !batch.isEmpty else { NSSound.beep(); return }
                self.autoFix(batch)
            }
        }
    }

    /// The shortcut (⌃⌥W): opens the word card for the word at the caret, or the selected word. The card shows up
    /// at once with the word; the spellings or other words follow from the dictionary a moment later, and the
    /// model's order after that.
    fileprivate func wordHelp() {
        guard model.enabled, model.wordHelp else { return }
        panel.hide()
        if wordCard.isVisible { wordCard.hide(); return }  // the shortcut again closes it
        monitor.caretWord { [weak self] found in
            guard let self else { return }
            let mouse = NSEvent.mouseLocation
            guard let found else {
                // no field, or no word at the caret: say so where the user is looking
                let t = self.wordCard.open(word: "", under: CGRect(x: mouse.x, y: mouse.y - 8, width: 1, height: 16))
                self.wordCard.nothing(ticket: t)
                return
            }
            let local = NSRange(location: found.range.location - found.offset, length: found.range.length)
            let word = (found.text as NSString).substring(with: local)
            // an app that will not say where its words are: the card opens at the pointer
            let rect = found.rect ?? CGRect(x: mouse.x, y: mouse.y - 8, width: 1, height: 16)
            let ticket = self.wordCard.open(word: word, under: rect)
            self.wordCardField = found.element
            Log.debug("word help \(word) atEnd=\(found.atEnd)")
            self.checker.help(text: found.text, offset: found.offset, range: local, atCaret: found.atEnd, partial: { [weak self] help in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if let help { self.wordCard.show(help, ticket: ticket) } else { self.wordCard.nothing(ticket: ticket) }
                }
            }, done: { [weak self] help in
                DispatchQueue.main.async { self?.wordCard.show(help, ticket: ticket) }
            })
        }
    }

    /// After a double-click: when the selected word has other words, a small "Other words" button appears under
    /// it. They are worked out now, so the card opens with them at once when the button is clicked.
    private func offerWordPill(_ request: Int) {
        guard model.enabled, model.wordHelp, model.wordPill, !wordCard.isVisible, request == pillRequest else { return }
        monitor.caretWord { [weak self] found in
            guard let self, request == self.pillRequest, let found, found.selected, let rect = found.rect else { return }
            let local = NSRange(location: found.range.location - found.offset, length: found.range.length)
            self.pillField = found.element
            self.checker.help(text: found.text, offset: found.offset, range: local, atCaret: false, partial: { [weak self] help in
                DispatchQueue.main.async {
                    // only while nothing has happened since the double-click
                    guard let self, request == self.pillRequest, let help, help.kind == .synonyms, !help.options.isEmpty,
                          !self.wordCard.isVisible, NSEvent.pressedMouseButtons == 0 else { return }
                    self.wordPill.show(help, under: rect)
                }
            }, done: { [weak self] help in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.wordPill.update(help)
                    // the card was opened from the button before the model had finished: it gets the new order
                    if let card = self.pillCard, card.range == help.range, card.word == help.word {
                        self.wordCard.show(help, ticket: card.ticket)
                    }
                }
            })
        }
    }

    /// The mouse button went down: if it stays down on a word without moving, the word card opens under the word.
    private func beginPress() {
        guard model.enabled, model.wordHelp, model.wordHold, !wordCard.isVisible else { return }
        let point = NSEvent.mouseLocation
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.holdFired(at: point) } }
        press = (point, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdTime, execute: work)
    }

    private func endPress() {
        press?.work.cancel()
        press = nil
        pressOpenedCard = false
    }

    /// The press has put the caret in the word under the pointer, so that is the word read. Its box must be under
    /// the pointer: a press on a button, a picture or the empty part of a field is not about a word. A word there
    /// is nothing to offer for ("the") opens nothing.
    private func holdFired(at point: CGPoint) {
        guard let started = press?.work else { return }
        monitor.caretWord { [weak self] found in
            guard let self, self.press?.work === started, let found, let rect = found.rect,
                  rect.insetBy(dx: -3, dy: -4).contains(point) else { return }
            let local = NSRange(location: found.range.location - found.offset, length: found.range.length)
            nonisolated(unsafe) var ticket: Int?
            self.checker.help(text: found.text, offset: found.offset, range: local, atCaret: false, partial: { [weak self] help in
                DispatchQueue.main.async {
                    guard let self, self.press?.work === started, let help, !help.options.isEmpty else { return }
                    self.panel.hide()
                    self.dropPill()
                    self.wordCardField = found.element
                    let t = self.wordCard.open(word: help.word, under: rect)
                    self.wordCard.show(help, ticket: t)
                    self.pressOpenedCard = true
                    ticket = t
                }
            }, done: { [weak self] help in
                DispatchQueue.main.async {
                    if let ticket { self?.wordCard.show(help, ticket: ticket) }
                }
            })
        }
    }

    /// Hides the "Other words" button, and keeps one still on its way from showing.
    private func dropPill() {
        pillRequest += 1
        wordPill.hide()
    }

    private func openPillCard(_ help: WordHelp, under rect: CGRect) {
        guard let field = pillField else { return }
        wordCardField = field
        let ticket = wordCard.open(word: help.word, under: rect)
        wordCard.show(help, ticket: ticket)
        pillCard = (help.range, help.word, ticket)
    }

    /// Puts the word picked on the word card in place of the word. It goes into the fix history, so ⌃⌥Z and the
    /// menu can put the old word back.
    private func applyWordHelp(_ help: WordHelp, _ choice: String) {
        guard let element = wordCardField else { return }
        let monitor = self.monitor
        monitor.queue.async {
            let before = AX.selection(element)
            let ok = KeyHold.shared.during {
                TextReplacer.replace(in: element, range: help.range, expected: help.word, with: choice, keysReachField: true)
            }
            // the word was selected: the caret goes after the new word, as after typing it
            if ok, let before, before.length > 0, NSIntersectionRange(before, help.range).length == help.range.length {
                AX.setSelection(element, NSRange(location: help.range.location + (choice as NSString).length, length: 0))
            }
            DispatchQueue.main.async {
                Log.debug("word help \(help.word) -> \(choice): \(ok)")
                if ok {
                    self.lastEdit = Date()
                    self.record(original: help.word, fixed: choice, automatic: false, element: element,
                                location: help.range.location)
                    // the chosen word is the writer's: auto mode leaves it alone, and a spelling they asked for
                    // tells the learner the typed word was a slip
                    self.settle(choice, at: help.range.location)
                    if help.kind == .spelling { self.learner.corrected(help.word) }
                    self.model.count(fixed: help.kind == .spelling ? 1 : 0)
                } else {
                    NSSound.beep()
                }
                self.monitor.refresh(after: 0.12)
            }
        }
    }

    /// The shortcut: only ever undoes a fix in the field the user is looking at.
    fileprivate func undoLast() {
        guard let element = snapshot?.element, let r = history.latestUndoable(in: element) else {
            NSSound.beep()
            return
        }
        undoFix(r.id)
    }
}
