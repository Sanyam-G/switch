import CoreGraphics
// Runs ArmCheck's decisions through the cases #211 and #198 depend on. Built by tools/selfcheck/run.sh.
import Foundation

var failures = 0
var count = 0

func check<T: Equatable>(_ name: String, _ got: T, _ want: T) {
    count += 1
    if got != want {
        failures += 1
        print("FAIL \(name): got \(got), want \(want)")
    }
}

/// A tick's verdict as text, since a tuple isn't Equatable.
func tick(_ c: inout ArmCheck.TickCounts, sticky: Bool = false, untracked: Bool = false, hidden: Bool = false,
          hardware: Bool = true, session: Bool = true) -> String {
    guard let v = ArmCheck.onTick(&c, sticky: sticky, untracked: untracked, hidden: hidden, hardware: hardware,
                                  session: session) else { return "keep" }
    return "\(v.commit ? "commit" : "cancel") \(v.reason)"
}

func key(sticky: Bool = false, trigger: Bool = false, event: Bool = true, hardware: Bool = true,
         session: Bool = true, steady: TimeInterval = 5) -> ArmCheck.KeyVerdict {
    ArmCheck.onKey(sticky: sticky, trigger: trigger, event: event, hardware: hardware, session: session, hardwareSteady: steady)
}

// A key while armed.
check("held everywhere keeps", key(), .keep)
check("sticky keeps with nothing held", key(sticky: true, event: false, hardware: false, session: false), .keep)
check("key without the modifier lets go", key(event: false), .release(.keyWithoutModifier))
check("key without the modifier lets go even if the trigger", key(trigger: true, event: false), .release(.keyWithoutModifier))
check("up in keyboard and session lets go", key(hardware: false, session: false), .release(.modifierUp))
check("release in the last half second rechecks", key(hardware: false, session: false, steady: 0.2), .recheck)
check("hotkey's own key rechecks", key(trigger: true, hardware: false, session: false), .recheck)
check("session up, keyboard held rechecks", key(session: false), .recheck)
check("keyboard up, session held keeps (posted modifier)", key(hardware: false), .keep)
check("Karabiner: virtual keyboard held keeps", key(hardware: true, session: true), .keep)

// Every second while armed.
var t = ArmCheck.TickCounts()
check("held: keep", tick(&t), "keep")
check("held: keep again", tick(&t), "keep")
t = .init()
check("session up commits at once", tick(&t, session: false), "commit sessionUp")
t = .init()
check("keyboard up, first check keeps", tick(&t, hardware: false), "keep")
check("keyboard up, second check commits", tick(&t, hardware: false), "commit hardwareUp")
t = .init()
_ = tick(&t, untracked: true, hardware: false)
check("untracked arm never goes by the keyboard", tick(&t, untracked: true, hardware: false), "keep")
check("untracked arm still commits on session up", tick(&t, untracked: true, hardware: false, session: false), "commit sessionUp")
t = .init()
_ = tick(&t, hardware: false)
check("keyboard back down resets", tick(&t), "keep")
check("keyboard up again starts over", tick(&t, hardware: false), "keep")
t = .init()
check("sticky with nothing held keeps", tick(&t, sticky: true, hardware: false, session: false), "keep")
check("sticky with nothing held keeps again", tick(&t, sticky: true, hardware: false, session: false), "keep")
t = .init()
check("sticky hidden, first check keeps", tick(&t, sticky: true, hidden: true, hardware: false, session: false), "keep")
check("sticky hidden, second check cancels", tick(&t, sticky: true, hidden: true, hardware: false, session: false), "cancel stickyHidden")
t = .init()
_ = tick(&t, sticky: true, hidden: true)
check("sticky shown again resets", tick(&t, sticky: true), "keep")
check("sticky hidden again starts over", tick(&t, sticky: true, hidden: true), "keep")
t = .init()
_ = tick(&t, hidden: true)
check("held and hidden keeps (held keys let go by release)", tick(&t, hidden: true), "keep")

// Main thread stuck while armed.
check("no ping out is not a stall", ArmCheck.mainStalled(pingAge: nil, trigger: false), false)
check("a ping just out is not a stall", ArmCheck.mainStalled(pingAge: 0.3, trigger: false), false)
check("a ping out 1.9 s is not a stall", ArmCheck.mainStalled(pingAge: 1.9, trigger: false), false)
check("a ping out 2 s is a stall", ArmCheck.mainStalled(pingAge: 2, trigger: false), true)
check("the hotkey's own key stays with the picker", ArmCheck.mainStalled(pingAge: 30, trigger: true), false)

