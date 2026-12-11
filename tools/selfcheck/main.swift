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

print("\(count - failures) of \(count) checks passed")
exit(failures == 0 ? 0 : 1)
