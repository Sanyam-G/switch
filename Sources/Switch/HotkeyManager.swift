import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import os

final class HotkeyManager {
    enum Mode { case allWindows, applications, currentApp, spaces }
    enum Direction { case left, right, up, down, first, last }

    /// How a binding arms the picker: base mode plus per-binding overrides (#131, #130).
    struct ArmStyle {
        let mode: Mode
        var sticky = false
        var currentSpaceOnly = false
        var currentDisplayOnly = false
        /// Shift held at arm: start from the least-recent window, like native ⌘⇧Tab (#144).
        var reverse = false
        var modifierString = "⌘"
        var fromMenu = false
    }

    private static let armSlots: [(slot: HotkeyConfig.Slot, style: ArmStyle)] = [
        (.allWindows, ArmStyle(mode: .allWindows)),
        (.allWindowsAlternate, ArmStyle(mode: .allWindows)),
        (.applications, ArmStyle(mode: .applications)),
        (.spaces, ArmStyle(mode: .spaces)),
        (.spacesAlternate, ArmStyle(mode: .spaces)),
        (.currentApp, ArmStyle(mode: .currentApp)),
        (.currentAppAlternate, ArmStyle(mode: .currentApp)),
        (.allWindowsSticky, ArmStyle(mode: .allWindows, sticky: true)),
        (.currentAppSticky, ArmStyle(mode: .currentApp, sticky: true)),
        (.currentSpace, ArmStyle(mode: .allWindows, currentSpaceOnly: true)),
        (.currentDisplay, ArmStyle(mode: .allWindows, currentDisplayOnly: true))
    ]

    /// Not NSLog: macOS 26 shows its text as <private> in `log show`, so bug reports came back blank.
    static let log = Logger(subsystem: "com.sanyamgarg.switch", category: "hotkeys")

    var onArm: ((ArmStyle) -> Void)?
    /// (reverse, clamp): clamp is set for held keys so they stop at the ends (#200).
    var onAdvance: ((Bool, Bool) -> Void)?
    /// Shift pressed alone steps back (false); a chord then undoes that step (true) (#199).
    var onShiftStep: ((Bool) -> Void)?
    /// True for a sticky-mode quick tap: the picker never showed, so commit the previous window (#96).
    var onCommit: ((Bool) -> Void)?
    var onCancel: (() -> Void)?
    var onCloseSelected: (() -> Void)?
    var onQuitSelected: (() -> Void)?
    var onHideSelected: (() -> Void)?
    var onNavigate: ((Direction) -> Void)?
    var onPickIndex: ((Int) -> Void)?
    var onPickSelectOnly: ((Int) -> Void)?
    var onFilterAppend: ((Character) -> Void)?
    var onFilterBackspace: (() -> Void)?
    var onStickyToggle: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    private let stateLock = NSLock()
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var armedBinding: HotkeyBinding?
    private var armedSticky = false
    private var armedAt: Date?
    /// Bumped per arm. shownArmGen is the last one main received, so main never clears an arm it hasn't seen.
    private var armGen = 0
    private var shownArmGen = 0
    private var keysWhileArmed = 0
    /// The keyboard's own state didn't show the modifier when the arm began: another app posted the key
    /// (remote control, keyboard sharing) or rewrote its flags (a modifier remapper's tap). checkArm doesn't
    /// go by that state for such an arm.
    private var armedUntracked = false
    /// Main thread only: the arm age logLongArm last wrote a line at.
    private var longArmLoggedAt = 0
    private var advanced = false
    private var lastShift = false
    /// Shift's press stepped back and nothing else followed yet, so a key now makes it a chord to undo (#199).
    private var shiftTapPending = false
    private var shiftRepeating = false
    /// Bumped on every Shift edge and key, so a stale repeat timer stops.
    private var shiftGen = 0
    private var suspended = false
    /// Read on the tap thread; NSWorkspace is only safe to query from main.
    private var frontmostBundleID: String?
    /// Read on the tap thread; TIS calls hit TSM, which is only safe from main.
    private var layoutData: Data?
    private var keyboardType: UInt32 = 0

    private var tapThread: Thread?
    private var tapRunLoop: CFRunLoop?
    private let tapReady = DispatchSemaphore(value: 0)

