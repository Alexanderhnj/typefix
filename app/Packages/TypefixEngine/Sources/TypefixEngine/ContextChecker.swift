import Foundation

/// A close alternative to a correctly spelled word ("wan" -> "want", "there" -> "their").
public struct Alternative: Sendable, Equatable {
    /// How the two words are related. slip: a key or two away. mixup: from the list of words people mix up ("bare" /
    /// "bear"). sound: sounds the same, not on the list. form: another form of the same word ("went" / "gone").
    /// tense: the same verb in the present or the past ("says" / "said"). usage: does a similar job in a sentence
    /// ("depends of" / "on").
    public enum Kind: String, Sendable { case slip, mixup, sound, form, tense, usage }
    public let word: String
    public let cost: Double      // how cheap the slip is (keyboard edit cost; fixed for the other kinds)
    public let freq: Double      // English frequency per billion words
    public let kind: Kind
    /// How much more likely than the word as typed it can at most be after what comes before (from `screen`).
    public var bound = 0.0
}

/// A real word that is probably the wrong word in its sentence ("I wan to", "there car", "as intend").
public struct ContextIssue: Sendable {
    public let range: NSRange       // UTF-16, in the checked text
    public let word: String
    public let suggestions: [String] // best first, cased like what was typed
    public let score: Double        // how much better the best alternative reads; higher is surer
    public let margin: Double       // best alternative minus the runner-up (or the word as typed)
    public var autoFixable: Bool
    /// The best alternative is another form of the verb or article ("I has" -> "have"): shown as grammar.
    public let grammar: Bool

    public init(range: NSRange, word: String, suggestions: [String], score: Double, margin: Double, autoFixable: Bool,
                grammar: Bool = false) {
        self.range = range; self.word = word; self.suggestions = suggestions
        self.score = score; self.margin = margin; self.autoFixable = autoFixable; self.grammar = grammar
    }
}

/// Tuned on the development halves of wrongword_en, realword_en and correct_en, with `engine-cli realword`: the
/// numbers below flag about nine in ten of these mistakes.
public struct ContextTuning: Sendable, Codable, Equatable {
    public var costWeight = 2.5
    public var freqWeight = 0.0
    /// What each kind of alternative gets on top (or, below zero, has to make up for): the known mix-ups are
    /// mistakes people really make, while "in" for "on" is often a matter of meaning.
    public var mixupBonus = 2.5
    public var soundBonus = 0.0
    public var formBonus = 2.0
    public var usageBonus = 1.0
    public func bonus(_ k: Alternative.Kind) -> Double {
        switch k {
        case .mixup: return mixupBonus
        case .sound: return soundBonus
        case .form: return formBonus
        case .usage: return usageBonus
        case .slip, .tense: return 0
        }
    }
    /// The part of the mix-up bonus that only counts for flagging.
    public var mixupFlagBonus = 0.5
    public var flagScore = 3.5
    /// The last word and the last but one of a sentence that is still being typed need this much, as what comes next
    /// may change everything. They are only underlined, and judged again when the sentence goes on. Measured on
    /// sentences cut off after each word: 0 and 2 wrong in about 1000 words, and the slip shows a word or two sooner.
    public var earlyScores = [9.0, 5.0]
    public var autoScore = 4.0
    public var autoMargin = 4.0
    /// One letter typed as another ("make" for "take") changes the meaning too often to fix unasked;
    /// known mix-ups, missing or extra letters, swaps and apostrophes are fixed automatically.
    public var autoSubstitutions = false
    public var maxAlternatives = 8
    /// An alternative whose first letters are this much less likely than the word as typed, after what comes before
    /// it (log-probability), is not read any further. Measured on wrongword_en (dev): keeps 98% of the right words
    /// that go on to score well, and leaves two or three of a dozen alternatives to score.
    public var screenSlack = 1.5
    /// Known mix-ups get this much more room: with both words common in the same place ("ensure" / "insure"), only
    /// what follows tells them apart.
    public var screenMixupSlack = 3.5
    /// What the model reads around a word: this many words to the right, and about this much text to the left
    /// (window of 4 words: same flags on realword_en_holdout within 1%, at a third of the work while typing).
    public var rightWords = 4
    public var leftCharacters = 280
    public init() {}
}

/// The LM's view of one word: how each alternative changes the sentence's log-probability.
public struct WordScores: Sendable {
    public let token: Token
    public let alternatives: [(Alternative, Double)]  // (alternative, log-prob gain over the word as typed)
    public let ownFreq: Double
}

