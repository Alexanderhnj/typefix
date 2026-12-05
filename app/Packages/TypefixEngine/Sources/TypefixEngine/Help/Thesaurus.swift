import Foundation

/// Other words for a word, from WordNet 3.1 (`Resources/thesaurus_en.txt`, built by
/// `phase0/bench/build_thesaurus.py`). Only read the first time someone asks for other words, so people who never
/// do pay nothing for it at launch or in memory.
///
/// A word is looked up in every form it can be ("walked" is "walk" in the past), and the other words come back in
/// that same form ("strolled", "marched"). Which of them fit the sentence is for the model to say (`WordHelper`).
public final class Thesaurus: @unchecked Sendable {
    public enum Pos: Character, Sendable { case noun = "n", verb = "v", adjective = "a", adverb = "r" }

    /// How a word is formed from its base word.
    public enum Form: Sendable, Equatable {
        case base, plural, thirdPerson, past, gerund, comparative, superlative
    }

    /// One other word, already in the typed word's form.
    public struct Alternative: Sendable, Equatable {
        public let word: String
        /// The base word it comes from ("stroll" for "strolled").
        public let base: String
        public let pos: Pos
        /// Which meaning of the typed word it belongs to, most common meaning first.
        public let sense: Int
    }

    private struct Entry { let pos: Pos; let senses: [[String]] }
    private let entries: [String: [Entry]]
    /// "ran" -> run (verb), "better" -> good, well (adjective).
    private let irregular: [String: [(lemma: String, pos: Pos)]]
    /// The other way round: "run" (verb) -> ran.
    private let irregularForms: [String: [String]]

