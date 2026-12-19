import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

extension CGEventFlags {
    static let primaryModifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl]
}

/// User-rebindable hotkey for arming the switcher.
struct HotkeyBinding: Codable, Equatable {
    var keyCode: UInt16
    /// CGEventFlags raw value of the modifier mask required to trigger the hotkey.
    var modifiersRaw: UInt64

    var cgFlags: CGEventFlags { CGEventFlags(rawValue: modifiersRaw) }

    static let defaultAllWindows = HotkeyBinding(
        keyCode: 48, // Tab
        modifiersRaw: CGEventFlags.maskCommand.rawValue
    )

    static let defaultCurrentApp = HotkeyBinding(
        keyCode: 50, // Backtick
        modifiersRaw: CGEventFlags.maskAlternate.rawValue
    )

    /// Whether `flags` include all the required modifiers (ignoring shift, which is used for reverse).
    func modifiersHeld(_ flags: CGEventFlags) -> Bool {
        let need = cgFlags.intersection(.primaryModifiers)
        return !need.isEmpty && flags.contains(need)
    }

    /// Match a keyDown trigger: required modifiers held, no extra primary modifiers, key matches.
    /// Shift is ignored for matching (reserved for reverse-direction nav).
    func matchesTrigger(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        guard CGKeyCode(self.keyCode) == keyCode else { return false }
        return flags.intersection(.primaryModifiers) == cgFlags.intersection(.primaryModifiers)
    }

    func conflicts(with other: HotkeyBinding) -> Bool {
        other.matchesTrigger(keyCode: CGKeyCode(keyCode), flags: cgFlags)
    }

    func matchesAction(flags: CGEventFlags, followHotkey: Bool, sticky: Bool, filtering: Bool) -> Bool {
        let held = flags.intersection(.primaryModifiers)
        let trigger = cgFlags.intersection(.primaryModifiers)
        let command = held.contains(.maskCommand) && held.subtracting(trigger.union(.maskCommand)).isEmpty
        let follows = followHotkey && !trigger.isEmpty && held == trigger
        // Sticky sessions can type after releasing the hotkey. Otherwise protect W, Q and H.
        return (command || follows) && (sticky || !filtering || flags.contains(.maskShift))
    }

    var displayString: String { modifierString + KeyName.string(for: keyCode) }

    var modifierString: String {
        var s = ""
        if cgFlags.contains(.maskControl) { s += "⌃" }
        if cgFlags.contains(.maskAlternate) { s += "⌥" }
        if cgFlags.contains(.maskCommand) { s += "⌘" }
        return s
    }
}

/// Persistent config for the arming hotkeys, one optional binding per slot.
final class HotkeyConfig {
    enum Slot: String, CaseIterable {
        case allWindows = "switch.hotkey.allWindows"
        case allWindowsAlternate = "switch.hotkey.allWindows.alternate"
        case applications = "switch.hotkey.applications"
        case currentApp = "switch.hotkey.currentApp"
        case currentAppAlternate = "switch.hotkey.currentApp.alternate"
        case spaces = "switch.hotkey.spaces"
        case spacesAlternate = "switch.hotkey.spaces.alternate"
        case stickyToggle = "switch.hotkey.stickyToggle"
        case allWindowsSticky = "switch.hotkey.allWindows.sticky"
        case currentAppSticky = "switch.hotkey.currentApp.sticky"
        case currentSpace = "switch.hotkey.currentSpace"
        case currentDisplay = "switch.hotkey.currentDisplay"

        var seededDefault: HotkeyBinding? {
            switch self {
            case .allWindows: return .defaultAllWindows
            case .currentApp: return .defaultCurrentApp
            // Spaces ships unbound; ⌃Tab would swallow browser tab switching (#91). Opt in via Settings.
            default: return nil
            }
        }
    }

    static let shared = HotkeyConfig()

    private let defaults = UserDefaults.standard
    private let seededKey = "switch.hotkey.seeded"
    private let lock = NSLock()
    private var cache: [Slot: HotkeyBinding] = [:]