extension SpellEngine {
    static let contextMinFreq = 2_000.0
    /// The verb that agrees with its subject: "I has" -> "have", "there is many" -> "are", "he go" -> "goes".
    static let agreement: [String: [String]] = [
        "has": ["have"], "have": ["has"], "is": ["are", "am"], "are": ["is", "am"], "am": ["are", "is"],
        "was": ["were"], "were": ["was"], "do": ["does"], "does": ["do"], "go": ["goes"], "goes": ["go"],
        "don't": ["doesn't"], "doesn't": ["don't"], "isn't": ["aren't"], "aren't": ["isn't"],
        "wasn't": ["weren't"], "weren't": ["wasn't"], "hasn't": ["haven't"], "haven't": ["hasn't"],
    ]

    /// Costs of the kinds that are not measured in keys.
    static let mixupCost = 0.5, soundCost = 0.8, formCost = 0.8, usageCost = 0.8
    static let soundMinFreq = 5_000.0, twoSlipMinFreq = 20_000.0

    /// Words this one could have been meant as: known mix-ups, other forms of the word, words with a similar job,
    /// one keyboard slip away (two in a long word), sounding the same, or a missing apostrophe. Most likely first.
    /// The list is long on purpose: `ContextChecker` drops the ones that cannot fit before scoring any.
    public func alternatives(for word: String, limit: Int = .max) -> [Alternative] {
        let lw = word.lowercased()
        guard (1...16).contains(lw.count), !isPersonal(lw), lw.allSatisfy({ $0.isLetter || $0 == "'" }) else { return [] }
        if let known = alternativeCache[lw] { return Array(known.prefix(limit)) }
        var seen: Set<String> = [lw]
        var out: [Alternative] = []
        func add(_ c: String, _ cost: Double, _ kind: Alternative.Kind, minFreq: Double = Self.contextMinFreq) {
            guard !seen.contains(c) else { return }
            let f = c.contains("'") ? max(freq(c), Self.contractionFreq) : freq(c)
            guard f >= minFreq, validEN(c) || c == "i" else { return }
            if kind != .mixup, isOtherSpelling(lw, c) { return }
            seen.insert(c)
            out.append(Alternative(word: c, cost: cost, freq: f, kind: kind == .form && mixups.differInTense(lw, c) ? .tense : kind))
        }
        for c in mixups.mixed[lw] ?? [] { add(c, Self.mixupCost, .mixup, minFreq: 0) }
        // the same mix-up in another form of the word, when that form is a common word itself
        for c in confusedForms(lw) { add(c, Self.mixupCost, .mixup) }
        for c in Self.agreement[lw] ?? [] { add(c, 0.6, .form) }
        for c in mixups.verbForms(lw) { add(c, Self.formCost, .form, minFreq: 0) }
        for a in apostropheCandidates(lw) { add(a.word.lowercased(), Self.apostropheCost, .slip) }
        for f in Self.forms(lw) { add(f, Self.formCost, .form) }
        for c in mixups.used[lw] ?? [] { add(c, Self.usageCost, .usage, minFreq: 0) }
        for c in symspell.lookup(lw, maxEdit: 1, limit: 40) { add(c, EditCost.cost(typed: lw, candidate: c), .slip) }
        if lw.count >= 3, !lw.contains("'") {
            let code = Metaphone.encode(lw)
            for i in phoneticEN.values(for: StableHash.of(code)).prefix(200) {
                let c = lexicon.words[Int(i)]
                guard abs(c.count - lw.count) <= 2, Metaphone.encode(c) == code else { continue }
                add(c, max(Self.soundCost, min(EditCost.cost(typed: lw, candidate: c), 1.4)), .sound, minFreq: Self.soundMinFreq)
            }
        }
        if lw.count >= 7 {
            for c in symspell.lookup(lw, maxEdit: 2, limit: 20) {
                add(c, EditCost.cost(typed: lw, candidate: c), .slip, minFreq: Self.twoSlipMinFreq)
            }
        }
        let ranked = out.sorted {
            let a = $0.cost - 0.3 * log10(1 + $0.freq) - ($0.kind == .mixup ? 1 : 0)
            let b = $1.cost - 0.3 * log10(1 + $1.freq) - ($1.kind == .mixup ? 1 : 0)
            return a < b
        }
        alternativeCache[lw] = ranked
        return Array(ranked.prefix(limit))
    }

