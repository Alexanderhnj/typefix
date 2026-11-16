import Foundation

/// One fix Typefix made. `Field` is whatever identifies the text field (an `AXUIElement` in the app).
public struct FixRecord<Field>: Identifiable {
    public enum State: Sendable { case applied, undone, gone }

    public let id: String
    public let original: String
    public let fixed: String
    public let automatic: Bool
    public let field: Field
    /// Where the fixed word is in the field's text. Nil once an edit touched it.
    public fileprivate(set) var location: Int?
    public fileprivate(set) var state: State = .applied
    /// The change in length this fix makes, until that change has been seen coming back as an edit.
    fileprivate var ownDelta: Int

    /// How far from `location` the word may have moved and still count as the same word.
    private static var nearby: Int { 8 }

    /// Where the fixed word is in `text` now: at its place or, after changes Typefix did not see, close by or
    /// the only one in the text. Nil when an edit touched the word or its place cannot be told, because changing
    /// some other "the" back would add a typo.
    public func place(in text: String) -> NSRange? {
        guard let location else { return nil }
        let found = occurrences(in: text)
        if found.contains(location) { return range(at: location) }
        let close = found.filter { abs($0 - location) <= Self.nearby }
        if let best = close.min(by: { abs($0 - location) < abs($1 - location) }) { return range(at: best) }
        return found.count == 1 ? range(at: found[0]) : nil
    }

    private func range(at location: Int) -> NSRange {
        NSRange(location: location, length: (fixed as NSString).length)
    }

    /// Whole-word occurrences of the fixed word. Curly and straight apostrophes count as the same.
    private func occurrences(in text: String) -> [Int] {
        let ns = text.replacingOccurrences(of: "\u{2019}", with: "'") as NSString
        let word = fixed.replacingOccurrences(of: "\u{2019}", with: "'")
        let length = (word as NSString).length
        guard length > 0 else { return [] }
        var found: [Int] = []
        var from = 0
        while from < ns.length {
            let r = ns.range(of: word, options: .literal, range: NSRange(location: from, length: ns.length - from))
            guard r.location != NSNotFound else { break }
            let before = r.location > 0 && Self.isWordCharacter(ns.character(at: r.location - 1))
            let after = r.location + length < ns.length && Self.isWordCharacter(ns.character(at: r.location + length))
            if !before && !after { found.append(r.location) }
            from = r.location + 1
        }
        return found
    }

    private static func isWordCharacter(_ unit: unichar) -> Bool {
        guard let scalar = UnicodeScalar(unit) else { return true }  // half of a pair: an emoji or a rare letter
        return CharacterSet.alphanumerics.contains(scalar)
    }
}

/// The fixes made since Typefix started, newest first. Kept in memory only, so what the user typed is never
/// written to disk.
public struct FixHistory<Field: Equatable> {
    public static var limit: Int { 30 }

    public private(set) var records: [FixRecord<Field>] = []

    public init() {}

    public mutating func add(id: String = UUID().uuidString, original: String, fixed: String, automatic: Bool,
                             field: Field, location: Int) {
        let delta = (fixed as NSString).length - (original as NSString).length
        records.insert(FixRecord(id: id, original: original, fixed: fixed, automatic: automatic, field: field,
                                 location: location, ownDelta: delta), at: 0)
        if records.count > Self.limit { records.removeLast(records.count - Self.limit) }
    }

    public func record(_ id: String) -> FixRecord<Field>? { records.first { $0.id == id } }

    /// The newest fix in this field that can still be changed back.
    public func latestUndoable(in field: Field) -> FixRecord<Field>? {
        records.first { $0.field == field && $0.state == .applied }
    }

    public mutating func setState(_ state: FixRecord<Field>.State, of id: String) {
        guard let i = records.firstIndex(where: { $0.id == id }) else { return }
        records[i].state = state
    }

    public mutating func clear() { records.removeAll() }

    /// The field's text changed by `delta` characters and the caret is now at `caret`: keeps each fix's place.
    public mutating func textChanged(in field: Field, caret: Int, delta: Int) {
        guard delta != 0 else { return }
        let start = delta > 0 ? caret - delta : caret
        let end = delta > 0 ? caret : caret - delta
        for i in records.indices where records[i].field == field {
            guard let location = records[i].location else { continue }
            let stop = location + (records[i].fixed as NSString).length
            if (delta > 0 ? start : end) <= location {
                records[i].location = location + delta
            } else if start >= stop {
                continue
            } else if records[i].ownDelta == delta {
                records[i].ownDelta = 0  // the fix itself arriving, not the user editing the word
            } else {
                records[i].location = nil
            }
        }
    }
}

extension Array where Element == Finding {
    /// The finding the fix shortcut acts on: the closest one behind the caret, since that is the word just
    /// typed, or else the first one after it. Only findings with a suggestion count.
    public func nearest(toCaret caret: Int) -> Finding? {
        let fixable = filter { !$0.suggestions.isEmpty }
        let behind = fixable.filter { $0.range.location + $0.range.length <= caret }
        if let closest = behind.max(by: { $0.range.location < $1.range.location }) { return closest }
        return fixable.min { $0.range.location < $1.range.location }
    }
}
