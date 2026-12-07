import Foundation

/// A word found in a piece of text. `range` is in UTF-16 units, the same units the macOS
/// Accessibility API uses, so it can be handed straight to `kAXBoundsForRangeParameterizedAttribute`.
public struct Token: Equatable, Sendable {
    public enum Kind: Sendable { case word, skip }
    public let range: NSRange
    public let text: String
    public let kind: Kind
}

/// Finds checkable words and skips URLs, emails, numbers, code-like tokens and short acronyms.
public enum WordTokenizer {
    private static let chunk = try! NSRegularExpression(pattern: "\\S+")
    /// Web addresses, typed whole or in part: "https://...", "www.anything", "localhost:3000", and a name with a
    /// dot before a domain ending ("github.com", "docs.google.com/x", "typefix.app?ref=1"). A domain ending is any
    /// two lower-case letters (country domains) or a common longer one, written in lower case: "sentence.And" is
    /// two sentences run together, and the run-together check needs "word.then" left as a word.
    private static let url = try! NSRegularExpression(
        pattern: "(://|^(?i:www)\\.|^(?i:localhost)([:/]|$)|^[\\p{L}\\p{N}_-]+(\\.[\\p{L}\\p{N}_-]+)*\\.(\(topLevelDomains)|[a-z]{2})(:[0-9]+)?([/?#].*)?$)")
    /// Domain endings longer than two letters that people type. Endings that are also common English words
    /// ("now", "you", "how", "new", "one") are left out: "done.now" is a missing space, not an address.
    static let topLevelDomains = [
        "com", "net", "org", "edu", "gov", "mil", "int", "info", "biz", "app", "dev", "xyz", "site", "online",
        "tech", "store", "shop", "blog", "page", "link", "live", "news", "cloud", "website", "space", "design",
        "club", "pro", "name", "mobi", "email", "tools", "agency", "studio", "media", "digital", "network",
        "systems", "solutions", "works", "world", "today", "guru", "ninja", "wiki", "codes", "host", "lol",
        "zone", "fun", "inc", "fyi", "cafe", "chat", "social", "games", "aero", "coop", "travel", "museum",
        "local", "localhost", "onion", "eth",
    ].joined(separator: "|")
    private static let camel = try! NSRegularExpression(pattern: "[a-zæøå][A-ZÆØÅ]")
    private static let letters = try! NSRegularExpression(pattern: "^[A-Za-zÀ-ÖØ-öø-ÿ'\\-.]+$")
    private static let edge: Set<unichar> = Set(".,;:!?\"()[]{}«»“”„‘’'…*/\\<>|".utf16)
    private static let fileName = try! NSRegularExpression(
        pattern: "\\.(md|txt|rtf|pdf|docx?|xlsx?|pptx?|csv|tsv|json|ya?ml|toml|xml|plist|html?|css|js|jsx|ts|tsx|py|rb|go|rs|swift|java|cpp|sh|sql|log|lock|env|png|jpe?g|gif|svg|webp|zip|mov|mp3|mp4|wav)$",
        options: [.caseInsensitive])
    private static let innerStops: Set<unichar> = Set(",;!?".utf16)
    private static let period = unichar(0x2E)
    /// "we;re": a contraction typed with the wrong key, which the grammar rules fix.
    private static let contractionTails: Set<String> = ["re", "ve", "ll"]

    public static func tokens(in text: String) -> [Token] {
        let ns = text.replacingOccurrences(of: "’", with: "'") as NSString
        let code = codeRanges(in: ns)
        var out: [Token] = []
        for m in chunk.matches(in: ns as String, range: NSRange(location: 0, length: ns.length)) {
            var s = m.range.location, e = m.range.location + m.range.length
            while s < e, edge.contains(ns.character(at: s)) { s += 1 }
            while e > s, edge.contains(ns.character(at: e - 1)) { e -= 1 }
            if s >= e { continue }
            // "getdata()", "printf(x)": a name called like a function
            let called = e < NSMaxRange(m.range) && ns.character(at: e) == 0x28
            let inCode = called || code.contains { NSIntersectionRange($0, m.range).length > 0 }
            for r in pieces(of: NSRange(location: s, length: e - s), in: ns) {
                let w = ns.substring(with: r)
                out.append(Token(range: r, text: w, kind: inCode ? .skip : kind(of: w)))
            }
        }
        return out
    }

