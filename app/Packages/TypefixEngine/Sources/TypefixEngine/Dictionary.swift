import CHunspell
import Foundation

/// One Hunspell dictionary. Hunspell is not thread-safe, so every call is serialised by a lock.
final class HunspellDictionary: @unchecked Sendable {
    private let handle: OpaquePointer
    private let lock = NSLock()
    private var cache: [String: Bool] = [:]

    init?(aff: URL, dic: URL) {
        guard let h = Hunspell_create(aff.path, dic.path) else { return nil }
        handle = h
    }

    deinit { Hunspell_destroy(handle) }

    func forgetResults() {
        lock.lock(); cache.removeAll(); lock.unlock()
    }

    func spell(_ word: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[word] { return hit }
        let ok = Hunspell_spell(handle, word) != 0
        if cache.count > 200_000 { cache.removeAll(keepingCapacity: true) }
        cache[word] = ok
        return ok
    }
}

/// English word frequencies, per billion words (SymSpell's MIT-licensed English list).
/// English first: the Danish frequency list (CC-BY-SA) is not shipped.
final class Lexicon: @unchecked Sendable {
    let words: [String]
    let freq: [Float]
    private let index: [String: Int32]

    /// `extra`: words to add when the list does not have them, at `extraFreq` (rare, but known).
    init(url: URL, extra: [String] = [], extraFreq: Float = 2000) throws {
        let text = try String(contentsOf: url, encoding: .utf8)
        var w: [String] = [], f: [Float] = [], idx: [String: Int32] = [:]
        w.reserveCapacity(90_000); f.reserveCapacity(90_000); idx.reserveCapacity(90_000)
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let word = String(line[..<tab])
            idx[word] = Int32(w.count)
            w.append(word)
            f.append(Float(line[line.index(after: tab)...]) ?? 0)
        }
        for word in extra where idx[word] == nil {
            idx[word] = Int32(w.count)
            w.append(word)
            f.append(extraFreq)
        }
        words = w; freq = f; index = idx
    }

    func frequency(_ word: String) -> Double {
        guard let i = index[word.lowercased()] else { return 0 }
        return Double(freq[Int(i)])
    }
}
