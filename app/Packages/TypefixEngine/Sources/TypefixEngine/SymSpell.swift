import Foundation

/// Symmetric-delete candidate index (same idea and settings as symspellpy: max edit distance 2,
/// prefix length 7). Deletes are stored as 64-bit hashes in one sorted array, which is compact and
/// fast to search; every hit is verified with a real edit distance, so hash collisions are harmless.
final class SymSpellIndex: @unchecked Sendable {
    static let maxDistance = 2
    static let prefixLength = 7
    private let words: [String]
    private let frequencies: [Float]
    private let postings: HashPostings

    init(words: [String], frequencies: [Float], postings: HashPostings) {
        self.words = words
        self.frequencies = frequencies
        self.postings = postings
    }

    /// What `postings` holds for these words: each word's deletes, sorted by hash, then word number.
    static func entries(for words: [String]) -> [(UInt64, Int32)] {
        var pairs: [(UInt64, Int32)] = []
        pairs.reserveCapacity(words.count * 24)
        var seen = Set<UInt64>()
        for (i, word) in words.enumerated() {
            seen.removeAll(keepingCapacity: true)
            for d in deletes(Array(word.prefix(prefixLength)), maxDistance) {
                let h = hash(d)
                if seen.insert(h).inserted { pairs.append((h, Int32(i))) }
            }
        }
        pairs.sort { $0.0 < $1.0 || ($0.0 == $1.0 && $0.1 < $1.1) }
        return pairs
    }

    /// All words within `maxEdit` (OSA) of `input`, best first: by distance, then by frequency.
    func lookup(_ input: String, maxEdit: Int = 2, limit: Int = 60) -> [String] {
        let s = Array(input)
        let prefix = Array(s.prefix(Self.prefixLength))
        var hits: [Int32: Int] = [:]
        for d in Self.deletes(prefix, maxEdit) {
            for idx in postings.values(for: Self.hash(d)) where hits[idx] == nil {
                let w = Array(words[Int(idx)])
                if abs(w.count - s.count) > maxEdit { hits[idx] = -1; continue }
                let dist = EditCost.osa(s, w, limit: maxEdit)
                hits[idx] = dist <= maxEdit && w != s ? dist : -1
            }
        }
        let found = hits.compactMap { (i, d) -> (Int, Int)? in d >= 0 ? (Int(i), d) : nil }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 < b.1 }
                let (x, y) = (frequencies[a.0], frequencies[b.0])
                return x != y ? x > y : a.0 < b.0
            }
        return found.prefix(limit).map { words[$0.0] }
    }

    static func deletes(_ w: [Character], _ maxDistance: Int) -> [[Character]] {
        var out: [[Character]] = [w]
        var frontier: [[Character]] = [w]
        var seen = Set<[Character]>([w])
        for _ in 0..<maxDistance {
            var next: [[Character]] = []
            for x in frontier where x.count > 1 {
                for i in 0..<x.count {
                    var y = x
                    y.remove(at: i)
                    if seen.insert(y).inserted { next.append(y); out.append(y) }
                }
            }
            frontier = next
        }
        return out
    }

    /// FNV-1a over the UTF-8 bytes.
    static func hash(_ w: [Character]) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for c in w {
            for b in c.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        }
        return h
    }
}