var recovery = ArmCheck.TapRecovery()
check("one immediate tap retry", recovery.shouldEnable(at: 0), true)
check("rapid disable leaves recovery to watchdog", recovery.shouldEnable(at: 0.001), false)
check("no retry loop during first second", recovery.shouldEnable(at: 0.999), false)
check("later timeout can recover", recovery.shouldEnable(at: 1), true)

// Tap repair, every second.
func sync(_ c: inout ArmCheck.TapCounts, active: Bool = true, trusted: Bool = true, live: Bool = true) -> String {
    let (step, back) = ArmCheck.syncTap(&c, sessionActive: active, trusted: trusted, tapLive: live)
    return "\(step)\(back ? " back" : "")"
}
var c = ArmCheck.TapCounts()
check("trusted and live does nothing", sync(&c), "none")
check("one bad reading keeps the tap", sync(&c, trusted: false), "none")
check("good reading clears it", sync(&c), "none")
check("bad reading again keeps the tap", sync(&c, trusted: false), "none")
check("second bad reading in a row drops", sync(&c, trusted: false), "drop(first: true)")
check("still off drops again, quietly", sync(&c, trusted: false), "drop(first: false)")
check("back with no tap reinstalls and says so", sync(&c, live: false), "reinstall back")
check("says back once", sync(&c, live: false), "reinstall")
for _ in 0..<3 { _ = sync(&c, live: false) }
check("five tries then leaves it to the health check", sync(&c, live: false), "none")
check("one bad reading keeps the retry limit", sync(&c, trusted: false), "none")
check("still no retries after it", sync(&c, live: false), "none")
check("a live tap resets the retries", sync(&c), "none")
check("so a later loss retries again", sync(&c, live: false), "reinstall")
c = .init()
check("background session does nothing while off", sync(&c, active: false, trusted: false), "none")
check("background session leaves counts alone", c, ArmCheck.TapCounts())
check("background session never reinstalls", sync(&c, active: false, live: false), "none")


// #222. Use a throwaway directory, never the running app or its real event tap.
func checkInstallationMonitor() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    for moveBundle in [true, false] {
        let app = root.appendingPathComponent(UUID().uuidString + ".app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        let binary = app.appendingPathComponent("Switch")
        try Data().write(to: binary)
        let removed = DispatchSemaphore(value: 0)
        let monitor = InstallationMonitor(bundle: app, executable: binary, queue: DispatchQueue(label: "test")) {
            removed.signal()
        }
        try withExtendedLifetime(monitor) {
            try Data().write(to: app.appendingPathComponent("unrelated"))
            precondition(removed.wait(timeout: .now() + 0.05) == .timedOut)
            if moveBundle {
                try fm.moveItem(at: app, to: root.appendingPathComponent("old.app"))
            } else {
                try Data([1]).write(to: binary, options: .atomic)
            }
            precondition(removed.wait(timeout: .now() + 3) == .success)
        }
    }
}
let appWindows = (1...10).map { id -> WindowInfo in
    let app = id <= 5 ? "Chrome" : id <= 8 ? "Finder" : "Code"
    return WindowInfo(id: UInt32(id), pid: Int32(id), appName: app, bounds: .zero,
                      title: id == 2 ? "budget" : "", bundleID: app)
}
check("unnamed row matches app", WindowFilter.excludes(appWindows[0], matching: ["chrome"]), true)
check("recovered title replaces app name", WindowFilter.excludes(appWindows[1], matching: ["chrome"]), false)
check("recovered title excluded before display", WindowFilter.excludes(appWindows[1], matching: ["budg"]), true)
WindowMRU.touch(5)
WindowMRU.touch(7)
check("10 windows, 3 apps, most recent per app", WindowInfo.representatives(appWindows, searching: false).map(\.id), [5,7,9])
let search = WindowFilter.ranked(appWindows, by: "budget")
check("search finds a different window of the same app", WindowInfo.representatives(search, searching: true).map(\.id), [2])
var anonymous = Array(appWindows.prefix(2))
for index in anonymous.indices { anonymous[index].bundleID = nil }
check("separate processes without bundle IDs", WindowInfo.representatives(anonymous, searching: false).count, 2)
check("new slot doesn't take a shortcut", HotkeyConfig.Slot.applications.seededDefault, nil)

