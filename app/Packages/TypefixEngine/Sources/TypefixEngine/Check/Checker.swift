import Foundation

/// A flagged word in the focused field.
public struct Finding: Identifiable, Equatable {
    /// Stable while the user types elsewhere: the word plus which occurrence of it this is.
    public let id: String
    public var range: NSRange          // in the field's full text (UTF-16)
    public let word: String
    public let flag: Flag
    public var suggestions: [String]
    public var autoFixable: Bool
    public var ranked: Bool            // true once the LM has had its say
    public var context = false         // a real word that reads wrong in its sentence ("there" for "their")
    public var capital = false         // a missing capital letter
    public var title: String? = nil    // the card's heading, when not the flag's ("Repeated word", "Apostrophe")
    public var symbol: String? = nil
    public var danish = false          // found by the Danish check (Apple's checker, ranked by the engine)
    public var closeFix = false        // one slip from a real word: a typo left in, never a word of the user's own
    public var rect: CGRect = .zero    // AppKit screen coordinates

    public init(id: String, range: NSRange, word: String, flag: Flag, suggestions: [String], autoFixable: Bool, ranked: Bool) {
        self.id = id
        self.range = range
        self.word = word
        self.flag = flag
        self.suggestions = suggestions
        self.autoFixable = autoFixable
        self.ranked = ranked
    }

    public static func == (a: Finding, b: Finding) -> Bool {
        a.id == b.id && a.range == b.range && a.suggestions == b.suggestions && a.rect == b.rect
    }
}

public enum EngineState: Equatable { case loading, dictionaryReady, ready, failed(String) }

/// What a field is for. Search and address fields hold queries, not sentences, so nothing there gets a
/// capital on its own. Spelling is checked as everywhere else.
public enum FieldKind: Sendable {
    case text, search

    private static let searchWords = try! NSRegularExpression(
        pattern: "(^|[^\\p{L}])(search|s\u{00F8}g|s\u{00F8}gning|omnibox|address bar|address and search|url)([^\\p{L}]|$)")

    private static let passwordWords = try! NSRegularExpression(
        pattern: "(^|[^\\p{L}])(password|passcode|passphrase|adgangskode|kodeord|pinkode|pin code|cvv|cvc|kortnummer|card number)([^\\p{L}]|$)")

    private static let addressWords = try! NSRegularExpression(
        pattern: "(^|[^\\p{L}])(address|adresse\\p{L}*|omnibox|url|location bar|web ?site name|webstedsnavn|search or (enter|type)|s\u{00F8}g eller (angiv|indtast|skriv))([^\\p{L}]|$)")

