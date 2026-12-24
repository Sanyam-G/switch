// Window owner and display holder checks. Built by tools/display-holder/run.sh from the app's own sources.
import AppKit

var failures = 0
func check(_ ok: Bool, _ name: String) {
    print(ok ? "ok    \(name)" : "FAIL  \(name)")
    if !ok { failures += 1 }
}

// A Dock app can have the same name as a background helper (#227).
for name in ["Hermes Agent", "Print Service", "Browser Extension", "Renderer", "Setup Helper"] {
    check(WindowEnumerator.listsWindows(of: name, policy: .regular, included: []), "list the regular app \(name)")
}
check(!WindowEnumerator.listsWindows(of: "Hermes Agent", policy: .accessory, included: []), "skip accessory apps by default")
check(WindowEnumerator.listsWindows(of: "Hermes Agent", policy: .accessory, included: ["hermes"]), "honour Always include apps")
check(!WindowEnumerator.listsWindows(of: "Helper", policy: nil, included: []), "skip an unknown owner")

let game: pid_t = 100, other: pid_t = 200, own: pid_t = 300
let shielding = Int(CGShieldingWindowLevel())
let left = DisplayHolder.Display(id: 1, bounds: CGRect(x: 0, y: 0, width: 1800, height: 1169), captured: false)
let right = DisplayHolder.Display(id: 2, bounds: CGRect(x: 1800, y: 0, width: 2560, height: 1440), captured: false)
func captured(_ d: DisplayHolder.Display) -> DisplayHolder.Display { .init(id: d.id, bounds: d.bounds, captured: true) }

func window(_ pid: pid_t, layer: Int, _ bounds: CGRect, alpha: Double = 1) -> [String: Any] {
    [kCGWindowOwnerPID as String: pid, kCGWindowLayer as String: layer, kCGWindowAlpha as String: alpha,
     kCGWindowBounds as String: bounds.dictionaryRepresentation]
}
func target(_ bounds: CGRect, windowless: Bool = false) -> WindowInfo {
    WindowInfo(id: 1, pid: other, appName: "Target", bounds: bounds, title: "", isWindowless: windowless)
}
func held(_ windows: [[String: Any]], _ displays: [DisplayHolder.Display]) -> Set<CGDirectDisplayID> {
    DisplayHolder.heldDisplays(by: game, windows: windows, displays: displays)
}

// What holds a display.
let drag = window(game, layer: Int(CGWindowLevelForKey(.draggingWindow)), left.bounds)
check(held([drag], [left]).isEmpty, "a drag image covering the display doesn't hold it")
check(held([drag, window(game, layer: shielding, right.bounds)], [left, right]) == [2],
      "a drag image on one display doesn't mask a game on the other")
check(held([window(game, layer: shielding, left.bounds)], [left]) == [1], "borderless window at the shielding level holds its display")
check(held([window(game, layer: 0, left.bounds)], [captured(left)]) == [1], "captured display with the game's window over it is held")
check(held([window(game, layer: 0, left.bounds)], [left]) == [], "fullscreen Space window at level 0 on an uncaptured display is not held")
check(held([window(game, layer: -2147483603, left.bounds)], [captured(left)]) == [], "desktop-level window never holds, captured or not")
check(held([window(game, layer: 3, left.bounds)], [left]) == [1], "floating window over a whole display holds it")
check(held([window(game, layer: shielding, CGRect(x: 0, y: 0, width: 1800, height: 1100))], [left]) == [], "a window short of the whole display does not hold it")
check(held([window(game, layer: shielding, left.bounds, alpha: 0)], [left]) == [], "an invisible window does not hold")
check(held([window(other, layer: shielding, left.bounds)], [left]) == [], "another app's window does not count")
check(held([window(game, layer: shielding, left.bounds)], [left, right]) == [1], "a game on one display holds only that one")
// A display with a notch: macOS puts fullscreen content below the camera housing (38 pt on a 14" MacBook Pro).
let notched = DisplayHolder.Display(id: 1, bounds: left.bounds, captured: false, notch: 38)
let belowNotch = CGRect(x: 0, y: 38, width: 1800, height: 1131)
check(held([window(game, layer: shielding, belowNotch)], [notched]) == [1], "a game filling the display below the notch holds it")
check(held([window(game, layer: shielding, belowNotch)], [left]) == [], "the same window on a display without a notch leaves the menu bar out and does not hold it")
check(held([window(game, layer: shielding, CGRect(x: 0, y: 38, width: 1800, height: 1100))], [notched]) == [], "below the notch but short of the bottom does not hold")
check(held([window(game, layer: shielding, CGRect(x: 0, y: 38, width: 1700, height: 1131))], [notched]) == [], "below the notch but short of the side does not hold")
check(held([window(game, layer: 26, CGRect(x: 0, y: 0, width: 1800, height: 39))], [notched]) == [], "a native fullscreen titlebar strip does not hold")
check(held([window(game, layer: 0, belowNotch)], [notched]) == [], "native fullscreen content below the notch at level 0 does not hold")
check(DisplayHolder.landingDisplay(of: target(CGRect(x: 100, y: 100, width: 800, height: 600)), in: [left], pickerDisplay: { fatalError("picker display asked for") }()) == 1, "a target with a window never asks for the picker display")

