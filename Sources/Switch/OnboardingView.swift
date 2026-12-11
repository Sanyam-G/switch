import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject var model: OnboardingModel
    /// Off in Settings' Permissions tab, where Done would close Settings.
    var showsDone = true
    @State private var host = HostWindow()

    /// The set main hotkeys as the user bound them, e.g. "⌘Tab and ⌥`".
    private var mainHotkeys: String? {
        let keys = [HotkeyConfig.Slot.allWindows, .currentApp].compactMap { HotkeyConfig.shared[$0]?.displayString }
        return keys.isEmpty ? nil : keys.joined(separator: " and ")
    }

    private var readyText: String {
        HotkeyConfig.shared[.allWindows].map { "Ready. Hold \($0.displayString) to switch windows." } ?? "Ready."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                if let icon = NSImage(named: "AppIcon") {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 56, height: 56)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Switch")
                        .font(.system(size: 16, weight: .semibold))
                    Text(model.allGranted ? "Everything Switch needs is granted."
                         : model.requiresScreenCapture ? "Accessibility is required; Screen Recording adds thumbnails."
                         : "One permission before you can switch windows.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }

            VStack(spacing: 8) {
                row(
                    name: "Accessibility",
                    detail: "Lets Switch catch \(mainHotkeys ?? "its hotkeys").",
                    granted: model.accessibility,
                    open: model.openAccessibility
                )
                row(
                    name: "Screen Recording",
                    detail: "Optional: live thumbnails of your windows.",
                    granted: model.screenCapture,
                    open: model.openScreenCapture
                )
            }

            HStack {
                if model.allGranted {
                    Label(readyText, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.system(size: 12, weight: .medium))
                } else {
                    Text("Click Open System Settings and turn on Switch. This window updates on its own.")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if model.accessibility && model.requiresScreenCapture && !model.screenCapture {
                    Button("Continue without thumbnails") {
                        SwitchPreferences.shared.showThumbnails = false
                        model.refresh()
                    }
                    .controlSize(.small)
                }
                if showsDone && model.allGranted {
                    Button("Done") { host.window?.performClose(nil) }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        // In Settings it fills the tab like the other tabs' cards; as its own window it keeps a fixed width.
        .padding(showsDone ? 20 : 24)
        .frame(width: showsDone ? 440 : nil)
        .frame(maxWidth: showsDone ? nil : .infinity, alignment: .leading)
        .themedText()
        .background(HostWindowReader(host: host))
        .onAppear { model.startPolling() }
        .onDisappear { model.stopPolling() }
    }

    private func row(name: String, detail: String, granted: Bool, open: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 18))
                .foregroundStyle(granted ? Color.green : Theme.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 13, weight: .medium))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(granted ? "Granted" : "Not granted")
            Spacer(minLength: 8)
            Button(granted ? "Granted" : "Open System Settings", action: open)
                .disabled(granted)
                .accessibilityLabel(granted ? "\(name) granted" : "Open System Settings for \(name)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(SettingsRowBackground())
    }
}

/// Settings' Permissions tab: the onboarding rows with their own polling model.
struct PermissionsTabView: View {
    @StateObject private var perms = OnboardingModel()

    var body: some View {
        ScrollView {
            OnboardingView(showsDone: false).environmentObject(perms)
        }
    }
}

/// The window the onboarding view sits in, so Done closes that window and not whichever is key.
private final class HostWindow {
    weak var window: NSWindow?
}

private struct HostWindowReader: NSViewRepresentable {
    let host: HostWindow

    func makeNSView(context: Context) -> NSView { ReaderView(host: host) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class ReaderView: NSView {
        let host: HostWindow
        init(host: HostWindow) {
            self.host = host
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            host.window = window
        }
    }
}