    /// Code is never checked: spans in backticks (`like this`, ``` blocks ```) and lines that read as code
    /// ("if (x == 1) {", "total = a + b;", "<div class=...>", "$ brew install"). Words like "let" or "import"
    /// at the start of a line are not enough: "let me know" is a sentence.
    private static let codeSpan = try! NSRegularExpression(pattern: "```[\\s\\S]*?(```|$)|`[^`\\n]+`")
    private static let codeLine = try! NSRegularExpression(
        pattern: "[{}]|=>|[=!<>]=|&&|\\|\\||;\\s*$|</?[a-zA-Z][^>]*>|^\\s*(\\$|#include)\\s",
        options: [.anchorsMatchLines])
    static func codeRanges(in ns: NSString) -> [NSRange] {
        let all = NSRange(location: 0, length: ns.length)
        guard ns.length > 0 else { return [] }
        var out = ns.range(of: "`").location == NSNotFound ? [] : codeSpan.matches(in: ns as String, range: all).map(\.range)
        for m in codeLine.matches(in: ns as String, range: all) {
            let line = ns.lineRange(for: NSRange(location: m.range.location, length: 0))
            if out.last != line { out.append(line) }
        }
        return out
    }

    /// "test,without" holds two words. A stop inside a chunk splits it when each side has at least two letters,
    /// so numbers, addresses, "a,b" and "don;t" stay whole. A period only splits before a capital
    /// ("sentence.And"), since "e.g." and "node.js" are single words.
    private static func pieces(of r: NSRange, in ns: NSString) -> [NSRange] {
        guard r.length >= 5 else { return [r] }
        var cuts: [Int] = []
        for i in (r.location + 1)..<(NSMaxRange(r) - 1) {
            let c = ns.character(at: i)
            guard innerStops.contains(c) || c == period,
                  let before = Unicode.Scalar(ns.character(at: i - 1))?.properties,
                  let after = Unicode.Scalar(ns.character(at: i + 1))?.properties,
                  before.isAlphabetic, after.isAlphabetic else { continue }
            if c == period && !(before.isLowercase && after.isUppercase) { continue }
            cuts.append(i)
        }
        guard !cuts.isEmpty else { return [r] }
        let whole = ns.substring(with: r)
        if isAddressOrNumber(whole) || isFileName(whole) { return [r] }
        var out: [NSRange] = [], start = r.location
        for cut in cuts + [NSMaxRange(r)] {
            let piece = NSRange(location: start, length: cut - start)
            let text = ns.substring(with: piece)
            // "today?i am" holds two words too: "i" is the one word of one letter typed without thinking
            let loneI = text.lowercased() == "i" && cut == NSMaxRange(r) && !out.isEmpty
            if (text.filter(\.isLetter).count < 2 && !loneI) || contractionTails.contains(text) { return [r] }
            out.append(piece)
            start = cut + 1
        }
        return out
    }

    private static func isAddressOrNumber(_ w: String) -> Bool {
        w.contains("@") || w.contains("_") || w.contains(where: { $0.isNumber })
            || url.firstMatch(in: w, range: NSRange(location: 0, length: (w as NSString).length)) != nil
    }

    private static func isFileName(_ w: String) -> Bool {
        fileName.firstMatch(in: w, range: NSRange(location: 0, length: (w as NSString).length)) != nil
    }

    static func kind(of w: String) -> Token.Kind {
        let full = NSRange(location: 0, length: (w as NSString).length)
        if isAddressOrNumber(w) || isFileName(w) { return .skip }
        if camel.firstMatch(in: w, range: full) != nil {
            let rest = String(w.dropFirst())
            if !(rest == rest.lowercased() && rest.contains(where: { $0.isLetter })) { return .skip }
        }
        if w == w.uppercased() && w.contains(where: { $0.isLetter }) && w.count <= 6 { return .skip }
        if letters.firstMatch(in: w, range: full) == nil || !w.contains(where: { $0.isLetter }) { return .skip }
        return .word
    }
}
