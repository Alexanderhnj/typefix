import Foundation

/// What the word card offers for one word: spellings for a word that is not a word (yet), or other words for one
/// that is.
public struct WordHelp: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case spelling, synonyms }
    public let kind: Kind
    /// The word as it stands in the field.
    public let word: String
    /// Where it stands, in the field's full text (UTF-16).
    public let range: NSRange
    /// Best first, cased like the word.
    public var options: [String]
    /// True once the model has read the sentence and ordered the options.
    public var ranked: Bool

    public init(kind: Kind, word: String, range: NSRange, options: [String], ranked: Bool) {
        self.kind = kind; self.word = word; self.range = range; self.options = options; self.ranked = ranked
    }
}

/// Works out what to offer for a word, and orders it by how well each option reads in the sentence. Only runs
/// when asked (the shortcut, or a word far from any word), never on the way from a key to its underline.
final class WordHelper: @unchecked Sendable {
    let engine: SpellEngine
    /// Built the first time a half-typed word is completed.
    private var prefixes: PrefixIndex?
    private let lock = NSLock()

    /// How many options the card shows.
    static let spellingCount = 5, synonymCount = 6
    /// The most options the model reads for one word, in one batch.
    static let spellingReads = 10, synonymReads = 24
    /// Other words that read this much worse than the word itself (log-probability) do not fit the sentence and
    /// are left out, as long as a few are left.
    static let synonymSlack = 9.0, synonymMinimum = 3
    /// A spelling this far from what was typed (keyboard edit cost) is more than a slip or two away.
    static let farCost = 1.5
    /// How much less likely a word is when only its start was typed, than a whole word typed in full.
    static let unfinished = 0.2
    /// How much better (log-probability) a newly found spelling must read than the card's first suggestion to go
    /// before it.
    static let rescueMargin = 2.0
    /// And this much more for each unit of edit cost it is further from what was typed than the card's first.
    static let rescuePerCost = 2.0

    init(engine: SpellEngine) { self.engine = engine }

    /// The dictionary's part: what kind of help, and the options in the dictionary's order with how likely each is
    /// before the sentence is read.
    struct Plan {
        let kind: WordHelp.Kind
        let word: String
        let range: NSRange           // in the text that was given
        var options: [(word: String, prior: Double, sense: Int)]
        /// Spellings that sound like what was typed (its own sound code, or a respelling's), lowercased.
        var heard: Set<String> = []
    }

    /// `range`: the word, in `text`. `atCaret`: the caret is at its end, so it may be only the start of a word.
    /// `keep`: suggestions already shown for it, which stay among the options.
    func plan(text: String, range: NSRange, atCaret: Bool, keep: [String] = []) -> Plan? {
        let ns = text as NSString
        guard range.location >= 0, NSMaxRange(range) <= ns.length, range.length > 0 else { return nil }
        let word = ns.substring(with: range)
        guard word.contains(where: \.isLetter) else { return nil }
        let lw = word.lowercased()
        let known = engine.isValid(word, pDa: 0) != nil || engine.isValid(lw, pDa: 0) != nil
        // a Danish word that is not English ("fotograf") may be an English word spelled by ear
        let danishOnly = known && !engine.validEN(lw) && engine.validDA(lw)

        if known {
            let alternatives = Thesaurus.bundled?.alternatives(for: word, limit: Self.synonymReads,
                                                               valid: { self.engine.validEN($0) }) ?? []
            if !alternatives.isEmpty || (!atCaret && !danishOnly) {
                // a meaning further down the list is less likely to be the one meant
                let options = alternatives.enumerated().map { (i, a) in
                    (word: matchCase(word, a.word), prior: -0.15 * Double(a.sense) - 0.01 * Double(i), sense: a.sense)
                }
                return Plan(kind: .synonyms, word: word, range: range, options: options)
            }
            // a real word with no other words, at the caret: it may be the start of a longer one ("bureau")
        }

        var heard: Set<String> = []
        // `far`: only found as a spelling more than a slip or two away
        var best: [String: (prior: Double, order: Int, far: Bool)] = [:]
        var order = 0
        func add(_ w: String, _ prior: Double, far: Bool = false) {
            let k = w.lowercased()
            guard k != lw else { return }
            let wasFar = best[k]?.far ?? true
            if let old = best[k], old.prior >= prior {
                best[k]?.far = old.far && far
                return
            }
            best[k] = (prior, best[k]?.order ?? order, wasFar && far)
            order += 1
        }
        func logFreq(_ f: Double) -> Double { 0.5 * log10(1 + f) }
        for (i, s) in keep.enumerated() { add(s, 3 - 0.1 * Double(i)) }
        if let fix = engine.knownMisspelling(lw) { add(fix, 10) }
        if !known || danishOnly {
            for c in engine.candidates(for: word).filter({ $0.ve }).prefix(6) {
                add(c.word, -2 * c.cost + logFreq(c.fe), far: c.cost > Self.farCost)
            }
            for c in engine.soundAlikes(for: word, limit: 8) {
                add(c.word, -1.2 * c.cost + logFreq(c.fe) - 0.3, far: c.cost > Self.farCost)
                if c.phon { heard.insert(c.word.lowercased()) }
            }
        }
        var startsWords = false
        if atCaret {
            lock.lock()
            if prefixes == nil { prefixes = PrefixIndex(lexicon: engine.lexicon) }
            let index = prefixes!
            lock.unlock()
            for c in engine.completions(for: word, in: index, limit: 6) {
                // a word that goes on past what was typed needs the rest typed too: a whole word spelled the
                // same way by sound ("kwestion" -> question) comes before its longer forms
                let unfinished = c.source == .phonetic ? 0 : Self.unfinished
                add(c.word, -2 * c.cost + logFreq(c.fe) - 0.3 - unfinished)
                if c.cost == 0 && c.source != .phonetic { startsWords = true }
            }
        }
        // the letters typed are the start of real words ("bureauc"): it is most likely one of those, so spellings
        // far from it ("break", "basic") would only be in the way
        if startsWords { best = best.filter { !$0.value.far } }
        let options = best.sorted { $0.value.prior != $1.value.prior ? $0.value.prior > $1.value.prior : $0.value.order < $1.value.order }
            .prefix(Self.spellingReads)
            .map { (word: matchCase(word, $0.key), prior: $0.value.prior, sense: 0) }
        return Plan(kind: .spelling, word: word, range: range, options: Array(options), heard: heard)
    }

