import Cocoa
import TypefixEngine

/// Holds the user's key presses for the moment a fix is being written into the field, then replays
/// them in order. Without it, a key pressed during a fix could land inside the word being fixed, or
/// the caret could end up there. The tap only filters while a fix runs, and never longer than `limit`.
final class KeyHold: @unchecked Sendable {
    static let shared = KeyHold()

    /// Marks the key events Typefix posts itself, so the hold lets them through.
    static let ownMarker: Int64 = 0x7479_7065_6678  // "typefx"
    /// Marks the user's own keys when the hold lets them go, so they still count as the user typing.
    static let replayMarker: Int64 = 0x7479_7065_6679
    private static let limit: TimeInterval = 1.2

    private let lock = NSLock()
    private var tap: CFMachPort?
    private var holding = false
    private var held: [CGEvent] = []
    private var heldDowns = 0
    private var started = Date.distantPast
    private var thread: Thread?

    private init() {}

    /// True while keys are being held, so typing a fix cannot mix with the user's own keys.
    var isHolding: Bool {
        lock.lock(); defer { lock.unlock() }
        return holding && Date().timeIntervalSince(started) < Self.limit
    }

    /// How many keys the user pressed since the hold began: they are typing again, so a batch of fixes stops.
    var heldKeys: Int {
        lock.lock(); defer { lock.unlock() }
        return heldDowns
    }

    /// Runs `body` with the user's keys held back. Falls back to running it plainly if the tap can't be made.
    func during<T>(_ body: () -> T) -> T {
        guard ensureTap() else { return body() }
        lock.lock(); holding = true; held.removeAll(); heldDowns = 0; started = Date(); lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        let result = body()
        release()
        return result
    }

    private func release() {
        lock.lock()
        holding = false
        let replay = held
        held.removeAll()
        lock.unlock()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        for e in replay {
            e.setIntegerValueField(.eventSourceUserData, value: Self.replayMarker)
            e.post(tap: .cgSessionEventTap)
        }
        if !replay.isEmpty { Log.debug("held \(replay.count) key events during a fix") }
    }

    /// Called on the tap's thread for every key event while enabled.
    fileprivate func filter(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            lock.lock(); let on = holding; lock.unlock()
            if on, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        let mark = event.getIntegerValueField(.eventSourceUserData)
        if mark == Self.ownMarker || mark == Self.replayMarker { return Unmanaged.passUnretained(event) }
        lock.lock(); defer { lock.unlock() }
        guard holding, Date().timeIntervalSince(started) < Self.limit, let copy = event.copy() else {
            return Unmanaged.passUnretained(event)
        }
        held.append(copy)
        if type == .keyDown { heldDowns += 1 }
        return nil
    }

    private func ensureTap() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if tap != nil { return true }
        // a filtering tap needs the Accessibility permission Typefix already has; check without asking
        guard CGPreflightPostEventAccess() else { return false }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: CGEventMask(mask), callback: keyHoldCallback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            Log.debug("key hold: no event tap")
            return false
        }
        CGEvent.tapEnable(tap: port, enable: false)
        tap = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        let t = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CFRunLoopRun()
        }
        t.name = "dk.typefix.keyhold"
        t.qualityOfService = .userInteractive
        t.start()
        thread = t
        return true
    }
}

private func keyHoldCallback(_ proxy: CGEventTapProxy, _ type: CGEventType, _ event: CGEvent,
                             _ refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<KeyHold>.fromOpaque(refcon).takeUnretainedValue().filter(type, event)
}

/// When the user last pressed a key, as seen by the global key monitor. Typefix's own typed fixes are left
/// out, so a fix does not make the next one wait.
final class KeyClock: @unchecked Sendable {
    static let shared = KeyClock()
    private let lock = NSLock()
    /// When the last key was pressed, in seconds since the Mac started (the clock of event timestamps).
    private var last: TimeInterval = -.infinity
    /// The last gaps between keys while typing on (pauses longer than a second are not typing).
    private var gaps: [Double] = []

    /// `time`: the key's own timestamp, so a key handled late (the main thread was busy) still counts from
    /// when it was pressed.
    func pressed(at stamp: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let now = ProcessInfo.processInfo.systemUptime
        let time = abs(stamp - now) < 5 ? min(stamp, now) : now  // a stamp on another clock is not trusted
        lock.lock()
        let gap = time - last
        if gap < 1, gap >= 0 {
            gaps.append(gap)
            if gaps.count > 60 { gaps.removeFirst(gaps.count - 60) }
        }
        last = max(last, time)
        lock.unlock()
    }

    var idle: Double {
        lock.lock(); defer { lock.unlock() }
        return ProcessInfo.processInfo.systemUptime - last
    }

    /// The usual gap between this user's keys (the median of the last 60), or nil before there are enough.
    var typicalGap: Double? {
        lock.lock(); defer { lock.unlock() }
        guard gaps.count >= 20 else { return nil }
        return gaps.sorted()[gaps.count / 2]
    }
}