check(held([window(game, layer: shielding, left.bounds), window(game, layer: shielding, right.bounds)], [left, right]) == [1, 2], "a game over both displays holds both")

// Who may be hidden.
check(DisplayHolder.isCandidate(front: game, regular: true, target: other, own: own), "a regular frontmost app is a candidate")
check(!DisplayHolder.isCandidate(front: game, regular: false, target: other, own: own), "an accessory overlay or dimmer covering the screen is never a candidate")
check(!DisplayHolder.isCandidate(front: game, regular: true, target: game, own: own), "the target app is never hidden")
check(!DisplayHolder.isCandidate(front: own, regular: true, target: other, own: own), "Switch never hides itself")

// Where the switch lands.
let onLeft = target(CGRect(x: 100, y: 100, width: 800, height: 600))
let onRight = target(CGRect(x: 2000, y: 100, width: 800, height: 600))
let straddling = target(CGRect(x: 1500, y: 100, width: 1000, height: 600))
check(DisplayHolder.landingDisplay(of: onLeft, in: [left, right], pickerDisplay: 2) == 1, "a target window lands on its own display, not the picker's")
check(DisplayHolder.landingDisplay(of: onRight, in: [left, right], pickerDisplay: 1) == 2, "a target on another display lands there")
check(DisplayHolder.landingDisplay(of: straddling, in: [left, right], pickerDisplay: 1) == 2, "a straddling window lands where most of it is")
check(DisplayHolder.landingDisplay(of: target(.zero, windowless: true), in: [left, right], pickerDisplay: 2) == 2, "a windowless app lands on the picker's display")
check(DisplayHolder.landingDisplay(of: target(CGRect(x: -5000, y: 0, width: 100, height: 100)), in: [left, right], pickerDisplay: 1) == 1, "a window on no display falls back to the picker's display")

// The whole rule.
func hides(front regular: Bool = true, _ windows: [[String: Any]], _ displays: [DisplayHolder.Display], _ t: WindowInfo, picker: CGDirectDisplayID?) -> Bool {
    DisplayHolder.shouldHide(front: game, regular: regular, target: t, own: own, windows: windows, displays: displays, pickerDisplay: picker)
}
let shield = [window(game, layer: shielding, left.bounds)]
check(!hides([drag, window(game, layer: 0, belowNotch)], [left], onLeft, picker: 1),
      "switching while dragging from a browser leaves the browser visible")
check(hides(shield, [left], onLeft, picker: 1), "one display: a game at the shielding level is hidden")
check(hides([window(game, layer: 0, left.bounds)], [captured(left)], onLeft, picker: 1), "one display: a game on a captured display is hidden")
check(!hides([window(game, layer: 0, left.bounds)], [left], onLeft, picker: 1), "one display: a native fullscreen app is left alone")
check(!hides(front: false, shield, [left], onLeft, picker: 1), "one display: an accessory overlay over the screen is left alone")
check(!hides(shield, [left, right], onRight, picker: 1), "two displays: a target on the display the game doesn't cover leaves the game alone")
check(hides(shield, [left, right], onLeft, picker: 2), "two displays: a target under the game is hidden even with the picker on the other display")
check(hides(shield, [left, right], target(.zero, windowless: true), picker: 1), "two displays: a windowless app picked on the game's display hides it")
check(!hides(shield, [left, right], target(.zero, windowless: true), picker: 2), "two displays: a windowless app picked on the other display leaves the game alone")
check(!hides(shield, [left], WindowInfo(id: 2, pid: game, appName: "Game", bounds: left.bounds, title: ""), picker: 1), "picking the game's own window leaves it alone")

let hiddenRow = WindowInfo(id: 3, pid: game, appName: "Game", bounds: left.bounds, title: "", isHidden: true,
                           isWindowless: true, isSwitchHidden: true)
let visibleRow = WindowInfo(id: 4, pid: other, appName: "Document", bounds: left.bounds, title: "")
check(WindowMRU.quickTarget(from: [visibleRow, hiddenRow], mixSpaces: false)?.id == visibleRow.id,
      "a more recent visible window still wins")
check(WindowMRU.quickTarget(from: [hiddenRow, visibleRow], mixSpaces: false)?.id == hiddenRow.id,
      "quick pick returns to a Switch-hidden app ahead of older visible windows")
check(WindowMRU.quickTarget(from: [visibleRow, hiddenRow], mixSpaces: true)?.id == visibleRow.id,
      "mixed-Spaces quick pick keeps the overall MRU order")

print(failures == 0 ? "All checks passed." : "\(failures) failed.")
exit(failures == 0 ? 0 : 1)
