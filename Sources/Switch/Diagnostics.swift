import AppKit
import ApplicationServices
import Carbon.HIToolbox
import OSLog

/// Copy diagnostics in About and the menu bar (#211, #198, #217): version, permissions, event tap state,
/// displays and Spaces, settings that change input, and Switch's recent log lines, as text on the pasteboard.
/// Nothing goes over the network or to disk. Window titles and typed keys are never logged, so they can't
/// end up here either; log lines with a private field read <private>.
enum Diagnostics {
    static let subsystem = "com.sanyamgarg.switch"

    /// Things that happened to the event tap since launch. Bumped from the tap thread and main.
    enum Counter: Int, CaseIterable {
        case tapInstalled, tapCreateFailed, tapDisabledByTimeout, tapDisabledByUserInput
        case tapReinstalled, tapThreadRestarted, missedRelease, mainStalled, pickerOffScreen

        var label: String {
            switch self {
            case .tapInstalled: return "Installs"
            case .tapCreateFailed: return "Install failures"
            case .tapDisabledByTimeout: return "Disabled by timeout"
            case .tapDisabledByUserInput: return "Disabled by user input"
            case .tapReinstalled: return "Found off and reinstalled"
            case .tapThreadRestarted: return "Thread restarts"
            case .missedRelease: return "Missed modifier releases"
            case .mainStalled: return "Let go while main was stalled"
            case .pickerOffScreen: return "Picker closed off screen"
            }
        }
    }

    private static let counts = OSAllocatedUnfairLock(initialState: [Int](repeating: 0, count: Counter.allCases.count))
    private static let launchedAt = Date()
    /// Callers waiting on the report being collected; nil when none is.
    @MainActor private static var waiting: [@MainActor () -> Void]?

    static func count(_ counter: Counter) {
        counts.withLock { $0[counter.rawValue] += 1 }
    }

    /// At launch, so the log read starts there.
    static func markLaunch() { _ = launchedAt }

