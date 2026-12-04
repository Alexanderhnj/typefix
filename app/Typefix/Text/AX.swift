import ApplicationServices
import Cocoa

/// Small, typed helpers over the Accessibility C API. Every call here may block for up to the messaging
/// timeout if the other app is busy, so they only run on `TextMonitor`'s background queue.
enum AX {
    private static let ownPID = getpid()
    /// How long a call waits for another app. Each element has its own: without this, one busy app holds the
    /// queue for the system's default of six seconds per call.
    static let messagingTimeout: Float = 0.25

    /// AX calls into our own windows (the onboarding demo field) run in-process and touch AppKit
    /// directly, so they must happen on the main thread. Calls into other apps run where they are.
    static func run<T>(_ element: AXUIElement, _ body: () -> T) -> T {
        if Thread.isMainThread { return body() }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid == ownPID else { return body() }
        return DispatchQueue.main.sync(execute: body)
    }

    private static func copy(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        run(element) {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
    }

    private static func copy(_ element: AXUIElement, _ name: String, _ param: CFTypeRef) -> CFTypeRef? {
        run(element) {
            var value: CFTypeRef?
            return AXUIElementCopyParameterizedAttributeValue(element, name as CFString, param, &value) == .success
                ? value : nil
        }
    }

    static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        copy(element, name) as? T
    }

    static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = copy(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let found = value as! AXUIElement
        AXUIElementSetMessagingTimeout(found, messagingTimeout)
        return found
    }

    static func range(_ element: AXUIElement, _ name: String) -> NSRange? {
        guard let value = copy(element, name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var r = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &r) else { return nil }
        return NSRange(location: r.location, length: r.length)
    }

    static func point(_ element: AXUIElement, _ name: String) -> CGPoint? {
        guard let value = copy(element, name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &p) ? p : nil
    }

    static func size(_ element: AXUIElement, _ name: String) -> CGSize? {
        guard let value = copy(element, name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &s) ? s : nil
    }

