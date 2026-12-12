import AppKit
import CoreGraphics

/// A game in exclusive fullscreen holds its display: it captures it, or keeps a borderless window over all of it
/// above every normal one. The picked window comes forward underneath, so the switch seems to do nothing (#216).
/// Commit hides such a game first. Native fullscreen windows sit at level 0 on their own Space and never match.
/// Hiding frees a captured display only if the game lets go of its capture when hidden; a process that never
/// releases it keeps the display whatever Switch does.
enum DisplayHolder {
    struct Display: Equatable {
        let id: CGDirectDisplayID
        /// Global coordinates with the origin at the top-left of the primary display, like kCGWindowBounds.
        let bounds: CGRect
        let captured: Bool
        /// The camera housing's height on a display with a notch, else 0. A game may fill only the part below it.
        var notch: CGFloat = 0
    }

    /// Run at commit only, never while cycling: hides the frontmost app if it holds the display the switch lands on.
    /// `pickerDisplay` is only asked for when the target has no window on a display.
    static func hideFrontmost(before target: WindowInfo, pickerDisplay: () -> CGDirectDisplayID?) {
        let own = ProcessInfo.processInfo.processIdentifier
        // Picking another window of the front app, or a menu bar or overlay app being frontmost, stops here.
        guard let front = NSWorkspace.shared.frontmostApplication,
              isCandidate(front: front.processIdentifier, regular: front.activationPolicy == .regular, target: target.pid, own: own)
        else { return }
        // About 2 ms: one on-screen window list.
        let interval = Perf.begin("Display holder")
        defer { Perf.end("Display holder", interval) }
        guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return }
        if shouldHide(front: front.processIdentifier, regular: true, target: target, own: own,
                      windows: windows, displays: activeDisplays(), pickerDisplay: pickerDisplay()) {
            front.hide()
        }
    }

    /// The whole rule: a candidate app holds the display the switch lands on.
    static func shouldHide(front: pid_t, regular: Bool, target: WindowInfo, own: pid_t,
                           windows: [[String: Any]], displays: [Display], pickerDisplay: @autoclosure () -> CGDirectDisplayID?) -> Bool {
        guard isCandidate(front: front, regular: regular, target: target.pid, own: own) else { return false }
        let held = heldDisplays(by: front, windows: windows, displays: displays)
        guard !held.isEmpty, let landing = landingDisplay(of: target, in: displays, pickerDisplay: pickerDisplay()) else { return false }
        return held.contains(landing)
    }

    /// Only a regular app can be a game. Accessory and agent apps (dimmers, HUDs, Notification Center) draw
    /// screen-covering overlays without holding anything, and the target or Switch itself is never hidden.
    static func isCandidate(front: pid_t, regular: Bool, target: pid_t, own: pid_t) -> Bool {
        regular && front != target && front != own
    }

    /// The displays `pid` holds. Either an on-screen window of its above the normal level covers the whole
    /// display (the shielding window of a captured display is one, at CGShieldingWindowLevel), or the display
    /// is captured and a normal-level window of its covers all of it. Desktop-level windows, like Finder's, never count.
    static func heldDisplays(by pid: pid_t, windows: [[String: Any]], displays: [Display]) -> Set<CGDirectDisplayID> {
        var held = Set<CGDirectDisplayID>()
        for d in windows {
            guard d[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let layer = d[kCGWindowLayer as String] as? Int,
                  (d[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                  let bounds = (d[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) })
            else { continue }
            for display in displays where (layer > 0 || layer == 0 && display.captured) && covers(bounds, display) {
                held.insert(display.id)
            }
        }
        return held
    }

    /// The window spans the display edge to edge. On a display with a notch it may start below the camera
    /// housing, where macOS puts fullscreen content; elsewhere a window that leaves the menu bar out doesn't count.
    static func covers(_ bounds: CGRect, _ display: Display) -> Bool {
        let b = bounds.insetBy(dx: -1, dy: -1), d = display.bounds
        return b.minX <= d.minX && b.maxX >= d.maxX && b.maxY >= d.maxY && b.minY <= d.minY + display.notch
    }

    /// Where the switch lands: the display showing most of the target window, or for a windowless app
    /// (or one whose window is on no display) the display the picker was shown on.
    static func landingDisplay(of target: WindowInfo, in displays: [Display], pickerDisplay: @autoclosure () -> CGDirectDisplayID?) -> CGDirectDisplayID? {
        guard !target.isWindowless, !target.bounds.isEmpty else { return pickerDisplay() }
        let best = displays.map { ($0.id, area(target.bounds.intersection($0.bounds))) }.max { $0.1 < $1.1 }
        guard let best, best.1 > 0 else { return pickerDisplay() }
        return best.0
    }

    private static func area(_ r: CGRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }

    private static func activeDisplays() -> [Display] {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        let notches = Dictionary(NSScreen.screens.compactMap { s in
            (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { ($0.uint32Value, s.safeAreaInsets.top) }
        }, uniquingKeysWith: { a, _ in a })
        return ids.prefix(Int(count)).map {
            Display(id: $0, bounds: CGDisplayBounds($0), captured: isCaptured($0), notch: notches[$0] ?? 0)
        }
    }

    // CGDisplayIsCaptured is unavailable to Swift but still answers for a capture by any process.
    // Looked up at runtime so a macOS without it only loses this signal.
    private typealias IsCapturedFunction = @convention(c) (CGDirectDisplayID) -> boolean_t
    private static let isCapturedFunction: IsCapturedFunction? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGDisplayIsCaptured")
        .map { unsafeBitCast($0, to: IsCapturedFunction.self) }

    private static func isCaptured(_ display: CGDirectDisplayID) -> Bool {
        isCapturedFunction.map { $0(display) != 0 } ?? false
    }
}

/// League's exclusive match sits above the picker. Hide it on ⌘Tab so the user can cycle,
/// and keep a way back even if the game drops its shielding window while hidden (#216).
struct LeagueMatch {
    static let bundleID = "com.riotgames.LeagueofLegends.GameClient"
    let app: NSRunningApplication
    let window: WindowInfo

    static func frontmost(_ app: NSRunningApplication?) -> Self? {
        guard let app, app.bundleIdentifier == bundleID, app.isActive,
              let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]],
              let window = surface(pid: app.processIdentifier, name: app.localizedName ?? "League of Legends", rows: rows)
        else { return nil }
        return Self(app: app, window: window)
    }

    // Borderless mode can fill the same display at level zero. Only the match's own shield counts.
    static func surface(pid: pid_t, name: String, rows: [[String: Any]]) -> WindowInfo? {
        let shield = Int(CGShieldingWindowLevel())
        guard shield > 0 else { return nil }
        for row in rows {
            guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let layer = row[kCGWindowLayer as String] as? Int, layer >= shield,
                  let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = (row[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  WindowEnumerator.meetsListSize(bounds.size, titled: false) else { continue }
            return WindowInfo(id: id, pid: pid, appName: name, bounds: bounds, title: "Match", bundleID: bundleID)
        }
        return nil
    }

    // hide() can return false even when the game releases the display a moment later.
    @MainActor func waitForHide() async -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while !app.isHidden && !app.isTerminated && ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(25)) } catch { return false }
        }
        return !Task.isCancelled && (app.isHidden || app.isTerminated)
    }
}
