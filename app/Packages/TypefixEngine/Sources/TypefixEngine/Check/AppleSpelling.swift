import Cocoa

/// Apple's spell checker, for sentences in the user's other languages (Danish, German, Swedish…), where
/// Typefix's own engine only knows English. Suggestions only, never fixed automatically. Used from both
/// check queues, one at a time; results are remembered per sentence so typing elsewhere does not ask again.
public final class AppleSpelling: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [String: [(range: NSRange, word: String, guesses: [String])]] = [:]

    func misspellings(in sentence: String, language: String) -> [(range: NSRange, word: String, guesses: [String])] {
        lock.lock(); defer { lock.unlock() }
        let key = language + "\u{1}" + sentence
        if let hit = cache[key] { return hit }
        let checker = NSSpellChecker.shared
        let ns = sentence as NSString
        var out: [(range: NSRange, word: String, guesses: [String])] = []
        var start = 0
        while start < ns.length {
            let r = checker.checkSpelling(of: sentence, startingAt: start, language: language, wrap: false,
                                          inSpellDocumentWithTag: 0, wordCount: nil)
            guard r.location != NSNotFound, r.length > 0, r.location >= start else { break }
            let guesses = checker.guesses(forWordRange: r, in: sentence, language: language, inSpellDocumentWithTag: 0) ?? []
            out.append((r, ns.substring(with: r), guesses))
            start = NSMaxRange(r)
        }
        if cache.count > 400 { cache.removeAll() }
        cache[key] = out
        return out
    }

    func forgetResults() {
        lock.lock(); cache.removeAll(); lock.unlock()
    }

    /// True when Apple's checker knows `word` in `language`.
    func isWord(_ word: String, language: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: language, wrap: false,
                                            inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }

    /// The languages Apple's checker has on this Mac, English variants shown once as English.
    public static func available() -> [(code: String, name: String)] {
        var seen = Set<String>()
        var out: [(String, String)] = []
        for code in NSSpellChecker.shared.availableLanguages {
            let family = LanguageChoice.family(code)
            // one English (Typefix's own engine covers US and UK spelling)
            let key = family == "en" ? "en" : code
            guard seen.insert(key).inserted else { continue }
            out.append((key, name(key)))
        }
        return out.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    public static func name(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forIdentifier: code) ?? code
    }
}
