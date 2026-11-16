import Foundation

/// The fixes for one Danish word, best first, and whether the best one may be applied on its own.
public struct DanishVerdict: Sendable, Equatable {
    public let suggestions: [String]
    public let autoFixable: Bool
}

/// Weights for ranking Danish fixes (tuned with phase0/bench/tune_danish.py on synth_da; `engine-cli danish`
/// on synth_da_holdout: top-1 83% with the model, 78% without; Apple's own order gave 61%).
public struct DanishTuning: Sendable {
    public var costWeight = 3.0      // per unit of keyboard edit cost, against the model's log-probability
    public var notApple = 1.0        // a Danish word Apple's checker did not suggest
    public var notAppleNoLM = 0.6    // the same, without the model (ranked on edit cost alone)
    public var shortlist = 12        // candidates the model reads
    public var knownCost = 0.5       // the fix of a common English misspelling
    public var nameCost = 0.6        // the word as a name: dearer than a dropped letter, cheaper than a swapped word
    // applied on its own only when the model clearly prefers it: half of the typos, 99.5% right on synth_da_holdout
    public var autoMargin = 7.0, autoGain = 6.0, autoMaxCost = 1.5
    public var splitCost = 0.5       // a missing space ("gangi" -> "gang i"), as cheap as a dropped letter
    public init() {}
}

extension SpellEngine {
    static let danishLetters = Array("abcdefghijklmnopqrstuvwxyzæøå")

    /// Short forms Danish writes without (or before) a full stop: "1.299 kr.", "osv.", "bla bla".
    static let danishAbbreviations: Set<String> = [
        "osv", "kr", "fx", "ca", "bl", "mht", "evt", "spsk", "tsk", "dvs", "mv", "pga", "etc", "inkl", "ekskl",
        "nr", "tlf", "jf", "ift", "vha", "mfl", "mm", "cm", "km", "kg", "stk", "bla", "ok", "hhv", "iflg", "vedr",
        "gl", "obs", "pt", "mvh", "vh", "kl", "md", "mdr", "årh", "ang", "afd",
    ]

    /// Danish words one edit (a letter dropped, added, changed or two swapped) from `lw`. Hunspell's Danish
    /// compounding accepts nonsense ("definutely"), so `isWord` (Apple's Danish dictionary) has the last word.
    func danishEdits(_ lw: String, isWord: ((String) -> Bool)? = nil) -> [String] {
        let c = Array(lw)
        var seen = Set<String>()
        func add(_ s: [Character]) { if s.count >= 1 { seen.insert(String(s)) } }
        for i in 0...c.count {
            if i < c.count { add(Array(c[..<i] + c[(i + 1)...])) }
            if i + 1 < c.count { var d = c; d.swapAt(i, i + 1); add(d) }
            for a in Self.danishLetters {
                if i < c.count, a != c[i] { var d = c; d[i] = a; add(d) }
                add(Array(c[..<i]) + [a] + Array(c[i...]))
            }
        }
        seen.remove(lw)
        return seen.filter { validDA($0) && (isWord?($0) ?? true) }.sorted()
    }

    /// Short Danish words that are often run into their neighbour ("gangi", "sagdeat", "digpå").
    static let danishGlue: Set<String> = [
        "i", "å", "at", "på", "og", "en", "et", "er", "de", "den", "det", "der", "til", "af", "for", "fra", "med",
        "om", "op", "ud", "ind", "har", "var", "jeg", "du", "han", "hun", "vi", "os", "dig", "mig", "sig", "ham",
        "som", "men", "så", "ikke", "kan", "skal", "vil", "nu", "her", "da", "når", "hvis", "efter", "over",
    ]

    /// Two Danish words run together, one of them short and common: "gangi" -> "gang i". Words that are only
    /// compounds written apart ("hjemme opgave") are left out, since Danish writes those as one word.
    func danishSplits(_ lw: String, isWord: ((String) -> Bool)? = nil) -> [String] {
        let c = Array(lw)
        guard c.count >= 3 else { return [] }
        func ok(_ w: String) -> Bool { (w.count >= 2 || w == "i" || w == "å") && validDA(w) && (isWord?(w) ?? true) }
        return (1..<c.count).compactMap { i in
            let a = String(c[..<i]), b = String(c[i...])
            guard Self.danishGlue.contains(a) || Self.danishGlue.contains(b), ok(a), ok(b) else { return nil }
            return a + " " + b
        }
    }

    /// True for a word the Danish check leaves alone although Apple's checker does not know it: one the
    /// engine accepts, a Danish short form, or an English stem with a Danish ending ("dashboardet").
    public func acceptsInDanish(_ w: String) -> Bool {
        let lw = w.lowercased()
        return accepts(w, danish: true) || Self.danishAbbreviations.contains(lw) || mixedStem(lw) != nil
    }
}