    /// "colour" and "color", "yoghurt" and "yogurt": one word, spelled the British and the American way. One of the two
    /// is missing from the British or the American dictionary, and they sound the same. Not for short words, where that
    /// is mostly chance ("ther").
    func isOtherSpelling(_ a: String, _ b: String) -> Bool {
        guard min(a.count, b.count) >= 4, a.first == b.first, !a.contains("'"), !b.contains("'") else { return false }
        guard enUS.spell(a) != enGB.spell(a) || enUS.spell(b) != enGB.spell(b) else { return false }
        func sound(_ w: String) -> String { Metaphone.encode(w.replacingOccurrences(of: "gh", with: "g")) }
        return sound(a) == sound(b)
    }

    /// Other forms of the same word: intend -> intended / intends / intending, stopped -> stop, try -> tries,
    /// exciting -> excited, slow -> slowly, fast -> faster. Spellings only: the caller keeps the ones that are words.
    static func forms(_ w: String) -> [String] {
        guard w.count >= 2 else { return [] }
        var bases = [w]
        func stem(_ s: String) {
            guard s.count >= 2 else { return }
            bases.append(s)
            bases.append(s + "e")                                                      // making -> make
            let c = Array(s)
            if c.count >= 3, c[c.count - 1] == c[c.count - 2] { bases.append(String(c.dropLast())) }  // stopped -> stop
        }
        if w.hasSuffix("ies") || w.hasSuffix("ied") || w.hasSuffix("ier") { bases.append(String(w.dropLast(3)) + "y") }
        else if w.hasSuffix("iest") || w.hasSuffix("ily") { bases.append(String(w.dropLast(w.hasSuffix("ily") ? 3 : 4)) + "y") }
        for s in ["s", "es", "ed", "ing", "er", "est", "ly"] where w.hasSuffix(s) && w.count - s.count >= 2 {
            let cut = String(w.dropLast(s.count))
            if s == "s" || s == "ly" { bases.append(cut) } else { stem(cut) }
        }
        var out: [String] = Array(bases.dropFirst())
        for b in Set(bases).sorted() where b.count >= 2 {
            let c = Array(b)
            out += ["s", "es", "ed", "d", "ing", "er", "r", "est", "st", "ly"].map { b + $0 }
            if b.hasSuffix("e") { out.append(String(b.dropLast()) + "ing") }
            if b.hasSuffix("y") { out += ["ies", "ied", "ier", "iest", "ily"].map { String(b.dropLast()) + $0 } }
            if c.count >= 3, !"aeiouwxy".contains(c[c.count - 1]), "aeiou".contains(c[c.count - 2]) {
                out += ["ed", "ing", "er", "est"].map { b + String(c[c.count - 1]) + $0 }  // stop -> stopping
            }
        }
        // only words with the same beginning: "red" is no form of "re"
        let start = w.prefix(max(2, w.count - 4))
        return out.filter { $0 != w && $0.hasPrefix(start) }
    }

    /// A mix-up carried over to another form of the word: "righting" -> "writing", "brakes" -> "breaks".
    /// Spellings only: the caller keeps the ones that are words.
    func confusedForms(_ w: String) -> [String] {
        var out: [String] = []
        for s in ["s", "es", "d", "ed", "ing"] where w.hasSuffix(s) && w.count - s.count >= 2 {
            let stem = String(w.dropLast(s.count))
            let dropsE = s != "s" && s != "d"  // "writing" is "write" without its e
            for base in dropsE ? [stem, stem + "e"] : [stem] {
                for other in mixups.mixed[base] ?? [] where !other.contains("'") {
                    out.append(other + s)
                    if dropsE && other.hasSuffix("e") { out.append(String(other.dropLast()) + s) }
                }
            }
        }
        return out
    }

    func ownFrequency(_ w: String) -> Double {
        w.contains("'") ? max(freq(w.lowercased()), Self.contractionFreq) : freq(w.lowercased())
    }

    /// The sentence that holds `range`: from the previous sentence end to the next one. An end is . ! or ?
    /// followed by a space, or a line break.
    static func sentenceRange(around range: NSRange, in ns: NSString) -> NSRange {
        var s = range.location
        while s > 0 && !isSentenceStop(at: s - 1, ns) { s -= 1 }
        var e = range.location + range.length
        while e < ns.length {
            let stop = isSentenceStop(at: e, ns)
            e += 1
            if stop { break }
        }
        return NSRange(location: s, length: e - s)
    }