    /// The options in the dictionary's order, as many as the card shows.
    func unranked(_ plan: Plan) -> [String] {
        Array(plan.options.prefix(plan.kind == .spelling ? Self.spellingCount : Self.synonymCount).map { $0.word })
    }

    /// For an underlined word's card: its own suggestions, which the checker already ordered, stay in their order.
    /// A word that sounds like what was typed and is not among them goes first only when it reads clearly better
    /// in the sentence than the card's first ("yatch": yacht before hatch), the more so the further it is from what
    /// was typed. Words from the everyday search were already weighed by the checker and never go first. Otherwise
    /// what was found fills the card up to `count` after them. Nil when nothing changes.
    func rescue(_ plan: Plan, kept: [String], text: String, scorer: LMScorer, count: Int = 3) -> [String]? {
        let keptKeys = Set(kept.map { $0.lowercased() })
        let fresh = plan.options.indices.filter { !keptKeys.contains(plan.options[$0].word.lowercased()) }
        guard !fresh.isEmpty else { return nil }
        let words = fresh.map { plan.options[$0].word }
        let scores = scorer.score(LMContext.texts(text: text, range: plan.range, typed: plan.word,
                                                  candidates: words + kept.prefix(1)))
        guard scores.count == words.count + min(kept.count, 1) else { return nil }
        let order = words.indices.sorted {
            scores[$0] + 0.5 * plan.options[fresh[$0]].prior > scores[$1] + 0.5 * plan.options[fresh[$1]].prior
        }
        // a card with nothing on it ("fotograf") gets what was found
        guard let top = kept.first else { return order.prefix(count).map { words[$0] } }
        let first = plan.options.first { $0.word.lowercased() == top.lowercased() }?.prior ?? 0
        let topScore = scores[words.count] + 0.5 * first
        let topCost = EditCost.cost(typed: plan.word, candidate: top)
        if let best = order.first(where: { plan.heard.contains(words[$0].lowercased()) }) {
            let bestScore = scores[best] + 0.5 * plan.options[fresh[best]].prior
            let further = max(0, EditCost.cost(typed: plan.word, candidate: words[best]) - topCost)
            if bestScore > topScore + Self.rescueMargin + Self.rescuePerCost * further { return [words[best]] + kept }
        }
        guard kept.count < count else { return nil }
        return Array((kept + order.map { words[$0] }).prefix(count))
    }

    /// The model's part: the options ordered by how well they read where the word is. For other words, those
    /// that read far worse than the word itself are dropped: they belong to another meaning.
    func ranked(_ plan: Plan, text: String, scorer: LMScorer) -> [String] {
        guard !plan.options.isEmpty else { return [] }
        let words = plan.options.map { $0.word }
        let scores = scorer.score(LMContext.texts(text: text, range: plan.range, typed: plan.word,
                                                  candidates: words + [plan.word]))
        guard scores.count == words.count + 1 else { return unranked(plan) }
        let own = scores[words.count]
        switch plan.kind {
        case .spelling:
            let order = plan.options.indices.sorted {
                scores[$0] + 0.5 * plan.options[$0].prior > scores[$1] + 0.5 * plan.options[$1].prior
            }
            return order.prefix(Self.spellingCount).map { plan.options[$0].word }
        case .synonyms:
            let order = plan.options.indices.sorted {
                scores[$0] + plan.options[$0].prior > scores[$1] + plan.options[$1].prior
            }
            var fits = order.filter { scores[$0] >= own - Self.synonymSlack }
            if fits.count < Self.synonymMinimum { fits = Array(order.prefix(Self.synonymMinimum)) }
            return fits.prefix(Self.synonymCount).map { plan.options[$0].word }
        }
    }
}

extension Checker {
    /// Help with one word: other spellings, or other words. `range` is the word in `text`, and `offset` where
    /// `text` starts in the field. `atCaret`: the caret is right after the word, which may be unfinished.
    /// `partial` gets the dictionary's answer at once (nil when there is nothing to help with); `done` gets the
    /// model's order, when the model is loaded.
    public func help(text: String, offset: Int, range: NSRange, atCaret: Bool,
                     partial: @escaping @Sendable (WordHelp?) -> Void, done: @escaping @Sendable (WordHelp) -> Void) {
        queue.async {
            guard let helper = self.wordHelper, let plan = helper.plan(text: text, range: range, atCaret: atCaret) else {
                partial(nil)
                return
            }
            let placed = NSRange(location: offset + range.location, length: range.length)
            let quick = WordHelp(kind: plan.kind, word: plan.word, range: placed, options: helper.unranked(plan), ranked: false)
            partial(quick)
            guard let scorer = self.corrector?.scorer, plan.options.count > 1 else { return }
            self.modelQueue.async {
                let options = helper.ranked(plan, text: text, scorer: scorer)
                done(WordHelp(kind: plan.kind, word: plan.word, range: placed, options: options, ranked: true))
            }
        }
    }
}