    /// A browser's address bar ("Address and search bar", "Adresse- og søgelinje",
    /// "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD", "Search or enter address"), or any field that says it holds a web
    /// or email address. What is typed there is never touched.
    public static func isAddress(labels: [String]) -> Bool {
        let text = labels.joined(separator: " ").lowercased().replacingOccurrences(of: "_", with: " ")
        return addressWords.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// A field that says it holds a password or a card number, though it does not present itself as secure.
    public static func isPassword(labels: [String]) -> Bool {
        let text = labels.joined(separator: " ").lowercased().replacingOccurrences(of: "_", with: " ")
        return passwordWords.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// From a field's description, placeholder, title or identifier ("Smart Search Field",
    /// "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD"). "ansøgning" is not a search.
    public static func from(labels: [String]) -> FieldKind {
        let text = labels.joined(separator: " ").lowercased().replacingOccurrences(of: "_", with: " ")
        let found = searchWords.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        return found == nil ? .text : .search
    }
}

/// The text to check, as read from a field. The app makes one from what it reads over Accessibility.
public struct CheckInput: Sendable {
    /// Newer inputs replace older ones: a result for an older input is dropped.
    public let generation: Int
    /// Location of `text`'s first character in the field's full text (UTF-16).
    public let offset: Int
    public let text: String
    /// Selection in the field's full text; the word touching the caret is never checked.
    public let selection: NSRange?
    public let fieldKind: FieldKind

    public init(generation: Int, offset: Int = 0, text: String, selection: NSRange?, fieldKind: FieldKind = .text) {
        self.generation = generation
        self.offset = offset
        self.text = text
        self.selection = selection
        self.fieldKind = fieldKind
    }

    /// Marks that may be the middle of a web address, an email address or a path: ".", ":", "/", "@".
    static let addressMarks: Set<unichar> = Set(".:/@".utf16)

    /// "githb." with the caret right after the dot may be "githb.com" on its way, and "name@" an email address:
    /// the word before such a mark counts as the word at the caret, and is only checked once something follows
    /// the mark ("teh. " is a sentence, "githb.com" an address, which the tokenizer leaves alone).
    /// The app applies this to what it reads while the user types.
    public static func openWord(_ selection: NSRange, offset: Int, text: String) -> NSRange {
        guard selection.length == 0 else { return selection }
        let ns = text as NSString
        let caret = selection.location - offset
        guard caret >= 2, caret <= ns.length, addressMarks.contains(ns.character(at: caret - 1)),
              let before = Unicode.Scalar(ns.character(at: caret - 2)),
              CharacterSet.alphanumerics.contains(before) else { return selection }
        return NSRange(location: selection.location - 1, length: 0)
    }
}

/// Runs the spell engine and the LM off the main thread, and remembers verdicts so a word is only
/// ranked once per context. The dictionary pass and the model have a queue each, so an underline never
/// waits for the model.
public final class Checker: @unchecked Sendable {
    let queue = DispatchQueue(label: "dk.typefix.check", qos: .userInitiated)
    /// The model's work. A newer snapshot stops the running job at its next word.
    let modelQueue = DispatchQueue(label: "dk.typefix.model", qos: .userInitiated)
    private(set) var corrector: Corrector?
    /// Capital letters, grammar rules and languages, from Settings (the queue's copy).
    private var options = CheckOptions()
    private let apple = AppleSpelling()
    /// Guards everything below up to `latest`, which both queues use. A job's results only go in while the
    /// epoch it started in is current, so a job caught by a change of model or settings leaves nothing behind.
    private let cacheLock = NSLock()
    private var cacheEpoch = 0
    /// Real words used wrongly; needs the AI model.
    private var context: ContextChecker?
    /// The call on one word, by what the model read around it.
    private var contextCache: [String: ContextIssue?] = [:]
    /// What may have been meant by a word, by the word and what comes before it.
    private var screenCache: [String: [Alternative]] = [:]
    private var verdicts: [String: Verdict] = [:]
    /// Danish fixes per word in its sentence, with ("lm") and without the model.
    private var danishVerdicts: [String: DanishVerdict] = [:]
    private var verdictOrder: [String] = []
    /// Spelling help for words far from any word, by the word and what comes before it.
    private var helpCache: [String: [String]] = [:]
    /// Spellings and other words for the word card, and for words far from any word. Set once the engine loads.
    private(set) var wordHelper: WordHelper?
    private let lock = NSLock()
    private var latest = 0

    /// Kept here too, for fixes set before the engine has loaded.
    private var learnedFixes: [String: LearnedFix] = [:]

    public init() {}

    public func load(modelURL: URL?, personal: Set<String>, state: @escaping @Sendable (EngineState) -> Void) {
        queue.async {
            self.modelState = state
            self.modelURL = modelURL
            self.watchMemoryPressure()
            do {
                let engine = try SpellEngine()
                engine.setPersonalWords(personal)
                engine.setLearnedFixes(self.learnedFixes)
                self.corrector = Corrector(engine: engine)
                self.wordHelper = WordHelper(engine: engine)
                state(.dictionaryReady)
            } catch {
                state(.failed("Could not load the dictionaries."))
                return
            }
            guard let modelURL else { state(.ready); return }
            self.loadModel(modelURL, state: state)
        }
    }

    /// Switches the AI model on (a folder) or off (nil) while running.
    public func setModel(_ url: URL?, state: @escaping @Sendable (EngineState) -> Void) {
        queue.async {
            self.modelGeneration += 1
            self.modelState = state
            self.modelURL = url
            self.modelLeftForMemory = false
            guard let url else {
                self.corrector?.detachScorer()
                self.setContext(nil)
                self.clearVerdicts()
                if self.corrector != nil { state(.ready) }
                return
            }
            guard self.corrector != nil else { return }
            state(.dictionaryReady)
            self.loadModel(url, state: state)
        }
    }

    private var modelGeneration = 0
    private var modelURL: URL?
    private var modelState: (@Sendable (EngineState) -> Void)?
    /// The model was unloaded because the Mac ran short of memory, and comes back when that is over.
    private var modelLeftForMemory = false
    /// Until a model has loaded MLX has nothing to give back, and asking would load its Metal library for nothing.
    private var modelHasRun = false
    private var memoryWatch: DispatchSourceMemoryPressure?

    public enum MemoryPressure: Sendable { case normal, warning, critical }

    private func watchMemoryPressure() {
        let watch = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: queue)
        watch.setEventHandler { [weak self, weak watch] in
            guard let self, let event = watch?.data else { return }
            self.handle(event.contains(.critical) ? .critical : event.contains(.warning) ? .warning : .normal)
        }
        watch.resume()
        memoryWatch = watch
    }

    /// What the system reports about memory, for a Mac that is running short. Dictionary checks keep working
    /// throughout: only what can be built again goes.
    public func respond(to pressure: MemoryPressure) { queue.async { self.handle(pressure) } }

    /// Runs on `queue`.
    private func handle(_ pressure: MemoryPressure) {
        Log.debug("memory pressure: \(pressure)")
        switch pressure {
        case .normal:
            guard modelLeftForMemory, let modelURL, let modelState else { return }
            modelLeftForMemory = false
            modelState(.dictionaryReady)
            loadModel(modelURL, state: modelState)
        case .warning:
            releaseCaches()
        case .critical:
            if corrector?.scorer != nil {
                modelGeneration += 1
                modelLeftForMemory = true
                corrector?.detachScorer()
                setContext(nil)
            }
            releaseCaches()
        }
    }

    private func releaseCaches() {
        clearVerdicts()
        apple.forgetResults()
        corrector?.engine.releaseMemory()
        if modelHasRun {
            corrector?.scorer?.forgetSentence()
            LMScorer.releaseMemory()
        }
    }

    /// Runs on `queue`.
    private func loadModel(_ url: URL, state: @escaping @Sendable (EngineState) -> Void) {
        let generation = modelGeneration
        Task.detached(priority: .utility) {
            do {
                let scorer = try await LMScorer.load(directory: url)
                self.queue.async {
                    self.modelHasRun = true
                    guard generation == self.modelGeneration else { return }  // removed meanwhile
                    self.corrector?.attach(scorer: scorer)
                    if let engine = self.corrector?.engine { self.setContext(ContextChecker(engine: engine, scorer: scorer)) }
                    self.clearVerdicts()
                    state(.ready)
                }
            } catch {
                Log.debug("LM load failed: \(error)")
                self.queue.async { state(.ready) }  // dictionary-only ranking still works
            }
        }
    }

    /// What the main thread last asked for (the queue's copy is `options`).
    public var optionsOn = CheckOptions()
    public func setOptions(_ o: CheckOptions) { optionsOn = o; queue.async { self.options = o; self.clearVerdicts() } }

    public func setPersonal(_ words: Set<String>) {
        queue.async { self.corrector?.engine.setPersonalWords(words); self.clearVerdicts() }
    }

    /// What the word is that the user put back in place of `fix`, on the main thread.
    public func kept(_ original: String, insteadOf fix: String, _ done: @escaping @MainActor @Sendable (SpellEngine.KeptWord) -> Void) {
        queue.async {
            let kept = self.corrector?.engine.kept(original, insteadOf: fix) ?? .other
            DispatchQueue.main.async { done(kept) }
        }
    }

    /// The fixes the user picked before, so they come first (and, picked often enough, are made on their own).
    public func setLearnedFixes(_ fixes: [String: LearnedFix]) {
        queue.async {
            self.learnedFixes = fixes
            self.corrector?.engine.setLearnedFixes(fixes)
            self.clearVerdicts()
        }
    }

    public func markLatest(_ generation: Int) { lock.lock(); latest = generation; lock.unlock() }
    private func isLatest(_ generation: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return generation == latest }

    private func withCaches<T>(_ body: () -> T) -> T {
        cacheLock.lock(); defer { cacheLock.unlock() }
        return body()
    }

    private func clearVerdicts() {
        withCaches {
            cacheEpoch += 1
            verdicts.removeAll(); verdictOrder.removeAll(); contextCache.removeAll(); screenCache.removeAll(); danishVerdicts.removeAll()
            helpCache.removeAll()
        }
    }

    private func setContext(_ c: ContextChecker?) { withCaches { context = c } }

    /// Everything the model stage needs from the dictionary stage.
    private struct ModelJob {
        let snap: CheckInput
        let corrector: Corrector
        let context: ContextChecker?
        let plan: [(range: NSRange, language: SentenceLanguage)]
        let choice: LanguageChoice
        let ignored: Set<String>
        let starts: Set<Int>
        let ruled: [NSRange]
        let ruledCapitals: [Finding]
        let others: [Finding]
        let appleSkip: Set<Int>
        let found: [(Issue, String)]
        let pending: [(Issue, String)]
        let hasLM: Bool
        let danishPending: Bool
        let epoch: Int
    }

    /// Finds the flagged words in a snapshot, never the word at the caret. `partial` delivers the
    /// dictionary-only result at once; `done` follows when the LM has ranked everything.
    public func check(_ snap: CheckInput, ignored: Set<String>,
               partial: @escaping @Sendable ([Finding]) -> Void, done: @escaping @Sendable ([Finding]) -> Void) {
        markLatest(snap.generation)
        queue.async {
            guard let corrector = self.corrector, self.isLatest(snap.generation) else { return }
            let ns = snap.text as NSString
            let engine = corrector.engine
            // which language each sentence is in: English gets the full check, Danish the English-first
            // check, other chosen languages Apple's checker, the rest is left alone
            let opts = self.options
            let plan = SentenceLanguages.plan(snap.text, choice: opts.languages)
            func language(_ location: Int) -> SentenceLanguage { Self.language(at: location, plan) }
            func ours(_ location: Int) -> Bool { [.english, .danish].contains(language(location)) }

            // 0. grammar rules and capital letters: no AI needed, shown at once
            let capitalsOn = opts.capitals && snap.fieldKind == .text
            let starts = capitalsOn ? engine.sentenceStarts(in: snap.text, atTextStart: snap.offset == 0) : []
            let grammar = (opts.grammar ? self.grammarFindings(snap, engine, ignored: ignored, starts: starts) : [])
                .filter { ours($0.range.location - snap.offset) }
            let ruled = grammar.map { NSRange(location: $0.range.location - snap.offset, length: $0.range.length) }
            func inRule(_ location: Int) -> Bool { ruled.contains { NSLocationInRange(location, $0) } }
            // "dont" at a sentence start: one fix ("Don't"), not two
            let ruledCapitals = grammar + (capitalsOn ? self.capitalFindings(snap, engine, ignored: ignored, keep: { c in
                switch language(c.range.location) {
                case .english, .danish: return true
                case .other: return c.kind == .sentenceStart  // "i" is a word in Italian; names follow their own rules
                case .skip: return false
                }
            }) : []).filter { !inRule($0.range.location - snap.offset) }
            let capitalAt = Set(ruledCapitals.map { $0.range.location - snap.offset })
            var found: [(Issue, String)] = []
            for issue in engine.issues(in: snap.text) {
                guard ours(issue.range.location) else { continue }
                if capitalAt.contains(issue.range.location) || inRule(issue.range.location) { continue }  // "london": a capital, not a typo
                let abs = NSRange(location: snap.offset + issue.range.location, length: issue.range.length)
                if let sel = snap.selection, Self.touches(abs, sel) { continue }
                if ignored.contains(issue.word.lowercased()) { continue }
                found.append((issue, Self.contextKey(issue, ns)))
            }

            // other languages: Apple's spell checker (Danish too, when the user writes Danish)
            let epoch = self.withCaches { self.cacheEpoch }
            let appleSkip = capitalAt.union(found.map { $0.0.range.location })
            let others = self.appleFindings(snap, corrector, plan: plan, choice: opts.languages, ignored: ignored,
                                            skip: appleSkip, useLM: false, epoch: epoch)

            // 1. dictionary-only (or cached LM) result, right away; suspicious words wait for the LM
            let hasLM = corrector.scorer != nil
            var quick: [Finding] = ruledCapitals + others
            var pendingLM: [(Issue, String)] = []
            var counts: [String: Int] = [:]
            for (issue, key) in found {
                if let v = self.withCaches({ self.verdicts[key] }) {
                    if let f = Self.spellingFinding(issue, v, ranked: true, snap, starts, &counts) { quick.append(f) }
                } else {
                    // a common misspelling has one right spelling, which the model does not get a say in: its
                    // fix is final now and need not wait for the model's turn
                    // so is a fix the dictionary is sure of on its own
                    let sure = hasLM ? corrector.settledVerdict(for: issue, in: snap.text) : nil
                    let settled = !hasLM || sure != nil
                    if issue.flag == .unknown || settled {
                        let v = sure ?? corrector.verdictWithoutLM(for: issue, in: snap.text)
                        if hasLM && settled { self.remember(key, v, epoch: epoch) }
                        if let f = Self.spellingFinding(issue, v, ranked: settled, snap, starts, &counts) { quick.append(f) }
                    }
                    if !settled { pendingLM.append((issue, key)) }
                }
            }
            if hasLM { quick = quick.map { self.knownBetterSpelling($0, snap, plan) } }
            Log.debug("partial \(quick.map { "\($0.word)->\($0.suggestions.first ?? "-")" }) pendingLM=\(pendingLM.count)")
            let contextChecker = self.withCaches { self.context }
            let danishPending = hasLM && others.contains { $0.danish }
            guard !pendingLM.isEmpty || contextChecker != nil || danishPending else { done(quick); return }
            partial(quick)

            let job = ModelJob(snap: snap, corrector: corrector, context: contextChecker, plan: plan,
                               choice: opts.languages, ignored: ignored, starts: starts, ruled: ruled,
                               ruledCapitals: ruledCapitals, others: others, appleSkip: appleSkip, found: found,
                               pending: pendingLM, hasLM: hasLM, danishPending: danishPending, epoch: epoch)
            self.modelQueue.async { self.runModel(job, partial: partial, done: done) }
        }
    }

    /// The stage that needs the model. Stops as soon as the text has changed.
    private func runModel(_ job: ModelJob, partial: @escaping @Sendable ([Finding]) -> Void,
                          done: @escaping @Sendable ([Finding]) -> Void) {
        let snap = job.snap, corrector = job.corrector

        // 2. LM ranking, nearest the caret first
        let caret = snap.selection?.location ?? 0
        var ranked: [String: Verdict] = [:]
        for (issue, key) in job.pending.sorted(by: {
            abs(snap.offset + $0.0.range.location - caret) < abs(snap.offset + $1.0.range.location - caret)
        }) {
            guard isLatest(snap.generation) else { return }
            let v = corrector.verdict(for: issue, in: snap.text)
            ranked[key] = v
            remember(key, v, epoch: job.epoch)
        }
        // Danish words: ranked again with the model, which also decides which may be fixed on their own
        let othersRanked = job.danishPending
            ? appleFindings(snap, corrector, plan: job.plan, choice: job.choice, ignored: job.ignored,
                            skip: job.appleSkip, useLM: true, epoch: job.epoch, generation: snap.generation)
            : job.others
        guard isLatest(snap.generation) else { return }
        var counts: [String: Int] = [:]
        var final = job.ruledCapitals + othersRanked + job.found.compactMap { (issue, key) -> Finding? in
            let v = ranked[key] ?? withCaches { verdicts[key] }
                ?? (job.hasLM ? corrector.settledVerdict(for: issue, in: snap.text) : corrector.verdictWithoutLM(for: issue, in: snap.text))
            return v.flatMap { Self.spellingFinding(issue, $0, ranked: true, snap, job.starts, &counts) }
        }
        // a word far from every word ("nesesery", "fenomenon"): the words that sound like it are read too
        final = final.map { betterSpelling($0, job) }
        // ranked spelling fixes go out now, so the real-word check below does not hold them up
        if !job.pending.isEmpty, job.context != nil, isLatest(snap.generation) { partial(final) }

        // 3. real words that read wrong in their sentence
        guard isLatest(snap.generation) else { return }
        let context = contextFindings(job, skip: Set(job.found.map { $0.0.range.location })).filter { f in
            let local = f.range.location - snap.offset
            return !job.ruled.contains { NSLocationInRange(local, $0) } && Self.language(at: local, job.plan) == .english
        }
        // a mix-up wins over a missing capital on the same word ("its" -> "It's", not "Its")
        let mixedUp = Set(context.map(\.range.location))
        final.removeAll { $0.capital && mixedUp.contains($0.range.location) }
        final += context
        Log.debug("final \(final.map { "\($0.word)->\($0.suggestions.joined(separator: "/"))\($0.context ? "*" : "")" })")
        if isLatest(snap.generation) { done(final) }
    }

    /// Spelling help for an underlined word with nothing within one slip of it, which is what a word spelled by
    /// ear looks like: the words that sound like it join the dictionary's, and the model orders them for the
    /// sentence. Only the card's suggestions change; such a word is never fixed on its own.
    private func betterSpelling(_ f: Finding, _ job: ModelJob) -> Finding {
        guard let place = helpKey(f, job.snap, job.plan), let helper = wordHelper,
              let scorer = job.corrector.scorer, isLatest(job.snap.generation) else { return f }
        let key = place.key, local = place.local, capital = place.capital
        var options = withCaches { helpCache[key] }
        if options == nil {
            guard let plan = helper.plan(text: job.snap.text, range: local, atCaret: false, keep: f.suggestions),
                  plan.kind == .spelling, plan.options.count > 1 else { return f }
            // the card's own order stays (the checker's ranking is tuned for it); a spelling found by sound only
            // goes first when the sentence clearly wants it
            let found = helper.rescue(plan, kept: f.suggestions, text: job.snap.text, scorer: scorer) ?? []
            withCaches {
                guard job.epoch == cacheEpoch else { return }
                if helpCache.count > 400 { helpCache.removeAll() }
                helpCache[key] = found
            }
            options = found
        }
        guard let options, !options.isEmpty else { return f }
        var g = f
        g.suggestions = options.map { capital ? Self.capitalised($0) : $0 }
        return g
    }

    /// The suggestions `betterSpelling` found for this word before, so the quick result shows them too and the
    /// card does not switch back and forth while the sentence is read again.
    private func knownBetterSpelling(_ f: Finding, _ snap: CheckInput, _ plan: [(range: NSRange, language: SentenceLanguage)]) -> Finding {
        guard let place = helpKey(f, snap, plan), let options = withCaches({ helpCache[place.key] }), !options.isEmpty
        else { return f }
        var g = f
        g.suggestions = options.map { place.capital ? Self.capitalised($0) : $0 }
        return g
    }

    /// Which underlined words get spelling help, and the key their help is kept under: the word and what comes
    /// before it. Also where the word is in the text, and whether its suggestions carry a sentence start's capital.
    private func helpKey(_ f: Finding, _ snap: CheckInput, _ plan: [(range: NSRange, language: SentenceLanguage)])
        -> (key: String, local: NSRange, capital: Bool)? {
        guard f.flag == .unknown, f.ranked, !f.autoFixable, !f.closeFix, !f.danish, !f.capital, f.title == nil,
              !f.context, f.word.count >= 4 else { return nil }
        let ns = snap.text as NSString
        let local = NSRange(location: f.range.location - snap.offset, length: f.range.length)
        guard local.location >= 0, NSMaxRange(local) <= ns.length,
              Self.language(at: local.location, plan) == .english else { return nil }
        // a capital in the middle of a sentence may be a name
        let before = ns.substring(to: local.location).trimmingCharacters(in: .whitespacesAndNewlines)
        if f.word.first?.isUppercase == true, let last = before.last, !".!?".contains(last) { return nil }
        // at a sentence start the suggestions carry its capital ("Nesesary" for "nesesary"), and so do these
        let capital = f.word.first?.isLowercase == true && f.suggestions.first?.first?.isUppercase == true
        let from = max(0, local.location - 80)
        let key = f.word + "\u{1}" + ns.substring(with: NSRange(location: from, length: local.location - from))
        return (key: key, local: local, capital: capital)
    }

    private static func language(at location: Int, _ plan: [(range: NSRange, language: SentenceLanguage)]) -> SentenceLanguage {
        plan.first { NSLocationInRange(location, $0.range) }?.language ?? .english
    }

    private static func spellingFinding(_ issue: Issue, _ v: Verdict, ranked: Bool, _ snap: CheckInput, _ starts: Set<Int>,
                                        _ counts: inout [String: Int]) -> Finding? {
        guard v.flagged, !v.suggestions.isEmpty || issue.flag == .unknown else { return nil }
        let key = issue.word.lowercased()
        let n = counts[key, default: 0]; counts[key] = n + 1
        // a typo that starts a sentence is fixed with its capital ("teh" -> "The")
        let capital = starts.contains(issue.range.location) && issue.word.first?.isLowercase == true
        let suggestions = v.suggestions.prefix(3).map { capital ? capitalised($0) : $0 }
        var f = Finding(id: "\(key)#\(n)",
                        range: NSRange(location: snap.offset + issue.range.location, length: issue.range.length),
                        word: issue.word, flag: issue.flag, suggestions: Array(suggestions),
                        autoFixable: v.autoFixable, ranked: ranked)
        // a split is not a slip: "typefix" may well be the user's own word, whatever "type fix" reads like
        f.closeFix = issue.candidates.contains { $0.source == .known }
            || (v.topCost <= 1 && v.suggestions.first?.contains(" ") == false)
        return f
    }

    /// Words near the caret that read wrong, nearest first. A sentence still being typed only has its words
    /// checked once two more words follow them, so a word is not judged on half a sentence. The model only
    /// sees a window around each word, so a word's answer can be kept while the sentence grows.
    private func contextFindings(_ job: ModelJob, skip: Set<Int>) -> [Finding] {
        guard let context = job.context else { return [] }
        let snap = job.snap
        let ns = snap.text.replacingOccurrences(of: "\u{2019}", with: "'") as NSString
        let caret = (snap.selection?.location ?? snap.offset + ns.length) - snap.offset
        var work: [(word: Token, sentence: NSRange)] = []
        var early: [Int: Double] = [:]  // the last words of a sentence that goes on, and the score they need
        for (sentence, words) in context.sentences(in: snap.text) {
            let finished = ns.substring(with: sentence).trimmingCharacters(in: .whitespacesAndNewlines).last
                .map { ".!?".contains($0) } ?? false
            for (i, t) in words.enumerated() where abs(t.range.location - caret) < 600 {
                let after = words.count - i - 1
                if !finished && after < context.tuning.earlyScores.count {
                    guard NSMaxRange(t.range) < ns.length else { continue }  // still being typed
                    early[t.range.location] = context.tuning.earlyScores[after]
                }
                if skip.contains(t.range.location) || job.ignored.contains(t.text.lowercased()) { continue }
                if let sel = snap.selection,
                   Self.touches(NSRange(location: snap.offset + t.range.location, length: t.range.length), sel) { continue }
                work.append((t, sentence))
            }
        }
        work.sort { abs($0.word.range.location - caret) < abs($1.word.range.location - caret) }

        // what may stand in each word's place only depends on what comes before it, so a word is looked at once, all
        // the new ones in one reading, and kept while the sentence grows
        var starts: Set<Int> = []
        var kept: [Int: [Alternative]] = [:]
        var windows: [Int: (left: String, right: String)] = [:]
        var fresh: [Token] = []
        for (t, sentence) in work {
            let at = t.range.location
            let window = context.window(of: t, in: snap.text, sentence: sentence)
            windows[at] = window
            // a sentence start typed without its capital is read with it (whether or not capitals are fixed)
            if t.text.first?.isLowercase == true, context.engine.startsSentence(at, ns, snap.offset == 0) { starts.insert(at) }
            if let known = withCaches({ screenCache[window.left + "\u{1}" + t.text] }) { kept[at] = known } else { fresh.append(t) }
        }
        if !fresh.isEmpty {
            guard isLatest(snap.generation) else { return [] }
            for (at, found) in context.screen(fresh, in: snap.text, capitalised: starts) {
                kept[at] = found
                guard let t = fresh.first(where: { $0.range.location == at }), let window = windows[at] else { continue }
                withCaches {
                    guard job.epoch == cacheEpoch else { return }
                    if screenCache.count > 4000 { screenCache.removeAll() }
                    screenCache[window.left + "\u{1}" + t.text] = found
                }
            }
        }

        var issues: [ContextIssue] = []
        for (t, sentence) in work {
            guard isLatest(snap.generation) else { return [] }
            guard let window = windows[t.range.location], let options = kept[t.range.location], !options.isEmpty else { continue }
            let capitalised = starts.contains(t.range.location)
            let key = window.left + "\u{1}" + t.text + "\u{1}" + window.right + (capitalised ? "\u{1}^" : "")
            let issue: ContextIssue?
            if let cached = withCaches({ contextCache[key] }) {
                issue = cached?.shifted(by: t.range.location)
            } else {
                issue = context.decide(context.score(t, options, in: snap.text, sentence: sentence, capitalised: capitalised))
                withCaches {
                    guard job.epoch == cacheEpoch else { return }
                    if contextCache.count > 4000 { contextCache.removeAll() }
                    contextCache.updateValue(issue?.shifted(by: -t.range.location), forKey: key)
                }
            }
            guard var issue, !issue.suggestions.isEmpty else { continue }
            if let needed = early[t.range.location] {
                guard issue.score >= needed else { continue }
                issue.autoFixable = false
            }
            issues.append(issue)
        }

        // ids go by position in the text, so they stay put while the caret moves
        var counts: [String: Int] = [:]
        return issues.sorted { $0.range.location < $1.range.location }.map { issue in
            let lw = issue.word.lowercased()
            let n = counts[lw, default: 0]; counts[lw] = n + 1
            let capital = job.starts.contains(issue.range.location) && issue.word.first?.isLowercase == true
            var f = Finding(id: "\(lw)~\(n)", range: NSRange(location: snap.offset + issue.range.location, length: issue.range.length),
                            word: issue.word, flag: issue.grammar ? .grammar : .suspicious,
                            suggestions: issue.suggestions.map { capital ? Self.capitalised($0) : $0 },
                            autoFixable: issue.autoFixable, ranked: true)
            f.context = true
            if issue.grammar { f.title = "Grammar"; f.symbol = "text.badge.checkmark" }
            return f
        }
    }

    /// Missing capital letters, never on the word at the caret.
    private func capitalFindings(_ snap: CheckInput, _ engine: SpellEngine, ignored: Set<String>,
                                 keep: (CapitalIssue) -> Bool) -> [Finding] {
        var counts: [String: Int] = [:]
        return engine.capitalIssues(in: snap.text, atTextStart: snap.offset == 0).filter(keep).compactMap { c in
            let abs = NSRange(location: snap.offset + c.range.location, length: c.range.length)
            if let sel = snap.selection, Self.touches(abs, sel) { return nil }
            let lw = c.word.lowercased()
            if ignored.contains(lw) { return nil }
            let n = counts[lw, default: 0]; counts[lw] = n + 1
            var f = Finding(id: "\(lw)^\(n)", range: abs, word: c.word, flag: .grammar, suggestions: [c.fixed],
                            autoFixable: true, ranked: true)
            f.capital = true
            return f
        }
    }

    /// Misspellings Apple's checker finds in sentences of the user's other languages. Words the English
    /// engine knows (an English word in a Danish sentence) and names mid-sentence are left alone.
    /// Danish words are ranked by the engine (Apple's guesses plus Danish and English words one edit away),
    /// with the model when `useLM`; other languages keep Apple's guesses.
    private func appleFindings(_ snap: CheckInput, _ corrector: Corrector, plan: [(range: NSRange, language: SentenceLanguage)],
                               choice: LanguageChoice, ignored: Set<String>, skip: Set<Int>,
                               useLM: Bool, epoch: Int, generation: Int? = nil) -> [Finding] {
        let engine = corrector.engine
        let ns = snap.text as NSString
        var out: [Finding] = []
        var counts: [String: Int] = [:]
        for (range, lang) in plan {
            let code: String
            switch lang {
            case .other(let c): code = c
            case .danish where choice.includes("da"): code = choice.all.first { LanguageChoice.family($0) == "da" } ?? "da"
            default: continue
            }
            let danish = LanguageChoice.family(code) == "da"
            let sentence = ns.substring(with: range)
            let lead = sentence.prefix { $0.isWhitespace || $0.isPunctuation }.utf16.count
            // a common Danish misspelling has one right spelling, whatever Apple's dictionary or the model make of it
            var fromTable = Set<Int>()
            if danish {
                for t in WordTokenizer.tokens(in: sentence) where t.kind == .word && !skip.contains(range.location + t.range.location) {
                    guard let fix = engine.knownDanishMisspelling(t.text, atSentenceStart: t.range.location == lead) else { continue }
                    let local = NSRange(location: range.location + t.range.location, length: t.range.length)
                    fromTable.insert(local.location)
                    let abs = NSRange(location: snap.offset + local.location, length: local.length)
                    if let sel = snap.selection, Self.touches(abs, sel) { continue }
                    let lw = t.text.lowercased()
                    if ignored.contains(lw) { continue }
                    let n = counts[lw, default: 0]; counts[lw] = n + 1
                    var f = Finding(id: "\(lw)%\(n)", range: abs, word: t.text, flag: .unknown, suggestions: [fix],
                                    autoFixable: t.text.first?.isLowercase == true && t.text.count >= 4, ranked: true)
                    f.danish = true
                    f.closeFix = !fix.contains(" ")
                    f.title = "Spelling \u{00B7} " + AppleSpelling.name(code)
                    out.append(f)
                }
            }
            for m in apple.misspellings(in: sentence, language: code) {
                if let generation, !isLatest(generation) { return out }
                let local = NSRange(location: range.location + m.range.location, length: m.range.length)
                guard !skip.contains(local.location), !fromTable.contains(local.location),
                      !m.guesses.isEmpty || m.word.count >= 4 else { continue }
                guard WordTokenizer.tokens(in: m.word).first?.kind == .word else { continue }
                if danish ? engine.acceptsInDanish(m.word) : engine.accepts(m.word, danish: false) { continue }
                // names: a capital mid-sentence (German writes every noun with one, so not there)
                if m.word.first?.isUppercase == true, m.range.location > lead, LanguageChoice.family(code) != "de" { continue }
                let abs = NSRange(location: snap.offset + local.location, length: local.length)
                if let sel = snap.selection, Self.touches(abs, sel) { continue }
                let lw = m.word.lowercased()
                if ignored.contains(lw) { continue }
                let n = counts[lw, default: 0]; counts[lw] = n + 1
                var suggestions = Array(m.guesses.prefix(3))
                var auto = false
                if danish {
                    let key = "\(useLM ? "lm" : "-")|\(code)|\(m.range.location)|\(sentence)"
                    let v = withCaches({ danishVerdicts[key] }) ?? corrector.danishVerdict(
                        word: m.word, range: local, in: snap.text, guesses: m.guesses,
                        isWord: { [apple] in apple.isWord($0, language: code) }, useLM: useLM)
                    withCaches {
                        guard epoch == cacheEpoch else { return }
                        if danishVerdicts.count > 600 { danishVerdicts.removeAll() }
                        danishVerdicts[key] = v
                    }
                    suggestions = v.suggestions
                    auto = v.autoFixable
                }
                guard !suggestions.isEmpty else { continue }
                var f = Finding(id: "\(lw)%\(n)", range: abs, word: m.word, flag: .unknown,
                                suggestions: suggestions, autoFixable: auto,
                                ranked: useLM || !danish || corrector.scorer == nil)
                f.danish = danish
                f.closeFix = danish && suggestions.first.map { !$0.contains(" ") && EditCost.cost(typed: lw, candidate: $0.lowercased()) <= 1 } == true
                f.title = "Spelling \u{00B7} " + AppleSpelling.name(code)
                out.append(f)
            }
        }
        return out
    }

    /// Repeated words, "a"/"an", missing apostrophes and verbs that do not agree, never at the caret. At a
    /// sentence start the fix keeps its capital ("dont" -> "Don't").
    private func grammarFindings(_ snap: CheckInput, _ engine: SpellEngine, ignored: Set<String>,
                                 starts: Set<Int>) -> [Finding] {
        var counts: [String: Int] = [:]
        return engine.grammarIssues(in: snap.text).compactMap { g in
            let abs = NSRange(location: snap.offset + g.range.location, length: g.range.length)
            if let sel = snap.selection, Self.touches(abs, sel) { return nil }
            let lw = g.word.lowercased()
            if ignored.contains(lw) { return nil }
            let n = counts[lw, default: 0]; counts[lw] = n + 1
            let fix = starts.contains(g.range.location) && g.word.first?.isLowercase == true ? Self.capitalised(g.fixed) : g.fixed
            var f = Finding(id: "\(lw)=\(n)", range: abs, word: g.word, flag: .grammar, suggestions: [fix],
                            autoFixable: g.autoFixable, ranked: true)
            switch g.kind {
            case .repeated: f.title = "Repeated word"; f.symbol = "repeat"
            case .article: f.title = "A or an"; f.symbol = "textformat"
            case .apostrophe: f.title = "Apostrophe"; f.symbol = "quote.closing"
            case .agreement: f.title = "Grammar"; f.symbol = "text.badge.checkmark"
            case .mixup: f.title = "Mixed-up word"; f.symbol = "arrow.left.arrow.right"
            case .spacing: f.title = "Missing space"; f.symbol = "space"
            case .punctuation: f.title = "Punctuation"; f.symbol = "textformat.characters"
            }
            return f
        }
    }

    static func capitalised(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }

    private func remember(_ key: String, _ v: Verdict, epoch: Int) {
        withCaches {
            guard epoch == cacheEpoch else { return }
            if verdicts[key] == nil { verdictOrder.append(key) }
            verdicts[key] = v
            if verdictOrder.count > 4000 {
                for k in verdictOrder.prefix(1000) { verdicts.removeValue(forKey: k) }
                verdictOrder.removeFirst(1000)
            }
        }
    }

    static func touches(_ word: NSRange, _ selection: NSRange) -> Bool {
        if selection.length == 0 {
            return selection.location >= word.location && selection.location <= word.location + word.length
        }
        return NSIntersectionRange(word, selection).length > 0
    }

    /// The word plus what the LM sees around it, so the cache is invalidated when the context changes. The
    /// document's own terms come from anywhere in the text, so they are part of the key too.
    static func contextKey(_ issue: Issue, _ ns: NSString) -> String {
        let leftStart = max(0, issue.range.location - 80)
        let left = ns.substring(with: NSRange(location: leftStart, length: issue.range.location - leftStart))
        let rest = ns.substring(from: issue.range.location + issue.range.length)
        let terms = issue.candidates.filter { $0.source == .document }.map(\.word).sorted().joined(separator: ",")
        return issue.word + "\u{1}" + left + "\u{1}" + LMContext.rightWords(rest, 3)
            + "\u{1}" + (issue.documentTerm ? "term" : "") + "\u{1}" + terms
    }
}

extension ContextIssue {
    func shifted(by delta: Int) -> ContextIssue {
        ContextIssue(range: NSRange(location: range.location + delta, length: range.length), word: word,
                     suggestions: suggestions, score: score, margin: margin, autoFixable: autoFixable, grammar: grammar)
    }
}

/// What the user switched on in Settings that changes what is checked.
public struct CheckOptions: Equatable, Sendable {
    public var capitals: Bool
    public var grammar: Bool
    public var languages: LanguageChoice

    public init(capitals: Bool = true, grammar: Bool = true, languages: LanguageChoice = LanguageChoice()) {
        self.capitals = capitals
        self.grammar = grammar
        self.languages = languages
    }
}
