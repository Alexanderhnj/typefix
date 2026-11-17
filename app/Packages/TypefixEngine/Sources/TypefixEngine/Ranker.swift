import Foundation

public struct RankWeights: Sendable, Codable, Equatable {
    public var cost: Double, freq: Double, phon: Double, lm: Double
    public init(cost: Double, freq: Double, phon: Double, lm: Double) {
        self.cost = cost; self.freq = freq; self.phon = phon; self.lm = lm
    }
}

/// Tuned settings from the Phase 0 harness (Qwen3 0.6B, word + 3 words to the right, 4 candidates).
public struct Tuning: Sendable, Codable, Equatable {
    public var withLM = RankWeights(cost: 4, freq: 0.5, phon: 0.5, lm: 0.25)
    public var noLM = RankWeights(cost: 2, freq: 0.5, phon: 1, lm: 0)
    /// Picks which candidates the LM scores (fixed in Phase 0).
    public var preselect = RankWeights(cost: 3, freq: 1, phon: 0.5, lm: 0)
    public var lmCandidates = 4
    /// Score of "leave the word as it is".
    public var kappa = -4.0
    /// The lead a fix needs over the next best word (and over leaving the word as it is) to go in on its own.
    /// Tuned on the dev sets with `typefix-bench tune`: as precise as 2.0 was before, with more fixes.
    public var autoConfidence = 0.5, autoMargin = 1.5, autoMaxCost = 9.0
    /// The lead a fix needs over a missing space that would also explain the word ("befor": "before" or "be for").
    public var splitRivalLead = 3.0
    /// The lead a fix needs when it is more than one slip from what was typed ("tjhe" -> "the").
    public var autoMarginFar = 2.0
    /// Up to this cost a fix counts as one slip away.
    public static let oneSlip = 1.0
    /// The dictionary's own lead at which a one-slip fix goes in without asking the model (`typefix-bench sure`):
    /// 100% right on the dev sets, 99.6% on test, no change to correct text. About a third of typos.
    public var sureMargin = 2.0
    /// Words of up to `shortLength` letters have many close words ("hw": he, how, has): their fix needs this lead.
    /// `tune` on dev: 2.0 is as precise as 2.5 (99.8%) and makes 1.7 points more fixes.
    public var shortLength = 3, autoMarginShort = 2.0
    /// The model's own lead (in log-probability) at which a one-slip fix goes in although the blended lead is
    /// small. "Did thi actually fix": "the" is seven times as common as "this" and sounds like "thi", which eats
    /// the lead of "this" in the blend, yet the model finds "this" several hundred times as likely there.
    public var modelLead = 5.0
    /// That rule needs a sentence to read: at least this many other words around the word. A word on its own
    /// only tells the model which word is more common ("ganster" -> "hamster").
    public var modelLeadContext = 2
    /// And no word further away may read better than the fix by more than this ("terb down" is "torn", not "term").
    public var modelLeadSlack = 1.0
    /// When the model's top two are closer than `widenBelow`, it reads `widenTo` candidates instead of
    /// `lmCandidates`. Only close calls pay for the extra words.
    public var widenBelow = 1.0, widenTo = 8
    /// When no candidate is within one slip of what was typed, the model reads this many from the start.
    public var farCandidates = 8
    public init() {}
}

/// The final call on one flagged word.
public struct Verdict: Sendable {
    public let flagged: Bool            // false when the LM likes a suspicious word as written
    public let suggestions: [String]    // best first, cased like what was typed
    public let confidence: Double
    public let margin: Double
    public let topCost: Double
    public let autoFixable: Bool        // safe enough for Auto mode (Phase 2)
}

public enum Ranker {
    static func logFreq(_ c: Candidate, pEn: Double) -> Double { log10(1 + c.fe * pEn) }

    static func baseScore(_ c: Candidate, pEn: Double, _ w: RankWeights) -> Double {
        -w.cost * c.cost + w.freq * logFreq(c, pEn: pEn) + w.phon * (c.phon ? 1 : 0)
    }

