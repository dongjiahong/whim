import Carbon
import Foundation

enum GlobalHotKeyPreset: String, CaseIterable, Identifiable {
    case cmdShiftJ = "cmd_shift_j"
    case optionSpace = "option_space"
    case cmdShiftN = "cmd_shift_n"
    case ctrlShiftJ = "ctrl_shift_j"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .cmdShiftJ: return "⌘⇧J"
        case .optionSpace: return "⌥Space"
        case .cmdShiftN: return "⌘⇧N"
        case .ctrlShiftJ: return "⌃⇧J"
        }
    }

    var description: String {
        switch self {
        case .cmdShiftJ: return "⌘⇧J（默认）"
        case .optionSpace: return "⌥Space（单手极速）"
        case .cmdShiftN: return "⌘⇧N"
        case .ctrlShiftJ: return "⌃⇧J"
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .cmdShiftJ, .ctrlShiftJ: return UInt32(kVK_ANSI_J)
        case .optionSpace: return UInt32(kVK_Space)
        case .cmdShiftN: return UInt32(kVK_ANSI_N)
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .cmdShiftJ, .cmdShiftN: return UInt32(cmdKey | shiftKey)
        case .optionSpace: return UInt32(optionKey)
        case .ctrlShiftJ: return UInt32(controlKey | shiftKey)
        }
    }
}

/// Registers a customizable system-wide global hotkey using Carbon RegisterEventHotKey.
final class GlobalHotKeyManager {
    static let shared = GlobalHotKeyManager()
    private static let storageKey = "whim.hotkey.preset"

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var onTrigger: (() -> Void)?

    private init() {}

    var currentPreset: GlobalHotKeyPreset {
        let raw = UserDefaults.standard.string(forKey: Self.storageKey) ?? GlobalHotKeyPreset.cmdShiftJ.rawValue
        return GlobalHotKeyPreset(rawValue: raw) ?? .cmdShiftJ
    }

    var displayShortcut: String {
        currentPreset.label
    }

    func registerCmdShiftJ(onTrigger: @escaping () -> Void) {
        self.onTrigger = onTrigger
        installHandlerIfNeeded()
        register(preset: currentPreset)
    }

    func applyPreset(_ preset: GlobalHotKeyPreset) {
        UserDefaults.standard.set(preset.rawValue, forKey: Self.storageKey)
        installHandlerIfNeeded()
        register(preset: preset)
    }

    private func installHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData in
                guard let userData else { return noErr }
                let mgr = Unmanaged<GlobalHotKeyManager>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    mgr.onTrigger?()
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &handlerRef
        )
    }

    private func register(preset: GlobalHotKeyPreset) {
        if let existing = hotKeyRef {
            UnregisterEventHotKey(existing)
            hotKeyRef = nil
        }
        let hotKeyID = EventHotKeyID(signature: OSType(0x5748494D), id: 1) // 'WHIM'
        RegisterEventHotKey(
            preset.keyCode,
            preset.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
