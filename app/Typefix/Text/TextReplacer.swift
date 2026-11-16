import ApplicationServices
import Cocoa
import TypefixEngine

/// Replaces one word in the focused field when the user picks a fix. It first checks that the word is
/// still there, then tries the clean Accessibility route (the app records it in its own undo), and only
/// if the app does not support that, types the fix over the selected word. The caret goes back where it was.
enum TextReplacer {
    /// `canType`: asked right before falling back to typing (auto mode only types while the user is not).
    /// `keysReachField`: the user's last key press changed this field, so typed keys land there.
    /// `caretAfterWord`: only go ahead while the caret sits after the word with nothing selected (auto mode:
    /// the user is typing on, not editing that word or a selection).
    static func replace(in element: AXUIElement, range: NSRange, expected: String, with replacement: String,
                        keysReachField: Bool = false, caretAfterWord: Bool = false,
                        canType: () -> Bool = { true }) -> Bool {
        let t0 = Date()
        guard stillThere(element, range, expected) else { return false }
        let (saved, count) = caretAndCount(element)
        if caretAfterWord {
            guard let saved, saved.length == 0, saved.location >= range.location + range.length else { return false }
        }
        let delta = (replacement as NSString).length - range.length

        guard select(element, range) else {
            // the app did not take the selection: nothing is written, since it would land at the caret
            if let saved { AX.setSelection(element, saved) }
            Log.debug("replace: the word could not be selected")
            return false
        }
        var ok = false
        var typed = false
        let pid = AX.pid(element)
        // apps known to ignore the Accessibility write (Electron, Chromium, Word) go straight to typing
        let typesOnly = pid.map(TypedApps.shared.contains) ?? false
        if !typesOnly, AX.set(element, kAXSelectedTextAttribute, replacement as CFString) {
            ok = settled(element, range.location, replacement)
        }
        // WebKit editors without a writable selection (Mail's compose body): a text operation
        if !ok, !typesOnly, AX.usesMarkers(element), stillThere(element, range, expected),
           AX.replaceWithTextOperation(element, range, replacement) {
            ok = settled(element, range.location, replacement)
        }
        // e.g. some web and Electron editors ignore the AX write: select the word and type the fix,
        // but only if the original word is untouched (never type twice) and the keys will reach this window
        if !ok, stillThere(element, range, expected), holdsKeyboard(element, keysReachField), canType(),
           select(element, range) {
            type(replacement)
            typed = true
            ok = waitFor(element, at: range.location, replacement)
            if ok, let pid { TypedApps.shared.insert(pid) }
        }
        if let saved {
            var caret = saved
            let after = saved.location >= range.location + range.length
            if ok, after { caret.location += delta }
            // counted from the end of the text, the caret's place does not depend on what the app had taken in
            // when it was read
            let fromEnd = ok && after ? count.map { $0 - NSMaxRange(saved) } : nil
            let fixEnd = range.location + (replacement as NSString).length
            restore(element, caret, fromEnd: fromEnd, notBefore: fixEnd, patient: typed)
        }
        Log.debug("replace \(typed ? "typed" : "ax") ok=\(ok) \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
        return ok
    }

    /// The caret and the length of the text, read so that both describe the same text: an app that is still
    /// taking in a key answers the two questions differently, and the caret's place from the end would be off.
    private static func caretAndCount(_ element: AXUIElement) -> (NSRange?, Int?) {
        var before = AX.characterCount(element)
        for _ in 0..<3 {
            let caret = AX.selection(element)
            let after = AX.characterCount(element)
            if before == after { return (caret, after) }
            before = after
        }
        return (AX.selection(element), nil)
    }

    /// Selects the word and waits until the app says it is selected. Chromium and Electron apps take a selection
    /// in a moment later; a fix written or typed before that lands at the caret instead of over the word, which
    /// leaves the typo and puts the fixed word next to what the user was typing. A field that does not report
    /// its selection is trusted, as before.
    private static func select(_ element: AXUIElement, _ range: NSRange) -> Bool {
        guard AX.setSelection(element, range) else { return false }
        var seen: NSRange?
        for attempt in 0..<24 {
            guard let now = AX.selection(element) else { return true }
            if now == range { return true }
            seen = now
            if attempt % 8 == 7 { AX.setSelection(element, range) }
            usleep(10_000)
        }
        // some editors report a selection a little differently (a trailing space): close enough. A caret, or a
        // selection somewhere else, is not.
        guard let seen, seen.length > 0 else { return false }
        return NSIntersectionRange(seen, range).length == range.length && seen.length <= range.length + 2
    }

    /// How many keys the app may still have been taking in when the caret was read.
    private static let lateKeys = 12

    /// Where the caret belongs now. `caret` is where it was, moved by the fix. `fromEnd` is how far it was
    /// from the end of the text: a key the app had not shown yet when the caret was read (a letter, or a
    /// delete) has arrived since, and the caret belongs after it. Never before `notBefore`, the end of the fix.
    private static func place(_ element: AXUIElement, _ caret: NSRange, fromEnd: Int?, notBefore: Int) -> NSRange {
        guard let fromEnd, fromEnd >= 0, let count = AX.characterCount(element) else { return caret }
        let location = count - fromEnd - caret.length
        guard location != caret.location, abs(location - caret.location) <= lateKeys, location >= notBefore else { return caret }
        return NSRange(location: location, length: caret.length)
    }

    /// Puts the caret back and checks that it stays there. After typed keys some apps (Word, Chromium) move the
    /// caret a moment later, so there it must have stayed put three times in a row.
    private static func restore(_ element: AXUIElement, _ caret: NSRange, fromEnd: Int?, notBefore: Int, patient: Bool) {
        var target = place(element, caret, fromEnd: fromEnd, notBefore: notBefore)
        AX.setSelection(element, target)
        var steady = 0
        for i in 0..<(patient ? 25 : 4) {
            if patient || i > 0 { usleep(15_000) }
            let wanted = place(element, caret, fromEnd: fromEnd, notBefore: notBefore)
            guard let now = AX.selection(element) else { return }
            if wanted == target, now == target {
                steady += 1
                if steady >= (patient ? 3 : 1) { return }
            } else {
                steady = 0
                target = wanted
                AX.setSelection(element, target)
            }
        }
        Log.debug("caret did not settle at \(target.location)")
    }

    /// Typed keys arrive asynchronously in some apps: wait up to about half a second for them to show.
    private static func waitFor(_ element: AXUIElement, at location: Int, _ text: String) -> Bool {
        for _ in 0..<40 {
            usleep(12_000)
            if verify(element, at: location, text) { return true }
        }
        return false
    }

    /// True when the field's window is the key window, so typed keys land there and nowhere else.
    /// Apps that do not report window focus count as key while they are the active app.
    private static func holdsKeyboard(_ element: AXUIElement, _ keysReachField: Bool) -> Bool {
        guard let pid = AX.pid(element), NSRunningApplication(processIdentifier: pid)?.isActive == true,
              let window = AX.element(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute) else { return false }
        guard (AX.attribute(window, kAXFocusedAttribute) as Bool?) == false else { return true }
        // Word and Electron apps report their window as unfocused even while typing in it. Accept the focused
        // field of the main window, unless another app's window holds the keyboard (a panel can). Some
        // always-on-top side panels claim it without having it, so the user's last key press changing this
        // field wins over their claim.
        guard (AX.attribute(element, kAXFocusedAttribute) as Bool?) == true,
              (AX.attribute(window, kAXMainAttribute) as Bool?) == true else { return false }
        return keysReachField || !anotherAppHoldsKeyboard(than: pid)
    }

    /// Asks every other app with a window on screen whether one of its windows is the key window.
    private static func anotherAppHoldsKeyboard(than pid: pid_t) -> Bool {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let owners = Set(info.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t })
            .subtracting([pid, getpid()])
        for owner in owners {
            let app = AXUIElementCreateApplication(owner)
            AXUIElementSetMessagingTimeout(app, 0.1)
            var windows: CFTypeRef?
            guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success,
                  let list = windows as? [AXUIElement] else { continue }
            if list.contains(where: { (AX.attribute($0, kAXFocusedAttribute) as Bool?) == true }) { return true }
        }
        return false
    }

