import AppKit
import Carbon.HIToolbox

/// System-wide keyboard shortcuts via Carbon's RegisterEventHotKey (no extra permission needed).
@MainActor
final class HotkeyManager {
    static let shared = HotkeyManager()

    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var actions: [UInt32: String] = [:]
    private var handlerInstalled = false
    private var registered: [String: Hotkey] = [:]

    var onAction: ((String) -> Void)?

    /// Replaces every registered shortcut with `bindings` (action id -> key). No-op if unchanged.
    func register(_ bindings: [String: Hotkey]) {
        guard bindings != registered else { return }
        registered = bindings
        installHandlerIfNeeded()

        for ref in refs.values { UnregisterEventHotKey(ref) }
        refs.removeAll()
        actions.removeAll()

        var nextID: UInt32 = 1
        for (action, key) in bindings {
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: 0x5746_4B48, id: nextID) // 'WFKH'
            let status = RegisterEventHotKey(key.keyCode, key.modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs[nextID] = ref
                actions[nextID] = action
            }
            nextID += 1
        }
    }

    fileprivate func fire(_ id: UInt32) {
        if let action = actions[id] { onAction?(action) }
    }

    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotKeyCallback, 1, &spec, nil, nil)
    }
}

private func hotKeyCallback(_ next: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
    if status == noErr {
        let id = hotKeyID.id
        DispatchQueue.main.async { MainActor.assumeIsolated { HotkeyManager.shared.fire(id) } }
    }
    return noErr
}

enum KeyNames {
    private static let table: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q", 13: "W",
        14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9",
        26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J",
        39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".", 36: "↩", 48: "⇥", 49: "Space",
        51: "⌫", 123: "←", 124: "→", 125: "↓", 126: "↑", 122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5",
        97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]

    static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111].contains(keyCode)
    }

    static func display(_ key: Hotkey) -> String {
        var text = ""
        if key.modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if key.modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if key.modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if key.modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text + (table[key.keyCode] ?? "Key \(key.keyCode)")
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        return mask
    }
}