    // Seed the default arming hotkeys once so a fresh install gets them; after that nil means disabled.
    private init() {
        if !defaults.bool(forKey: seededKey) {
            for slot in Slot.allCases {
                if let seed = slot.seededDefault, load(slot) == nil { write(seed, slot: slot) }
            }
            defaults.set(true, forKey: seededKey)
        }
        for slot in Slot.allCases { cache[slot] = load(slot) }
    }

    subscript(slot: Slot) -> HotkeyBinding? {
        get {
            lock.lock(); defer { lock.unlock() }
            return cache[slot]
        }
        set {
            if let newValue { write(newValue, slot: slot) }
            else { defaults.removeObject(forKey: slot.rawValue) }
            lock.lock()
            cache[slot] = newValue
            lock.unlock()
        }
    }

    func resetToDefaults() {
        lock.lock()
        for slot in Slot.allCases {
            if let seed = slot.seededDefault {
                write(seed, slot: slot)
                cache[slot] = seed
            } else {
                defaults.removeObject(forKey: slot.rawValue)
                cache[slot] = nil
            }
        }
        lock.unlock()
    }

    private func load(_ slot: Slot) -> HotkeyBinding? {
        guard let data = defaults.data(forKey: slot.rawValue) else { return nil }
        return try? JSONDecoder().decode(HotkeyBinding.self, from: data)
    }

    private func write(_ b: HotkeyBinding, slot: Slot) {
        if let data = try? JSONEncoder().encode(b) { defaults.set(data, forKey: slot.rawValue) }
    }
}

/// Reserved combos we refuse to rebind onto (would break the system or the user's other shortcuts).
enum HotkeyValidator {
    private static let reserved: [(keyCode: UInt16, flags: CGEventFlags)] = [
        (12, .maskCommand),  // ⌘Q
        (13, .maskCommand),  // ⌘W
        (1,  .maskCommand),  // ⌘S
        (8,  .maskCommand),  // ⌘C
        (9,  .maskCommand),  // ⌘V
        (7,  .maskCommand),  // ⌘X
        (6,  .maskCommand),  // ⌘Z
        (15, .maskCommand),  // ⌘R
        (3,  .maskCommand)   // ⌘F
    ]

    /// Returns nil if the combo is allowed; otherwise a short human reason.
    static func reject(_ b: HotkeyBinding) -> String? {
        // Shift never takes part in matching, so ⌘⇧Z would fire on (and swallow) plain ⌘Z.
        let cleaned = b.cgFlags.intersection(.primaryModifiers)
        if cleaned.isEmpty {
            return "Add ⌘, ⌥ or ⌃ to the shortcut."
        }
        for (rk, rf) in reserved where rk == b.keyCode && rf == cleaned {
            return "\(b.displayString) is a common app shortcut. Pick another."
        }
        return nil
    }
}

enum KeyName {
    /// Human-readable key name (single char where possible, "Tab" / "F1" etc otherwise).
    static func string(for code: UInt16) -> String {
        if let s = special[code] { return s }
        if let layout = layoutData(),
           let cs = translate(layout, code: code, action: kUCKeyActionDisplay, modifiers: 0, kbdType: UInt32(LMGetKbdType())) {
            return cs.uppercased()
        }
        return "Key \(code)"
    }

    private static let special: [UInt16: String] = [
        48: "Tab",
        49: "Space",
        50: "`",
        53: "Esc",
        36: "Return",
        76: "Enter",
        51: "Delete",
        117: "Fwd Del",
        123: "←", 124: "→", 125: "↓", 126: "↑",
        122: "F1", 120: "F2", 99: "F3", 118: "F4",
        96: "F5", 97: "F6", 98: "F7", 100: "F8",
        101: "F9", 109: "F10", 103: "F11", 111: "F12"
    ]

    /// Main thread only: TIS calls hit TSM.
    static func layoutData() -> Data? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        return Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
    }

    /// Pure, so the tap thread can call it with layout data cached on main.
    static func translate(_ layout: Data, code: UInt16, action: Int, modifiers: UInt32, kbdType: UInt32) -> String? {
        var deadKeyState: UInt32 = 0
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 4)
        let status = layout.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> OSStatus in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(base, code, UInt16(action), modifiers, kbdType,
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeyState, 4, &length, &buffer)
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: buffer, count: length)
    }
}
