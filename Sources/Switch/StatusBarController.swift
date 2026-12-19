import AppKit

@MainActor
final class StatusBarController {
    private var item: NSStatusItem
    /// Why hotkeys aren't working, if they aren't (#198). Kept here so a recreated item shows it too.
    private var warning: String?
    /// Shown in place of the icon for a moment after Copy diagnostics.
    private var flashSymbol: String?

    init() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        configure(item)
        item.isVisible = !SwitchPreferences.shared.hideMenuBarIcon
    }

    private func configure(_ item: NSStatusItem) {
        if let button = item.button {
            let symbol = flashSymbol ?? (warning == nil ? "square.on.square" : "exclamationmark.triangle")
            let img = NSImage(systemSymbolName: symbol,
                              accessibilityDescription: warning.map { "Switch: \($0)" } ?? "Switch")
            img?.isTemplate = true
            button.image = img
            button.toolTip = warning
        }

        let menu = NSMenu()

        let header = NSMenuItem(title: "Switch", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if let warning {
            let note = NSMenuItem(title: warning, action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
            // Offer the pane the warning names; Secure Input is not fixed there.
            if warning.contains("Accessibility") {
                let open = NSMenuItem(title: "Open Accessibility settings…", action: #selector(openAccessibility), keyEquivalent: "")
                open.target = self
                menu.addItem(open)
            }
        }

        menu.addItem(.separator())

        let picker = NSMenuItem(title: "Show windows", action: #selector(showPicker), keyEquivalent: "")
        picker.target = self
        picker.toolTip = "Swipe sideways over the picker to move, then click a window."
        menu.addItem(picker)
        menu.addItem(.separator())

        let about = NSMenuItem(title: "About Switch", action: #selector(openAbout), keyEquivalent: "")
        about.target = self
        menu.addItem(about)

        let updates = NSMenuItem(title: "Check for updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        updates.target = self
        menu.addItem(updates)

        let diagnostics = NSMenuItem(title: "Copy diagnostics", action: #selector(copyDiagnostics), keyEquivalent: "")
        diagnostics.target = self
        diagnostics.toolTip = "Copies Switch's version, permissions and recent log lines for a bug report."
        menu.addItem(diagnostics)

        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Quit Switch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)

        item.menu = menu
    }

    // Showing recreates the item: macOS won't reliably bring back an icon the user dragged off via isVisible alone.
    func setHidden(_ hidden: Bool) {
        if hidden {
            item.isVisible = false
        } else {
            NSStatusBar.system.removeStatusItem(item)
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            configure(item)
            item.isVisible = true
        }
    }

    func setWarning(_ text: String?) {
        guard text != warning else { return }
        warning = text
        configure(item)
    }

    @objc private func showPicker() {
        DispatchQueue.main.async { AppDelegate.shared?.openFromMenu() }
    }

    @objc private func openSettings() { UtilityWindow.settings.show() }

    @objc private func openAbout() { UtilityWindow.about.show() }

    @objc private func checkForUpdates() {
        AppDelegate.shared?.sparkleUpdater?.checkForUpdates()
    }

    // The menu is gone by the time the report is ready, so the icon shows an ellipsis, then a checkmark.
    @objc private func copyDiagnostics() {
        setFlash("ellipsis")
        Diagnostics.copy { [weak self] in
            self?.setFlash("checkmark")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated {
                    if self?.flashSymbol == "checkmark" { self?.setFlash(nil) }
                }
            }
        }
    }

    private func setFlash(_ symbol: String?) {
        flashSymbol = symbol
        configure(item)
    }

    @objc private func openAccessibility() { NSWorkspace.shared.open(OnboardingModel.accessibilitySettingsURL) }
}
