import AppKit
import ApplicationServices
import os

enum WindowFocuser {
    private static var focusGen = 0  // main thread only
    /// Bumped by every pick and by the picker opening: a landing check from an earlier pick must not
    /// switch Space or activate anything under an open picker. Main thread only.
    private static var landingGen = 0
    /// Which path a focus took and whether it raised, plus one line per cross-Space landing check (#217).
    /// Never the window's title or app.
    static let log = Logger(subsystem: "com.sanyamgarg.switch", category: "focus")

    /// `bringHere` pulls a desktop window from another Space into this one;
    /// Spaces mode passes false so picking a Space goes there instead.
    static func focus(_ window: WindowInfo, bringHere: Bool = true) {
        focusGen &+= 1
        landingGen &+= 1
        // A hidden match can replace its window. Activate the existing process without reopening its bundle.
        if window.bundleID == LeagueMatch.bundleID {
            guard let game = NSRunningApplication(processIdentifier: window.pid),
                  game.bundleIdentifier == window.bundleID, !game.isTerminated else { return }
            if game.isHidden || window.isWindowless {
                game.unhide()
                cooperativeActivate(game)
                WindowMRU.touch(window.id)
                return
            }
        }
        if window.isWindowless {
            let app = NSRunningApplication(processIdentifier: window.pid)
            if app?.isHidden == true { app?.unhide() }
            if let url = app?.bundleURL {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
            } else {
                app?.activate(options: [])
            }
            log.notice("windowless app, opening it")
            return
        }
        let frontAtPick = window.isCrossSpace ? NSWorkspace.shared.frontmostApplication?.processIdentifier : nil
        var moved: Bool?
        // "Bring the window here" only between desktop Spaces. Fullscreen
        // windows own their Space and can't be moved into another one, and
        // moving a desktop window while standing on a fullscreen Space sucks
        // it INTO that Space. Any fullscreen involvement → go to the window.
        if bringHere && window.isCrossSpace && !window.isFullscreenSpace {
            let cid = CGSMainConnectionID()
            let currentSpace = CGSGetActiveSpace(cid)
            if WindowEnumerator.spaceMetadata(cid: cid).labels[Int(currentSpace)]?.isFullscreen != true {
                let ids = [NSNumber(value: window.id)] as CFArray
                CGSMoveWindowsToManagedSpace(cid, ids, currentSpace)
                // Exempt from the current-space-claim prune: if the raise below
                // fails, the moved window sits here off-screen with no AX element.
                WindowEnumerator.noteSwitchMovedWindow(window.id)
                // Since macOS 26.5 the move does nothing to another app's window. The landing
                // check below then finds it still on its own Space and goes there instead.
                moved = WindowEnumerator.spaces(of: window.id, cid: cid).contains(Int(currentSpace))
            }
        }

        let app = NSRunningApplication(processIdentifier: window.pid)
        if app?.isHidden == true { app?.unhide() }

        // Same-Space targets get an early best-effort activate so slow AX apps
        // (Godot, #117) start coming forward before the raise calls below. The
        // late activate still runs; cross-Space skips this because the
        // focused-window write must steer activation first.
        if !window.isCrossSpace { cooperativeActivate(app) }

        let appAX = AXUIElementCreateApplication(window.pid)
        var raised = false
        var element: AXUIElement?
        var path = "no matching element"
        // The sweep cached this window's own element. While it still answers with this id it is the element the
        // window list would match, so it gets the one raise the full path would make; a busy app isn't asked twice.
        if let cached = AXHelpers.cachedElement(for: window) {
            element = cached
            let raiseInterval = Perf.begin("Raise")
            path = "cached element"
            raised = raise(cached, in: appAX)
            if let raiseInterval { Perf.signposter.endInterval("Raise", raiseInterval, "cached, raised \(raised)") }
            recheck(cached, in: appAX, for: window)
        } else {
            let listInterval = Perf.begin("AX window list")
            let axWindows = AXHelpers.windowList(of: appAX)
            if let listInterval { Perf.signposter.endInterval("AX window list", listInterval, "\(axWindows.count) windows") }
            let matchInterval = Perf.begin("Best match")
            let match = bestMatch(for: window, in: axWindows)
            if let matchInterval { Perf.signposter.endInterval("Best match", matchInterval, "found \(match != nil)") }
            if let target = match {
                element = target
                let raiseInterval = Perf.begin("Raise")
                path = "window list match"
                raised = raise(target, in: appAX)
                if let raiseInterval { Perf.signposter.endInterval("Raise", raiseInterval, "raised \(raised)") }
                if AXHelpers.windowID(of: target) == window.id { recheck(target, in: appAX, for: window) }
            }
        }
        // No usable element (Chromium hiding off-Space windows + cold cache, or
        // a stale cached handle): let the app focus it via its own Window menu.
        var menuPressed: Bool?
        if !raised && window.isCrossSpace {
            let menuInterval = Perf.begin("Window menu")
            menuPressed = focusViaWindowMenu(window)
            Perf.end("Window menu", menuInterval)
        }
        if !window.isCrossSpace {
            log.notice("via \(path, privacy: .public), raised \(raised, privacy: .public), full screen \(window.isFullscreenSpace, privacy: .public)")
        }

        cooperativeActivate(app)

        if window.isCrossSpace {
            let movedText = moved.map { $0 ? "yes" : "no effect" } ?? "not tried"
            let menuText = menuPressed.map { $0 ? "pressed" : "no unique item" } ?? "not tried"
            log.notice("cross-Space pick: window \(window.id, privacy: .public) pid \(window.pid, privacy: .public), fullscreen Space \(window.isFullscreenSpace, privacy: .public), moved here \(movedText, privacy: .public), app already frontmost \(frontAtPick == window.pid, privacy: .public), via \(path, privacy: .public), raised \(raised, privacy: .public), window menu \(menuText, privacy: .public)")
            let steps = LandingStep.plan(skyLight: SkyLight.available, windowMenuTried: menuPressed != nil)
            checkLanding(window, element: element, frontAtPick: frontAtPick, steps: steps[...])
        }

        if UserDefaults.standard.bool(forKey: SwitchPreferences.moveCursorToWindowKey) { moveCursor(to: window.bounds) }
        WindowMRU.touch(window.id)
    }

