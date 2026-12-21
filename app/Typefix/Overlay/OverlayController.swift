import Cocoa
import QuartzCore
import TypefixEngine

/// Draws the underlines in transparent, click-through windows that float just above normal windows,
/// one per screen. Underlines draw in from left to right, glide when text moves, and wipe away when fixed.
@MainActor
final class OverlayController {
    private var windows: [OverlayWindow] = []
    private var items: [String: UnderlineItem] = [:]
    private(set) var findings: [Finding] = []
    private var hovered: String?
    private var markItems: [String: MarkItem] = [:]
    private(set) var marks: [AutoMark] = []

    init() {
        rebuildWindows()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildWindows() }
        }
    }

    private func rebuildWindows() {
        ScreenGeometry.update()
        windows.forEach { $0.orderOut(nil) }
        items.values.forEach { $0.removeImmediately() }
        items.removeAll()
        markItems.values.forEach { $0.removeImmediately() }
        markItems.removeAll()
        marks.removeAll()
        windows = NSScreen.screens.map { OverlayWindow(screen: $0) }
        windows.forEach { $0.orderFrontRegardless() }
        let old = findings
        findings = []
        update(old, clip: nil, animated: false)
    }

    /// Shows exactly `newFindings`: new ones draw in, known ones move, missing ones fade out.
    func update(_ newFindings: [Finding], clip: CGRect?, animated: Bool = true) {
        let visible = newFindings.filter { f in
            f.rect.width > 0 && (clip.map { $0.insetBy(dx: -2, dy: -2).intersects(f.rect) } ?? true)
        }
        let ids = Set(visible.map(\.id))
        for (id, item) in items where !ids.contains(id) {
            item.remove(animated: animated)
            items.removeValue(forKey: id)
        }
        for f in visible {
            guard let window = window(for: f.rect) else { continue }
            if let item = items[f.id], item.window === window {
                item.move(to: f.rect, flag: f.flag)
                item.reveal()
            } else {
                items[f.id]?.removeImmediately()
                items[f.id] = UnderlineItem(in: window, rect: f.rect, flag: f.flag, drawIn: animated)
            }
        }
        findings = visible
        if let h = hovered, items[h] == nil { hovered = nil }
    }

    func clear(animated: Bool = true) {
        items.values.forEach { $0.remove(animated: animated) }
        items.removeAll()
        findings = []
        hovered = nil
        markItems.values.forEach { $0.remove(animated: animated) }
        markItems.removeAll()
        marks = []
    }

    /// Scrolling: fade out at once, the next update fades them back in place.
    func hideForScroll() {
        items.values.forEach { $0.conceal() }
        markItems.values.forEach { $0.conceal() }
    }

    // MARK: auto mode

    /// A typo was fixed automatically: its red line fades, a soft highlight morphs from the typo's width to
    /// the fix's, the typo floats away above it, and a thin blue line stays under the fix until it is
    /// hovered (to undo) or expires.
    func autoFixed(findingID: String, from old: CGRect, mark: AutoMark) {
        if let item = items.removeValue(forKey: findingID) { item.remove(animated: true) }
        findings.removeAll { $0.id == findingID }
        if hovered == findingID { hovered = nil }
        // a word Typefix could not find on screen is fixed without the animation
        guard mark.rect.width > 0, let window = window(for: mark.rect) else { return }
        MorphEffect.play(in: window, from: old.width > 0 ? old : mark.rect, to: mark.rect, original: mark.original)
        markItems[mark.id]?.removeImmediately()
        markItems[mark.id] = MarkItem(in: window, rect: mark.rect, delay: 0.35)
        marks.removeAll { $0.id == mark.id }
        marks.append(mark)
    }

    /// New positions for the marks (text moved); marks left out are removed.
    func updateMarks(_ list: [AutoMark], animated: Bool = true) {
        let ids = Set(list.map(\.id))
        for (id, item) in markItems where !ids.contains(id) {
            item.remove(animated: animated)
            markItems.removeValue(forKey: id)
        }
        for m in list {
            guard m.rect.width > 0, let window = window(for: m.rect) else {
                markItems[m.id]?.conceal()
                continue
            }
            if let item = markItems[m.id], item.window === window {
                item.move(to: m.rect)
                item.reveal()
            } else {
                markItems[m.id]?.removeImmediately()
                markItems[m.id] = MarkItem(in: window, rect: m.rect, delay: 0)
            }
        }
        marks = list
    }

    func removeMark(_ id: String) {
        markItems.removeValue(forKey: id)?.remove(animated: true)
        marks.removeAll { $0.id == id }
    }

    func mark(at point: CGPoint) -> AutoMark? {
        marks.first { $0.rect.width > 0 && $0.rect.insetBy(dx: -2, dy: -3).contains(point) }
    }

    func setMarkHover(_ id: String?) {
        for (key, item) in markItems { item.setHighlighted(key == id) }
    }

    func markFixed(_ id: String) {
        items[id]?.wipe()
        items.removeValue(forKey: id)
        findings.removeAll { $0.id == id }
        if hovered == id { hovered = nil }
    }

    func remove(word: String) {
        for f in findings where f.word.lowercased() == word.lowercased() {
            items[f.id]?.remove(animated: true)
            items.removeValue(forKey: f.id)
        }
        findings.removeAll { $0.word.lowercased() == word.lowercased() }
    }

    func setHover(_ id: String?) {
        guard id != hovered else { return }
        if let h = hovered { items[h]?.setHighlighted(false) }
        hovered = id
        if let id { items[id]?.setHighlighted(true) }
    }

    func finding(at point: CGPoint) -> Finding? {
        findings.first { $0.rect.insetBy(dx: -2, dy: -3).contains(point) }
    }

    private func window(for rect: CGRect) -> OverlayWindow? {
        let mid = CGPoint(x: rect.midX, y: rect.midY)
        return windows.first { $0.frame.contains(mid) } ?? windows.first
    }
}