    /// True when the character at `i` ends a sentence.
    static func isSentenceStop(at i: Int, _ ns: NSString) -> Bool {
        switch ns.character(at: i) {
        case 0x21, 0x3F, 0x0A, 0x0D, 0x2028, 0x2029: return true  // ! ? and line breaks
        case 0x2E:
            if i + 1 >= ns.length { return true }
            let next = ns.character(at: i + 1)
            return (next == 0x20 || next == 0x0A) && periodEndsSentence(at: i, ns)
        default: return false
        }
    }
}

extension ContextTuning {
    /// The call on one word: flagged when an alternative reads clearly better, after paying for how
    /// unlikely the slip is.
    public func decide(_ s: WordScores) -> ContextIssue? {
        let t = self
        let scored = s.alternatives.map { a, gain -> (Alternative, Double) in
            (a, gain - t.costWeight * a.cost + t.freqWeight * log10((1 + a.freq) / (1 + s.ownFreq))
                + t.bonus(a.kind))
        }.sorted { $0.1 > $1.1 }
        guard let best = scored.first, best.1 >= t.flagScore else { return nil }
        let runnerUp = max(scored.count > 1 ? scored[1].1 : 0, 0)
        let margin = best.1 - runnerUp
        let suggestions = scored.filter { $0.1 >= t.flagScore - 2 }.prefix(3).map {
            ContextChecker.cased($0.0.word, like: s.token.text)
        }
        let lw = s.token.text.lowercased()
        // what makes a word be flagged sooner does not make it be fixed sooner, and a swap of "on" and "in" never is
        let sure = best.1 - (best.0.kind == .form ? t.formBonus : best.0.kind == .mixup ? t.mixupFlagBonus : 0)
        let grammar = SpellEngine.agreement[lw]?.contains(best.0.word) == true
            || (["a", "an"].contains(lw) && ["a", "an"].contains(best.0.word))
        return ContextIssue(range: s.token.range, word: s.token.text, suggestions: Array(suggestions),
                            score: best.1, margin: margin,
                            autoFixable: sure >= t.autoScore && margin >= t.autoMargin && best.0.kind != .usage
                                && (best.0.kind == .mixup || t.autoSubstitutions || !Self.isSubstitution(s.token.text, best.0.word))
                                && !(Self.determiners.contains(lw) && Self.determiners.contains(best.0.word) && best.0.kind != .mixup),
                            grammar: grammar)
    }

    /// "his" and "this" both fit the same slot: swapping one for another changes the meaning, so it is
    /// only ever suggested, never fixed on its own.
    static let determiners: Set<String> = ["the", "a", "an", "this", "that", "these", "those", "his", "her",
                                           "my", "your", "our", "their", "its", "some", "any", "each", "every"]

    /// True unless `b` is `a` with one letter more or less, two neighbours swapped, or an apostrophe changed.
    static func isSubstitution(_ a: String, _ b: String) -> Bool {
        let x = Array(a.lowercased()), y = Array(b.lowercased())
        if x.filter({ $0 != "'" }) == y.filter({ $0 != "'" }) { return false }
        if abs(x.count - y.count) == 1 {
            let (long, short) = x.count > y.count ? (x, y) : (y, x)
            for i in 0..<long.count where Array(long[..<i] + long[(i + 1)...]) == short { return false }
            return true
        }
        guard x.count == y.count else { return true }
        let d = (0..<x.count).filter { x[$0] != y[$0] }
        return !(d.count == 2 && d[1] == d[0] + 1 && x[d[0]] == y[d[1]] && x[d[1]] == y[d[0]])
    }
}

/// Finds real words used wrongly, by asking the LM whether a close alternative makes the sentence read
/// clearly better. English sentences only, and only words that are spelled correctly (misspellings are
/// the dictionary check's job).
public final class ContextChecker: @unchecked Sendable {
    public let engine: SpellEngine
    public let scorer: LMScorer
    public var tuning = ContextTuning()

    public init(engine: SpellEngine, scorer: LMScorer) {
        self.engine = engine
        self.scorer = scorer
    }

