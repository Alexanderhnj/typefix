import Foundation

/// A close alternative to a correctly spelled word ("wan" -> "want", "there" -> "their").
public struct Alternative: Sendable, Equatable {
    public let word: String
    public let cost: Double      // how cheap the slip is (keyboard edit cost; fixed for known mix-ups)
    public let freq: Double      // English frequency per billion words
    public let confusion: Bool   // from the list of words people mix up
}

/// A real word that is probably the wrong word in its sentence ("I wan to", "there car", "as intend").
public struct ContextIssue: Sendable {
    public let range: NSRange       // UTF-16, in the checked text
    public let word: String
    public let suggestions: [String] // best first, cased like what was typed
    public let score: Double        // how much better the best alternative reads; higher is surer
    public let margin: Double       // best alternative minus the runner-up (or the word as typed)
    public let autoFixable: Bool
    /// The best alternative is another form of the verb or article ("I has" -> "have"): shown as grammar.
    public let grammar: Bool

    public init(range: NSRange, word: String, suggestions: [String], score: Double, margin: Double, autoFixable: Bool,
                grammar: Bool = false) {
        self.range = range; self.word = word; self.suggestions = suggestions
        self.score = score; self.margin = margin; self.autoFixable = autoFixable; self.grammar = grammar
    }
}

/// Tuned on realword_en / correct_en (bench/tune_realword.py): flags about 84% of these mistakes with
/// 1 false alarm per ~2300 correct words, fixes about 63% automatically with 1 wrong fix per ~12000.
public struct ContextTuning: Sendable, Codable, Equatable {
    public var costWeight = 2.5
    public var freqWeight = 0.0
    public var confusionBonus = 2.0
    public var flagScore = 4.0
    public var autoScore = 4.0
    public var autoMargin = 4.0
    /// One letter typed as another ("make" for "take") changes the meaning too often to fix unasked;
    /// known mix-ups, missing or extra letters, swaps and apostrophes are fixed automatically.
    public var autoSubstitutions = false
    public var maxAlternatives = 8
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
    /// Pairs people mix up, both ways; plus "would of" -> "would have" (one way).
    static let confusionPairs: [(String, String)] = [
        ("there", "their"), ("there", "they're"), ("their", "they're"), ("your", "you're"), ("its", "it's"),
        ("then", "than"), ("to", "too"), ("were", "where"), ("were", "we're"), ("where", "wear"),
        ("whose", "who's"), ("lose", "loose"), ("affect", "effect"), ("accept", "except"), ("except", "expect"),
        ("weather", "whether"), ("quite", "quiet"), ("advice", "advise"), ("of", "off"), ("hear", "here"),
        ("know", "now"), ("no", "know"), ("passed", "past"), ("by", "buy"), ("piece", "peace"),
        ("led", "lead"), ("brake", "break"), ("site", "sight"), ("principal", "principle"),
        ("which", "witch"), ("whole", "hole"), ("write", "right"), ("week", "weak"), ("a", "an"),
        ("then", "them"), ("from", "form"), ("dose", "does"), ("sent", "send"), ("lets", "let's"),
        ("thing", "think"), ("message", "massage"), ("tired", "tried"), ("grate", "great"),
    ]
    static let oneWay: [String: [String]] = ["of": ["have"]]
    static let confusions: [String: [String]] = {
        var map: [String: [String]] = oneWay
        for (a, b) in confusionPairs { map[a, default: []].append(b); map[b, default: []].append(a) }
        return map
    }()
    static let contextMinFreq = 2_000.0
    /// The verb that agrees with its subject: "I has" -> "have", "there is many" -> "are", "he go" -> "goes".
    static let agreement: [String: [String]] = [
        "has": ["have"], "have": ["has"], "is": ["are", "am"], "are": ["is", "am"], "am": ["are", "is"],
        "was": ["were"], "were": ["was"], "do": ["does"], "does": ["do"], "go": ["goes"], "goes": ["go"],
        "don't": ["doesn't"], "doesn't": ["don't"], "isn't": ["aren't"], "aren't": ["isn't"],
        "wasn't": ["weren't"], "weren't": ["wasn't"], "hasn't": ["haven't"], "haven't": ["hasn't"],
    ]

