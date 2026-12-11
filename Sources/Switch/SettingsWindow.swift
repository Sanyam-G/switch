import AppKit
import SwiftUI

/// Back to menu-bar-only once no titled window (Settings, About, onboarding, Sparkle) is left on screen.
/// The picker panel is borderless, so it never counts. A quick reopen is still visible by the time this runs.
func demoteIfNoWindows() {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
        MainActor.assumeIsolated {
            if !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) }) {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}

/// The Settings or About window, built on first show. Close demotes in case Sparkle promoted to .regular.
@MainActor
final class UtilityWindow: NSObject, NSWindowDelegate {
    static let settings = UtilityWindow {
        let host = NSHostingController(rootView: SettingsView())
        host.sizingOptions = .minSize // resizable, SwiftUI only sets the floor (#209)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 460),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Switch Settings"
        Theme.style(win)
        win.contentViewController = host
        // After contentViewController, which can resize the window to the hosting view.
        win.setContentSize(NSSize(width: 500, height: 460))
        win.center()
        win.setFrameAutosaveName("SwitchSettings")
        return win
    }

    static let about = UtilityWindow {
        let host = NSHostingController(rootView: AboutView())
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 360),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "About Switch"
        Theme.style(win)
        win.contentMinSize = NSSize(width: 380, height: 360)
        win.contentViewController = host
        win.center()
        return win
    }

    private let make: () -> NSWindow
    private var window: NSWindow?

    private init(make: @escaping () -> NSWindow) {
        self.make = make
    }

    func show() {
        // Stays .accessory: an inactive .regular app's activate() calls are ignored, breaking switching.
        if window == nil {
            let win = make()
            win.isReleasedWhenClosed = false
            win.delegate = self
            window = win
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        // On the next turn, so the window isn't released inside its own close.
        Task { @MainActor in
            window = nil
            demoteIfNoWindows()
        }
    }
}

/// The name AppDelegate opens Settings by.
enum SettingsWindow {
    @MainActor static var shared: UtilityWindow { .settings }
}
