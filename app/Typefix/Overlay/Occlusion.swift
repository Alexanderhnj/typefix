import ApplicationServices
import CoreGraphics
import Foundation

/// Tells whether a point of the target app's text is actually visible, or covered by another app's
/// window (a floating video, a chat bubble, a window dragged on top). Underlines on covered text are hidden.
final class Occlusion {
    private struct Win { let id: Int; let pid: pid_t; let layer: Int; let bounds: CGRect }
    private let windows: [Win]
    private let target: pid_t
    /// Floating windows found to let the target show through (invisible always-on-top panels).
    private var seeThrough: Set<Int> = []
    private var solid: Set<Int> = []

    /// Snapshot of the on-screen windows, front to back. Takes about a millisecond.
    init(target: pid_t) {
        self.target = target
        let own = getpid()
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        windows = info.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  let id = w[kCGWindowNumber as String] as? Int,
                  let layer = w[kCGWindowLayer as String] as? Int, layer >= 0, layer < 20,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.1,
                  let b = w[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: b as CFDictionary),
                  rect.width > 2, rect.height > 2 else { return nil }
            return Win(id: id, pid: pid, layer: layer, bounds: rect)
        }
    }

    /// `rect` is in Accessibility coordinates (top-left origin). Visible if the frontmost window under
    /// both ends of the word belongs to the target app.
    func isVisible(_ rect: CGRect) -> Bool {
        if target == getpid() { return true }  // our own demo field: our windows are not in the list
        for p in [CGPoint(x: rect.minX + 1, y: rect.midY), CGPoint(x: rect.maxX - 1, y: rect.midY)] {
            guard let top = windows.first(where: { $0.bounds.contains(p) }), top.pid != target else { continue }
            // a normal window of another app covers the text
            if top.layer == 0 { return false }
            // floating panels are often invisible (dictation and planner side panels): ask what is really there
            if !passesThrough(top, at: p) { return false }
        }
        return true
    }

    private func passesThrough(_ win: Win, at p: CGPoint) -> Bool {
        if seeThrough.contains(win.id) { return true }
        if solid.contains(win.id) { return false }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.1)
        var hit: AXUIElement?
        var pid: pid_t = 0
        let through = AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit) == .success
            && hit.map { AXUIElementGetPid($0, &pid) == .success } == true && pid == target
        if through { seeThrough.insert(win.id) } else { solid.insert(win.id) }
        return through
    }
}
