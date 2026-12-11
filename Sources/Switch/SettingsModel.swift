import AppKit
import SwiftUI
import ServiceManagement
import Sparkle
import os

@MainActor
final class SettingsModel: ObservableObject {
    private static let log = Logger(subsystem: "com.sanyamgarg.switch", category: "settings")

    @Published var launchAtLogin: Bool = false
    /// Why Launch at login isn't simply on or off, shown in place of the row's usual detail.
    @Published private(set) var loginItemNote: String?
    @Published var autoUpdateCheck: Bool = true
    @Published var bindings: [HotkeyConfig.Slot: HotkeyBinding] = [:]
    @Published private(set) var rejectMessage: String?

    init() { refresh() }

    private var updater: SPUUpdater? { AppDelegate.shared?.sparkleUpdater }

    func refresh() {
        refreshLoginItem()
        autoUpdateCheck = updater?.automaticallyChecksForUpdates ?? true
        bindings = HotkeyConfig.Slot.allCases.reduce(into: [:]) { $0[$1] = HotkeyConfig.shared[$1] }
    }

    private static let approvalNote = "Waiting for approval in System Settings → General → Login Items."

    /// Also run when Switch becomes active, since approval happens in System Settings.
    func refreshLoginItem() {
        let status = SMAppService.mainApp.status
        // Registered but waiting for approval in Login Items still counts as on.
        launchAtLogin = [.enabled, .requiresApproval].contains(status)
        loginItemNote = status == .requiresApproval ? Self.approvalNote : nil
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
            loginItemNote = enabled && SMAppService.mainApp.status == .requiresApproval ? Self.approvalNote : nil
        } catch {
            Self.log.error("login item toggle failed: \(error.localizedDescription, privacy: .public)")
            refresh()
            loginItemNote = "macOS didn't allow this. Turn Switch \(enabled ? "on" : "off") in System Settings → General → Login Items."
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

    func recordingUnavailable() {
        rejectMessage = AXIsProcessTrusted()
            ? "macOS didn't let Switch record a shortcut."
            : "Recording a shortcut needs Accessibility. Grant it in the Permissions tab."
    }

    func resetHotkeys() {
        rejectMessage = nil
        HotkeyConfig.shared.resetToDefaults()
        refresh()
    }
}
