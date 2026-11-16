import Foundation

/// The user's own typos, kept only on this Mac and only when they turn it on in Settings: each fix they picked
/// or took back, with its sentence, in the same JSONL shape as the test sets (`phase0/testsets`), so
/// `typefix-bench --testsets` can measure Typefix on how this person really types. Nothing is sent anywhere.
public enum TypoLog {
    public static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Typefix/my_typos.jsonl")
    }
    /// Old rows go first once the file holds this many.
    static let limit = 5000
    /// Each change reads and rewrites the whole file, so one runs at a time.
    private static let lock = NSLock()

    /// What happened to the word: the user picked `gold`, or put the typed word back after Typefix changed it.
    public enum Outcome: String, Sendable { case picked, undone }

    /// The sentence around `range` in `text`, with the word's place in it, or nil when there is no sentence.
    public static func sentence(around range: NSRange, in text: String) -> (text: String, start: Int, end: Int)? {
        let ns = text as NSString
        guard range.location >= 0, NSMaxRange(range) <= ns.length else { return nil }
        let stops = Set(".!?\n".utf16)
        var a = range.location
        while a > 0, !stops.contains(ns.character(at: a - 1)) { a -= 1 }
        var b = NSMaxRange(range)
        while b < ns.length, !stops.contains(ns.character(at: b)) { b += 1 }
        if b < ns.length, ns.character(at: b) != 0x0A { b += 1 }  // keep the stop
        while a < range.location, ns.character(at: a) == 0x20 { a += 1 }
        let s = ns.substring(with: NSRange(location: a, length: b - a))
        guard (s as NSString).length <= 600 else { return nil }
        let start = range.location - a
        // the test sets count Unicode scalars (Python's str), not UTF-16 units or Swift's grapheme clusters
        let prefix = (s as NSString).substring(to: start).unicodeScalars.count
        let word = ns.substring(with: range).unicodeScalars.count
        return (s, prefix, prefix + word)
    }

    public static func append(sentence: String, start: Int, end: Int, typo: String, gold: String, outcome: Outcome,
                              to file: URL = url) {
        let row: [String: Any] = [
            "set": "my_typos", "lang": "en", "text": sentence, "start": start, "end": end, "typo": typo,
            "gold": gold, "outcome": outcome.rawValue, "split": "test",
            "id": "my_typos_\(Int(Date().timeIntervalSince1970 * 1000))",
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]),
              let line = String(data: data, encoding: .utf8) else { return }
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var lines = (try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
        lines.append(line)
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
        try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    public static func forget(at file: URL = url) {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: file)
    }

    public static func count(at file: URL = url) -> Int {
        lock.lock(); defer { lock.unlock() }
        return ((try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").count) ?? 0
    }
}
