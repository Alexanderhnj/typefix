import Foundation

/// Tiny sentence-language detector: stopwords, Danish letters, and words only one language's
/// dictionary knows (so "Thanks for the quick reply" reads as English with no stopword).
public enum LanguageDetector {
    public enum Only: Sendable { case english, danish }

    static let english: Set<String> = Set("""
    a about all also an and are at be because been but can can't could did do does don't for from get got had has \
    have he her here him his how i i'll i'm if in is isn't it it's just let man me men my no not of on or our out over \
    really she should so than that that's the their them then there they this to too under up us very was we we're \
    were what when where which who will with would yes you you're your
    """.split(separator: " ").map(String.init))

    static let danish: Set<String> = Set("""
    ad af alle alt anden at bare blev blive bliver da de dem den denne der deres det dette dig din disse dog du efter \
    eller en end er et for fra får godt ham han hans har havde have hende hendes her hos hun hvad hvis hvor i ikke ind \
    ja jeg jer jo kan kunne lige man mange med meget men mig min mine mit mod ned nej noget nogle nok nu når og også om \
    op os over på selv sig sin sine sit skal skulle som sådan tak thi til ud under var vi vil ville vor være været
    """.split(separator: " ").map(String.init))

    static let dictionaryEvidence = 0.5
    private static let word = try! NSRegularExpression(pattern: "[A-Za-zæøåÆØÅ']+")

    public static func probabilities(_ text: String, skipping skip: String? = nil,
                                     onlyIn: ((String) -> Only?)? = nil) -> (en: Double, da: Double) {
        LanguageEvidence(text, onlyIn: onlyIn).probabilities(skipping: skip)
    }

    fileprivate static func words(in text: String) -> [NSTextCheckingResult] {
        word.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }
}

/// What the words of a text say about its language. Counted once, then asked per word, leaving that word out.
struct LanguageEvidence {
    private var en = 0.0, da = 0.0
    private var perWord: [String: (en: Double, da: Double)] = [:]

    init(_ text: String, onlyIn: ((String) -> LanguageDetector.Only?)?) {
        let ns = text as NSString
        for m in LanguageDetector.words(in: text) {
            let raw = ns.substring(with: m.range)
            let w = raw.lowercased()
            var e = 0.0, d = 0.0
            if raw == "I" {
                // Capital "I" is English mid-sentence; at sentence start it can be Danish ("I morgen").
                let before = ns.substring(to: m.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
                e = 1
                d = before.isEmpty || ".!?".contains(before.last!) ? 0.5 : 0
            } else {
                let isEn = LanguageDetector.english.contains(w), isDa = LanguageDetector.danish.contains(w)
                if isEn { e += 1 }
                if isDa { d += 1 }
                if w.contains(where: { "æøå".contains($0) }) {
                    d += 0.5
                } else if let onlyIn, w.count >= 3, !isEn, !isDa {
                    switch onlyIn(raw) {
                    case .english?: e += LanguageDetector.dictionaryEvidence
                    case .danish?: d += LanguageDetector.dictionaryEvidence
                    case nil: break
                    }
                }
            }
            en += e; da += d
            let so = perWord[w, default: (0, 0)]
            perWord[w] = (so.en + e, so.da + d)
        }
    }

    func probabilities(skipping skip: String?) -> (en: Double, da: Double) {
        let left = skip.flatMap { perWord[$0.lowercased()] } ?? (0, 0)
        let en = max(0, self.en - left.en), da = max(0, self.da - left.da)
        let pDa = (da + 0.1) / (en + da + 0.2)
        return (1 - pDa, pDa)
    }
}

/// Danish phonetic key (Phase 0 rules), used only for the "sounds alike" ranking feature.
enum DanishPhonetic {
    private static func re(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    private static let rules: [(NSRegularExpression, String)] = [
        (re("^hv"), "v"), (re("^hj"), "j"), (re("(ss|t|s)ion"), "sjon"),
    ]
    private static let plain: [(String, String)] = [
        ("ph", "f"), ("th", "t"), ("ch", "sj"), ("x", "ks"), ("z", "s"), ("w", "v"), ("q", "k"),
        ("dt", "t"), ("aa", "å"), ("é", "e"),
    ]
    private static let tail: [(NSRegularExpression, String)] = [
        (re("c(?=[aouålrkt]|$)"), "k"), (re("c"), "s"),
        (re("(?<=[lnr])d(?=[^aeiouyæøå]|$)"), ""), (re("(.)\\1+"), "$1"),
    ]

    static func encode(_ word: String) -> String {
        var w = word.lowercased()
        func apply(_ r: NSRegularExpression, _ t: String) {
            w = r.stringByReplacingMatches(in: w, range: NSRange(location: 0, length: (w as NSString).length),
                                           withTemplate: t)
        }
        for (r, t) in rules { apply(r, t) }
        for (a, b) in plain { w = w.replacingOccurrences(of: a, with: b) }
        for (r, t) in tail { apply(r, t) }
        return w
    }
}