    @discardableResult
    private static func raise(_ target: AXUIElement, in appAX: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
        // Focused-window steers which Space activate() lands on when the
        // app has windows across several Spaces (fullscreen Chrome).
        AXUIElementSetAttributeValue(appAX, kAXFocusedWindowAttribute as CFString, target)
        return AXUIElementPerformAction(target, kAXRaiseAction as CFString) == .success
    }

    // activate() lands asynchronously, after the raise, and AppKit can then
    // restore the app's previous key window over the target (#57). Once the
    // app is frontmost, raise the same element again if it lost. Never a sibling.
    private static func recheck(_ target: AXUIElement, in appAX: AXUIElement, for window: WindowInfo) {
        let gen = focusGen
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let interval = Perf.begin("Recheck")
            defer { Perf.end("Recheck", interval) }
            guard gen == focusGen,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid else { return }
            let focused = AXHelpers.attribute(kAXFocusedWindowAttribute, of: appAX).flatMap { AXHelpers.windowID(of: $0 as! AXUIElement) }
            if focused != window.id {
                log.notice("the app brought another window forward after activating, raising again")
                raise(target, in: appAX)
            }
        }
    }

    // Only when the target sits on a different display than the pointer (#151).
    private static func moveCursor(to bounds: CGRect) {
        guard let mouse = CGEvent(source: nil)?.location else { return }
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        var mouseDisplay = CGDirectDisplayID(0), targetDisplay = CGDirectDisplayID(0), n: UInt32 = 0
        CGGetDisplaysWithPoint(mouse, 1, &mouseDisplay, &n)
        CGGetDisplaysWithPoint(center, 1, &targetDisplay, &n)
        if mouseDisplay != targetDisplay { CGWarpMouseCursorPosition(center) }
    }

    // macOS 26 cooperative activation ignores activate() from the active app; yield first (#90).
    private static func cooperativeActivate(_ app: NSRunningApplication?) {
        if let app, NSApp.isActive { NSApp.yieldActivation(to: app) }
        app?.activate(options: [])
    }

    /// Last-resort cross-Space focus: press the app's Window-menu item whose
    /// title matches the target window. The menu bar stays AX-accessible even
    /// when the app hides off-Space windows from enumeration (Chromium), and
    /// the app's own handler does makeKeyAndOrderFront, so macOS performs the
    /// Space switch natively. Only a unique match is pressed: two "New Tab" items
    /// can't be told apart, and the wrong one switches to the wrong window.
    private static func focusViaWindowMenu(_ window: WindowInfo) -> Bool {
        guard !window.title.isEmpty,
              let bar = AXHelpers.attribute(kAXMenuBarAttribute, of: AXUIElementCreateApplication(window.pid)) else { return false }
        // Window/Help only; Chrome's History menu matches closed windows by title and pressing one reopens it (#115).
        let hits = AXHelpers.children(of: bar as! AXUIElement).suffix(2)
            .flatMap(AXHelpers.children(of:))  // submenus
            .flatMap(AXHelpers.children(of:))  // items
            .filter { AXHelpers.title(of: $0) == window.title }
        return hits.count == 1 && AXUIElementPerformAction(hits[0], kAXPressAction as CFString) == .success
    }

    // MARK: Cross-Space landing (#217)

    // On macOS 27, with the target's app already frontmost, activate() is a no-op and AXRaise of a
    // window on another Space reports success without going there (#217, as #176 looked). So a
    // cross-Space pick checks where it landed and, until it has, tries the next step.
    private static let landingCheckDelay = 0.2

    /// The picker is opening: stop an earlier pick's landing steps. Its #57 recheck stays, since the
    /// picker can still be cancelled and that pick then stands.
    static func cancelLanding() {
        landingGen &+= 1
    }

    /// Where a cross-Space pick stands a moment after it. Pure, so tools can check it without a Space.
    struct Landing {
        let windowID: CGWindowID
        let pid: pid_t
        /// Every Space the window is on; none for a minimized or closed window.
        let windowSpaces: [Int]
        /// The current Space of each display.
        let currentSpaces: Set<Int>
        let frontPID: pid_t?
        /// The app's focused window, read only once the rest has landed; nil when unread or unknown.
        let focusedID: CGWindowID?

        var onCurrentSpace: Bool { windowSpaces.contains(where: currentSpaces.contains) }
        var frontmost: Bool { frontPID == pid }
        /// An app that doesn't say which window is focused (no id) is taken at its word once its Space is current.
        var landed: Bool { onCurrentSpace && frontmost && (focusedID == nil || focusedID == windowID) }
        /// Nothing to check against: the window left every Space (minimized, closed).
        var unplaced: Bool { windowSpaces.isEmpty }

        /// Another app came forward since the pick, so someone else moved focus. Switch itself
        /// is frontmost for a moment during `reactivate`.
        func movedOn(frontAtPick: pid_t?, selfPID: pid_t) -> Bool {
            guard let frontPID else { return false }
            return frontPID != pid && frontPID != frontAtPick && frontPID != selfPID
        }
    }

    enum LandingStep: String {
        /// WindowServer's own front-process call, as a click on the window does.
        case skyLight
        /// The app's Window-menu item for the window, when the raise path didn't already press it.
        case windowMenu
        /// Hand activation to Switch and back, so the app's activation is real and goes to its focused window.
        case reactivate

        static func plan(skyLight: Bool, windowMenuTried: Bool) -> [LandingStep] {
            (skyLight ? [.skyLight] : []) + (windowMenuTried ? [] : [.windowMenu]) + [.reactivate]
        }
    }

    private static func checkLanding(_ window: WindowInfo, element: AXUIElement?, frontAtPick: pid_t?,
                                     steps: ArraySlice<LandingStep>, after: String = "raise") {
        let gen = landingGen
        DispatchQueue.main.asyncAfter(deadline: .now() + landingCheckDelay) {
            guard gen == landingGen else {  // a later pick, or the picker opening, owns focus now
                log.notice("window \(window.id, privacy: .public): later pick or picker open, not checking after \(after, privacy: .public)")
                return
            }
            let interval = Perf.begin("Landing check")
            let landing = readLanding(of: window)
            Perf.end("Landing check", interval)
            let id = window.id
            if landing.landed {
                log.notice("window \(id, privacy: .public) landed after \(after, privacy: .public)")
                return
            }
            if landing.unplaced {
                log.notice("window \(id, privacy: .public) is on no Space after \(after, privacy: .public), not checking further")
                return
            }
            if landing.movedOn(frontAtPick: frontAtPick, selfPID: getpid()) {
                log.notice("window \(id, privacy: .public): pid \(landing.frontPID ?? 0, privacy: .public) came forward after \(after, privacy: .public), stopping")
                return
            }
            let focusedText = landing.focusedID.map(String.init) ?? "unread"
            log.notice("window \(id, privacy: .public) not landed after \(after, privacy: .public): Space current \(landing.onCurrentSpace, privacy: .public), app frontmost \(landing.frontmost, privacy: .public), focused window \(focusedText, privacy: .public)")
            var rest = steps
            while let step = rest.popFirst() {
                if run(step, for: window, element: element) {
                    checkLanding(window, element: element, frontAtPick: frontAtPick, steps: rest, after: step.rawValue)
                    return
                }
                log.notice("window \(id, privacy: .public): \(step.rawValue, privacy: .public) could not act")
            }
            log.notice("window \(id, privacy: .public): no step left, giving up")
        }
    }

    private static func readLanding(of window: WindowInfo) -> Landing {
        let cid = CGSMainConnectionID()
        let spaces = WindowEnumerator.spaces(of: window.id, cid: cid)
        let current = WindowEnumerator.spaceMetadata(cid: cid).currentSpaces
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        var focused: CGWindowID?
        if front == window.pid, spaces.contains(where: current.contains),
           let ref = AXHelpers.attribute(kAXFocusedWindowAttribute, of: AXHelpers.appElement(for: window.pid)),
           CFGetTypeID(ref) == AXUIElementGetTypeID() {
            focused = AXHelpers.windowID(of: ref as! AXUIElement)
        }
        return Landing(windowID: window.id, pid: window.pid, windowSpaces: spaces, currentSpaces: current,
                       frontPID: front, focusedID: focused)
    }

    /// False when the step had nothing to act on, so the next one runs without waiting.
    private static func run(_ step: LandingStep, for window: WindowInfo, element: AXUIElement?) -> Bool {
        switch step {
        case .skyLight:
            guard makeFrontViaSkyLight(window) else { return false }
            if let element { AXUIElementPerformAction(element, kAXRaiseAction as CFString) }
            return true
        case .windowMenu:
            return focusViaWindowMenu(window)
        case .reactivate:
            let app = NSRunningApplication(processIdentifier: window.pid)
            let handBack = {
                if let element { raise(element, in: AXUIElementCreateApplication(window.pid)) }
                cooperativeActivate(app)
            }
            // The frontmost app's own activate() changes nothing, so take activation first. Not while
            // Settings or About is open: activating Switch would bring that window forward instead.
            let ownWindowOpen = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid, !ownWindowOpen else {
                handBack()
                return true
            }
            NSApp.activate(ignoringOtherApps: true)
            // Only a later pick skips the hand-back (it activates its own app). The picker opening
            // doesn't: cancelled, it would leave Switch active with no window of its own.
            let gen = focusGen
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                if gen == focusGen { handBack() }
            }
            return true
        }
    }

    /// What a click on the window does: WindowServer brings the app forward with this window key
    /// and goes to its Space, even when the app is frontmost already.
    private static func makeFrontViaSkyLight(_ window: WindowInfo) -> Bool {
        guard let setFront = SkyLight.setFrontProcessWithOptions, let post = SkyLight.postEventRecordTo,
              let processForPID = SkyLight.processForPID else { return false }
        var psn = ProcessSerialNumber()
        guard processForPID(window.pid, &psn) == noErr,
              setFront(&psn, window.id, SkyLight.userGenerated) == .success else { return false }
        for var record in makeKeyRecords(for: window.id) {
            _ = record.withUnsafeMutableBufferPointer { post(&psn, $0.baseAddress!) }
        }
        return true
    }

    /// The pair of event records that make a window key (layout as in Hammerspoon #370 and AltTab):
    /// 0xF8 bytes, length at 0x04, kind 1 then 2 at 0x08, 0xFF over 0x20..<0x30, 0x10 at 0x3A, window id at 0x3C.
    static func makeKeyRecords(for windowID: CGWindowID) -> [[UInt8]] {
        [UInt8(0x01), 0x02].map { kind in
            var bytes = [UInt8](repeating: 0, count: 0xF8)
            bytes[0x04] = 0xF8
            bytes[0x08] = kind
            bytes.replaceSubrange(0x20..<0x30, with: repeatElement(UInt8(0xFF), count: 0x10))
            bytes[0x3A] = 0x10
            withUnsafeBytes(of: windowID.littleEndian) { bytes.replaceSubrange(0x3C..<0x40, with: $0) }
            return bytes
        }
    }

    /// Direct CGWindowID match via private SPI, then AXWindowCache (Chromium
    /// apps hide off-Space windows from kAXWindowsAttribute entirely). Bounds
    /// and title only as last resorts, and only when exactly one window fits:
    /// raising an arbitrary sibling sends focus to the wrong window. A window
    /// whose id resolves isn't the target (the exact match already failed),
    /// so only id-less elements (Java/Qt, a failed lookup) are candidates.
    private static func bestMatch(for window: WindowInfo, in axWindows: [AXUIElement]) -> AXUIElement? {
        if let exact = AXHelpers.element(for: window, in: axWindows) { return exact }
        let unknown = axWindows.filter { AXHelpers.windowID(of: $0) == nil }
        let b = window.bounds
        let near = unknown.filter { ax in
            guard let f = AXHelpers.frame(of: ax) else { return false }
            return abs(f.minX - b.minX) + abs(f.minY - b.minY) + abs(f.width - b.width) + abs(f.height - b.height) < 40
        }
        if near.count == 1 { return near[0] }
        guard !window.title.isEmpty else { return nil }
        let titled = (near.isEmpty ? unknown : near).filter { AXHelpers.title(of: $0) == window.title }
        return titled.count == 1 ? titled[0] : nil
    }
}