    /// Words worth checking in `text`, grouped by sentence. `within`: only words inside this range.
    public func sentences(in text: String, within: NSRange? = nil) -> [(sentence: NSRange, words: [Token])] {
        let normalized = text.replacingOccurrences(of: "\u{2019}", with: "'")
        let ns = normalized as NSString
        let index = TextSentences(ns)
        var groups: [(NSRange, [Token])] = []
        for t in WordTokenizer.tokens(in: normalized) where t.kind == .word {
            if let within, NSIntersectionRange(within, t.range).length == 0 { continue }
            let s = index.range(around: t.range)
            if let last = groups.last, last.0 == s { groups[groups.count - 1].1.append(t) } else { groups.append((s, [t])) }
        }
        return groups.compactMap { (s, words) in
            let sentence = ns.substring(with: s)
            let (pEn, pDa) = LanguageDetector.probabilities(sentence, skipping: nil, onlyIn: engine.onlyIn)
            guard pDa <= SpellEngine.danishSkip, pEn >= 0.5 else { return nil }
            let opening = sentence.prefix { $0.isWhitespace }.utf16.count
            // "op", "da": in the English dictionary, but hardly English
            let foreign = words.map { engine.freq($0.text.lowercased()) == 0 && $0.text.count > 1 && engine.validDA($0.text) }
            let checkable = words.indices.filter { i in
                let t = words[i], w = t.text
                // two in a row are a Danish phrase in an English sentence ("hold da op")
                if foreign[i], (i > 0 && foreign[i - 1]) || (i + 1 < words.count && foreign[i + 1]) { return false }
                let first = t.range.location == s.location + opening
                let me = w == "I" || w.hasPrefix("I'")
                if w.first?.isUppercase == true && !me && (!first || engine.names.contains(w.lowercased())) { return false }  // names
                if w.count > 1 && isAllUpper(w) { return false }
                return engine.isValid(w, pDa: pDa) == .en  // English words only ("Fadil" is only valid in Danish)
            }.map { words[$0] }
            return checkable.isEmpty ? nil : (s, checkable)
        }
    }

    /// What the model reads around a word: left context, up to `leftCharacters`, and the next few words of
    /// its sentence. Two words with the same window get the same answer, however long the sentence is.
    public func window(of t: Token, in text: String, sentence: NSRange) -> (left: String, right: String) {
        let ns = text.replacingOccurrences(of: "\u{2019}", with: "'") as NSString
        let from = windowStart(t.range.location, ns)
        let left = ns.substring(with: NSRange(location: from, length: t.range.location - from))
        let restStart = NSMaxRange(t.range)
        let rest = ns.substring(with: NSRange(location: restStart, length: max(0, NSMaxRange(sentence) - restStart)))
        return (left, LMContext.rightWords(rest, tuning.rightWords))
    }

    /// Where the left context of a word at `location` starts. Moves on in steps, so the words of a passage share
    /// their start and the model reads it once.
    func windowStart(_ location: Int, _ ns: NSString) -> Int {
        let step = tuning.leftCharacters / 2
        guard location > tuning.leftCharacters else { return 0 }
        let from = (location - tuning.leftCharacters) / step * step
        let space = ns.range(of: " ", options: [], range: NSRange(location: from, length: location - from))
        return space.location == NSNotFound ? from : space.location + 1
    }

    /// The alternatives worth scoring for each word, by where the word is: the ones the model does not rule out
    /// from what comes before the word. One reading covers all the words, whatever number of alternatives they
    /// have. `capitalised`: words that start a sentence without their capital.
    public func screen(_ words: [Token], in text: String, capitalised: Set<Int> = []) -> [Int: [Alternative]] {
        let ns = NSMutableString(string: text.replacingOccurrences(of: "\u{2019}", with: "'"))
        for t in words where capitalised.contains(t.range.location) {
            ns.replaceCharacters(in: NSRange(location: t.range.location, length: 1), with: t.text.prefix(1).uppercased())
        }
        var out: [Int: [Alternative]] = [:]
        var groups: [Int: [(Token, [Alternative])]] = [:]
        for t in words {
            var all = engine.alternatives(for: t.text).filter { !Self.settled(t, against: $0.word, in: ns) }
            // "was build", "didn't came": only one form can follow, so it is no matter of present or past
            if all.contains(where: { $0.kind == .tense }), Self.leavesOneForm(before: t, in: ns) {
                all = all.map { $0.kind == .tense ? Alternative(word: $0.word, cost: $0.cost, freq: $0.freq, kind: .form) : $0 }
            }
            let start = windowStart(t.range.location, ns)
            if all.isEmpty { out[t.range.location] = [] }
            else if t.range.location == start || ns.character(at: t.range.location - 1) == 0x20 { groups[start, default: []].append((t, all)) }
            // after a quote or a bracket the tokens do not line up: the likeliest few are scored as they are
            else { out[t.range.location] = Array(all.prefix(tuning.maxAlternatives)) }
        }
        for (start, group) in groups {
            let group = group.sorted { $0.0.range.location < $1.0.range.location }
            let end = NSMaxRange(group.last!.0.range)
            let passage = ns.substring(with: NSRange(location: start, length: end - start))
            let bounds = scorer.screen(passage, group.map { t, all in
                let typed = capitalised.contains(t.range.location) ? t.text.prefix(1).uppercased() + t.text.dropFirst() : t.text
                return ScreenItem(range: NSRange(location: t.range.location - start, length: t.range.length),
                                  options: all.map { Self.cased($0.word, like: typed) })
            })
            for ((t, all), bound) in zip(group, bounds) {
                let kept = zip(all, bound).filter { $1 >= -tuning.screenSlack - ($0.kind == .mixup ? tuning.screenMixupSlack : 0) }
                    .sorted { $0.1 - tuning.costWeight * $0.0.cost > $1.1 - tuning.costWeight * $1.0.cost }
                out[t.range.location] = kept.prefix(tuning.maxAlternatives).map { a, b in
                    var a = a
                    a.bound = b
                    return a
                }
            }
        }
        return out
    }