    /// Candidates best first with their scores. `lm` maps candidate word -> log-probability.
    static func rank(_ cands: [Candidate], pEn: Double, _ w: RankWeights, lm: [String: Double]? = nil)
        -> [(Candidate, Double)]
    {
        var top = 0.0, floor = 0.0
        if let lm, let mx = lm.values.max(), let mn = lm.values.min() { top = mx; floor = mn - 3 }
        let scored = cands.enumerated().map { (i, c) -> (Candidate, Double, Int) in
            var s = baseScore(c, pEn: pEn, w)
            if let lm, w.lm != 0 { s += w.lm * ((lm[c.word] ?? floor) - top) }
            return (c, s, i)
        }
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }.map { ($0.0, $0.1) }
    }

    /// The words the LM should score: the top `k` of the no-LM ranking.
    public static func lmShortlist(_ issue: Issue, tuning: Tuning, count: Int? = nil) -> [Candidate] {
        Array(rank(issue.candidates, pEn: issue.pEn, tuning.preselect).prefix(count ?? tuning.lmCandidates).map(\.0))
    }

    /// `lm`: LM scores of shortlisted candidates; `lmOriginal`: LM score of the word as written.
    /// `capitalisedMidSentence`: the word starts with a capital and is not at a sentence start.
    /// `contextWords`: how many other words the model read around the word.
    public static func verdict(_ issue: Issue, tuning t: Tuning, lm: [String: Double]?, lmOriginal: Double?,
                               capitalisedMidSentence: Bool, contextWords: Int = 0) -> Verdict {
        // a common misspelling has one right spelling: nothing to rank
        if let known = issue.candidates.first(where: { $0.source == .known }) {
            let rest = rank(issue.candidates.filter { $0.source != .known }, pEn: issue.pEn, t.noLM).map(\.0.word)
            var words = [known.word] + rest
            // the user picked another fix for it once: theirs goes first, and neither is made on its own
            if let learned = issue.learnedFix, learned.lowercased() != known.word.lowercased() {
                words = [learned] + words.filter { $0.lowercased() != learned.lowercased() }
            }
            return Verdict(flagged: true, suggestions: words.map { matchCase(issue.word, $0) },
                           confidence: 1, margin: 9, topCost: known.cost,
                           autoFixable: !capitalisedMidSentence && issue.pDa <= SpellEngine.danishSkip
                               && words[0] == known.word)
        }
        let lmd = (lm?.isEmpty ?? true) ? nil : lm
        let w = lmd != nil ? t.withLM : t.noLM
        let ranked = rank(issue.candidates, pEn: issue.pEn, w, lm: w.lm != 0 ? lmd : nil)
        var flagged = true
        if issue.flag == .suspicious, let lmd, let lo = lmOriginal, lo >= lmd.values.max()! { flagged = false }
        guard let best = ranked.first else {
            return Verdict(flagged: flagged, suggestions: [], confidence: 0, margin: 0, topCost: 9, autoFixable: false)
        }
        let top = lmd?.values.max() ?? 0
        let keep = t.kappa + ((lmd != nil && lmOriginal != nil) ? w.lm * (lmOriginal! - top) : 0)
        let m = max(best.1, keep)
        let z = ranked.reduce(0) { $0 + exp($1.1 - m) } + exp(keep - m)
        let confidence = exp(best.1 - m) / z
        let margin = best.1 - max(ranked.count > 1 ? ranked[1].1 : -1e9, keep)
        var suggestions = ranked.map { matchCase(issue.word, $0.0.word) }

        // never auto-fix inside a Danish sentence: the English fix may be a Danish word typed wrong
        var auto = flagged && issue.flag == .unknown && !capitalisedMidSentence && issue.pDa <= SpellEngine.danishSkip
        if best.0.source == .split && best.0.commonPartFreq < SpellEngine.splitAutoFreq {
            auto = false  // missing space: auto only when one half is a very common word ("want to", not "coffee shop")
        }
        // "agains", "adebatable": as likely a missing space ("a debatable") as a typo: the writer picks. A fix
        // that reads far better than the split is not in doubt ("befor" -> "before", not "be for").
        if best.0.source != .split,
           let rival = ranked.first(where: { $0.0.source == .split && $0.0.commonPartFreq >= SpellEngine.splitAutoFreq }),
           best.1 - rival.1 < t.splitRivalLead {
            auto = false
        }
        if best.0.source == .merge || (isAllUpper(issue.word) && issue.word.count <= 6) {
            auto = false  // a stray space or a short word in capitals may be on purpose
        }
        // it may be a name typed in lower case ("500 usd"): only the model can tell it from a typo ("was usd")
        if lmd == nil && issue.candidates.contains(where: { $0.source == .name }) { auto = false }
        // "3,50 kr" is not "3,50 or". A name is still fine: "500 usd" is "500 USD".
        if issue.afterNumber && best.0.source != .name { auto = false }
        // the text uses this word more than once: the writer means it ("Typefix", "Qwen3")
        if issue.documentTerm { auto = false }
        var maxCost = t.autoMaxCost
        if issue.word.first?.isUppercase == true { maxCost = min(maxCost, 0.6) }
        var needed = best.0.cost <= Tuning.oneSlip ? t.autoMargin : t.autoMarginFar
        if issue.word.count <= t.shortLength { needed = max(needed, t.autoMarginShort) }
        // the sentence settles it: the model reads the best word far better than every other word one slip away
        // and than the word as typed, and the words further away trail by the usual lead
        var settledByModel = false
        if let lmd, let own = lmd[best.0.word], best.0.cost <= Tuning.oneSlip, best.0.source != .split, best.0.source != .merge,
           contextWords >= t.modelLeadContext, own >= lmd.values.max()! - t.modelLeadSlack {
            let floor = lmd.values.min()! - 3  // a word the model did not read counts as in `rank`
            let rest = ranked.dropFirst()
            let near = rest.filter { $0.0.cost <= Tuning.oneSlip }.map { lmd[$0.0.word] ?? floor }
            let far = rest.first { $0.0.cost > Tuning.oneSlip }?.1 ?? -1e9
            let lead = own - max(near.max() ?? -1e9, lmOriginal ?? -1e9)
            settledByModel = lead >= t.modelLead && best.1 - max(far, keep) >= needed
        }
        auto = auto && confidence >= t.autoConfidence && (margin >= needed || settledByModel) && best.0.cost <= maxCost
        // the user picked a fix for this word once: it goes first, and a different one is not made on its own
        if let learned = issue.learnedFix {
            let shown = matchCase(issue.word, learned)
            if suggestions.first?.lowercased() != shown.lowercased() {
                suggestions.removeAll { $0.lowercased() == shown.lowercased() }
                suggestions.insert(shown, at: 0)
                auto = false
            }
        }
        return Verdict(flagged: flagged, suggestions: suggestions, confidence: confidence, margin: margin,
                       topCost: best.0.cost, autoFixable: auto)
    }
}