    /// Some apps apply the change a moment later.
    private static func settled(_ element: AXUIElement, _ location: Int, _ text: String) -> Bool {
        for i in 0..<5 {
            if verify(element, at: location, text) { return true }
            if i < 4 { usleep(15_000) }
        }
        return false
    }

    private static func stillThere(_ element: AXUIElement, _ range: NSRange, _ expected: String) -> Bool {
        guard let current = AX.string(element, in: range) ?? fullText(element, range) else { return false }
        return normalise(current) == normalise(expected)
    }

    private static func normalise(_ s: String) -> String { s.replacingOccurrences(of: "\u{2019}", with: "'") }

    private static func fullText(_ element: AXUIElement, _ range: NSRange) -> String? {
        guard let value: String = AX.attribute(element, kAXValueAttribute) else { return nil }
        let ns = value as NSString
        guard range.location + range.length <= ns.length else { return nil }
        return ns.substring(with: range)
    }

    private static func verify(_ element: AXUIElement, at location: Int, _ text: String) -> Bool {
        let r = NSRange(location: location, length: (text as NSString).length)
        return (AX.string(element, in: r) ?? fullText(element, r)) == text
    }

    /// Types text as keyboard events (Unicode, so the keyboard layout does not matter).
    private static func type(_ text: String) {
        let source = CGEventSource(stateID: .combinedSessionState)
        let utf16 = Array(text.utf16)
        var i = 0
        while i < utf16.count {
            let chunk = Array(utf16[i..<min(i + 16, utf16.count)])
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { continue }
                chunk.withUnsafeBufferPointer { e.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: $0.baseAddress) }
                e.flags = []  // never a shortcut, even while a modifier is held
                e.setIntegerValueField(.eventSourceUserData, value: KeyHold.ownMarker)  // let through the key hold
                e.post(tap: .cghidEventTap)
            }
            i += 16
        }
    }
}

/// Apps where the Accessibility write did not take but typing did, remembered while they run.
final class TypedApps: @unchecked Sendable {
    static let shared = TypedApps()
    private let lock = NSLock()
    private var pids: Set<pid_t> = []
    func contains(_ pid: pid_t) -> Bool { lock.lock(); defer { lock.unlock() }; return pids.contains(pid) }
    func insert(_ pid: pid_t) { lock.lock(); pids.insert(pid); lock.unlock() }
}
