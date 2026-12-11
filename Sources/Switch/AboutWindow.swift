import AppKit
import SwiftUI

struct AboutView: View {
    @ObservedObject private var prefs = SwitchPreferences.shared

    var body: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 0)
            if let icon = NSImage(named: "AppIcon") {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 96, height: 96)
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                    .accessibilityHidden(true)
            }
            VStack(spacing: 4) {
                Text("Switch")
                    .font(.system(size: 22, weight: .semibold))
                Text("Version \(BuildInfo.versionLine)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if let stamp = BuildInfo.stamp {
                    Text(stamp)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                }
            }
            Text("Keyboard-driven window switcher for macOS.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)

            HStack(spacing: 8) {
                AboutPill(title: "Website", url: "https://switch-dev.sanyamgarg.com")
                AboutPill(title: "Source", url: "https://github.com/Sanyam-G/switch")
                AboutPill(title: "☕ Coffee", url: "https://www.paypal.com/paypalme/sanyamg0")
            }

            Button {
                AppDelegate.shared?.sparkleUpdater?.checkForUpdates()
            } label: {
                Text("Check for updates…")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(prefs.accent.color.opacity(0.14))
                    .foregroundStyle(prefs.accent.color)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)
            Text("© 2026 Sanyam Garg")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .padding(.bottom, 12)
        }
        .frame(width: 380, height: 340)
        .padding(.vertical, 8)
    }
}

private struct AboutPill: View {
    let title: String
    let url: String
    var body: some View {
        Link(title, destination: URL(string: url)!)
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.06))
            .foregroundStyle(.primary)
            .clipShape(Capsule())
    }
}

enum BuildInfo {
    static var versionLine: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "\(v) (\(b))"
    }
    static var stamp: String? {
        let info = Bundle.main.infoDictionary
        guard let commit = info?["BuildCommit"] as? String,
              let date = info?["BuildDate"] as? String,
              !commit.isEmpty else { return nil }
        return "\(commit) · \(date)"
    }
}