    /// Frame in Accessibility coordinates (origin at the top-left of the main screen, y down).
    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let p = point(element, kAXPositionAttribute), let s = size(element, kAXSizeAttribute) else { return nil }
        return CGRect(origin: p, size: s)
    }

    static func string(_ element: AXUIElement, in range: NSRange) -> String? {
        var cf = CFRange(location: range.location, length: range.length)
        guard let param = AXValueCreate(.cfRange, &cf) else { return nil }
        if let s = copy(element, kAXStringForRangeParameterizedAttribute, param) as? String { return s }
        guard let markers = markerRange(element, range) else { return nil }
        return copy(element, "AXStringForTextMarkerRange", markers) as? String
    }

    /// Screen rectangle of a character range, in Accessibility coordinates.
    static func bounds(_ element: AXUIElement, for range: NSRange) -> CGRect? {
        if let r = plainBounds(element, range), r.width > 0 || r.height > 0 { return r }
        // Text markers. Chromium counts them from the start of the page, not the field, so only trust
        // them when they point at the same text as the plain range.
        guard let markers = markerRange(element, range),
              let r = rect(copy(element, "AXBoundsForTextMarkerRange", markers)) else { return nil }
        if let plain = plainString(element, range),
           let marked = copy(element, "AXStringForTextMarkerRange", markers) as? String, plain != marked { return nil }
        return r
    }

    static func plainBounds(_ element: AXUIElement, _ range: NSRange) -> CGRect? {
        var cf = CFRange(location: range.location, length: range.length)
        guard let param = AXValueCreate(.cfRange, &cf) else { return nil }
        return rect(copy(element, kAXBoundsForRangeParameterizedAttribute, param))
    }

    private static func plainString(_ element: AXUIElement, _ range: NSRange) -> String? {
        var cf = CFRange(location: range.location, length: range.length)
        guard let param = AXValueCreate(.cfRange, &cf) else { return nil }
        return copy(element, kAXStringForRangeParameterizedAttribute, param) as? String
    }

    private static func rect(_ value: CFTypeRef?) -> CGRect? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        return AXValueGetValue(value as! AXValue, .cgRect, &rect) ? rect : nil
    }

    /// The field's text as the pieces of static text it is drawn from. Chromium and Electron editors
    /// (the Claude app, Chrome pages) report no geometry on the field itself, only on these pieces.
    struct TextRuns {
        private struct Run { let element: AXUIElement; let start: Int; let text: String
            var length: Int { (text as NSString).length } }
        private let runs: [Run]

        /// Walks the field's children in order and finds each piece's place in the field's text.
        init?(_ field: AXUIElement, maxNodes: Int = 300) {
            guard let value: String = AX.attribute(field, kAXValueAttribute), !value.isEmpty else { return nil }
            let text = value as NSString
            var found: [Run] = []
            var cursor = 0, visited = 0
            func walk(_ node: AXUIElement, _ depth: Int) {
                guard depth < 12 else { return }
                for child in (AX.attribute(node, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
                    visited += 1
                    guard visited <= maxNodes else { return }
                    AXUIElementSetMessagingTimeout(child, AX.messagingTimeout)
                    guard (AX.attribute(child, kAXRoleAttribute) as String?) == kAXStaticTextRole else {
                        walk(child, depth + 1); continue
                    }
                    guard let piece: String = AX.attribute(child, kAXValueAttribute), !piece.isEmpty else { continue }
                    let at = text.range(of: piece, options: .literal,
                                        range: NSRange(location: cursor, length: text.length - cursor))
                    guard at.location != NSNotFound else { continue }
                    found.append(Run(element: child, start: at.location, text: piece))
                    cursor = at.location + at.length
                }
            }
            walk(field, 0)
            guard !found.isEmpty else { return nil }
            runs = found
        }

        /// Screen rectangle of a range of the field's text, in Accessibility coordinates, and the piece it starts in.
        func locate(_ range: NSRange) -> (CGRect, AXUIElement)? {
            var union: CGRect?
            var anchor: AXUIElement?
            for run in runs where run.start < range.location + range.length && range.location < run.start + run.length {
                let lo = max(range.location, run.start), hi = min(range.location + range.length, run.start + run.length)
                let local = NSRange(location: lo - run.start, length: hi - lo)
                guard let r = AX.plainBounds(run.element, local).flatMap({ $0.width > 0 ? $0 : nil })
                        ?? estimate(run, local) else { return nil }
                union = union.map { $0.union(r) } ?? r
                if anchor == nil { anchor = run.element }
            }
            guard let union, let anchor else { return nil }
            return (union, anchor)
        }

        /// No character geometry at all (Codex): work it out from the piece's frame.
        private func estimate(_ run: Run, _ local: NSRange) -> CGRect? {
            guard let frame = AX.frame(run.element) else { return nil }
            // Lines wrap at the paragraph's width when the piece starts the paragraph
            let paragraph = AX.element(run.element, kAXParentAttribute).flatMap { AX.frame($0) }
            let lineWidth = paragraph.flatMap { abs($0.minX - frame.minX) < 2 ? $0.width : nil }
            return TextEstimate.bounds(of: local, in: run.text, frame: frame, lineWidth: lineWidth)
        }
    }

    @discardableResult
    static func set(_ element: AXUIElement, _ name: String, _ value: CFTypeRef) -> Bool {
        run(element) { AXUIElementSetAttributeValue(element, name as CFString, value) == .success }
    }

    @discardableResult
    static func setRange(_ element: AXUIElement, _ name: String, _ range: NSRange) -> Bool {
        var cf = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &cf) else { return false }
        return set(element, name, value)
    }

    static func isSettable(_ element: AXUIElement, _ name: String) -> Bool {
        run(element) {
            var settable: DarwinBoolean = false
            return AXUIElementIsAttributeSettable(element, name as CFString, &settable) == .success && settable.boolValue
        }
    }

    static func pid(_ element: AXUIElement) -> pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(element, &pid) == .success ? pid : nil
    }

    // MARK: text through either plain ranges or WebKit text markers
    //
    // Most fields answer with plain character ranges. WebKit editors whose whole document is editable
    // (Mail's compose body) only expose the caret as a "text marker range", so selection, length and
    // writes fall back to markers, converted to and from plain indexes by the web area itself.

    /// The selection as a plain character range.
    static func selection(_ element: AXUIElement) -> NSRange? {
        if let r = range(element, kAXSelectedTextRangeAttribute) { return r }
        guard let value = copy(element, "AXSelectedTextMarkerRange"),
              CFGetTypeID(value) == AXTextMarkerRangeGetTypeID() else { return nil }
        let markers = value as! AXTextMarkerRange
        guard let a = index(element, AXTextMarkerRangeCopyStartMarker(markers)),
              let b = index(element, AXTextMarkerRangeCopyEndMarker(markers)) else { return nil }
        return NSRange(location: min(a, b), length: abs(b - a))
    }

    @discardableResult
    static func setSelection(_ element: AXUIElement, _ range: NSRange) -> Bool {
        if self.range(element, kAXSelectedTextRangeAttribute) != nil {
            return setRange(element, kAXSelectedTextRangeAttribute, range)
        }
        guard let markers = markerRange(element, range) else { return false }
        return set(element, "AXSelectedTextMarkerRange", markers)
    }

    /// Length of the field's text.
    static func characterCount(_ element: AXUIElement) -> Int? {
        if let n: Int = attribute(element, kAXNumberOfCharactersAttribute) { return n }
        guard let end = copy(element, "AXEndTextMarker"), CFGetTypeID(end) == AXTextMarkerGetTypeID() else { return nil }
        return index(element, end as! AXTextMarker)
    }

    /// True for fields that only speak text markers.
    static func usesMarkers(_ element: AXUIElement) -> Bool {
        range(element, kAXSelectedTextRangeAttribute) == nil && copy(element, "AXSelectedTextMarkerRange") != nil
    }

    static func markerRange(_ element: AXUIElement, _ range: NSRange) -> AXTextMarkerRange? {
        guard let a = marker(element, at: range.location),
              let b = marker(element, at: range.location + range.length) else { return nil }
        return AXTextMarkerRangeCreate(kCFAllocatorDefault, a, b)
    }

    /// Replaces a range the way assistive tools do in WebKit (one editing step, so the app's own Undo works).
    static func replaceWithTextOperation(_ element: AXUIElement, _ range: NSRange, _ text: String) -> Bool {
        guard let markers = markerRange(element, range) else { return false }
        let operation: [String: Any] = ["AXTextOperationMarkerRanges": [markers],
                                        "AXTextOperationType": "TextOperationReplace",
                                        "AXTextOperationReplacementString": text]
        return copy(element, "AXTextOperation", operation as CFDictionary) != nil
    }

    private static func index(_ element: AXUIElement, _ marker: AXTextMarker) -> Int? {
        (copy(element, "AXIndexForTextMarker", marker) as? NSNumber)?.intValue
    }

    private static func marker(_ element: AXUIElement, at index: Int) -> AXTextMarker? {
        guard let m = copy(element, "AXTextMarkerForIndex", index as CFNumber),
              CFGetTypeID(m) == AXTextMarkerGetTypeID() else { return nil }
        return (m as! AXTextMarker)
    }
}

/// The primary screen's height, readable from any thread (NSScreen is main-thread only).
enum ScreenGeometry {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var height: CGFloat = 0

    static var primaryHeight: CGFloat { lock.lock(); defer { lock.unlock() }; return height }

    /// Call on the main thread at launch and whenever screens change.
    static func update() {
        let h = NSScreen.screens.first?.frame.height ?? 0
        lock.lock(); height = h; lock.unlock()
    }
}

extension CGRect {
    /// Accessibility (top-left origin) to AppKit (bottom-left origin of the main screen) coordinates.
    var flippedToCocoa: CGRect {
        CGRect(x: minX, y: ScreenGeometry.primaryHeight - maxY, width: width, height: height)
    }
}
