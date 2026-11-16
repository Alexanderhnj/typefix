import Foundation

/// Learns the user's own words: a word Typefix underlines in red that the user leaves as it is, in three
/// different messages, goes into the personal dictionary (marked as learned, so it can be taken out again).
/// Seeing the same message again is not new evidence. A word the user ever corrected, by picking a suggestion
/// or keeping an automatic fix, is never learned, and neither is a lower-case word one slip from a real word:
/// that is a typo left in. Main thread only.
@MainActor
public final class WordLearner {
    public static let timesNeeded = 3
    private static let minimumSeconds: TimeInterval = 4
    private let dictionary: PersonalDictionary
    /// Red words in the current field: when they were first underlined, and how they were typed.
    private var pending: [String: (word: String, since: Date)] = [:]
    /// The field's text as last seen with something in it (a sent message clears the field).
    private var lastText = ""

    public init(dictionary: PersonalDictionary) { self.dictionary = dictionary }

    /// Called with every set of underlines shown. Returns true when a word was learned.
    @discardableResult
    public func saw(_ findings: [Finding], text: String) -> Bool {
        var learned = false
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            learned = finish()  // the message was sent (or the field cleared)
        } else {
            lastText = text
        }
        for f in findings where f.flag == .unknown && !f.context && f.word.count >= 3
            && f.word.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" })
            && !(f.closeFix && f.word.first?.isLowercase == true) {
            let lw = f.word.lowercased()
            if pending[lw] == nil { pending[lw] = (f.word, Date()) }
        }
        return learned
    }

    /// The user changed this word (a suggestion, or an automatic fix they kept).
    public func corrected(_ word: String) {
        let lw = word.lowercased()
        pending.removeValue(forKey: lw)
        dictionary.markCorrected(lw)
    }

    /// The user put the word back after an automatic fix: it does not count as corrected.
    public func restored(_ word: String) { dictionary.clearCorrection(word.lowercased()) }

    /// The field lost focus or was cleared: words still there, as typed, after a few seconds, were left on
    /// purpose. Returns true when one of them was learned now.
    @discardableResult
    public func finish() -> Bool { finish(after: 0) }

    /// `elapsed`: seconds to add to the time since each word was first seen, so tests need not wait.
    @discardableResult
    func finish(after elapsed: TimeInterval) -> Bool {
        defer { pending.removeAll(); lastText = "" }
        let words = Set(WordTokenizer.tokens(in: lastText).map(\.text))
        var learned = false
        for (_, p) in pending where Date().timeIntervalSince(p.since) + elapsed >= Self.minimumSeconds && words.contains(p.word) {
            if dictionary.sighted(p.word, place: Self.place(of: p.word, in: lastText), needed: Self.timesNeeded) {
                Log.debug("learned \(p.word)")
                learned = true
            }
        }
        return learned
    }

    /// Identifies the message around a word without keeping any of its text. Stable between launches.
    static func place(of word: String, in text: String) -> UInt32 {
        let ns = text as NSString
        let r = ns.range(of: word)
        let reach = 40
        let start = max(0, (r.location == NSNotFound ? 0 : r.location) - reach)
        let end = min(ns.length, (r.location == NSNotFound ? 0 : NSMaxRange(r)) + reach)
        return ns.substring(with: NSRange(location: start, length: end - start)).utf8.reduce(2_166_136_261) {
            ($0 ^ UInt32($1)) &* 16_777_619
        }
    }
}
