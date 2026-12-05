import Carbon.HIToolbox
import Foundation
import TypefixEngine

/// The global keyboard shortcuts. The fix shortcuts are off unless the user turns them on; word help is on unless
/// they turn it off. While on, each claims its key combination in every app. They read no other key and need no
/// extra permission.
@MainActor
final class HotKeys {
    enum Action: UInt32, CaseIterable { case fixNearest = 1, undoLast = 2, fixSentence = 3, wordHelp = 4 }

    /// Only the right labels for the keys on QWERTY keyboards: the codes are positions, not letters.
    static let fixLabel = "\u{2303}\u{2325}F"
    static let undoLabel = "\u{2303}\u{2325}Z"
    static let sentenceLabel = "\u{2303}\u{2325}S"
    static let wordLabel = "\u{2303}\u{2325}W"

    var onPress: ((Action) -> Void)?
    private var refs: [Action: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    private var on: Set<Action> = []

    /// Claims exactly these shortcuts. False when another app already holds one of them.
    @discardableResult
    func setEnabled(_ actions: Set<Action>) -> Bool {
        guard actions != on else { return Set(refs.keys) == on }
        unregister()
        on = actions
        guard !actions.isEmpty else { return true }
        installHandler()
        let modifiers = UInt32(controlKey | optionKey)
        for (action, key) in Self.keys where actions.contains(action) {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: action.rawValue)
            let status = RegisterEventHotKey(UInt32(key), modifiers, id, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs[action] = ref } else { Log.debug("hot key \(action) not free: \(status)") }
        }
        return Set(refs.keys) == on
    }

    /// True when this shortcut is claimed and works.
    func holds(_ action: Action) -> Bool { refs[action] != nil }

    private static let keys: [(Action, Int)] = [(.fixNearest, kVK_ANSI_F), (.undoLast, kVK_ANSI_Z), (.fixSentence, kVK_ANSI_S),
                                                (.wordHelp, kVK_ANSI_W)]

    nonisolated private static let signature: OSType = 0x5459_4658  // "TYFX"

    private func unregister() {
        refs.values.forEach { UnregisterEventHotKey($0) }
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
