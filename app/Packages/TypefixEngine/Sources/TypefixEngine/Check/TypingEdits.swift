import CoreGraphics
import Foundation

/// A fix for a word just behind the caret, made the way the user would make it: delete back to the word, then
/// type the fix and whatever was typed after the word. Nothing is selected and the caret never leaves the place
/// where the user is typing, so it works the same in every app that takes typed keys, and is over in a few
/// milliseconds. Used in apps that ignore Accessibility writes (Electron and Chromium apps, Word).
public struct RetypePlan: Equatable, Sendable {
    /// Backspaces to send: the word and everything typed after it.
    public let deletes: Int
    /// Then typed: the fix and what followed the word.
    public let text: String

    /// The most that may stand between the word and the caret: it is deleted and typed again.
    public static let maxTail = 12

    /// What may be typed again after the fix. No new line or tab (in a chat a new line sends the message, a tab
    /// moves on to the next field), and nothing that opens an app's own picker or command ("@", "#", ":", "/").
    static let tailCharacters = CharacterSet.letters.union(.decimalDigits)
        .union(CharacterSet(charactersIn: " .,;!?'\"-()\u{00A0}\u{2019}\u{2018}\u{201C}\u{201D}"))

    /// `word` is where the typo stands in the field and `expected` the typo; `caret` is the caret (nothing
    /// selected) and `typed` the field's text from the word's start up to the caret, read just now. Nil when the
    /// word is not right behind the caret, the text is not what was expected, or some of it cannot be deleted
    /// one key per character.
    public static func make(word: NSRange, expected: String, replacement: String, caret: Int, typed: String) -> RetypePlan? {
        let end = NSMaxRange(word)
        guard word.length > 0, caret >= end, caret - end <= maxTail, !replacement.isEmpty else { return nil }
        let ns = typed as NSString
        guard ns.length == caret - word.location else { return nil }
        guard normalised(ns.substring(to: word.length)) == normalised(expected) else { return nil }
        // one backspace takes one character: only characters that are one UTF-16 unit, never a new line
        guard typed.allSatisfy({ $0.utf16.count == 1 && !$0.isNewline }) else { return nil }
        let tail = ns.substring(from: word.length)
        guard tail.unicodeScalars.allSatisfy({ tailCharacters.contains($0) }) else { return nil }
        guard !replacement.contains(where: { $0.isNewline || $0 == "\t" }) else { return nil }
        return RetypePlan(deletes: ns.length, text: replacement + tail)
    }

    /// True when `found` (read from the field where the fix was typed) is the fix and its tail. An app may
    /// change what is typed as it goes (curly quotes, a capital after a full stop), so the tail is compared
    /// loosely.
    public func landed(as found: String, replacement: String) -> Bool {
        let a = Self.normalised(found), b = Self.normalised(text)
        let fix = Self.normalised(replacement)
        guard a.hasPrefix(fix), (a as NSString).length == (b as NSString).length else { return false }
        return a.lowercased() == b.lowercased()
    }

    static func normalised(_ s: String) -> String {
        s.replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }
}

/// Stretches of a field's text that move along as the text around them is edited: here, text that was pasted
/// in. What is typed inside a stretch is not part of it, so the stretch splits around it.
public struct TextSpans: Equatable, Sendable {
    public private(set) var ranges: [NSRange] = []
    /// Only the newest are kept.
    public static let limit = 40

    public init() {}

    public mutating func add(_ range: NSRange) {
        guard range.length > 0 else { return }
        var merged = range
        ranges.removeAll { r in
            guard r.location <= NSMaxRange(merged), merged.location <= NSMaxRange(r) else { return false }
            merged = NSUnionRange(merged, r)
            return true
        }
        ranges.append(merged)
        ranges.sort { $0.location < $1.location }
        if ranges.count > Self.limit { ranges.removeFirst(ranges.count - Self.limit) }
    }