let option = HotkeyBinding(keyCode: 48, modifiersRaw: CGEventFlags.maskAlternate.rawValue)
check("default Option is unchanged", option.matchesAction(flags: .maskAlternate, followHotkey: false, sticky: false, filtering: false), false)
check("Option acts when enabled", option.matchesAction(flags: .maskAlternate, followHotkey: true, sticky: false, filtering: false), true)
check("typing q still filters", option.matchesAction(flags: .maskAlternate, followHotkey: true, sticky: false, filtering: true), false)
check("Shift Option acts during filtering", option.matchesAction(flags: [.maskAlternate,.maskShift], followHotkey: true, sticky: false, filtering: true), true)
check("sticky release allows typing", option.matchesAction(flags: [], followHotkey: true, sticky: true, filtering: true), false)
check("sticky Command still works", option.matchesAction(flags: .maskCommand, followHotkey: true, sticky: true, filtering: true), true)
check("Lock Screen never quits", option.matchesAction(flags: [.maskControl,.maskCommand], followHotkey: true, sticky: true, filtering: false), false)

var swipe = PickerSwipe()
check("ignore small movement", swipe.steps(x: 38, y: 1, began: true, ended: false, momentum: false), 0)
check("one step", swipe.steps(x: 22, y: 0, began: false, ended: false, momentum: false), 1)
check("ignore momentum", swipe.steps(x: 145, y: 0, began: false, ended: false, momentum: true), 0)
check("vertical scrolling stays with the list", swipe.steps(x: 62, y: 90, began: true, ended: false, momentum: false), 0)
check("change direction", swipe.steps(x: -110, y: 0, began: true, ended: false, momentum: false), -2)
let instant = Date()
for (seconds, label) in [(-1, "now"), (59, "now"), (60, "1m"), (3599, "59m"), (3600, "1h"), (86400, "1d")] {
    check("age at \(seconds)s", WindowMRU.ageLabel(since: instant, now: instant.addingTimeInterval(Double(seconds))), label)
}
// The production extension contains the landing decisions. No focus or event tap is needed here.
enum WindowFocuser {}
func landing(spaces: [Int] = [3], front: pid_t = 3, focus: CGWindowID? = 27) -> WindowFocuser.Landing {
    .init(windowID: 27, pid: 3, windowSpaces: spaces, currentSpaces: [1,3], frontPID: front, focusedID: focus)
}
check("correct window on second display", landing().landed, true)
check("focus alone isn't a Space transition", landing(spaces: [2]).landed, false)
check("wrong sibling", landing(focus: 28).landed, false)
check("unknown focused window", landing(focus: nil).landed, true)
check("minimized while switching", landing(spaces: []).unplaced, true)
check("don't steal focus back", landing(front: 4).movedOn(frontAtPick: 2, selfPID: 1), true)
check("no second Window menu click", WindowFocuser.LandingStep.plan(skyLight: false, windowMenuTried: true), [.reactivate])
check("don't hide our target", DisplayHolder.isCandidate(front: 3, regular: true, target: 3, own: 1), false)
check("ignore overlays", DisplayHolder.isCandidate(front: 3, regular: false, target: 4, own: 1), false)
check("game row doesn't collide with another process", WindowInfo.appRowID(3) == WindowInfo.appRowID(4), false)
let gameRow = WindowInfo(id: WindowInfo.appRowID(3), pid: 3, appName: "Game", bounds: .zero, title: "",
                         isHidden: true, isWindowless: true, isSwitchHidden: true)
let gameWindow = WindowInfo(id: 12, pid: 3, appName: "Game", bounds: .zero, title: "", isHidden: true)
for elsewhere in [false, true] {
    for hide in [false, true] {
        var active = elsewhere ? [] : [gameWindow]
        var cross = elsewhere ? [gameWindow] : []
        WindowFilter.applyVisibility(active: &active, cross: &cross, hideMinimized: hide, hiddenApps: [gameRow])
        check("return to game, cross Space \(elsewhere), hide minimized \(hide)", active + cross, [hide ? gameRow : gameWindow])
    }
}
let hiddenByUser = WindowInfo(id: 13, pid: 4, appName: "Editor", bounds: .zero, title: "", isHidden: true)
var frontRows = [hiddenByUser]
var otherRows = [WindowInfo(id: 14, pid: 5, appName: "Browser", bounds: .zero, title: "", isMinimized: true)]
WindowFilter.applyVisibility(active: &frontRows, cross: &otherRows, hideMinimized: true, hiddenApps: [gameRow])
check("only Switch-hidden games get fallback rows", frontRows + otherRows, [gameRow])
try checkInstallationMonitor()
print("Installation replacement checks passed")
print("\(count - failures) of \(count) checks passed")
exit(failures == 0 ? 0 : 1)
