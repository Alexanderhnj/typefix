import Carbon.HIToolbox
import Foundation
import TypefixEngine

/// The global keyboard shortcuts, off unless the user turns them on. While on they claim these three key
/// combinations in every app. They read no other key and need no extra permission.
@MainActor
final class HotKeys {
    enum Action: UInt32 { case fixNearest = 1, undoLast = 2, fixSentence = 3 }

    /// Only the right labels for the keys on QWERTY keyboards: the codes are positions, not letters.
    static let fixLabel = "\u{2303}\u{2325}F"
    static let undoLabel = "\u{2303}\u{2325}Z"
    static let sentenceLabel = "\u{2303}\u{2325}S"

    var onPress: ((Action) -> Void)?
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var isOn = false

    /// Turns the shortcuts on or off. False when another app already holds one of them.
    @discardableResult
    func setEnabled(_ on: Bool) -> Bool {
        guard on != isOn else { return !on || refs.count == Self.keys.count }
        isOn = on
        guard on else { unregister(); return true }
        installHandler()
        let modifiers = UInt32(controlKey | optionKey)
        for (action, key) in Self.keys {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: action.rawValue)
            let status = RegisterEventHotKey(UInt32(key), modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) } else { Log.debug("hot key \(action) not free: \(status)") }
        }
        return refs.count == Self.keys.count
    }

    private static let keys: [(Action, Int)] = [(.fixNearest, kVK_ANSI_F), (.undoLast, kVK_ANSI_Z), (.fixSentence, kVK_ANSI_S)]

    nonisolated private static let signature: OSType = 0x5459_4658  // "TYFX"

    private func unregister() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs.removeAll()
    }

    private func installHandler() {
        guard handler == nil else { return }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == HotKeys.signature, let action = HotKeys.Action(rawValue: id.id) else {
                return OSStatus(eventNotHandledErr)
            }
            // Carbon delivers these on the main thread
            let keys = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { keys.onPress?(action) }
            return noErr
        }, 1, &pressed, me, &handler)
    }
}