    private static let stickyQuickTapMS: Double = 200
    private static let shiftRepeatExtraDelay: TimeInterval = 0.25
    private var retired = false
    private var recovery = ArmCheck.TapRecovery()
    private var healthTimer: Timer?
    private var tapPingPending = false
    private var tapMissingChecks = 0
    private var tapCounts = ArmCheck.TapCounts()
    private var sessionActive = true
    /// Main thread. Reset for each arm, so one arm's readings never count toward the next.
    private var tickCounts = ArmCheck.TickCounts()
    private var tickArmGen = 0
    /// When the tap last pinged main while armed, nil once main answers. ProcessInfo.systemUptime.
    private var mainPingAt: TimeInterval?

    private static let kcEscape = CGKeyCode(kVK_Escape)
    private static let kcReturn = CGKeyCode(kVK_Return)
    private static let kcKeypadEnter = CGKeyCode(kVK_ANSI_KeypadEnter)
    private static let kcDelete = CGKeyCode(kVK_Delete)
    private static let kcLeftArrow = CGKeyCode(kVK_LeftArrow)
    private static let kcRightArrow = CGKeyCode(kVK_RightArrow)
    private static let kcDownArrow = CGKeyCode(kVK_DownArrow)
    private static let kcUpArrow = CGKeyCode(kVK_UpArrow)
    private static let kcHome = CGKeyCode(kVK_Home)
    private static let kcEnd = CGKeyCode(kVK_End)
    private static let kcBacktick = CGKeyCode(kVK_ANSI_Grave)
    private static let kcDigits: [CGKeyCode] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    private static let kcKeypadDigits: [CGKeyCode] = [83, 84, 85, 86, 87, 88, 89, 91, 92]

    /// False when Accessibility isn't granted yet, so the caller retries instead of treating hotkeys as running.
    @discardableResult
    func start() -> Bool {
        // No prompt: start() is polled, and onboarding's Open Settings already prompts.
        guard AXIsProcessTrusted() else { return false }
        startTapThread()
        installWakeObserver()
        installFrontmostObserver()
        installLayoutObserver()
        startHealthCheck()
        return true
    }

    private func startTapThread() {
        guard tapThread == nil else { return }
        let thread = Thread { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            self.tapRunLoop = CFRunLoopGetCurrent()
            self.stateLock.unlock()
            self.installTap()
            self.tapReady.signal()
            while true {
                let result = CFRunLoopRunInMode(.defaultMode, 3600, false)
                if result == .finished { Thread.sleep(forTimeInterval: 1.0) }
            }
        }
        thread.name = "com.sanyamgarg.switch.eventtap"
        thread.qualityOfService = .userInteractive
        tapThread = thread
        thread.start()
        _ = tapReady.wait(timeout: .now() + 1.0)
    }

