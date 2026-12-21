import Foundation

/// The groups of words that get used in each other's place, from `Resources/mixups_en.txt`.
struct Mixups: Sendable {
    /// Sound-alikes and look-alikes: "bare" -> bear.
    let mixed: [String: [String]]
    /// Words with a similar job: "of" -> on, for, in…
    let used: [String: [String]]
    /// Irregular verbs: any form -> the verbs it is a form of ("lay" is lie's past and a verb itself).
    private let verbs: [String: [[String]]]

    init(url: URL) {
        var mixed: [String: [String]] = [:], used: [String: [String]] = [:], verbs: [String: [[String]]] = [:]
        var section = ""
        for line in ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n") {
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("[") { section = String(line); continue }
            let words = line.split(separator: " ").map(String.init)
            for w in Set(words) {
                let others = words.filter { $0 != w }
                switch section {
                case "[mixup]": mixed[w.lowercased(), default: []] += others
                case "[usage]": used[w.lowercased(), default: []] += others
                case "[verb]": verbs[w, default: []].append(words)
                default: break
                }
            }
        }
        self.mixed = mixed; self.used = used; self.verbs = verbs
    }

    /// "went" -> gone, "rang" -> rung: the form that goes with "have", for a past that never does. nil when the past
    /// is the participle too ("made"), or is also a word of its own that "have" can stand before ("I have saw blades").
    func participle(ofPast w: String) -> String? {
        guard !["saw", "rose", "bit", "spoke", "got", "lay", "proved", "showed"].contains(w), let v = verbs[w]?.first(where: { $0.count >= 3 && $0[1] == w }),
              v[2] != w, v[0] != w, verbs[w]?.contains(where: { $0.dropFirst(2).contains(w) }) == false else { return nil }
        return v[2]
    }

    /// "says" and "said", "walk" and "walked": the same verb in the present and the past. Both are usually right.
    func differInTense(_ a: String, _ b: String) -> Bool {
        let x = tenses(a), y = tenses(b)
        return !x.past.isDisjoint(with: y.present) || !x.present.isDisjoint(with: y.past)
    }

    /// The verbs `w` can be the present or the past of. Spellings only.
    private func tenses(_ w: String) -> (present: Set<String>, past: Set<String>) {
        var present: Set<String> = [w], past: Set<String> = []
        if w == "has" { present.insert("have") }
        if w.hasSuffix("s") { present.insert(String(w.dropLast())) }
        if w.hasSuffix("es") { present.insert(String(w.dropLast(2))) }
        if w.hasSuffix("ies") { present.insert(w.dropLast(3) + "y") }
        if w.hasSuffix("ed") {
            past.formUnion([String(w.dropLast(1)), String(w.dropLast(2))])
            let stem = Array(w.dropLast(2))
            if stem.count > 2, stem[stem.count - 1] == stem[stem.count - 2] { past.insert(String(stem.dropLast())) }
            if w.hasSuffix("ied") { past.insert(w.dropLast(3) + "y") }
        }
        for v in verbs[w] ?? [] where v.count > 1 && v[1] == w { past.insert(v[0]) }
        return (present, past)
    }

    /// Every other form of an irregular verb: "went" -> go, gone, goes, going. Spellings only.
    func verbForms(_ w: String) -> [String] {
        var out: [String] = []
        // "goes" and "going" are regular forms of the base
        var bases = verbs[w] ?? []
        for s in ["s", "es", "ing"] where w.hasSuffix(s) && w.count > s.count + 1 {
            let stem = String(w.dropLast(s.count))
            let options = s == "ing" ? [stem, stem + "e", String(stem.dropLast())] : [stem]
            for b in options { bases += (verbs[b] ?? []).filter { $0[0] == b } }
        }
        for v in bases {
            out += v
            let b = v[0]
            out += [b + "s", b + "es", b + "ing", String(b.dropLast()) + "ing", b + String(b.last!) + "ing"]
        }
        return out.filter { $0 != w }
    }
}

/// Alternatives worked out before, by word. They only depend on the bundled lists. Used from several threads.
final class AlternativeCache: @unchecked Sendable {
    private let lock = NSLock()
    private var known: [String: [Alternative]] = [:]

    subscript(_ word: String) -> [Alternative]? {
        get { lock.lock(); defer { lock.unlock() }; return known[word] }
        set {
            lock.lock(); defer { lock.unlock() }
            if known.count > 5000 { known.removeAll() }
            known[word] = newValue
        }
    }

    func forget() { lock.lock(); known.removeAll(); lock.unlock() }
}
