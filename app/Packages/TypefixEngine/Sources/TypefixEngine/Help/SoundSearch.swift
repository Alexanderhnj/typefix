import Foundation

/// Finding the word someone meant when they could not spell it: by how it sounds ("sycology", "nolege",
/// "rythm"), and from its first letters while it is still being typed ("bureauc"). The everyday search
/// (`SpellEngine.candidates`) looks one or two slips away; a word spelled by ear is often further than that.
extension SpellEngine {
    /// Ways to write a sound, tried one or two at a time on the typed word before it is encoded: "f" may be
    /// "ph" or "gh", "k" may be "ch" or "c", "shus" may be "cious".
    static let soundRespellings: [(String, String)] = [
        ("ph", "f"), ("f", "ph"), ("f", "gh"), ("gh", "f"), ("k", "ch"), ("ch", "k"), ("k", "c"), ("c", "k"), ("c", "ch"),
        ("s", "c"), ("c", "s"), ("s", "ps"), ("sh", "ti"), ("sh", "ci"), ("sh", "ch"), ("ch", "sh"), ("j", "g"),
        ("g", "j"), ("j", "dg"), ("z", "s"), ("s", "z"), ("ks", "x"), ("x", "ks"), ("kw", "qu"), ("qu", "kw"),
        ("er", "ur"), ("er", "or"), ("i", "y"), ("y", "i"), ("n", "kn"), ("n", "pn"), ("r", "wr"), ("w", "wh"),
        ("sh", "s"), ("s", "sh"), ("t", "pt"), ("m", "mb"), ("n", "gn"), ("au", "o"), ("o", "au"), ("ee", "ea"),
        ("ee", "ie"), ("oo", "u"), ("u", "oo"), ("i", "ee"), ("a", "ai"), ("a", "ay"), ("cks", "x"), ("eau", "o"),
        ("o", "eau"), ("af", "augh"), ("of", "ough"), ("uf", "ough"), ("or", "augh"), ("aw", "augh"),
        ("sh", "sci"), ("us", "ous"), ("shus", "cious"), ("shun", "tion"), ("shun", "sion"), ("zhun", "sion"),
        ("chur", "ture"), ("cher", "ture"), ("ul", "le"), ("el", "le"), ("er", "re"),
    ]

    /// The typed word with each rule applied once at each place it fits, and (for words up to 12 letters) twice.
    static func respellings(_ lw: String) -> Set<String> {
        func once(_ w: String) -> Set<String> {
            var out: Set<String> = [w]
            for (from, to) in soundRespellings {
                var search = w.startIndex..<w.endIndex
                while let r = w.range(of: from, range: search) {
                    out.insert(w.replacingCharacters(in: r, with: to))
                    search = w.index(after: r.lowerBound)..<w.endIndex
                }
            }
            return out
        }
        let first = once(lw)
        guard lw.count <= 12 else { return first }
        var both = first
        for w in first where w != lw { both.formUnion(once(w)) }
        return both
    }

    /// Phonetic codes one change away from `code`: a sound left out, added, changed or two swapped.
    static func nearbyCodes(_ code: String) -> Set<String> {
        let letters = Array("BFHJKLMNPRSTWXY0"), k = Array(code)
        var out: Set<String> = [code]
        for i in k.indices {
            out.insert(String(k[..<i] + k[(i + 1)...]))
            for a in letters { out.insert(String(k[..<i] + [a] + k[(i + 1)...])) }
        }
        for i in 0...k.count { for a in letters { out.insert(String(k[..<i] + [a] + k[i...])) } }
        for i in k.indices.dropLast() {
            var s = k
            s.swapAt(i, i + 1)
            out.insert(String(s))
        }
        return out
    }

    /// English words that sound like `word`, best first. For words the usual search finds little or nothing for.
    /// Each comes with its keyboard edit cost, which is high: these are for suggestions, never for fixing on
    /// their own.
    public func soundAlikes(for word: String, limit: Int = 12) -> [Candidate] {
        let lw = word.lowercased()
        let length = lw.count
        guard length >= 3, lw.allSatisfy({ $0.isLetter && $0.isASCII }) else { return [] }
        let code = Metaphone.encode(lw)
        guard !code.isEmpty else { return [] }
        // a code one change away costs more than the typed word's own code, or a respelling's
        var keys: [String: Double] = [:]
        for k in Self.nearbyCodes(code) { keys[k] = 0.8 }
        for r in Self.respellings(lw) {
            let k = Metaphone.encode(r)
            if !k.isEmpty { keys[k] = min(keys[k] ?? 9, 0.3) }
        }
        keys[code] = 0
        let reach = max(3.0, 0.45 * Double(length))
        var found: [String: (score: Double, candidate: Candidate)] = [:]
        for (key, penalty) in keys {
            for i in phoneticEN.values(for: StableHash.of(key)) {
                let c = lexicon.words[Int(i)]
                let f = Double(lexicon.freq[Int(i)])
                guard c != lw, f >= 50, abs(c.count - length) <= max(3, length / 3) else { continue }
                // a code one change away must at least start the same ("sykology" may be "sociology", not "ecology")
                if penalty > 0.5 && c.first != lw.first { continue }
                guard validEN(c) || extra[c] != nil else { continue }
                let cost = (EditCost.cost(typed: lw, candidate: c) * 1000).rounded() / 1000
                guard cost <= reach + (penalty > 0.5 ? 0 : 1) else { continue }
                let score = cost + penalty - 0.35 * log10(max(f, 1))
                if let old = found[c], old.score <= score { continue }
                found[c] = (score, Candidate(word: extra[c] ?? c, cost: cost, fe: f, ve: true, vd: validDA(c),
                                             source: .phonetic, phon: penalty < 0.5))
            }
        }
        return found.values.sorted { $0.score < $1.score }.prefix(limit).map { $0.candidate }
    }
}