final class OverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        // just above normal windows, below floating panels, menus and the Dock
        level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        view.layer = CALayer()
        view.layer?.contentsScale = screen.backingScaleFactor
        contentView = view
        setFrame(screen.frame, display: false)
    }

    var rootLayer: CALayer { contentView!.layer! }
    var scale: CGFloat { screen?.backingScaleFactor ?? 2 }

    /// Screen rect to this window's layer coordinates.
    func local(_ rect: CGRect) -> CGRect { rect.offsetBy(dx: -frame.minX, dy: -frame.minY) }
}

/// One underline: a soft wave (red for spelling, amber for "did you mean"), plus a highlight on hover.
@MainActor
final class UnderlineItem {
    let window: OverlayWindow
    private let container = CALayer()
    private let line = CAShapeLayer()
    private let highlight = CALayer()
    private var rect: CGRect
    private var flag: Flag

    static let ease = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)

    init(in window: OverlayWindow, rect: CGRect, flag: Flag, drawIn: Bool) {
        self.window = window
        self.rect = rect
        self.flag = flag
        let scale = window.scale
        container.contentsScale = scale
        highlight.contentsScale = scale
        highlight.cornerRadius = 5
        highlight.cornerCurve = .continuous
        highlight.opacity = 0
        line.contentsScale = scale
        line.fillColor = nil
        line.lineCap = .round
        line.lineJoin = .round
        line.shadowOpacity = 0.35
        line.shadowRadius = 1.5
        line.shadowOffset = .zero
        container.addSublayer(highlight)
        container.addSublayer(line)
        window.rootLayer.addSublayer(container)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layout()
        CATransaction.commit()
        if drawIn {
            let draw = CABasicAnimation(keyPath: "strokeEnd")
            draw.fromValue = 0; draw.toValue = 1
            draw.duration = 0.42
            draw.timingFunction = Self.ease
            line.add(draw, forKey: "draw")
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0; fade.toValue = 1
            fade.duration = 0.2
            container.add(fade, forKey: "fade")
        }
    }

    private var color: NSColor {
        switch flag {
        case .unknown: Mark.nsTypo
        case .suspicious: Mark.nsWrongWord
        case .grammar: Mark.nsGrammar
        }
    }

    private func layout() {
        let r = window.local(rect)
        container.frame = r.insetBy(dx: -4, dy: -6)
        let inner = CGRect(x: 4, y: 6, width: r.width, height: r.height)
        highlight.frame = inner.insetBy(dx: -2.5, dy: -1)
        highlight.backgroundColor = color.layerColor(0.14, in: window)
        line.frame = container.bounds
        line.path = Self.wave(from: inner.minX + 0.5, to: inner.maxX - 0.5, y: inner.minY + 0.3, dotted: flag == .suspicious)
        line.strokeColor = color.layerColor(0.95, in: window)
        line.shadowColor = color.layerColor(in: window)
        line.lineWidth = flag == .suspicious ? 1.9 : flag == .grammar ? 1.7 : 1.5
        line.lineDashPattern = flag == .suspicious ? [0.01, 3.4] : nil
    }

    /// A smooth sine-like wave; "dotted" is a straight row of round dots.
    static func wave(from x0: CGFloat, to x1: CGFloat, y: CGFloat, dotted: Bool) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: x0, y: y))
        if dotted {
            path.addLine(to: CGPoint(x: max(x0, x1), y: y))
            return path
        }
        let half: CGFloat = 2.35, amp: CGFloat = 0.95
        var x = x0
        var up = true
        while x < x1 {
            let next = min(x + half, x1)
            let k = (next - x) / half
            path.addQuadCurve(to: CGPoint(x: next, y: y),
                              control: CGPoint(x: (x + next) / 2, y: y + (up ? amp : -amp) * 2 * k))
            x = next
            up.toggle()
        }
        return path
    }

    func move(to newRect: CGRect, flag newFlag: Flag) {
        guard newRect != rect || newFlag != flag else { return }
        let sameSize = abs(newRect.width - rect.width) < 0.5 && newFlag == flag
        rect = newRect
        flag = newFlag
        CATransaction.begin()
        // glide a short distance (text shifting while typing), jump far ones (scroll, window move)
        CATransaction.setDisableActions(!sameSize)
        CATransaction.setAnimationDuration(0.12)
        CATransaction.setAnimationTimingFunction(Self.ease)
        layout()
        CATransaction.commit()
    }

    func setHighlighted(_ on: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(on ? 0.16 : 0.24)
        highlight.opacity = on ? 1 : 0
        line.lineWidth = (flag == .suspicious ? 1.9 : flag == .grammar ? 1.7 : 1.5) + (on ? 0.4 : 0)
        CATransaction.commit()
    }

    func conceal() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08)
        container.opacity = 0
        CATransaction.commit()
    }

    func reveal() {
        guard container.opacity < 1 else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.18)
        container.opacity = 1
        CATransaction.commit()
    }

    func remove(animated: Bool) {
        guard animated else { removeImmediately(); return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        CATransaction.setCompletionBlock { [container] in container.removeFromSuperlayer() }
        container.opacity = 0
        container.transform = CATransform3DMakeTranslation(0, -1.5, 0)
        CATransaction.commit()
    }

    /// Fixed: the line turns green and wipes away to the right.
    func wipe() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.12)
        line.strokeColor = NSColor.systemGreen.cgColor
        line.shadowColor = NSColor.systemGreen.cgColor
        highlight.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.16).cgColor
        CATransaction.commit()
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.45)
        CATransaction.setAnimationTimingFunction(Self.ease)
        CATransaction.setCompletionBlock { [container] in container.removeFromSuperlayer() }
        line.strokeStart = 1
        highlight.opacity = 0
        container.opacity = 0
        CATransaction.commit()
    }

    func removeImmediately() { container.removeFromSuperlayer() }
}