    /// Follows one edit: `delta` characters put in at `start` (positive), or the `-delta` characters from
    /// `start` on taken out (negative).
    public mutating func edit(at start: Int, delta: Int) {
        guard delta != 0, !ranges.isEmpty else { return }
        var out: [NSRange] = []
        if delta > 0 {
            for r in ranges {
                if start <= r.location {
                    out.append(NSRange(location: r.location + delta, length: r.length))
                } else if start < NSMaxRange(r) {
                    out.append(NSRange(location: r.location, length: start - r.location))
                    out.append(NSRange(location: start + delta, length: NSMaxRange(r) - start))
                } else {
                    out.append(r)
                }
            }
        } else {
            let cut = NSRange(location: start, length: -delta)
            for r in ranges {
                if NSMaxRange(r) <= cut.location {
                    out.append(r)
                } else if r.location >= NSMaxRange(cut) {
                    out.append(NSRange(location: r.location + delta, length: r.length))
                } else {
                    let left = r.length - NSIntersectionRange(r, cut).length
                    if left > 0 { out.append(NSRange(location: min(r.location, cut.location), length: left)) }
                }
            }
        }
        ranges = out
    }

    public func intersects(_ range: NSRange) -> Bool {
        ranges.contains { NSIntersectionRange($0, range).length > 0 }
    }

    public mutating func removeAll() { ranges.removeAll() }
}

/// Telling a word's box from a box that is not one. Asked where a word is, some apps answer with the box of the
/// whole line, a paragraph, or two lines when the word wraps; drawn as is, that puts a line under whole
/// sentences.
public enum WordRects {
    /// The height of one line of text among these boxes: the low quarter, so a few boxes that span lines do not
    /// set it. With fewer than three boxes, `known`: the line height found before in the same field.
    public static func lineHeight(_ rects: [CGRect], known: CGFloat?) -> CGFloat? {
        let heights = rects.map(\.height).filter { $0 > 2 }.sorted()
        guard heights.count >= 3 else { return known }
        return heights[heights.count / 4]
    }

    /// True when `rect` can be the box of `length` characters on one line.
    public static func plausible(_ rect: CGRect, length: Int, lineHeight: CGFloat?) -> Bool {
        guard rect.width > 0.5, rect.height > 2, rect.height < 160 else { return false }
        if let lineHeight, rect.height > lineHeight * 1.85 { return false }
        // no character is much wider than its line is tall
        let em = min(rect.height, lineHeight ?? rect.height)
        return rect.width <= CGFloat(max(length, 1)) * em * 1.1 + em * 1.5
    }
}

/// Following words through an edit of the field.
public enum EditShift {
    /// Where `range` is after an edit: `delta` characters put in from `start` to `end` (delta > 0), or the text
    /// from `start` to `end` taken out (delta < 0). Nil when the edit touched the word: typed right after it or
    /// inside it, or took out part of it or the space before it.
    public static func follow(_ range: NSRange, start: Int, end: Int, delta: Int) -> NSRange? {
        if NSMaxRange(range) < start { return range }
        if range.location > (delta > 0 ? start : end) { return NSRange(location: range.location + delta, length: range.length) }
        return nil
    }
}

/// Telling where a field's text changed between two readings.
public enum TextChange {
    /// Where two readings first differ, in the field's text, or nil when they agree. Each reading is a stretch
    /// of the field starting at its offset. `lengthChanged`: the field's length differs between the readings,
    /// so the text changed somewhere even if the two stretches agree where they overlap.
    public static func first(old: (Int, NSString), new: (Int, NSString), lengthChanged: Bool) -> Int? {
        let (ao, a) = old, (bo, b) = new
        let lo = max(ao, bo), hi = min(ao + a.length, bo + b.length)
        var i = lo
        while i < hi {
            if a.character(at: i - ao) != b.character(at: i - bo) { return i }
            i += 1
        }
        if ao == bo { return a.length == b.length && !lengthChanged ? nil : hi }
        return lengthChanged ? max(hi, lo) : nil
    }
}