    /// Words this one could have been meant as: known mix-ups, one keyboard slip away, a missing
    /// apostrophe, or another form of the same word. Most likely first.
    public func alternatives(for word: String, limit: Int = 8) -> [Alternative] {
        let lw = word.lowercased()
        guard (1...14).contains(lw.count), !isPersonal(lw), lw.allSatisfy({ $0.isLetter || $0 == "'" }) else { return [] }
        var seen: Set<String> = [lw]
        var out: [Alternative] = []
        func add(_ c: String, _ cost: Double, confusion: Bool = false) {
            guard !seen.contains(c) else { return }
            seen.insert(c)
            let f = c.contains("'") ? max(freq(c), Self.contractionFreq) : freq(c)
            guard confusion || (f >= Self.contextMinFreq && (validEN(c) || c == "i")) else { return }
            out.append(Alternative(word: c, cost: cost, freq: f, confusion: confusion))
        }
        for c in Self.confusions[lw] ?? [] { add(c, 0.5, confusion: true) }
        // the same mix-up in another form of the word, when that form is a common word itself
        for c in Self.confusedForms(lw) where freq(c) >= Self.contextMinFreq && validEN(c) { add(c, 0.5, confusion: true) }
        for c in Self.agreement[lw] ?? [] { add(c, 0.6) }
        for a in apostropheCandidates(lw) { add(a.word.lowercased(), Self.apostropheCost) }
        for c in symspell.lookup(lw, maxEdit: 1, limit: 40) { add(c, EditCost.cost(typed: lw, candidate: c)) }
        for f in Self.forms(lw) { add(f, 0.8) }
        let ranked = out.sorted {
            let a = $0.cost - 0.3 * log10(1 + $0.freq) - ($0.confusion ? 1 : 0)
            let b = $1.cost - 0.3 * log10(1 + $1.freq) - ($1.confusion ? 1 : 0)
            return a < b
        }
        return Array(ranked.prefix(limit))
    }

    /// Other forms of the same word: intend -> intended / intends / intending, wants -> want.
    static func forms(_ w: String) -> [String] {
        guard w.count >= 3 else { return [] }
        var out = ["s", "es", "d", "ed", "ing"].map { w + $0 }
        if w.hasSuffix("e") { out.append(String(w.dropLast()) + "ing") }
        for s in ["s", "es", "d", "ed", "ing"] where w.hasSuffix(s) && w.count - s.count >= 2 {
            out.append(String(w.dropLast(s.count)))
            if s == "ing" { out.append(String(w.dropLast(3)) + "e") }
        }
        return out
    }