/// A typo Typefix fixed by itself, kept so it can be undone.
struct AutoMark: Identifiable, Equatable {
    let id: String
    var range: NSRange          // the fix, in the field's full text
    let original: String
    let fixed: String
    var rect: CGRect            // AppKit screen coordinates
    let element: AXUIElement
    let created: Date

    static func == (a: AutoMark, b: AutoMark) -> Bool { a.id == b.id && a.range == b.range && a.rect == b.rect }
}

/// The thin blue line under an automatically fixed word. Its colour is Typefix's own, not the accent colour
/// chosen in System Settings, so a fixed word looks the same on every Mac.
@MainActor
final class MarkItem {
    let window: OverlayWindow
    private let container = CALayer()
    private let line = CAShapeLayer()
    private let highlight = CALayer()
    private var rect: CGRect

    init(in window: OverlayWindow, rect: CGRect, delay: Double) {
        self.window = window
        self.rect = rect
        let scale = window.scale
        let blue = Mark.nsFixed
        container.contentsScale = scale
        highlight.contentsScale = scale
        highlight.cornerRadius = 5
        highlight.cornerCurve = .continuous
        highlight.backgroundColor = blue.layerColor(0.14, in: window)
        highlight.opacity = 0
        line.contentsScale = scale
        line.fillColor = nil
        line.lineCap = .round
        line.strokeColor = blue.layerColor(0.9, in: window)
        line.lineWidth = 1.6
        container.addSublayer(highlight)
        container.addSublayer(line)
        window.rootLayer.addSublayer(container)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layout()
        CATransaction.commit()
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.beginTime = CACurrentMediaTime() + delay
        draw.duration = 0.45
        draw.timingFunction = UnderlineItem.ease
        draw.fillMode = .backwards
        line.add(draw, forKey: "draw")
    }

