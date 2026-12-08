import AppKit
import ApplicationServices

/// Watches AX focused-window changes across every running app so WindowMRU
/// reflects all focus events, not just the ones Switch initiated. Without
/// this, MRU only knows about Switch-driven focus, and active-Space ordering
/// falls back to CGWindowList z-order, which clusters all of an app's
/// windows together when any one of them is raised.
///
/// Every AX call and every observer callback runs on the tracker's own thread, so an app that is slow
/// to answer while it activates never holds up the main thread and the next ⌘Tab.
/// start() and the NSWorkspace observers run on main and only hand work to that thread.
/// observersByPID is touched only on the tracker thread; `lock` guards runLoop and pending;
/// WindowMRU takes its own lock.
final class FocusTracker {
    private var observersByPID: [pid_t: AXObserver] = [:]
    private var launchToken: NSObjectProtocol?
    private var terminateToken: NSObjectProtocol?
    private var activateToken: NSObjectProtocol?
    private var thread: Thread?
    private let lock = NSLock()
    private var runLoop: CFRunLoop?
    /// Work handed over before the thread's run loop existed, run in order once it does.
    private var pending: [() -> Void] = []
    private var eventTokens: [NSObjectProtocol] = []
    /// Main thread, after a window opens, an app launches, quits, hides or unhides, or the Space changes.
    /// Set before start().
    var onWindowEvent: (() -> Void)?

    func start() {
        startThread()
        let apps = NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0.activationPolicy) }
        perform { [weak self] in
            for (pid, policy) in apps { self?.attach(pid, policy: policy) }
        }
        let nc = NSWorkspace.shared.notificationCenter
        launchToken = nc.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier, policy = app.activationPolicy
            self?.perform { self?.attach(pid, policy: policy) }
            self?.onWindowEvent?()
        }
        terminateToken = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            self?.perform { self?.detach(pid) }
            self?.onWindowEvent?()
        }
        activateToken = nc.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier, policy = app.activationPolicy
            // Stamped with when the app activated, not when its slow answer arrives.
            let at = Date()
            self?.perform {
                // Retries an app whose AX wasn't ready at launch (Electron); a no-op once attached.
                self?.attach(pid, policy: policy)
                self?.touchFocused(of: pid, at: at)
            }
        }
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            eventTokens.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.onWindowEvent?()
            })
        }
    }

    /// Tracker thread, from the window-created observer.
    fileprivate func windowCreated() {
        DispatchQueue.main.async { [weak self] in self?.onWindowEvent?() }
    }

    private func startThread() {
        guard thread == nil else { return }
        let thread = Thread { [weak self] in
            // Keeps the run loop from finishing while no app has an observer yet.
            let keepAlive = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 1e9, 0, 0, 0) { _ in }
            CFRunLoopAddTimer(CFRunLoopGetCurrent(), keepAlive, .defaultMode)
            guard let self else { return }
            self.lock.lock()
            self.runLoop = CFRunLoopGetCurrent()
            let queued = self.pending
            self.pending = []
            self.lock.unlock()
            queued.forEach { $0() }
            while true {
                let result = CFRunLoopRunInMode(.defaultMode, 3600, false)
                if result == .finished { Thread.sleep(forTimeInterval: 1.0) }
            }
        }
        thread.name = "com.sanyamgarg.switch.focustracker"
        thread.qualityOfService = .userInitiated
        self.thread = thread
        thread.start()
    }

    private func perform(_ block: @escaping () -> Void) {
        lock.lock()
        guard let rl = runLoop else {
            pending.append(block)
            lock.unlock()
            return
        }
        lock.unlock()
        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue, block)
        CFRunLoopWakeUp(rl)
    }

    /// Tracker thread.
    private func attach(_ pid: pid_t, policy: NSApplication.ActivationPolicy) {
        guard pid > 0, observersByPID[pid] == nil, policy != .prohibited,
              pid != ProcessInfo.processInfo.processIdentifier else { return }
        var observer: AXObserver?
        let result = AXObserverCreate(pid, focusObserverCallback, &observer)
        guard result == .success, let observer else { return }
        let appAX = AXHelpers.appElement(for: pid)
        let added = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification].map {
            AXObserverAddNotification(observer, appAX, $0 as CFString, nil)
        }
        // Not stored on failure, so the next activation tries again.
        guard added.contains(where: { $0 == .success || $0 == .notificationAlreadyRegistered }) else { return }
        // The tracker lives as long as the app, so its observers never outlive it.
        AXObserverAddNotification(observer, appAX, kAXWindowCreatedNotification as CFString, Unmanaged.passUnretained(self).toOpaque())
        CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
        observersByPID[pid] = observer
    }

    /// Tracker thread.
    private func detach(_ pid: pid_t) {
        guard let observer = observersByPID.removeValue(forKey: pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(observer), .defaultMode)
    }

    /// Touch MRU on app activation as a backstop; AX observers don't always
    /// fire reliably immediately after an app launches, but didActivate does.
    /// Tracker thread.
    private func touchFocused(of pid: pid_t, at: Date) {
        let interval = Perf.begin("Touch focused")
        defer {
            if let interval { Perf.signposter.endInterval("Touch focused", interval, "main \(pthread_main_np() != 0)") }
        }
        // Our own windows aren't listed.
        guard pid != ProcessInfo.processInfo.processIdentifier,
              let element = AXHelpers.attribute(kAXFocusedWindowAttribute, of: AXHelpers.appElement(for: pid)),
              let id = AXHelpers.windowID(of: element as! AXUIElement) else { return }
        WindowMRU.touch(id, at: at)
    }
}

private let focusObserverCallback: AXObserverCallback = { _, element, notification, refcon in
    if notification as String == kAXWindowCreatedNotification {
        if let refcon { Unmanaged<FocusTracker>.fromOpaque(refcon).takeUnretainedValue().windowCreated() }
        return
    }
    let interval = Perf.begin("Focus callback")
    defer {
        if let interval { Perf.signposter.endInterval("Focus callback", interval, "main \(pthread_main_np() != 0)") }
    }
    if let id = AXHelpers.windowID(of: element) {
        WindowMRU.touch(id)
    }
}
