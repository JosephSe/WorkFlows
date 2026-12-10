import SwiftUI
import AppKit

/// A button that records a key combination when clicked. Esc cancels, Delete clears.
struct ShortcutRecorder: NSViewRepresentable {
    @Binding var hotkey: Hotkey?

    func makeNSView(context: Context) -> RecorderButton {
        let button = RecorderButton()
        button.onChange = { hotkey = $0 }
        return button
    }

    func updateNSView(_ button: RecorderButton, context: Context) {
        button.onChange = { hotkey = $0 }
        button.hotkey = hotkey
    }
}

final class RecorderButton: NSButton {
    var onChange: ((Hotkey?) -> Void)?
    var hotkey: Hotkey? { didSet { refreshTitle() } }
    private var recording = false { didSet { refreshTitle() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        bezelStyle = .rounded
        setButtonType(.momentaryPushIn)
        refreshTitle()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: 130, height: 24) }

    private func refreshTitle() {
        if recording {
            title = "Type shortcut…"
        } else if let hotkey {
            title = KeyNames.display(hotkey)
        } else {
            title = "Record Shortcut"
        }
    }

    override func mouseDown(with event: NSEvent) {
        recording = true
        window?.makeFirstResponder(self)
    }

    override func resignFirstResponder() -> Bool {
        recording = false
        return super.resignFirstResponder()
    }

    // ⌘-combinations reach performKeyEquivalent before keyDown (menus would otherwise claim them).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return false }
        record(event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { super.keyDown(with: event); return }
        record(event)
    }

    private func record(_ event: NSEvent) {
        let code = UInt32(event.keyCode)
        let modifiers = KeyNames.carbonModifiers(event.modifierFlags)
        switch code {
        case 53: // Esc
            recording = false
        case 51 where modifiers == 0: // Bare Delete clears; modified Delete (e.g. ⌘⌫, ⌥⌫) can still be bound.
            onChange?(nil)
            recording = false
        default:
            // A bare letter would steal normal typing everywhere, so require a modifier (F-keys excepted).
            guard modifiers != 0 || KeyNames.isFunctionKey(code) else { NSSound.beep(); return }
            onChange?(Hotkey(keyCode: code, modifiers: modifiers))
            recording = false
        }
    }
}
