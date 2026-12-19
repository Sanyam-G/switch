import AppKit
import Carbon.HIToolbox
import Combine
import IOKit
import SwiftUI
import Sparkle

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Under the SwiftUI lifecycle NSApp.delegate is SwiftUI's own wrapper, so casting it to AppDelegate finds nothing (#127).
    private(set) static weak var shared: AppDelegate?

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    private lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: self
    )
    var sparkleUpdater: SPUUpdater? { updaterController.updater }
    private var model: SwitchModel?
    private var hotkey: HotkeyManager?
    private var window: SwitcherWindow?
    private var statusBar: StatusBarController?
    private var onboardingModel: OnboardingModel?
    private var onboardingWindow: NSWindow?
    private var focusTracker: FocusTracker?
    private var servicesStarted = false
    private var installationMonitor: InstallationMonitor?
    private var watchdog: Timer?
    private var clickAwayMonitor: Any?
    private var pendingPresent: DispatchWorkItem?
    /// The menu bar warning last logged, so each change is logged once.
    private var loggedWarning: String?
    private var cancellables: Set<AnyCancellable> = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        DebugSnapshot.runIfRequested()
        #endif
        NSApp.setActivationPolicy(.accessory)
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
        Diagnostics.markLaunch()
        HotkeyManager.log.notice("Switch \(BuildInfo.versionLine, privacy: .public) launched, Accessibility \(AXIsProcessTrusted()), Screen Recording \(CGPreflightScreenCaptureAccess())")

        let model = SwitchModel()
        NotificationCenter.default.publisher(for: OtherSpaceTitles.didChange)
            .sink { [weak model] _ in model?.titlesArrived() }
            .store(in: &cancellables)
        let window = SwitcherWindow(model: model)
        let hotkey = HotkeyManager()

        // Most tap callbacks force a pending picker onto screen before acting.
        let present: () -> Void = { [weak self] in self?.presentNowIfPending() }

        hotkey.onArm = { [weak self] style in
            model.arm(style)
            window.prepare()
            self?.schedulePresent()
        }
        hotkey.onAdvance = { reverse, clamp in
            present()
            model.advance(reverse: reverse, clamp: clamp)
        }
        hotkey.onShiftStep = { undo in
            if undo {
                model.undoShiftStep()
            } else {
                present()
                model.shiftStepBack()
            }
        }
        hotkey.onCommit = { [weak self] quick in self?.finish(commit: true, stickyQuickTap: quick) }
        model.commitAndDismiss = { [weak self] in self?.finish(commit: true) }
        let cancelAndDismiss: () -> Void = { [weak self] in self?.finish(commit: false) }
        hotkey.onCancel = cancelAndDismiss
        model.cancelAndDismiss = cancelAndDismiss
        // Closes from outside the picker say why, so a log shows what ended an arm (#211).
        let cancelBecause: (String) -> Void = { reason in
            if model.visible { HotkeyManager.log.notice("closing the picker: \(reason, privacy: .public)") }
            cancelAndDismiss()
        }
        hotkey.onCloseSelected = { present(); model.closeSelected() }
        hotkey.onQuitSelected = { present(); model.quitSelected() }
        hotkey.onHideSelected = { present(); model.hideSelected() }
        hotkey.onNavigate = { present(); model.navigate(direction: $0) }
        hotkey.onPickIndex = { present(); model.pickIndex($0) }
        hotkey.onPickSelectOnly = { present(); model.selectIndex($0) }
        hotkey.onFilterAppend = { present(); model.appendFilter($0) }
        hotkey.onFilterBackspace = { present(); model.backspaceFilter() }
        hotkey.onStickyToggle = {
            SwitchPreferences.shared.stickyMode.toggle()
        }
        hotkey.onOpenSettings = {
            MainActor.assumeIsolated { SettingsWindow.shared.show() }
        }

        SwitchPreferences.shared.$appearance
            .sink { NSApp.appearance = $0.nsAppearance }
            .store(in: &cancellables)
        // present() sizes the panel, so settings changes need no resize here.
        SwitchPreferences.shared.$showThumbnails
            .dropFirst()
            .sink { [weak self] enabled in
                if enabled && CGPreflightScreenCaptureAccess() == false {
                    self?.showOnboarding()
                }
            }
            .store(in: &cancellables)
        SwitchPreferences.shared.$hideMenuBarIcon
            .dropFirst()
            .sink { [weak self] hidden in
                self?.statusBar?.setHidden(hidden)
            }
            .store(in: &cancellables)

        self.model = model
        self.hotkey = hotkey
        installationMonitor = InstallationMonitor(bundle: Bundle.main.bundleURL, executable: Bundle.main.executableURL) {
            HotkeyManager.log.notice("Switch was moved or replaced, releasing the keyboard and quitting")
            hotkey.retire()
            NSApp.terminate(nil)
        }
        self.window = window
        self.statusBar = StatusBarController()
        self.onboardingModel = OnboardingModel()
        let focusTracker = FocusTracker()
        focusTracker.onWindowEvent = { [weak model] in
            MainActor.assumeIsolated { model?.refreshSoon() }
        }
        self.focusTracker = focusTracker

        _ = updaterController

        // Hotkeys need only Accessibility; a missing or reset Screen Recording grant just loses thumbnails (#198).
        startServicesIfNeeded()
        if !OnboardingModel.requiredGranted { showOnboarding() }

        // Watchdog: installs the tap as soon as Accessibility is granted. Armed with no panel on screen
        // means the tap is consuming keystrokes for a picker that doesn't exist (the "keyboard stops
        // working until Switch quits" report), so clear it, and HotkeyManager.checkArm lets go of an arm
        // whose release never came. model.arm sets visible before scheduling the present.
        watchdog = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.startServicesIfNeeded()
                let trusted = AXIsProcessTrusted()
                if self.servicesStarted { self.hotkey?.syncTap(trusted: trusted) }
                let tapMissing = self.servicesStarted && self.hotkey?.tapIsMissing(trusted: trusted) == true
                let warning = Self.hotkeyWarning(tapMissing: tapMissing)
                if warning != self.loggedWarning {
                    // Only fixed text and the Secure Input app's name.
                    HotkeyManager.log.notice("menu bar warning: \(warning ?? "none", privacy: .public)")
                    self.loggedWarning = warning
                }
                self.statusBar?.setWarning(warning)
                guard let hotkey = self.hotkey, let model = self.model, let window = self.window else { return }
                guard hotkey.isArmed else { return }
                let orderedIn = window.isVisible
                let unoccluded = window.occlusionState.contains(.visible)
                hotkey.logLongArm(orderedIn: orderedIn, unoccluded: unoccluded)
                if !model.visible {
                    if hotkey.clearShownArm() { HotkeyManager.logDisarm(.noPicker) }
                } else if self.pendingPresent == nil && !orderedIn {
                    // Off screen with model.visible set. The likely cause is Switch being hidden, which is unproven (#211).
                    HotkeyManager.log.error("picker open but not on screen, closing it")
                    Diagnostics.count(.pickerOffScreen)
                    cancelAndDismiss()
                } else {
                    hotkey.checkArm(hidden: self.pendingPresent == nil && !unoccluded)
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: .switchRecorderBegan, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.model?.visible == true { cancelBecause("shortcut recording started") }
                self?.hotkey?.setSuspended(true)
            }
        }
        NotificationCenter.default.addObserver(
            forName: .switchRecorderEnded, object: nil, queue: .main
        ) { [weak self] _ in
            self?.hotkey?.setSuspended(false)
        }

        // Nothing releases ⌘ across sleep, lock or a user switch: on return the watchdog would commit the
        // stale selection, and a sticky picker would keep eating keys (#211).
        let ws = NSWorkspace.shared.notificationCenter
        for (name, reason) in [(NSWorkspace.willSleepNotification, "Mac going to sleep"),
                               (NSWorkspace.screensDidSleepNotification, "displays went to sleep"),
                               (NSWorkspace.sessionDidResignActiveNotification, "user switched away")] {
            ws.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { cancelBecause(reason) }
            }
        }
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { cancelBecause("screen locked") }
        }

        // A click in another app while the picker floats (sticky mode) should
        // dismiss it; otherwise the panel lingers and the tap keeps eating keys.
        // Global monitors never see events routed to our own panel.
        clickAwayMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.model?.visible == true else { return }
                cancelBecause("click in another app")
            }
        }
    }

    // Relaunching while already running reopens Settings and restores the menu bar icon if it was dragged off.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusBar?.setHidden(UserDefaults.standard.bool(forKey: SwitchPreferences.hideMenuBarIconKey))
        // Accessibility alone runs Switch (#198); Settings → Permissions covers Screen Recording.
        if AXIsProcessTrusted() {
            SettingsWindow.shared.show()
        } else {
            showOnboarding()
        }
        return true
    }

    /// For Copy diagnostics. No hotkey state before Accessibility lets the tap start.
    var diagnosticsState: (hotkeys: HotkeyManager.DiagnosticsState?, warning: String?) {
        (servicesStarted ? hotkey?.diagnosticsState : nil, loggedWarning)
    }

    /// Shown in the menu bar when macOS keeps keys from reaching the tap (#198).
    private static func hotkeyWarning(tapMissing: Bool) -> String? {
        if !AXIsProcessTrusted() { return "Hotkeys off: Accessibility is not granted" }
        // Granted but refused. A stale grant after an update is one cause, and re-adding Switch fixed that (#167).
        if tapMissing { return "Hotkeys off: macOS refused them. Re-adding Switch in Accessibility may help" }
        guard IsSecureEventInputEnabled() else { return nil }
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        let users = IORegistryEntryCreateCFProperty(root, "IOConsoleUsers" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [[String: Any]]
        let pid = users?.lazy.compactMap { $0["kCGSSessionSecureInputPID"] as? Int }.first
        let app = pid.flatMap { NSRunningApplication(processIdentifier: pid_t($0))?.localizedName } ?? "another app"
        return "Hotkeys paused: Secure Input is on in \(app)"
    }

    func openFromMenu() {
        hotkey?.openFromMenu()
    }

    private func schedulePresent() {
        cancelPendingPresent()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingPresent = nil
            self?.window?.present()
        }
        pendingPresent = work
        let ms = SwitchPreferences.storedActivationDelay
        DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000.0, execute: work)
    }

    private func presentNowIfPending() {
        guard pendingPresent != nil else { return }
        cancelPendingPresent()
        window?.present()
    }

    /// Every way the picker closes. clearShownArm leaves alone an arm the tap made after this one,
    /// so a stale close can't strand a fresh picker with nothing armed.
    @MainActor private func finish(commit: Bool, stickyQuickTap: Bool = false) {
        let interval = Perf.begin("Finish")
        if model?.visible == true {
            let keys = hotkey?.keysTakenThisArm ?? 0
            HotkeyManager.log.notice("\(commit ? "commit" : "cancel", privacy: .public)\(stickyQuickTap ? " (sticky quick tap)" : "", privacy: .public), picker \(self.pendingPresent == nil ? "shown" : "not shown yet", privacy: .public), open \(self.model?.msSinceArm ?? 0) ms, keys taken \(keys)")
        }
        cancelPendingPresent()
        hotkey?.clearShownArm()
        // Off screen first, so the picker goes on release and doesn't sit frozen through commit's AX calls.
        // The panel never activates or becomes key, so this changes nothing the focus path depends on.
        window?.dismiss()
        if commit { model?.commit(stickyQuickTap: stickyQuickTap) } else { model?.cancel() }
        if let interval { Perf.signposter.endInterval("Finish", interval, "commit \(commit)") }
    }

    private func cancelPendingPresent() {
        pendingPresent?.cancel()
        pendingPresent = nil
    }

    private func startServicesIfNeeded() {
        // A failed start leaves servicesStarted false so the watchdog tries again.
        guard !servicesStarted, hotkey?.start() == true else { return }
        servicesStarted = true
        // The tap is live now; onboarding or Sparkle went .regular only while it couldn't be, whatever window is still up.
        NSApp.setActivationPolicy(.accessory)
        WindowStore.shared.refresh()
        MainActor.assumeIsolated { model?.startPrewarm() }
        focusTracker?.start()
    }

    private func showOnboarding() {
        guard let onboardingModel else { return }
        if onboardingWindow == nil {
            let host = NSHostingController(rootView: OnboardingView().environmentObject(onboardingModel))
            let win = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 440, height: 260),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            win.title = "Switch"
            Theme.style(win)
            win.contentViewController = host
            win.center()
            win.isReleasedWhenClosed = false
            win.delegate = self
            onboardingWindow = win
        }
        comeForward()
        onboardingWindow?.makeKeyAndOrderFront(nil)
        onboardingWindow?.orderFrontRegardless()
    }

    /// An accessory app's windows are invisible to app switchers, so go .regular (Dock, ⌘-Tab), but only
    /// before the tap runs: an inactive .regular app's activate() is ignored, breaking switching.
    private func comeForward() {
        if !servicesStarted { NSApp.setActivationPolicy(.regular) }
        NSApp.activate(ignoringOtherApps: true)
    }
}

extension AppDelegate: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win == onboardingWindow else { return }
        onboardingModel?.stopPolling()
        onboardingWindow = nil
        demoteIfNoWindows()
    }
}

extension AppDelegate: SPUStandardUserDriverDelegate {
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        comeForward()
    }

    func standardUserDriverWillFinishUpdateSession() {
        demoteIfNoWindows()
    }
}