/// The English word list sorted by spelling, for finding the words that start with what has been typed so far.
/// Built the first time it is needed (about 80,000 words).
final class PrefixIndex: @unchecked Sendable {
    private let words: [String]
    private let freq: [Float]
    private let order: [Int32]

    init(lexicon: Lexicon) {
        words = lexicon.words
        freq = lexicon.freq
        order = lexicon.words.indices.sorted { lexicon.words[$0] < lexicon.words[$1] }.map { Int32($0) }
    }

    /// Words starting with `prefix`, most common first, each at least `minFreq` common. `prefix` itself is one of
    /// them only when `whole` is set.
    func words(startingWith prefix: String, limit: Int, minFreq: Float = 100, whole: Bool = false) -> [(word: String, freq: Double)] {
        var lo = 0, hi = order.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if words[Int(order[mid])] < prefix { lo = mid + 1 } else { hi = mid }
        }
        var best: [(String, Double)] = []
        var i = lo
        // a short prefix can start thousands of words; the first few thousand are plenty to pick the common ones
        while i < order.count, i - lo < 4000 {
            let k = Int(order[i])
            let w = words[k]
            guard w.hasPrefix(prefix) else { break }
            if freq[k] >= minFreq, whole || w != prefix { best.append((w, Double(freq[k]))) }
            i += 1
        }
        return best.sorted { $0.1 > $1.1 }.prefix(limit).map { (word: $0.0, freq: $0.1) }
    }
}

extension SpellEngine {
    /// `w` with one of its single consonants doubled.
    static func doublings(_ w: String) -> Set<String> {
        let chars = Array(w)
        var out: Set<String> = []
        for i in chars.indices where !"aeiouy".contains(chars[i])
            && (i == 0 || chars[i - 1] != chars[i]) && (i + 1 == chars.count || chars[i + 1] != chars[i]) {
            out.insert(String(chars[...i] + chars[i...]))
        }
        return out
    }

    /// Words that start like `prefix`: as typed, with one slip in it, or spelled another way by sound ("burocr"
    /// -> bureaucracy). `cost` says how far the start had to be changed, 0 when it was typed right. A start
    /// respelled into a whole word ("kwestion" -> question) is found too, with source `.phonetic`; the words that
    /// go on past their start have source `.symspell`.
    func completions(for prefix: String, in index: PrefixIndex, limit: Int = 8) -> [Candidate] {
        let lp = prefix.lowercased()
        guard lp.count >= 3, lp.allSatisfy({ $0.isLetter && $0.isASCII }) else { return [] }
        var starts: [String: Double] = [lp: 0]
        if lp.count >= 4 {
            for r in Self.respellings(lp) where r != lp { starts[r] = min(starts[r] ?? 9, 0.6) }
            // a letter written once that is doubled, or two of them ("acomod" -> accommodate)
            for d in Self.doublings(lp) {
                starts[d] = min(starts[d] ?? 9, 0.6)
                for dd in Self.doublings(d) { starts[dd] = min(starts[dd] ?? 9, 0.8) }
            }
            let chars = Array(lp), letters = Array("abcdefghijklmnopqrstuvwxyz")
            func add(_ s: [Character]) { let k = String(s); starts[k] = min(starts[k] ?? 9, 1.0) }
            for i in chars.indices {
                add(Array(chars[..<i] + chars[(i + 1)...]))
                for a in letters where a != chars[i] { add(Array(chars[..<i] + [a] + chars[(i + 1)...])) }
                if i + 1 < chars.count {
                    var s = chars
                    s.swapAt(i, i + 1)
                    add(s)
                }
            }
            for i in 1..<chars.count { for a in letters { add(Array(chars[..<i] + [a] + chars[i...])) } }
        }
        var found: [String: (score: Double, candidate: Candidate)] = [:]
        for (start, cost) in starts where start.count >= 3 {
            for (w, f) in index.words(startingWith: start, limit: 6, whole: start != lp) {
                guard w != lp, validEN(w) || extra[w] != nil else { continue }
                // a longer word is less likely the one meant than a short one, at the same frequency
                let score = 2 * cost - 0.5 * log10(max(f, 1)) + 0.05 * Double(w.count - lp.count)
                if let old = found[w], old.score <= score { continue }
                found[w] = (score, Candidate(word: extra[w] ?? w, cost: cost, fe: f, ve: true, vd: false,
                                             source: w == start ? .phonetic : .symspell, phon: cost == 0))
            }
        }
        return found.values.sorted { $0.score < $1.score }.prefix(limit).map { $0.candidate }
    }
}
