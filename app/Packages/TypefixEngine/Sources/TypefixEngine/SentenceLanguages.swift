import Foundation
import NaturalLanguage

/// Which languages the user writes in: one main language (assumed when a sentence is too short to tell)
/// and others to watch. Codes are Apple's spell-checker codes ("en", "da", "de", "pt_BR").
public struct LanguageChoice: Equatable, Sendable, Codable {
    public var main: String
    public var others: [String]
    public init(main: String = "en", others: [String] = ["da"]) { self.main = main; self.others = others }

    public var all: [String] { [main] + others.filter { $0 != main } }
    public func includes(_ code: String) -> Bool { all.contains { Self.family($0) == Self.family(code) } }

    /// Variants that read the same to the language detector: en_GB is English, nb / nn / no are Norwegian.
    public static func family(_ code: String) -> String {
        let base = String(code.prefix { $0 != "_" && $0 != "-" }).lowercased()
        return ["nb", "nn", "no"].contains(base) ? "no" : base
    }
}

/// How one sentence is checked.
public enum SentenceLanguage: Equatable, Sendable {
    case english        // the full engine: dictionaries, AI ranking, grammar, auto fixes
    case danish         // the engine's English-first check (English typos), plus Danish spelling when chosen
    case other(String)  // another chosen language: Apple's spell checker, suggestions only
    case skip           // clearly a language the user did not choose: left alone
}

public enum SentenceLanguages {
    /// Sentences of at least this many words in a language the user did not choose are left alone,
    /// when the detector is this sure.
    static let skipWords = 4, skipConfidence = 0.9

    /// Every sentence of `text` with how to check it.
    public static func plan(_ text: String, choice: LanguageChoice) -> [(range: NSRange, language: SentenceLanguage)] {
        let ns = text.replacingOccurrences(of: "\u{2019}", with: "'") as NSString
        let sentences = TextSentences(ns)
        var out: [(NSRange, SentenceLanguage)] = []
        var words: [NSRange: Int] = [:]
        var order: [NSRange] = []
        for t in WordTokenizer.tokens(in: ns as String) where t.kind == .word {
            let s = sentences.range(around: t.range)
            if words[s] == nil { order.append(s) }
            words[s, default: 0] += 1
        }
        // most of a text stays the same between keystrokes, and asking the recognizers takes milliseconds
        lock.lock(); defer { lock.unlock() }
        if choice != cachedChoice || cache.count > 2000 { cache.removeAll(); cachedChoice = choice }
        var free: NLLanguageRecognizer?, constrained: NLLanguageRecognizer?
        for s in order {
            let sentence = ns.substring(with: s)
            if let hit = cache[sentence] { out.append((s, hit)); continue }
            let a = free ?? NLLanguageRecognizer(), b = constrained ?? NLLanguageRecognizer()
            free = a; constrained = b
            let found = language(of: sentence, words: words[s] ?? 0, choice: choice, free: a, constrained: b)
            cache[sentence] = found
            out.append((s, found))
        }
        return out
    }

    private static let lock = NSLock()
    private nonisolated(unsafe) static var cache: [String: SentenceLanguage] = [:]
    private nonisolated(unsafe) static var cachedChoice = LanguageChoice()

    static func language(of sentence: String, words: Int, choice: LanguageChoice,
                         free: NLLanguageRecognizer, constrained: NLLanguageRecognizer) -> SentenceLanguage {
        if words < 3 { return kind(choice.main, choice) }
        free.reset(); free.processString(sentence)
        if words >= skipWords, let (top, p) = free.languageHypotheses(withMaximum: 1).first.map({ ($0.key, $0.value) }),
           p >= skipConfidence {
            let code = LanguageChoice.family(top.rawValue)
            // Danish and Norwegian look alike to the detector: Danish chosen counts for both
            let chosen = choice.includes(code) || (code == "no" && choice.includes("da"))
            if !chosen { return .skip }
        }
        // reset() also clears the constraints, so they are set again for every sentence
        constrained.reset()
        constrained.languageConstraints = choice.all.map { nl($0) }
        constrained.processString(sentence)
        guard let best = constrained.languageHypotheses(withMaximum: 1).first, best.value >= 0.35 else {
            return kind(choice.main, choice)
        }
        let family = LanguageChoice.family(best.key.rawValue)
        let code = choice.all.first { LanguageChoice.family($0) == family }
            ?? (family == "no" ? choice.all.first { LanguageChoice.family($0) == "da" } : nil)
            ?? choice.main
        return kind(code, choice)
    }

    static func kind(_ code: String, _ choice: LanguageChoice) -> SentenceLanguage {
        switch LanguageChoice.family(code) {
        case "en": return .english
        case "da": return .danish
        default: return .other(code)
        }
    }

    /// The detector's name for a spell-checker code.
    static func nl(_ code: String) -> NLLanguage {
        switch LanguageChoice.family(code) {
        case "no": return .norwegian
        case "zh": return code.lowercased().contains("hant") || code.hasSuffix("TW") ? .traditionalChinese : .simplifiedChinese
        default: return NLLanguage(rawValue: LanguageChoice.family(code))
        }
    }
}

extension SpellEngine {
    /// True when the word is fine as it is for the English engine: in the English dictionaries, the extra
    /// word list or the personal dictionary; with `danish`, also the Danish dictionary.
    public func accepts(_ w: String, danish: Bool) -> Bool {
        isPersonal(w) || extraForm(w) != nil || validEN(w) || validEN(w.lowercased()) || (danish && validDA(w))
    }
}