    private func performOnTapThread(_ block: @escaping () -> Void) {
        stateLock.lock()
        let rl = tapRunLoop
        stateLock.unlock()
        guard let rl else { return }
        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            // A thread abandoned by restartTapThread may unstick later; its queued work must not touch the new tap.
            guard let self else { return }
            self.stateLock.lock()
            let current = self.tapRunLoop === CFRunLoopGetCurrent()
            self.stateLock.unlock()
            if current { block() }
        }
        CFRunLoopWakeUp(rl)
    }

    /// Main thread. The tap thread is stuck (a callback never returned), so work queued to it never runs
    /// and reload() can't heal it. Abandon it and start a fresh one.
    // ponytail: leaks the stuck thread instead of killing it; Foundation has no safe way to kill one.
    private func restartTapThread() {
        stateLock.lock()
        tapRunLoop = nil
        tapPingPending = false
        stateLock.unlock()
        dropTap()
        Self.log.error("event tap thread stopped responding, restarting it")
        Diagnostics.count(.tapThreadRestarted)
        // The old thread may still hold a press the new tap never saw released.
        clearArmed()
        onCancel?()
        tapThread = nil
        startTapThread()
    }

    /// Main thread. Invalidating the port also removes its source from the tap thread's run loop.
    private func dropTap() {
        stateLock.lock()
        let oldTap = tap
        tap = nil
        source = nil
        stateLock.unlock()
        if let oldTap { killTap(oldTap) }
    }

    /// A queued reload or timeout must never resurrect this process's tap after an upgrade.
    func retire() {
        healthTimer?.invalidate()
        stateLock.lock()
        retired = true
        clearArmedLocked()
        stateLock.unlock()
        dropTap()
        onCancel?()
    }

    /// Main thread, every second. ArmCheck.syncTap decides; this carries it out.
    func syncTap(trusted: Bool) {
        let (step, back) = ArmCheck.syncTap(&tapCounts, sessionActive: sessionActive, trusted: trusted, tapLive: tapIsLive)
        if back { Self.log.notice("Accessibility is back") }
        switch step {
        case .none:
            break
        case .reinstall:
            reload()
        case .drop(let first):
            if first { Self.log.error("Accessibility is off, removing the event tap") }
            dropTap()
            // Every time: an arm the tap queued before it went can still open a picker no key could close.
            clearArmed()
            onCancel?()
        }
    }

    /// Main thread.
    func setSessionActive(_ active: Bool) {
        sessionActive = active
        tapCounts = ArmCheck.TapCounts()
        if active { reinstallIfNeeded() }
    }

    /// Main thread, every second. A reload leaves no tap for a moment, so only three checks in a row count.
    func tapIsMissing(trusted: Bool) -> Bool {
        stateLock.lock()
        let missing = trusted && tap == nil
        stateLock.unlock()
        tapMissingChecks = missing ? tapMissingChecks + 1 : 0
        return tapMissingChecks >= 3
    }

    private func uninstallTap() {
        stateLock.lock()
        let tap = self.tap
        let source = self.source
        self.tap = nil
        self.source = nil
        stateLock.unlock()
        if let tap { killTap(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes) }
    }

    private func killTap(_ tap: CFMachPort) {
        CGEvent.tapEnable(tap: tap, enable: false)
        // Without this a replaced tap can stay registered with the window server.
        CFMachPortInvalidate(tap)
    }

    /// Sleep/wake + screensaver-end can leave the tap in a disabled state that
    /// `tapDisabledByTimeout` doesn't always cover. Listen explicitly and
    /// reinstall.
    private func installWakeObserver() {
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.reinstallIfNeeded()
            }
        }
        for (name, active) in [(NSWorkspace.sessionDidResignActiveNotification, false),
                               (NSWorkspace.sessionDidBecomeActiveNotification, true)] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.setSessionActive(active)
            }
        }
    }

    private func installFrontmostObserver() {
        setFrontmost(NSWorkspace.shared.frontmostApplication)
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            self?.setFrontmost(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
    }

    private func setFrontmost(_ app: NSRunningApplication?) {
        stateLock.lock()
        frontmostBundleID = app?.bundleIdentifier
        stateLock.unlock()
    }

    private func installLayoutObserver() {
        refreshLayoutData()
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
            object: nil, queue: .main
        ) { [weak self] _ in
            self?.refreshLayoutData()
        }
    }

    private func refreshLayoutData() {
        let data = KeyName.layoutData()
        let type = UInt32(LMGetKbdType())
        stateLock.lock()
        layoutData = data
        keyboardType = type
        stateLock.unlock()
    }

    /// Hotkeys go to pass-through apps (VMs, remote desktops) instead of arming the picker.
    /// Once armed, keep handling them so cycling onto such an app doesn't drop the picker.
    private func shouldPassThrough(armed: Bool) -> Bool {
        guard !armed else { return false }
        stateLock.lock()
        let bid = frontmostBundleID
        stateLock.unlock()
        guard let bid else { return false }
        let apps = UserDefaults.standard.stringArray(forKey: SwitchPreferences.passthroughAppsKey) ?? []
        return apps.contains(bid)
    }

    /// The key and modifiers of any hotkey the tap acts on before the armed keys: arm slots, ⌘` and the sticky toggle.
    private func isTrigger(keyCode kc: CGKeyCode, flags: CGEventFlags) -> Bool {
        if kc == Self.kcBacktick && flags.contains(.maskCommand) { return true }
        let config = HotkeyConfig.shared
        if config[.stickyToggle]?.matchesTrigger(keyCode: kc, flags: flags) == true { return true }
        return Self.armSlots.contains { config[$0.slot]?.matchesTrigger(keyCode: kc, flags: flags) == true }
    }

    /// Defense in depth: even with timeout + wake handlers, occasionally a tap
    /// ends up disabled (TCC blip, run-loop weirdness). Cheap to check.
    private func startHealthCheck() {
        healthTimer?.invalidate()
        healthTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            self?.checkHealth()
        }
    }

    /// Pings the tap thread each tick. If last tick's ping never ran, the thread is stuck.
    private func checkHealth() {
        stateLock.lock()
        let stuck = tapPingPending
        tapPingPending = true
        stateLock.unlock()
        if stuck {
            restartTapThread()
            return
        }
        performOnTapThread { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            self.tapPingPending = false
            self.stateLock.unlock()
        }
        reinstallIfNeeded()
    }

    private var tapIsLive: Bool {
        stateLock.lock()
        let tap = self.tap
        stateLock.unlock()
        return tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false
    }

    /// Does nothing in a background user session; setSessionActive reinstalls on the way back.
    private func reinstallIfNeeded() {
        guard sessionActive, !tapIsLive else { return }
        stateLock.lock()
        let missing = tap == nil
        stateLock.unlock()
        // With Accessibility off there is no tap on purpose (syncTap); that isn't a repair.
        if AXIsProcessTrusted() {
            Self.log.notice("event tap \(missing ? "missing" : "disabled", privacy: .public), reinstalling it")
            Diagnostics.count(.tapReinstalled)
        }
        reload()
    }

    private func installTap() {
        stateLock.lock()
        let stopped = retired
        stateLock.unlock()
        guard !stopped else { return }
        // A reload can land after Accessibility was turned off. No tap means keys pass through.
        guard AXIsProcessTrusted() else { return }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        let info = Unmanaged.passUnretained(self).toOpaque()
        let cb: CGEventTapCallBack = { _, type, event, userInfo in
            if Perf.on { Perf.signposter.emitEvent("Key event", "type \(type.rawValue)") }
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let mgr = Unmanaged<HotkeyManager>.fromOpaque(userInfo).takeUnretainedValue()
            return mgr.handle(type: type, event: event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: cb,
            userInfo: info
        ) else {
            Self.log.error("failed to create event tap")
            Diagnostics.count(.tapCreateFailed)
            return
        }
        let src = CFMachPortCreateRunLoopSource(nil, tap, 0)
        // A thread restartTapThread abandoned mid-install must not publish a second live tap.
        stateLock.lock()
        let owner = !retired && tapRunLoop === CFRunLoopGetCurrent()
        if owner {
            self.tap = tap
            self.source = src
        }
        stateLock.unlock()
        guard owner else {
            CFMachPortInvalidate(tap)
            return
        }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        Self.log.notice("event tap installed, enabled \(CGEvent.tapIsEnabled(tap: tap))")
        Diagnostics.count(.tapInstalled)
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            Self.log.error("macOS disabled the event tap by \(type == .tapDisabledByTimeout ? "timeout" : "user input", privacy: .public)")
            Diagnostics.count(type == .tapDisabledByTimeout ? .tapDisabledByTimeout : .tapDisabledByUserInput)
            stateLock.lock()
            let retry = !retired && recovery.shouldEnable(at: ProcessInfo.processInfo.systemUptime)
            let tap = self.tap
            let cancel = !retry && armedBinding != nil
            if cancel { clearArmedLocked() }
            stateLock.unlock()
            guard retry, let tap else {
                if cancel { onMain { $0.onCancel?() } }
                return Unmanaged.passUnretained(event)
            }
            CGEvent.tapEnable(tap: tap, enable: true)
            // A release while the tap was off never reached us (#211).
            recoverIfReleaseWasMissed()
            return Unmanaged.passUnretained(event)
        }

        stateLock.lock()
        let isSuspended = suspended || retired
        stateLock.unlock()
        if isSuspended { return Unmanaged.passUnretained(event) }

        let flags = event.flags
        let cmd = flags.contains(.maskCommand)
        let shift = flags.contains(.maskShift)
        let kc = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        if type == .keyDown {
            stateLock.lock()
            // Any key while Shift is down makes it a chord (⇧⌘W), not a reverse tap (#143), so
            // take back the step Shift's press made unless it was already repeating (#199).
            let undoShiftStep = shiftTapPending && !shiftRepeating
            shiftTapPending = false
            shiftGen &+= 1
            let activeBinding = armedBinding, sticky = armedSticky
            let now = ProcessInfo.processInfo.systemUptime
            let pingAge = mainPingAt.map { now - $0 }
            let ping = activeBinding != nil && mainPingAt == nil
            if ping { mainPingAt = now }
            stateLock.unlock()
            if ping {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.stateLock.lock()
                    self.mainPingAt = nil
                    self.stateLock.unlock()
                }
            }
            if undoShiftStep {
                onMain { $0.onShiftStep?(true) }
            }
            let trigger = activeBinding != nil && isTrigger(keyCode: kc, flags: flags)

            // Ahead of everything else while armed: if main is stuck, nothing on main can end this arm,
            // so a key that isn't the hotkey ends it here and goes to the app. Main cancels when it's back.
            if activeBinding != nil, kc != Self.kcEscape, kc != Self.kcReturn, kc != Self.kcKeypadEnter,
               ArmCheck.mainStalled(pingAge: pingAge, trigger: trigger) {
                clearArmed()
                Self.logDisarm(.mainStalled)
                onMain { $0.onCancel?() }
                return Unmanaged.passUnretained(event)
            }

            // Ahead of the hotkey match: a key can carry a modifier that isn't down, so plain Tab
            // advances and every key is swallowed (#211). The keyboard and session states are read now,
            // not when the key was made, so ArmCheck.onKey allows for a release still queued behind it.
            if !sticky, let heldBinding = activeBinding, kc != Self.kcEscape, kc != Self.kcReturn, kc != Self.kcKeypadEnter {
                let verdict = ArmCheck.onKey(
                    sticky: false,
                    trigger: trigger,
                    event: heldBinding.modifiersHeld(flags),
                    hardware: heldBinding.modifiersHeld(CGEventSource.flagsState(.hidSystemState)),
                    session: heldBinding.modifiersHeld(CGEventSource.flagsState(.combinedSessionState)),
                    hardwareSteady: CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .flagsChanged)
                )
                switch verdict {
                case .keep:
                    break
                case .recheck:
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                        self?.recoverIfReleaseWasMissed()
                    }
                case .release(let reason):
                    clearArmed()
                    Self.logDisarm(reason)
                    onMain { $0.onCommit?(false) }
                    return Unmanaged.passUnretained(event)
                }
            }

            if let stickyBinding = HotkeyConfig.shared[.stickyToggle],
               stickyBinding.matchesTrigger(keyCode: kc, flags: flags) {
                if shouldPassThrough(armed: activeBinding != nil) { return Unmanaged.passUnretained(event) }
                onMain { $0.onStickyToggle?() }
                return nil
            }

            // Ahead of armSlots so a ⌘` binding steps back once armed; key code like the system ⌘` (#177).
            if cmd && kc == Self.kcBacktick && activeBinding != nil
                && UserDefaults.standard.bool(forKey: SwitchPreferences.backtickReversesKey) {
                stateLock.lock()
                advanced = true
                stateLock.unlock()
                onMain { $0.onAdvance?(true, isRepeat) }
                return nil
            }

            for (slot, style) in Self.armSlots {
                guard let binding = HotkeyConfig.shared[slot],
                      binding.matchesTrigger(keyCode: kc, flags: flags) else { continue }
                if shouldPassThrough(armed: activeBinding != nil) { return Unmanaged.passUnretained(event) }
                let untracked = event.getIntegerValueField(.eventSourceUnixProcessID) != 0
                    || !binding.modifiersHeld(CGEventSource.flagsState(.hidSystemState))
                armOrAdvance(style, binding: binding, shift: shift, isRepeat: isRepeat, untracked: untracked)
                return nil
            }

            if let activeBinding {
                stateLock.lock()
                keysWhileArmed += 1
                stateLock.unlock()
                let key = layoutChar(from: event)
                let (homeRow, vimNavigation, typeToFilter) = SwitchPreferences.storedInputModes()
                // ⌃⌘Q (Lock Screen) isn't ⌘Q: no primary modifiers beyond ⌘ and the binding's own.
                let actionModifierMatches = activeBinding.matchesAction(
                    flags: flags, followHotkey: PrefKeys.followHotkey.stored, sticky: sticky, filtering: typeToFilter)
                if kc == Self.kcEscape {
                    clearArmed()
                    onMain { $0.onCancel?() }
                    return nil
                }
                if kc == Self.kcReturn || kc == Self.kcKeypadEnter {
                    clearArmed()
                    onMain { $0.onCommit?(false) }
                    return nil
                }
                if typeToFilter && kc == Self.kcDelete {
                    onMain { $0.onFilterBackspace?() }
                    return nil
                }
                if actionModifierMatches && key == "w" {
                    if !isRepeat { onMain { $0.onCloseSelected?() } }
                    return nil
                }
                if key == "q" && flags.intersection(.primaryModifiers) == [.maskControl, .maskCommand] && !shift {
                    clearArmed()
                    onMain { $0.onCancel?() }
                    return Unmanaged.passUnretained(event)
                }
                if actionModifierMatches && key == "q" {
                    if !isRepeat { onMain { $0.onQuitSelected?() } }
                    return nil
                }
                // Vim's H moves left, so ⌘H needs Shift there (#171 left H out of home row keys for the same reason).
                if actionModifierMatches && key == "h" && (!vimNavigation || shift) {
                    if !isRepeat { onMain { $0.onHideSelected?() } }
                    return nil
                }
                if key == "," && (cmd || activeBinding.modifiersHeld(flags)) {
                    clearArmed()
                    onMain { $0.onCancel?(); $0.onOpenSettings?() }
                    return nil
                }
                if let direction = arrowDirection(for: kc) ?? (vimNavigation ? vimDirection(for: key) : nil) {
                    onMain { $0.onNavigate?(direction) }
                    return nil
                }
                if let index = digitIndex(for: kc)
                    ?? (homeRow ? key.flatMap { SwitchPreferences.homeRowKeys.firstIndex(of: $0) } : nil) {
                    let chain = cmd
                    onMain { chain ? $0.onPickSelectOnly?(index) : $0.onPickIndex?(index) }
                    return nil
                }
                if typeToFilter, let c = filterChar(from: event) {
                    onMain { $0.onFilterAppend?(c) }
                    return nil
                }
                // Unbound keys stay with the picker; otherwise ⌘S or ⌘X lands in the app underneath.
                return nil
            }
        }

        if type == .flagsChanged {
            stateLock.lock()
            let shiftRising = shift && !lastShift
            let shiftFalling = !shift && lastShift
            lastShift = shift
            guard armedBinding != nil else {
                stateLock.unlock()
                return Unmanaged.passUnretained(event)
            }
            let armingHeld = armedBinding?.modifiersHeld(flags) ?? false

            if shiftFalling {
                shiftTapPending = false
                shiftGen &+= 1
            }
            // Steps on press and repeats while held; a chord undoes the step, a pre-arm Shift never steps (#143, #199).
            if shiftRising && armingHeld && UserDefaults.standard.bool(forKey: SwitchPreferences.shiftTapReversesKey) {
                shiftTapPending = true
                shiftRepeating = false
                advanced = true
                shiftGen &+= 1
                let gen = shiftGen
                stateLock.unlock()
                onMain { $0.onShiftStep?(false); $0.scheduleShiftRepeat(gen, first: true) }
                return Unmanaged.passUnretained(event)
            }

            if !armingHeld {
                // Only quick if the picker hasn't shown yet, so a 0ms delay never flips back (#179).
                let delayMS = SwitchPreferences.storedActivationDelay
                let quickTapMS = min(Self.stickyQuickTapMS, delayMS)
                let quickTap = (armedAt.map { Date().timeIntervalSince($0) * 1000 < quickTapMS } ?? false) && !advanced
                if !armedSticky || quickTap {
                    let stickyQuickTap = armedSticky
                    clearArmedLocked()
                    stateLock.unlock()
                    onMain { $0.onCommit?(stickyQuickTap) }
                    return Unmanaged.passUnretained(event)
                }
            }
            stateLock.unlock()
            return Unmanaged.passUnretained(event)
        }

        return Unmanaged.passUnretained(event)
    }

    /// Main thread. Shift sends no key repeats, so follow the system repeat timing while it stays held alone.
    private func scheduleShiftRepeat(_ gen: Int, first: Bool) {
        // Longer than a key's repeat delay so a slow ⇧⌘W lands before Shift starts repeating.
        let delay = first ? NSEvent.keyRepeatDelay + Self.shiftRepeatExtraDelay : NSEvent.keyRepeatInterval
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let live = self.shiftGen == gen && self.shiftTapPending && self.armedBinding != nil
            if live { self.shiftRepeating = true }
            self.stateLock.unlock()
            guard live else { return }
            self.onAdvance?(true, true)
            self.scheduleShiftRepeat(gen, first: false)
        }
    }

    /// The tap thread never waits on main; it hands work over and returns the event.
    private func onMain(_ f: @escaping (HotkeyManager) -> Void) {
        DispatchQueue.main.async { [weak self] in self.map(f) }
    }

    func openFromMenu() {
        guard tapIsLive, !isArmed else { NSSound.beep(); return }
        let binding = HotkeyConfig.shared[.allWindows] ?? .defaultAllWindows
        armOrAdvance(ArmStyle(mode: .allWindows, sticky: true, fromMenu: true), binding: binding,
                     shift: false, isRepeat: false, untracked: false)
    }

    private func armOrAdvance(_ style: ArmStyle, binding: HotkeyBinding, shift: Bool, isRepeat: Bool, untracked: Bool) {
        var effective = style
        effective.sticky = style.sticky || UserDefaults.standard.bool(forKey: SwitchPreferences.stickyModeKey)
        effective.reverse = shift
        effective.modifierString = binding.modifierString
        stateLock.lock()
        let isFirst = armedBinding == nil
        if isFirst {
            armGen &+= 1
            armedBinding = binding
            armedSticky = effective.sticky
            armedAt = Date()
            keysWhileArmed = 0
            armedUntracked = untracked
            advanced = style.fromMenu
        } else {
            advanced = true
        }
        let gen = armGen
        stateLock.unlock()
        onMain {
            if isFirst {
                $0.stateLock.lock()
                $0.shownArmGen = gen
                let tookKeyAt = $0.armedAt
                $0.stateLock.unlock()
                // How long main was busy before it got to the arm.
                if Perf.on, let tookKeyAt {
                    Perf.signposter.emitEvent("Key to main", "\(Int(Date().timeIntervalSince(tookKeyAt) * 1_000_000)) us")
                }
                Self.log.notice("armed \(String(describing: effective.mode), privacy: .public), sticky \(effective.sticky), reverse \(effective.reverse), current Space only \(effective.currentSpaceOnly), current display only \(effective.currentDisplayOnly)")
                $0.onArm?(effective)
            } else {
                $0.onAdvance?(shift, isRepeat)
            }
        }
    }

    var isArmed: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return armedBinding != nil
    }

    /// Keys the picker took since the last arm. Counts keys, never which (#211).
    var keysTakenThisArm: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return keysWhileArmed
    }

    struct DiagnosticsState {
        let installed: Bool
        let enabled: Bool
        let armed: Bool
        let suspended: Bool
    }

    /// For Copy diagnostics.
    var diagnosticsState: DiagnosticsState {
        stateLock.lock()
        let tap = self.tap, armed = armedBinding != nil, suspended = self.suspended
        stateLock.unlock()
        return DiagnosticsState(installed: tap != nil, enabled: tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false,
                                armed: armed, suspended: suspended)
    }

    private func clearArmedLocked() {
        armedBinding = nil
        armedSticky = false
        armedAt = nil
        advanced = false
        shiftTapPending = false
        shiftRepeating = false
    }

    private func clearArmed() {
        stateLock.lock()
        clearArmedLocked()
        stateLock.unlock()
    }

    /// Main thread. Clears the arm main has shown, never a newer one whose onArm is still queued.
    /// True when there was such an arm to clear.
    @discardableResult
    func clearShownArm() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard armedBinding != nil, armGen == shownArmGen else { return false }
        clearArmedLocked()
        return true
    }

    static func logDisarm(_ reason: DisarmReason) {
        log.error("letting go of the hotkey: \(reason.rawValue, privacy: .public)")
        switch reason {
        case .keyWithoutModifier, .modifierUp, .sessionUp, .hardwareUp: Diagnostics.count(.missedRelease)
        case .mainStalled: Diagnostics.count(.mainStalled)
        case .stickyHidden, .noPicker: break
        }
    }

    /// Main thread, every second while the picker is open and armed. Lets go of an arm whose release never
    /// reached the tap, so it can't keep the keys for long whatever stopped the release (#211, #198).
    /// hidden: the panel is ordered in but none of it is on screen.
    func checkArm(hidden: Bool) {
        let hardware = CGEventSource.flagsState(.hidSystemState)
        let session = CGEventSource.flagsState(.combinedSessionState)
        stateLock.lock()
        // Never an arm whose onArm is still queued: it would open a picker with nothing armed.
        guard let binding = armedBinding, armGen == shownArmGen else {
            stateLock.unlock()
            return
        }
        if tickArmGen != armGen {
            tickArmGen = armGen
            tickCounts = ArmCheck.TickCounts()
        }
        let verdict = ArmCheck.onTick(&tickCounts, sticky: armedSticky, untracked: armedUntracked, hidden: hidden,
                                      hardware: binding.modifiersHeld(hardware), session: binding.modifiersHeld(session))
        if verdict != nil { clearArmedLocked() }
        stateLock.unlock()
        guard let verdict else { return }
        Self.logDisarm(verdict.reason)
        if verdict.commit { onCommit?(false) } else { onCancel?() }
    }

    /// Main thread, every second while armed. Says why a long arm hasn't ended; counts keys, never which (#211).
    /// Every 5 s for the first minute, then every minute: Copy diagnostics keeps only the last 200 lines,
    /// and a stuck arm must not push out the lines that show how it started.
    func logLongArm(orderedIn: Bool, unoccluded: Bool) {
        stateLock.lock()
        let age = armedAt.map { Int(Date().timeIntervalSince($0)) } ?? 0
        let sticky = armedSticky, keys = keysWhileArmed, untracked = armedUntracked
        let need = armedBinding?.cgFlags.rawValue ?? 0
        stateLock.unlock()
        guard age >= 5 else { longArmLoggedAt = 0; return }
        guard age < longArmLoggedAt || age - longArmLoggedAt >= (age < 60 ? 5 : 60) else { return }
        longArmLoggedAt = age
        let session = CGEventSource.flagsState(.combinedSessionState).rawValue
        let hardware = CGEventSource.flagsState(.hidSystemState).rawValue
        Self.log.notice("armed \(age, privacy: .public)s, sticky \(sticky, privacy: .public), keyboard untracked \(untracked, privacy: .public), panel ordered in \(orderedIn, privacy: .public), on screen \(unoccluded, privacy: .public), keys taken \(keys, privacy: .public), needs \(need, format: .hex, privacy: .public), session \(session, format: .hex, privacy: .public), hardware \(hardware, format: .hex, privacy: .public)")
    }

    func setSuspended(_ value: Bool) {
        Self.log.notice("hotkeys \(value ? "paused" : "resumed", privacy: .public) for shortcut recording")
        stateLock.lock()
        suspended = value
        if value { clearArmedLocked() }
        stateLock.unlock()
    }

    func recoverIfReleaseWasMissed() {
        let session = CGEventSource.flagsState(.combinedSessionState)
        stateLock.lock()
        guard let binding = armedBinding, !armedSticky, !binding.modifiersHeld(session) else {
            stateLock.unlock()
            return
        }
        clearArmedLocked()
        stateLock.unlock()
        Self.logDisarm(.sessionUp)
        onMain { $0.onCommit?(false) }
    }

    func reload() {
        performOnTapThread { [weak self] in
            // Several can queue while the thread is stuck; the first that works is enough.
            guard let self, !self.tapIsLive else { return }
            self.uninstallTap()
            self.installTap()
        }
    }

    // NSEvent character APIs hit TSM, which asserts main-queue on macOS 26.2+ and traps this thread.
    private func filterChar(from event: CGEvent) -> Character? {
        guard let c = layoutChar(from: event, keeping: .maskShift) else { return nil }
        if c.isLetter || c == " " || c == "-" || c == "." {
            return c
        }
        return nil
    }

    // The character the key produces on the current layout, so ⌘W is the W key on AZERTY too (#149).
    private func layoutChar(from event: CGEvent, keeping: CGEventFlags = []) -> Character? {
        // A key event's string is fixed when it's created, so clearing ⌥ on a copy still gives ç for C, and ⌃H gives 0x08.
        if !event.flags.intersection([.maskAlternate, .maskControl]).isEmpty, let c = translatedChar(from: event, keeping: keeping) {
            return c
        }
        guard let copy = event.copy() else { return nil }
        copy.flags = copy.flags.intersection(keeping)
        var length = 0
        var buffer = [UniChar](repeating: 0, count: 4)
        copy.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &buffer)
        guard length > 0, let c = String(utf16CodeUnits: buffer, count: length).first else { return nil }
        return Character(c.lowercased())
    }

    private func translatedChar(from event: CGEvent, keeping: CGEventFlags) -> Character? {
        stateLock.lock()
        let layout = layoutData
        let type = keyboardType
        stateLock.unlock()
        guard let layout else { return nil }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let shifted = keeping.contains(.maskShift) && event.flags.contains(.maskShift)
        return KeyName.translate(layout, code: code, action: kUCKeyActionDown,
                                 modifiers: shifted ? UInt32(shiftKey >> 8) : 0, kbdType: type)?.lowercased().first
    }

    private func arrowDirection(for kc: CGKeyCode) -> Direction? {
        switch kc {
        case Self.kcLeftArrow:  return .left
        case Self.kcRightArrow: return .right
        case Self.kcDownArrow:  return .down
        case Self.kcUpArrow:    return .up
        // Fn-← and Fn-→ on laptop keyboards.
        case Self.kcHome:       return .first
        case Self.kcEnd:        return .last
        default:                return nil
        }
    }

    private func vimDirection(for key: Character?) -> Direction? {
        switch key {
        case "h": return .left
        case "j": return .down
        case "k": return .up
        case "l": return .right
        default: return nil
        }
    }

    private func digitIndex(for kc: CGKeyCode) -> Int? {
        Self.kcDigits.firstIndex(of: kc) ?? Self.kcKeypadDigits.firstIndex(of: kc)
    }
}