    /// Pairs the model gets wrong although what comes before leaves no choice: "even though", and "Maybe" to open a
    /// sentence.
    static func settled(_ t: Token, against word: String, in ns: NSString) -> Bool {
        switch (t.text.lowercased(), word) {
        case ("though", _):
            let before = ns.substring(to: t.range.location).lowercased()
            return before.hasSuffix("even ") || before.hasSuffix("as ")
        case ("maybe", "may"): return t.text.first?.isUppercase == true
        default: return false
        }
    }

    /// True after a word that a verb follows in one form only: "was", "have", "didn't", "can", "to", "as".
    static func leavesOneForm(before t: Token, in ns: NSString) -> Bool {
        let from = max(0, t.range.location - 16)
        let before = ns.substring(with: NSRange(location: from, length: t.range.location - from)).lowercased()
        guard before.hasSuffix(" "), let last = before.split(separator: " ").last else { return false }
        return helpers.contains(String(last)) || last.hasSuffix("n't")
    }
    static let helpers: Set<String> = ["am", "is", "are", "was", "were", "be", "been", "being", "have", "has", "had", "do", "does", "did",
                                       "can", "could", "will", "would", "shall", "should", "may", "might", "must", "to", "as", "not",
                                       "get", "got", "i've", "you've", "we've", "they've", "i'll", "you'll", "we'll", "they'll"]

    static func cased(_ word: String, like typed: String) -> String { word == "i" ? "I" : matchCase(typed == "I" ? "i" : typed, word) }

    /// LM gains for the given alternatives of one word (from `screen`). The rows share the text left of the word, and carry the
    /// word as typed, so gains are comparable.
    /// `capitalised`: the word starts a sentence without its capital. Every row is read with the capital it will
    /// get, so the model compares words and not letter cases: a sentence that starts in lower case reads so
    /// oddly to it that almost any capitalised word looked better ("it works" -> "Bit works").
    public func score(_ t: Token, _ list: [Alternative], in text: String, sentence: NSRange, capitalised: Bool = false) -> WordScores {
        guard !list.isEmpty else { return WordScores(token: t, alternatives: [], ownFreq: engine.ownFrequency(t.text)) }
        let (left, right) = window(of: t, in: text, sentence: sentence)
        let typed = capitalised ? t.text.prefix(1).uppercased() + t.text.dropFirst() : t.text
        let rows = [left + typed + right] + list.map { left + Self.cased($0.word, like: typed) + right }
        let scores = scorer.score(rows)
        return WordScores(token: t, alternatives: zip(list, scores.dropFirst()).map { ($0, $1 - scores[0]) },
                          ownFreq: engine.ownFrequency(t.text))
    }

    /// LM gains for every alternative of every word in one sentence.
    public func score(text: String, sentence: NSRange, words: [Token]) -> [WordScores] {
        let kept = screen(words, in: text)
        return words.map { score($0, kept[$0.range.location] ?? [], in: text, sentence: sentence) }
    }

    /// The call on one word.
    public func decide(_ s: WordScores) -> ContextIssue? { tuning.decide(s) }

    /// Checks every eligible word in `text` (or only those inside `within`).
    public func issues(in text: String, within: NSRange? = nil) -> [ContextIssue] {
        sentences(in: text, within: within).flatMap { s, words in
            score(text: text, sentence: s, words: words).compactMap(decide)
        }
    }
}