    /// Collects off the main thread (reading the log takes 2 to 8 seconds) and calls back on main once
    /// the report is on the pasteboard. A press while one is collecting waits for that one.
    @MainActor static func copy(completion: @escaping @MainActor () -> Void) {
        guard waiting == nil else {
            waiting?.append(completion)
            return
        }
        waiting = [completion]
        let sections = facts()
        let since = launchedAt
        DispatchQueue.global(qos: .userInitiated).async {
            let log = recentLog(since: since)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let report = DiagnosticsReport(generatedAt: Date(), sections: sections, logLines: log.lines, logNote: log.note)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report.text, forType: .string)
                    let done = waiting ?? []
                    waiting = nil
                    if NSWorkspace.shared.isVoiceOverEnabled {
                        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                             userInfo: [.announcement: "Diagnostics copied",
                                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
                    }
                    done.forEach { $0() }
                }
            }
        }
    }

    @MainActor private static func facts() -> [DiagnosticsReport.Section] {
        typealias R = DiagnosticsReport
        var switchRows = [("Version", BuildInfo.versionLine)]
        if let stamp = BuildInfo.stamp { switchRows.append(("Build", stamp)) }
        switchRows.append(("Bundle", Bundle.main.bundleIdentifier ?? "unknown"))
        switchRows.append(("Running for", duration(Date().timeIntervalSince(launchedAt))))

        // "Version 26.1 (Build 25B78)"
        let os = ProcessInfo.processInfo.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: "")
        let macRows = [("Version", os), ("Mac", hardwareModel())]

        let state = AppDelegate.shared?.diagnosticsState
        var permissionRows = [
            ("Accessibility", AXIsProcessTrusted() ? "granted" : "not granted"),
            ("Screen Recording", CGPreflightScreenCaptureAccess() ? "granted" : "not granted"),
            ("Secure Input", R.onOff(IsSecureEventInputEnabled()))
        ]
        permissionRows.append(("Menu bar warning", state?.warning ?? "none"))

        var tapRows: [(String, String)] = []
        if let hotkeys = state?.hotkeys {
            tapRows += [
                ("Installed", R.yesNo(hotkeys.installed)),
                ("Enabled", R.yesNo(hotkeys.enabled)),
                ("Armed now", R.yesNo(hotkeys.armed)),
                ("Paused for recording", R.yesNo(hotkeys.suspended))
            ]
        } else {
            tapRows.append(("Installed", "no, waiting for Accessibility"))
        }
        let counted = counts.withLock { $0 }
        tapRows += Counter.allCases.map { ($0.label, String(counted[$0.rawValue])) }

        let spaces = WindowEnumerator.spaceMetadata(cid: CGSMainConnectionID()).labels.values
        let fullscreen = spaces.filter(\.isFullscreen).count
        let displayRows = [
            ("Displays", String(NSScreen.screens.count)),
            ("Separate Spaces per display", R.yesNo(NSScreen.screensHaveSeparateSpaces)),
            ("Desktop Spaces", String(spaces.count - fullscreen)),
            ("Full-screen Spaces", String(fullscreen)),
            ("Windows in last sweep", WindowStore.shared.current.map {
                "\($0.windows.activeSpace.count) on this Space, \($0.windows.crossSpace.count) on others"
            } ?? "none yet")
        ]

        let config = HotkeyConfig.shared
        let hotkeyRows: [(String, String)] = [
            ("All windows", .allWindows), ("All windows, alternate", .allWindowsAlternate),
            ("Current app", .currentApp), ("Current app, alternate", .currentAppAlternate),
            ("One per app", .applications),
            ("Spaces", .spaces), ("Spaces, alternate", .spacesAlternate),
            ("Open sticky, all windows", .allWindowsSticky), ("Open sticky, current app", .currentAppSticky),
            ("Current Space", .currentSpace), ("Current display", .currentDisplay), ("Toggle sticky", .stickyToggle)
        ].compactMap { (label: String, slot: HotkeyConfig.Slot) in config[slot].map { (label, $0.displayString) } }

        let prefs = SwitchPreferences.shared
        let modes = SwitchPreferences.storedInputModes()
        let settingRows = [
            ("Sticky mode", R.onOff(prefs.stickyMode)),
            ("Activation delay", "\(Int(prefs.pickerActivationDelay)) ms"),
            ("Type to filter", R.onOff(modes.typeToFilter)),
            ("Actions follow hotkey", R.onOff(prefs.followHotkey)),
            ("Vim keys", R.onOff(modes.vim)),
            ("Home row keys", R.onOff(modes.homeRow)),
            ("Shift steps back", R.onOff(prefs.shiftTapReverses)),
            ("⌘` steps back", R.onOff(prefs.backtickReverses)),
            ("Cross-Space windows", R.onOff(prefs.showCrossSpace)),
            ("Current display only", R.onOff(prefs.currentDisplayOnly)),
            ("Thumbnails", R.onOff(prefs.showThumbnails)),
            ("Vertical list", R.onOff(prefs.verticalList)),
            ("Click only", R.onOff(prefs.clickOnly)),
            ("Mouse off", R.onOff(prefs.disableMouse)),
            ("Excluded apps", String(prefs.blacklist.count)),
            ("Pass-through apps", String(prefs.passthroughApps.count))
        ]

        return [
            .init(title: "Switch", rows: switchRows),
            .init(title: "macOS", rows: macRows),
            .init(title: "Permissions", rows: permissionRows),
            .init(title: "Event tap", rows: tapRows),
            .init(title: "Displays and Spaces", rows: displayRows),
            .init(title: "Hotkeys", rows: hotkeyRows),
            .init(title: "Settings", rows: settingRows)
        ]
    }

    /// This process's own entries only; no entitlement needed. Debug-level lines are never kept, info lines while in memory.
    private static func recentLog(since: Date) -> (lines: [String], note: String?) {
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let entries = try store.getEntries(at: store.position(date: since),
                                               matching: NSPredicate(format: "subsystem == %@", subsystem))
            let lines = DiagnosticsReport.tail(entries.lazy.compactMap { $0 as? OSLogEntryLog }.map {
                DiagnosticsReport.line(date: $0.date, level: levelName($0.level), category: $0.category, message: $0.composedMessage)
            }, limit: DiagnosticsReport.logLimit)
            return (lines, lines.isEmpty ? "No lines yet." : nil)
        } catch {
            return ([], "Couldn't read the log: \(error.localizedDescription)")
        }
    }

    private static func levelName(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: return "debug"
        case .info: return "info"
        case .notice: return "notice"
        case .error: return "error"
        case .fault: return "fault"
        default: return "other"
        }
    }

    private static func hardwareModel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "unknown" }
        var bytes = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &bytes, &size, nil, 0)
        return String(cString: bytes)
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds) / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        return hours < 48 ? "\(hours) h \(minutes % 60) min" : "\(hours / 24) days"
    }
}
