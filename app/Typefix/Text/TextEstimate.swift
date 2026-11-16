import CoreText
import Foundation

/// Word rectangles worked out from where a piece of text sits, for apps that report each piece's frame but
/// no geometry for single characters (the Codex app). The piece is laid out in the system font, sized so it
/// fills the frame the app reports, and an answer is only given when that layout fits the frame.
enum TextEstimate {
    private static let reference: CGFloat = 13
    private static let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)

    /// `range` is within `text`; `frame` is the piece's frame (Accessibility coordinates). `lineWidth` is the
    /// width the piece's lines wrap at when the piece starts its paragraph; without it only one-line pieces work.
    static func bounds(of range: NSRange, in text: String, frame: CGRect, lineWidth: CGFloat?) -> CGRect? {
        guard range.length > 0, range.location >= 0, range.location + range.length <= (text as NSString).length,
              frame.width > 4, frame.height > 4 else { return nil }
        if let r = oneLine(range, text, frame) { return r }
        guard let lineWidth else { return nil }
        return wrapped(range, text, frame, lineWidth)
    }

    private static func font(_ size: CGFloat) -> CTFont { CTFontCreateUIFontForLanguage(.system, size, nil)! }

    private static func attributed(_ text: String, _ size: CGFloat) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [fontKey: font(size)])
    }

    /// Width without trailing spaces, and the height of one line's box.
    private static func measure(_ line: CTLine) -> (width: CGFloat, height: CGFloat) {
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        return (CGFloat(width) - CGFloat(CTLineGetTrailingWhitespaceWidth(line)), ascent + descent)
    }

    /// The whole piece on one line: scale the reference layout to the frame's width.
    private static func oneLine(_ range: NSRange, _ text: String, _ frame: CGRect) -> CGRect? {
        let line = CTLineCreateWithAttributedString(attributed(text, reference))
        let (width, height) = measure(line)
        guard width > 0 else { return nil }
        let scale = frame.width / width
        guard (9...30).contains(reference * scale), frame.height < height * scale * 1.6 else { return nil }
        let x0 = CTLineGetOffsetForStringIndex(line, range.location, nil)
        let x1 = CTLineGetOffsetForStringIndex(line, range.location + range.length, nil)
        return CGRect(x: frame.minX + x0 * scale, y: frame.minY, width: (x1 - x0) * scale, height: frame.height)
    }

    /// A piece over several lines: find the font size whose wrapping gives the frame's widest line.
    private static func wrapped(_ range: NSRange, _ text: String, _ frame: CGRect, _ lineWidth: CGFloat) -> CGRect? {
        guard lineWidth >= frame.width - 1 else { return nil }
        var best: (lines: [CTLine], box: CGFloat, error: CGFloat)?
        for step in 0...56 {
            let size = 10 + CGFloat(step) * 0.25
            let typesetter = CTTypesetterCreateWithAttributedString(attributed(text, size))
            var lines: [CTLine] = [], at = 0, widest: CGFloat = 0, box: CGFloat = 0
            let length = (text as NSString).length
            while at < length, lines.count < 40 {
                let count = CTTypesetterSuggestLineBreak(typesetter, at, Double(lineWidth))
                guard count > 0 else { break }
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: at, length: count))
                let m = measure(line)
                widest = max(widest, m.width); box = max(box, m.height)
                lines.append(line)
                at += count
            }
            guard lines.count >= 2 else { continue }
            let error = abs(widest - frame.width)
            if error < 2.5, error < best?.error ?? .infinity { best = (lines, box, error) }
        }
        guard let best else { return nil }
        let spacing = (frame.height - best.box) / CGFloat(best.lines.count - 1)
        guard spacing >= best.box * 0.9, spacing <= best.box * 2.5 else { return nil }
        for (i, line) in best.lines.enumerated() {
            let r = CTLineGetStringRange(line)
            guard range.location >= r.location, range.location < r.location + r.length else { continue }
            guard range.location + range.length <= r.location + r.length else { return nil }  // runs onto the next line
            let x0 = CTLineGetOffsetForStringIndex(line, range.location, nil)
            let x1 = CTLineGetOffsetForStringIndex(line, range.location + range.length, nil)
            return CGRect(x: frame.minX + x0, y: frame.minY + CGFloat(i) * spacing, width: x1 - x0, height: best.box)
        }
        return nil
    }
}