    /// A mix-up carried over to another form of the word: "righting" -> "writing", "brakes" -> "breaks".
    /// Spellings only: the caller keeps the ones that are words.
    static func confusedForms(_ w: String) -> [String] {
        var out: [String] = []
        for s in ["s", "es", "d", "ed", "ing"] where w.hasSuffix(s) && w.count - s.count >= 2 {
            let stem = String(w.dropLast(s.count))
            let dropsE = s != "s" && s != "d"  // "writing" is "write" without its e
            for base in dropsE ? [stem, stem + "e"] : [stem] {
                for other in confusionPairs.compactMap({ $0.0 == base ? $0.1 : $0.1 == base ? $0.0 : nil })
                where !other.contains("'") {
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
            let checkable = words.filter { t in
                let w = t.text
                let first = t.range.location == s.location + opening
                let me = w == "I" || w.hasPrefix("I'")
                if w.first?.isUppercase == true && !me && (!first || engine.names.contains(w.lowercased())) { return false }  // names
                if w.count > 1 && isAllUpper(w) { return false }
                return engine.isValid(w, pDa: pDa) == .en  // English words only ("Fadil" is only valid in Danish)
            }
            return checkable.isEmpty ? nil : (s, checkable)
        }
    }

    /// What the model reads around a word: left context, up to `leftCharacters`, and the next few words of
    /// its sentence. Two words with the same window get the same answer, however long the sentence is.
    public func window(of t: Token, in text: String, sentence: NSRange) -> (left: String, right: String) {
        let ns = text.replacingOccurrences(of: "\u{2019}", with: "'") as NSString
        var left = ns.substring(with: NSRange(location: max(0, t.range.location - tuning.leftCharacters),
                                              length: min(t.range.location, tuning.leftCharacters)))
        // start the left context at a word boundary
        if t.range.location > tuning.leftCharacters, let sp = left.firstIndex(of: " ") {
            left = String(left[left.index(after: sp)...])
        }
        let restStart = NSMaxRange(t.range)
        let rest = ns.substring(with: NSRange(location: restStart, length: max(0, NSMaxRange(sentence) - restStart)))
        return (left, LMContext.rightWords(rest, tuning.rightWords))
    }

    /// LM gains for every alternative of one word. The rows share the text left of the word, and carry the
    /// word as typed, so gains are comparable.
    /// `capitalised`: the word starts a sentence without its capital. Every row is read with the capital it will
    /// get, so the model compares words and not letter cases: a sentence that starts in lower case reads so
    /// oddly to it that almost any capitalised word looked better ("it works" -> "Bit works").
    public func score(_ t: Token, in text: String, sentence: NSRange, capitalised: Bool = false) -> WordScores {
        let list = engine.alternatives(for: t.text, limit: tuning.maxAlternatives)
        guard !list.isEmpty else { return WordScores(token: t, alternatives: [], ownFreq: engine.ownFrequency(t.text)) }
        let (left, right) = window(of: t, in: text, sentence: sentence)
        let typed = capitalised ? t.text.prefix(1).uppercased() + t.text.dropFirst() : t.text
        let rows = [left + typed + right] + list.map { left + ($0.word == "i" ? "I" : matchCase(typed, $0.word)) + right }
        let scores = scorer.score(rows)
        return WordScores(token: t, alternatives: zip(list, scores.dropFirst()).map { ($0, $1 - scores[0]) },
                          ownFreq: engine.ownFrequency(t.text))
    }

    /// LM gains for every alternative of every word in one sentence.
    public func score(text: String, sentence: NSRange, words: [Token]) -> [WordScores] {
        words.map { score($0, in: text, sentence: sentence) }
    }

    /// The call on one word: flagged when an alternative reads clearly better, after paying for how
    /// unlikely the slip is.
    public func decide(_ s: WordScores) -> ContextIssue? {
        let t = tuning
        let scored = s.alternatives.map { a, gain -> (Alternative, Double) in
            (a, gain - t.costWeight * a.cost + t.freqWeight * log10((1 + a.freq) / (1 + s.ownFreq))
                + (a.confusion ? t.confusionBonus : 0))
        }.sorted { $0.1 > $1.1 }
        guard let best = scored.first, best.1 >= t.flagScore else { return nil }
        let runnerUp = max(scored.count > 1 ? scored[1].1 : 0, 0)
        let margin = best.1 - runnerUp
        let suggestions = scored.filter { $0.1 >= t.flagScore - 2 }.prefix(3).map {
            $0.0.word == "i" ? "I" : matchCase(s.token.text, $0.0.word)
        }
        let lw = s.token.text.lowercased()
        let grammar = SpellEngine.agreement[lw]?.contains(best.0.word) == true
            || (["a", "an"].contains(lw) && ["a", "an"].contains(best.0.word))
        return ContextIssue(range: s.token.range, word: s.token.text, suggestions: Array(suggestions),
                            score: best.1, margin: margin,
                            autoFixable: best.1 >= t.autoScore && margin >= t.autoMargin
                                && (best.0.confusion || t.autoSubstitutions || !Self.isSubstitution(s.token.text, best.0.word))
                                && !(Self.determiners.contains(lw) && Self.determiners.contains(best.0.word) && !best.0.confusion),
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

    /// Checks every eligible word in `text` (or only those inside `within`).
    public func issues(in text: String, within: NSRange? = nil) -> [ContextIssue] {
        sentences(in: text, within: within).flatMap { s, words in
            score(text: text, sentence: s, words: words).compactMap(decide)
        }
    }
}