    private func layout() {
        let r = window.local(rect)
        container.frame = r.insetBy(dx: -4, dy: -6)
        let inner = CGRect(x: 4, y: 6, width: r.width, height: r.height)
        highlight.frame = inner.insetBy(dx: -2.5, dy: -1)
        line.frame = container.bounds
        let path = CGMutablePath()
        path.move(to: CGPoint(x: inner.minX + 0.5, y: inner.minY + 0.3))
        path.addLine(to: CGPoint(x: inner.maxX - 0.5, y: inner.minY + 0.3))
        line.path = path
    }

    func move(to newRect: CGRect) {
        guard newRect != rect else { return }
        let sameSize = abs(newRect.width - rect.width) < 0.5
        rect = newRect
        CATransaction.begin()
        CATransaction.setDisableActions(!sameSize)
        CATransaction.setAnimationDuration(0.12)
        CATransaction.setAnimationTimingFunction(UnderlineItem.ease)
        layout()
        CATransaction.commit()
    }

    func setHighlighted(_ on: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(on ? 0.16 : 0.24)
        highlight.opacity = on ? 1 : 0
        line.lineWidth = on ? 2 : 1.6
        CATransaction.commit()
    }

    func conceal() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.08)
        container.opacity = 0
        CATransaction.commit()
    }

    func reveal() {
        guard container.opacity < 1 else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.18)
        container.opacity = 1
        CATransaction.commit()
    }

    func remove(animated: Bool) {
        guard animated else { removeImmediately(); return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.35)
        CATransaction.setCompletionBlock { [container] in container.removeFromSuperlayer() }
        container.opacity = 0
        CATransaction.commit()
    }

    func removeImmediately() { container.removeFromSuperlayer() }
}

