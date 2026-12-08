import AppKit
import SwiftUI
import ServiceManagement
import Sparkle

@MainActor
final class SettingsModel: ObservableObject {
    @Published var launchAtLogin: Bool = false
    @Published var autoUpdateCheck: Bool = true
    @Published var bindings: [HotkeyConfig.Slot: HotkeyBinding] = [:]
    @Published private(set) var rejectMessage: String?

    init() { refresh() }

    private var updater: SPUUpdater? { AppDelegate.shared?.sparkleUpdater }

    func refresh() {
        // Registered but waiting for approval in Login Items still counts as on.
        launchAtLogin = [.enabled, .requiresApproval].contains(SMAppService.mainApp.status)
        autoUpdateCheck = updater?.automaticallyChecksForUpdates ?? true
        bindings = HotkeyConfig.Slot.allCases.reduce(into: [:]) { $0[$1] = HotkeyConfig.shared[$1] }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = enabled
        } catch {
            NSLog("Switch: login-item toggle failed: \(error)")
            refresh()
        }
    }

    func setAutoUpdateCheck(_ enabled: Bool) {
        updater?.automaticallyChecksForUpdates = enabled
        autoUpdateCheck = enabled
    }

    /// Saves the binding, or clears the slot when nil. A refused binding sets rejectMessage and returns false.
    @discardableResult
    func apply(_ b: HotkeyBinding?, to slot: HotkeyConfig.Slot) -> Bool {
        rejectMessage = b.flatMap { b in
            HotkeyValidator.reject(b)
                ?? (bindings.contains { $0.key != slot && $0.value.conflicts(with: b) } ? "\(b.displayString) is already used by another Switch hotkey." : nil)
        }
        guard rejectMessage == nil else { return false }
        HotkeyConfig.shared[slot] = b
        bindings[slot] = b
        return true
    }

    func resetHotkeys() {
        rejectMessage = nil
        HotkeyConfig.shared.resetToDefaults()
        refresh()
    }
}