extension Corrector {
    /// Ranks the fixes for a word Apple's Danish checker flagged. Candidates are Apple's guesses plus
    /// Danish words one edit away; they are ranked by keyboard edit cost, and with the model also by how
    /// each reads in its sentence. Only a lowercase word the model clearly corrects may be fixed on its own.
    /// `isWord`: Apple's Danish dictionary, to keep only real words among the one-edit candidates.
    /// English words one edit or so away are candidates too, for English typed into a Danish sentence.
    public func danishVerdict(word: String, range: NSRange, in text: String, guesses: [String],
                              isWord: ((String) -> Bool)? = nil, useLM: Bool,
                              tuning t: DanishTuning = DanishTuning()) -> DanishVerdict {
        let lw = word.lowercased()
        var words: [String] = []
        var fromApple = Set<String>()
        for g in guesses where !g.contains(" ") {
            let lg = g.lowercased()
            guard lg != lw, !words.contains(lg) else { continue }
            words.append(lg); fromApple.insert(lg)
        }
        for e in engine.danishEdits(lw, isWord: isWord) where !words.contains(e) { words.append(e) }
        let splits = engine.danishSplits(lw, isWord: isWord).filter { !words.contains($0) }
        words += splits; fromApple.formUnion(splits)
        var english = Set<String>()
        for c in engine.candidates(for: lw) where c.ve && c.fe >= 1000 && c.cost <= 1.5 && !c.word.contains(" ")
            && (c.source == .symspell || c.source == .phonetic || c.source == .known) && !words.contains(c.word) {
            words.append(c.word); english.insert(c.word)
        }
        // a name typed in lower case ("søren"): the model tells it from a typo ("ike" for "ikke")
        let name = word == lw ? engine.nameForm(lw) : nil
        if let name { words.insert(name, at: 0); fromApple.insert(name) }
        guard !words.isEmpty else { return DanishVerdict(suggestions: [], autoFixable: false) }
        var cost = Dictionary(uniqueKeysWithValues: words.map { ($0, EditCost.cost(typed: lw, candidate: $0)) })
        if let name { cost[name] = t.nameCost }
        for s in splits { cost[s] = t.splitCost }
        // a common English misspelling: English typed into a Danish sentence ("It's a bit wierd, men...")
        if let known = engine.knownMisspelling(lw), let c = cost[known] {
            cost[known] = min(c, t.knownCost)
            fromApple.insert(known)
        }

        // without the model: edit cost, Apple's guesses first among equals
        let byCost = words.enumerated().sorted { a, b in
            let x = cost[a.element]! + (fromApple.contains(a.element) ? 0 : t.notAppleNoLM)
            let y = cost[b.element]! + (fromApple.contains(b.element) ? 0 : t.notAppleNoLM)
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
        // the three shown, always with the name: only the user may know which one it is
        func shown(_ list: [String]) -> [String] {
            var out = Array(list.prefix(3))
            if let name, !out.contains(name) { out[out.count - 1] = name }
            return out.map { matchCase(word, $0) }
        }
        guard useLM, let scorer, text != word else {
            return DanishVerdict(suggestions: shown(byCost), autoFixable: false)
        }

        let short = Array(words.sorted { cost[$0]! < cost[$1]! }.prefix(t.shortlist))
        let scores = scorer.score(LMContext.texts(text: text, range: range, typed: word, candidates: short + [lw]))
        let original = scores.last ?? 0
        let lm = Dictionary(uniqueKeysWithValues: zip(short, scores))
        let ranked = words.map { w -> (String, Double) in
            (w, (lm[w] ?? -60) - t.costWeight * cost[w]! - (fromApple.contains(w) ? 0 : t.notApple))
        }.sorted { $0.1 > $1.1 }
        let best = ranked[0]
        let margin = best.1 - (ranked.count > 1 ? ranked[1].1 : best.1 - 99)
        let gain = (lm[best.0] ?? -60) - original
        // an English fix in a Danish sentence is only suggested (the word may be Danish typed wrong), and so
        // is anything when a missing space would also explain the word ("gangi": "gang" or "gang i")
        let auto = margin >= t.autoMargin && gain >= t.autoGain && cost[best.0]! <= t.autoMaxCost
            && word.first?.isLowercase == true && word.count >= 4 && !english.contains(best.0) && splits.isEmpty
        return DanishVerdict(suggestions: shown(ranked.map(\.0)), autoFixable: auto)
    }
}
