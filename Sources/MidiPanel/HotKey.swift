import AppKit
import Carbon

struct Shortcut: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var label: String

    static func from(event: NSEvent) -> Shortcut? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers: UInt32 = 0
        var symbols = ""
        if flags.contains(.control) { modifiers |= UInt32(controlKey); symbols += "⌃" }
        if flags.contains(.option) { modifiers |= UInt32(optionKey); symbols += "⌥" }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey); symbols += "⇧" }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey); symbols += "⌘" }
        guard flags.contains(.control) || flags.contains(.option) || flags.contains(.command) else { return nil }
        return Shortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers, label: symbols + keyName(event))
    }

    private static func keyName(_ event: NSEvent) -> String {
        let special: [UInt16: String] = [
            49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8",
            101: "F9", 109: "F10", 103: "F11", 111: "F12", 115: "Home", 119: "End", 116: "⇞", 121: "⇟",
        ]
        if let name = special[event.keyCode] { return name }
        return (event.charactersIgnoringModifiers ?? "?").uppercased()
    }
}

@MainActor
final class HotKeyManager {
    static let shared = HotKeyManager()
    var onPress: (() -> Void)?

    private var reference: EventHotKeyRef?
    private var handlerInstalled = false

    @discardableResult
    func register(_ shortcut: Shortcut?) -> Bool {
        if let reference {
            UnregisterEventHotKey(reference)
            self.reference = nil
        }
        guard let shortcut else { return true }
        guard installHandler() else { return false }

        let id = EventHotKeyID(signature: OSType(0x4D445050), id: 1)
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.modifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &reference
        )
        return status == noErr
    }

    private func installHandler() -> Bool {
        guard !handlerInstalled else { return true }
        var specification = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ in
                DispatchQueue.main.async { HotKeyManager.shared.onPress?() }
                return noErr
            },
            1,
            &specification,
            nil,
            nil
        )
        handlerInstalled = status == noErr
        if status != noErr {
            NSLog("MidiPanel: unable to install keyboard shortcut handler (%d)", status)
        }
        return handlerInstalled
    }
}