/// The one-off animation that shows an automatic fix happening.
@MainActor
enum MorphEffect {
    static func play(in window: OverlayWindow, from old: CGRect, to new: CGRect, original: String) {
        let root = window.rootLayer
        let scale = window.scale
        let a = window.local(old).insetBy(dx: -2.5, dy: -1)
        let b = window.local(new).insetBy(dx: -2.5, dy: -1)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // 1. a soft blue highlight that springs from the typo's box to the fix's box, then fades
        let glow = CALayer()
        glow.contentsScale = scale
        glow.cornerRadius = 5
        glow.cornerCurve = .continuous
        glow.backgroundColor = Mark.nsFixed.layerColor(0.24, in: window)
        glow.frame = b
        glow.opacity = 0
        root.addSublayer(glow)
        let moves: [(String, NSValue, NSValue)] = [
            ("bounds", NSValue(rect: CGRect(origin: .zero, size: a.size)), NSValue(rect: CGRect(origin: .zero, size: b.size))),
            ("position", NSValue(point: CGPoint(x: a.midX, y: a.midY)), NSValue(point: CGPoint(x: b.midX, y: b.midY))),
        ]
        for (key, from, to) in moves {
            let spring = CASpringAnimation(keyPath: key)
            spring.fromValue = from
            spring.toValue = to
            spring.mass = 1
            spring.stiffness = 320
            spring.damping = 22
            spring.duration = spring.settlingDuration
            glow.add(spring, forKey: key)
        }
        let glowFade = CAKeyframeAnimation(keyPath: "opacity")
        glowFade.values = [0, 1, 1, 0]
        glowFade.keyTimes = [0, 0.1, 0.5, 1]
        glowFade.duration = 1.2
        glow.add(glowFade, forKey: "fade")

        // 2. the typo, struck through in a small pill, floats up from the word and fades
        var ghost: CALayer?
        if let (image, size) = pill(original, scale: scale) {
            let g = CALayer()
            g.contentsScale = scale
            g.contents = image
            g.frame = CGRect(x: b.minX, y: b.maxY + 3, width: size.width, height: size.height)
            g.opacity = 0
            root.addSublayer(g)
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]
            fade.keyTimes = [0, 0.12, 0.6, 1]
            fade.duration = 1.6
            let rise = CABasicAnimation(keyPath: "position.y")
            rise.fromValue = g.position.y - 3
            rise.toValue = g.position.y + 6
            rise.duration = 1.6
            rise.timingFunction = CAMediaTimingFunction(name: .easeOut)
            let blur = CABasicAnimation(keyPath: "transform.scale")
            blur.fromValue = 0.9
            blur.toValue = 1
            blur.duration = 0.35
            blur.timingFunction = UnderlineItem.ease
            g.add(fade, forKey: "fade")
            g.add(rise, forKey: "rise")
            g.add(blur, forKey: "grow")
            ghost = g
        }
        CATransaction.commit()

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) {
            glow.removeFromSuperlayer()
            ghost?.removeFromSuperlayer()
        }
    }

    /// The typo drawn struck through on a small rounded label, in the system's light or dark look.
    private static func pill(_ text: String, scale: CGFloat) -> (CGImage, CGSize)? {
        var result: (CGImage, CGSize)?
        NSApp.effectiveAppearance.performAsCurrentDrawingAppearance {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .strikethroughColor: Mark.nsTypo.withAlphaComponent(0.75),
            ]
            let s = NSAttributedString(string: text, attributes: attrs)
            let t = s.size()
            let size = CGSize(width: ceil(t.width) + 14, height: ceil(t.height) + 4)
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                             pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0) else { return }
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            let r = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: 0.5)
            let path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
            NSColor.windowBackgroundColor.withAlphaComponent(0.94).setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.lineWidth = 0.5
            path.stroke()
            s.draw(at: CGPoint(x: 7, y: 2))
            NSGraphicsContext.restoreGraphicsState()
            if let cg = rep.cgImage { result = (cg, size) }
        }
        return result
    }
}
