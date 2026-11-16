import Foundation

/// The sentences of one text, found in a single pass, with what each says about its language. Looking up a
/// word's sentence is a binary search and the evidence is counted once per sentence: doing either per word
/// made long sentences quadratic (about 900 ms for 6,000 characters without a sentence end). One check only.
final class TextSentences {
    let ns: NSString
    /// Where each sentence starts. A sentence ends where the next one starts.
    private let starts: [Int]
    private var texts: [NSRange: String] = [:]
    private var evidence: [NSRange: LanguageEvidence] = [:]

    init(_ ns: NSString) {
        self.ns = ns
        var starts = [0]
        for i in 0..<ns.length where SpellEngine.isSentenceStop(at: i, ns) && i + 1 < ns.length { starts.append(i + 1) }
        self.starts = starts
    }

    /// The same range as `SpellEngine.sentenceRange(around:in:)`.
    func range(around r: NSRange) -> NSRange {
        let first = starts[lastStart(atOrBefore: r.location)]
        let next = lastStart(atOrBefore: NSMaxRange(r)) + 1
        return NSRange(location: first, length: (next < starts.count ? starts[next] : ns.length) - first)
    }

    /// The sentence around `r` without the spaces around it.
    func text(around r: NSRange) -> String {
        let s = range(around: r)
        if let hit = texts[s] { return hit }
        let t = ns.substring(with: s).trimmingCharacters(in: .whitespaces)
        texts[s] = t
        return t
    }

    func probabilities(around r: NSRange, skipping skip: String?,
                       onlyIn: ((String) -> LanguageDetector.Only?)?) -> (en: Double, da: Double) {
        let s = range(around: r)
        if let hit = evidence[s] { return hit.probabilities(skipping: skip) }
        let e = LanguageEvidence(text(around: r), onlyIn: onlyIn)
        evidence[s] = e
        return e.probabilities(skipping: skip)
    }

    private func lastStart(atOrBefore location: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= location { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }
}
