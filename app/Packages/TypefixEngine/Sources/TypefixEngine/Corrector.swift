import Foundation

/// Engine + LM + ranker: what the app calls for each flagged word.
public final class Corrector: @unchecked Sendable {
    public let engine: SpellEngine
    private let scorerLock = NSLock()
    private var currentScorer: LMScorer?
    /// Read from the dictionary and the model queue while the model can be attached or removed.
    public var scorer: LMScorer? {
        scorerLock.lock(); defer { scorerLock.unlock() }
        return currentScorer
    }
    public var tuning = Tuning()

    public init(engine: SpellEngine, scorer: LMScorer? = nil) {
        self.engine = engine
        currentScorer = scorer
    }

    public func attach(scorer: LMScorer) {
        scorerLock.lock(); currentScorer = scorer; scorerLock.unlock()
    }

    /// Back to dictionary-only ranking (the model was removed).
    public func detachScorer() {
        scorerLock.lock(); currentScorer = nil; scorerLock.unlock()
    }

    /// The word starts with a capital and is not at a sentence start: probably a name.
    func capitalisedMidSentence(_ issue: Issue, in text: String) -> Bool {
        let before = (text as NSString).substring(to: issue.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
        return issue.word.first?.isUppercase == true && issue.range.location > 0
            && !(before.last.map { ".!?".contains($0) } ?? true)
    }

    /// The dictionary-only ranking: without the model, or to show an underline before it has run.
    public func verdictWithoutLM(for issue: Issue, in text: String) -> Verdict {
        Ranker.verdict(issue, tuning: tuning, lm: nil, lmOriginal: nil,
                       capitalisedMidSentence: capitalisedMidSentence(issue, in: text))
    }

    /// True when the model would not be asked about `issue`: a common misspelling from the table, whose fix
    /// is not in doubt, or a word with nothing to choose from.
    public static func needsNoModel(_ issue: Issue) -> Bool {
        issue.candidates.isEmpty || issue.candidates.contains { $0.source == .known }
    }

    /// The dictionary alone is sure: one fix, one slip away, far ahead of the rest. Such a fix goes in at once,
    /// without waiting for the model, which would agree.
    public func dictionarySure(_ v: Verdict, _ issue: Issue) -> Bool {
        issue.flag == .unknown && v.autoFixable && v.topCost <= Tuning.oneSlip && v.margin >= tuning.sureMargin
    }

    /// The verdict when the model has nothing to add: a word from the misspelling table, or one the dictionary
    /// is sure of. Nil when the model should rank it.
    public func settledVerdict(for issue: Issue, in text: String) -> Verdict? {
        let v = verdictWithoutLM(for: issue, in: text)
        return Self.needsNoModel(issue) || dictionarySure(v, issue) ? v : nil
    }

    /// Ranks the candidates of `issue` found in `text`. Uses the LM when it is loaded and the word has
    /// context; otherwise falls back to the dictionary-only ranking.
    public func verdict(for issue: Issue, in text: String) -> Verdict {
        let capitalisedMid = capitalisedMidSentence(issue, in: text)
        guard let scorer, text != issue.word, settledVerdict(for: issue, in: text) == nil else {
            return Ranker.verdict(issue, tuning: tuning, lm: nil, lmOriginal: nil, capitalisedMidSentence: capitalisedMid)
        }
        // the other words of its sentence: what the model has to go on
        let ns = text as NSString
        let sentence = ns.substring(with: SpellEngine.sentenceRange(around: issue.range, in: ns))
        let contextWords = WordTokenizer.tokens(in: sentence).filter { $0.kind == .word }.count - 1
        func ranked(_ count: Int) -> Verdict {
            var words = Ranker.lmShortlist(issue, tuning: tuning, count: count).map(\.word)
            let typedLower = issue.word.lowercased()
            if !words.contains(typedLower) { words.append(typedLower) }
            let scores = scorer.score(LMContext.texts(text: text, range: issue.range, typed: issue.word,
                                                      candidates: words))
            var d = Dictionary(zip(words, scores), uniquingKeysWith: { a, _ in a })
            let original = d.removeValue(forKey: typedLower)
            return Ranker.verdict(issue, tuning: tuning, lm: d, lmOriginal: original,
                                  capitalisedMidSentence: capitalisedMid, contextWords: contextWords)
        }
        // nothing one slip away: likely two slips, where the right word is often 5th to 8th in the dictionary's
        // order (`typefix-bench candidates`), so the model reads more from the start
        if (issue.candidates.map(\.cost).min() ?? 0) > Tuning.oneSlip, tuning.farCandidates > tuning.lmCandidates {
            return ranked(tuning.farCandidates)
        }
        let v = ranked(tuning.lmCandidates)
        // a close call, with more words to choose from: let the model read them all, in one batch so the
        // scores compare
        if v.margin < tuning.widenBelow, tuning.widenTo > tuning.lmCandidates, issue.candidates.count > tuning.lmCandidates {
            return ranked(tuning.widenTo)
        }
        return v
    }
}