    public init(url: URL) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        var entries: [String: [Entry]] = [:], forms: [String: [String]] = [:]
        var irregular: [String: [(lemma: String, pos: Pos)]] = [:]
        entries.reserveCapacity(26_000)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) where line.first != "#" {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count == 3 else { continue }
            if line.first == "=" {
                // =form<TAB>word[,word]<TAB>pos
                guard let tag = parts[2].first, let pos = Pos(rawValue: tag) else { continue }
                let form = String(parts[0].dropFirst())
                for lemma in parts[1].split(separator: ",").map(String.init) {
                    irregular[form, default: []].append((lemma, pos))
                    forms[Self.key(lemma, pos), default: []].append(form)
                }
            } else {
                // word<TAB>pos<TAB>meaning|meaning
                guard let tag = parts[1].first, let pos = Pos(rawValue: tag) else { continue }
                let senses = parts[2].split(separator: "|").map { $0.split(separator: ",").map(String.init) }
                entries[String(parts[0]), default: []].append(Entry(pos: pos, senses: senses))
            }
        }
        self.entries = entries
        self.irregular = irregular
        self.irregularForms = forms
    }

    private static func key(_ lemma: String, _ pos: Pos) -> String { "\(pos.rawValue):\(lemma)" }

    private static let loadLock = NSLock()
    nonisolated(unsafe) private static var loaded: Thesaurus??

    /// The bundled thesaurus, read on first use. Nil if it could not be read.
    public static var bundled: Thesaurus? {
        loadLock.lock(); defer { loadLock.unlock() }
        if let loaded { return loaded }
        let made = try? Thesaurus(url: SpellEngine.bundledResources.appendingPathComponent("thesaurus_en.txt"))
        loaded = .some(made)
        return made
    }

    public func has(_ word: String) -> Bool { entries[word.lowercased()] != nil }

    // MARK: forms

    /// The base words `word` can be a form of, and how it is formed: "walked" is walk (verb, past), "better" is
    /// good (adjective, comparative), "houses" is house (noun, plural) and house (verb, third person).
    public func lemmas(of word: String) -> [(lemma: String, pos: Pos, form: Form)] {
        let w = word.lowercased()
        var out: [(lemma: String, pos: Pos, form: Form)] = []
        func add(_ lemma: String, _ pos: Pos, _ form: Form) {
            guard entries[lemma]?.contains(where: { $0.pos == pos }) == true,
                  !out.contains(where: { $0.lemma == lemma && $0.pos == pos }) else { return }
            out.append((lemma, pos, form))
        }
        for e in entries[w] ?? [] { add(w, e.pos, .base) }
        for (lemma, pos) in irregular[w] ?? [] { add(lemma, pos, Self.irregularForm(w, of: lemma, pos)) }
        for (end, back, pos, form) in Self.detachments where w.hasSuffix(end) && w.count > end.count + 1 {
            let stem = String(w.dropLast(end.count))
            add(stem + back, pos, form)
            // "stopped", "bigger": the last letter was doubled
            if back.isEmpty, [Form.past, .gerund, .comparative, .superlative].contains(form), stem.count >= 3,
               let last = stem.last, stem.dropLast().last == last {
                add(String(stem.dropLast()), pos, form)
            }
        }
        return out
    }

    /// WordNet's own rules for taking an ending off ("morphy"), with the form each ending makes.
    private static let detachments: [(String, String, Pos, Form)] = [
        ("ses", "s", .noun, .plural), ("xes", "x", .noun, .plural), ("zes", "z", .noun, .plural),
        ("ches", "ch", .noun, .plural), ("shes", "sh", .noun, .plural), ("men", "man", .noun, .plural),
        ("ies", "y", .noun, .plural), ("s", "", .noun, .plural),
        ("ies", "y", .verb, .thirdPerson), ("es", "e", .verb, .thirdPerson), ("es", "", .verb, .thirdPerson),
        ("s", "", .verb, .thirdPerson), ("ied", "y", .verb, .past), ("ed", "e", .verb, .past), ("ed", "", .verb, .past),
        ("ing", "e", .verb, .gerund), ("ing", "", .verb, .gerund),
        ("ier", "y", .adjective, .comparative), ("er", "e", .adjective, .comparative), ("er", "", .adjective, .comparative),
        ("iest", "y", .adjective, .superlative), ("est", "e", .adjective, .superlative), ("est", "", .adjective, .superlative),
    ]

    private static func irregularForm(_ form: String, of lemma: String, _ pos: Pos) -> Form {
        switch pos {
        case .noun: return .plural
        case .adjective, .adverb: return form.hasSuffix("st") ? .superlative : .comparative
        case .verb:
            if form.hasSuffix("ing") { return .gerund }
            if form == lemma + "s" || form == lemma + "es" { return .thirdPerson }
            return .past
        }
    }

    /// `lemma` in `form`: every spelling the rules allow that `valid` accepts, so "stop" gives "stopped" and
    /// "visit" gives "visited". Irregular words use their own forms ("run" -> "ran", "run"); the model picks.
    public func inflect(_ lemma: String, _ pos: Pos, _ form: Form, valid: (String) -> Bool) -> [String] {
        if form == .base { return [lemma] }
        let irregular = (irregularForms[Self.key(lemma, pos)] ?? []).filter { Self.irregularForm($0, of: lemma, pos) == form }
        if !irregular.isEmpty { return irregular }
        let chars = Array(lemma)
        guard let last = chars.last else { return [] }
        let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
        let consonantY = last == "y" && chars.count > 1 && !vowels.contains(chars[chars.count - 2])
        let sibilant = ["s", "x", "z", "ch", "sh"].contains { lemma.hasSuffix($0) }
        // a short word ending consonant-vowel-consonant may double its last letter ("stop" -> "stopped")
        let doubled = chars.count >= 3 && !vowels.contains(last) && !"wxy".contains(last)
            && vowels.contains(chars[chars.count - 2]) && !vowels.contains(chars[chars.count - 3])
            ? lemma + String(last) : nil
        var options: [String] = []
        switch form {
        case .base: return [lemma]
        case .plural, .thirdPerson:
            options = consonantY ? [String(lemma.dropLast()) + "ies"] : sibilant ? [lemma + "es"] : [lemma + "s", lemma + "es"]
        case .past:
            options = last == "e" ? [lemma + "d"] : consonantY ? [String(lemma.dropLast()) + "ied"] : [lemma + "ed"]
            if let doubled { options.append(doubled + "ed") }
        case .gerund:
            if lemma.hasSuffix("ie") { options = [String(lemma.dropLast(2)) + "ying"] }
            else if last == "e", !lemma.hasSuffix("ee"), !lemma.hasSuffix("ye"), !lemma.hasSuffix("oe") {
                options = [String(lemma.dropLast()) + "ing"]
            } else { options = [lemma + "ing"] }
            if let doubled { options.append(doubled + "ing") }
        case .comparative, .superlative:
            let end = form == .comparative ? "er" : "est"
            options = last == "e" ? [lemma + String(end.dropFirst())]
                : consonantY ? [String(lemma.dropLast()) + "i" + end] : [lemma + end]
            if let doubled { options.append(doubled + end) }
            let made = options.filter(valid)
            // long adjectives take "more" and "most" ("more beautiful")
            return made.isEmpty ? [(form == .comparative ? "more " : "most ") + lemma] : made
        }
        let made = options.filter(valid)
        return made.isEmpty ? [] : [made[0]]
    }

    // MARK: other words

    /// Other words for `word`, in its form, most common meaning first and the meanings taking turns, so every
    /// meaning has a word near the top. Up to `limit`.
    public func alternatives(for word: String, limit: Int = 24, valid: (String) -> Bool) -> [Alternative] {
        let w = word.lowercased()
        var perSense: [[Alternative]] = []
        for (lemma, pos, form) in lemmas(of: w) {
            for entry in entries[lemma] ?? [] where entry.pos == pos {
                for (i, sense) in entry.senses.enumerated() {
                    var list: [Alternative] = []
                    for base in sense {
                        for made in inflect(base, pos, form, valid: valid) where made != w {
                            list.append(Alternative(word: made, base: base, pos: pos, sense: i))
                        }
                    }
                    if !list.isEmpty { perSense.append(list) }
                }
            }
        }
        // the meanings take turns, the most common one with two words a turn, so each meaning has a word near
        // the top and the model can tell which meaning the sentence has
        var out: [Alternative] = [], seen: Set<String> = [w]
        var next = Array(repeating: 0, count: perSense.count)
        while out.count < limit {
            var took = false
            for i in perSense.indices {
                var taken = 0
                while taken < (i == 0 ? 2 : 1), next[i] < perSense[i].count {
                    let a = perSense[i][next[i]]
                    next[i] += 1
                    guard seen.insert(a.word).inserted else { continue }
                    out.append(a)
                    taken += 1
                    took = true
                    if out.count == limit { return out }
                }
            }
            if !took { break }
        }
        return out
    }
}