enum AXHelpers {
    static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var ref: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &ref)
        return ref
    }

    static func children(of element: AXUIElement) -> [AXUIElement] {
        attribute(kAXChildrenAttribute, of: element) as? [AXUIElement] ?? []
    }

    /// App element with a short timeout, so one hung app can't stall a sweep or the main thread.
    static func appElement(for pid: pid_t) -> AXUIElement {
        let el = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(el, 0.25)
        return el
    }

    static func title(of element: AXUIElement) -> String {
        attribute(kAXTitleAttribute, of: element) as? String ?? ""
    }

    /// Press a stoplight button (kAXCloseButtonAttribute etc.) on this exact window,
    /// never a sibling. False without acting when its element doesn't resolve.
    @discardableResult
    static func press(_ button: String, of window: WindowInfo) -> Bool {
        let interval = Perf.begin("Press")
        defer { Perf.end("Press", interval) }
        if let cached = cachedElement(for: window), let btn = attribute(button, of: cached) {
            return AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString) == .success
        }
        guard let target = element(for: window, in: windowList(of: AXUIElementCreateApplication(window.pid))),
              let btn = attribute(button, of: target) else { return false }
        return AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString) == .success
    }

    static func windowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(element, &id) == .success && id != 0 ? id : nil
    }

    /// The window a focused window's tile belongs to: a sheet's parent, otherwise the window itself.
    /// Focus lands on a Save sheet before any sweep has seen it, so MRU can't wait for the sweep to say it's a sheet.
    static func tileWindowID(of element: AXUIElement) -> CGWindowID? {
        guard let id = windowID(of: element) else { return nil }
        guard attribute(kAXRoleAttribute, of: element) as? String == kAXSheetRole,
              let parent = attribute(kAXParentAttribute, of: element), CFGetTypeID(parent) == AXUIElementGetTypeID(),
              let parentID = windowID(of: parent as! AXUIElement), parentID != id else { return id }
        return parentID
    }

    /// The element the sweep cached for this window, only while it still reports this window's id.
    /// Nil for a destroyed window, a stale handle or one that answers for another window.
    static func cachedElement(for window: WindowInfo) -> AXUIElement? {
        guard let cached = AXWindowCache.element(for: window.id), windowID(of: cached) == window.id else { return nil }
        return cached
    }

    /// This exact window's element, never a sibling: the live list, then
    /// AXWindowCache, then a remote-token scan of the app's element ids.
    /// kAXWindowsAttribute only lists windows on the current Space, so a window
    /// on another Space that this Switch process never saw on-screen (after a
    /// relaunch or update) needs the scan. The app keeps the ids it vended to
    /// earlier AX clients, so the scan finds them (#176).
    static func element(for window: WindowInfo, in axWindows: [AXUIElement]) -> AXUIElement? {
        if let live = axWindows.first(where: { windowID(of: $0) == window.id }) { return live }
        if let cached = AXWindowCache.element(for: window.id) { return cached }
        guard window.isCrossSpace, let found = scanForWindow(pid: window.pid, wid: window.id) else { return nil }
        AXWindowCache.store(found, for: window.id)
        return found
    }

    // Element ids count up from 0 over the app's lifetime (~40µs per probe).
    // ponytail: linear scan capped at 0.3s, misses windows created after
    // ~7k other elements; walk in the background at launch if that bites.
    private static func scanForWindow(pid: pid_t, wid: CGWindowID) -> AXUIElement? {
        var token = Data(count: 20)  // pid, 0, "coco", element id
        withUnsafeBytes(of: pid) { token.replaceSubrange(0..<4, with: $0) }
        withUnsafeBytes(of: UInt32(0x636f636f)) { token.replaceSubrange(8..<12, with: $0) }
        let deadline = Date().addingTimeInterval(0.3)
        var id: UInt64 = 0
        while Date() < deadline {
            withUnsafeBytes(of: id) { token.replaceSubrange(12..<20, with: $0) }
            id += 1
            guard let el = _AXUIElementCreateWithRemoteToken(token as CFData)?.takeRetainedValue() else { continue }
            AXUIElementSetMessagingTimeout(el, 0.1)
            if windowID(of: el) == wid, attribute(kAXRoleAttribute, of: el) as? String == kAXWindowRole { return el }
        }
        return nil
    }

    static func windowList(of appAX: AXUIElement) -> [AXUIElement] {
        attribute(kAXWindowsAttribute, of: appAX) as? [AXUIElement] ?? []
    }

    /// AX position + size as a CGRect, or nil if either attribute is missing.
    /// Used to disambiguate windows when titles collide (e.g. Chrome).
    static func frame(of element: AXUIElement) -> CGRect? {
        guard let posObj = attribute(kAXPositionAttribute, of: element),
              let sizeObj = attribute(kAXSizeAttribute, of: element) else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posObj as! AXValue, .cgPoint, &origin)
        AXValueGetValue(sizeObj as! AXValue, .cgSize, &size)
        return CGRect(origin: origin, size: size)
    }
}
