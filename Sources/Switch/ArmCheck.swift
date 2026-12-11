import Foundation

/// Why an arm ended without its release reaching the tap. Logged as is, so reports say which check let go (#211, #198).
enum DisarmReason: String {
    case keyWithoutModifier = "a key came without the hotkey modifier"
    case modifierUp = "a key came while the keyboard and the session both had the modifier up"
    case sessionUp = "the session has the modifier up"
    case hardwareUp = "the keyboard had the modifier up for two checks in a row"
    case stickyHidden = "a sticky picker was not visible for two checks in a row"
    case noPicker = "armed with no picker open"
}

/// The hotkey's let-go and tap repair decisions, kept apart from the tap and AppKit so tools/selfcheck
/// can run every case. "Held" is HotkeyBinding.modifiersHeld on one reading of the modifier flags.
enum ArmCheck {
    enum KeyVerdict: Equatable {
        case keep
        /// Act on the key, then look at the session again shortly.
        case recheck
        case release(DisarmReason)
    }

    /// Tap thread, a key while armed (Escape and Return close the picker themselves). hardwareSteady is
    /// how long the keyboard's modifiers have gone unchanged.
    static func onKey(sticky: Bool, trigger: Bool, event: Bool, hardware: Bool, session: Bool,
                      hardwareSteady: TimeInterval) -> KeyVerdict {
        guard !sticky else { return .keep }
        if !event { return .release(.keyWithoutModifier) }
        // Both readings, since input another app posts can show in only one. A release in the last half
        // second may still be queued behind this key on a slow tap, and the hotkey's own key may come from
        // a script that posts no modifier at all; the recheck handles both without letting the key through.
        if !hardware && !session && hardwareSteady >= 0.5 && !trigger { return .release(.modifierUp) }
        return session ? .keep : .recheck
    }

    struct TickCounts: Equatable {
        var hardwareUp = 0
        var hidden = 0
    }

    /// Main thread, every second while armed. posted: the arming key came from another app's CGEventPost.
    /// hidden: the panel is ordered in but none of it is on screen. Two checks in a row before the keyboard
    /// reading counts, so a script holding the modifier for a moment isn't cut off.
    static func onTick(_ counts: inout TickCounts, sticky: Bool, posted: Bool, hidden: Bool, hardware: Bool,
                       session: Bool) -> (commit: Bool, reason: DisarmReason)? {
        // A posted modifier may never show in the keyboard's state, so only the session counts for it.
        counts.hardwareUp = !sticky && !posted && !hardware ? counts.hardwareUp + 1 : 0
        counts.hidden = sticky && hidden ? counts.hidden + 1 : 0
        // Commit, as a release would have.
        if !sticky && !session { return (true, .sessionUp) }
        if counts.hardwareUp >= 2 { return (true, .hardwareUp) }
        // Nothing else ends a sticky arm, and a picker nobody can see shouldn't keep the keys.
        if counts.hidden >= 2 { return (false, .stickyHidden) }
        return nil
    }

    struct TapCounts: Equatable {
        var untrusted = 0
        var retries = 0
    }

    enum TapStep: Equatable {
        case none
        case reinstall
        /// Take the tap down and close any picker; first is set on the reading that decided it, for the log.
        case drop(first: Bool)
    }

    /// Main thread, every second. macOS can freeze the keyboard while an app holds a live tap it no longer
    /// has Accessibility for, with no event to say so (#211). Two readings in a row, so one bad answer keeps the tap.
    /// back is set when Accessibility returns after a drop.
    static func syncTap(_ counts: inout TapCounts, sessionActive: Bool, trusted: Bool,
                        tapLive: Bool) -> (step: TapStep, back: Bool) {
        // macOS turns taps off in a background user session; rebuilding one there can't help.
        guard sessionActive else { return (.none, false) }
        guard !trusted else {
            let back = counts.untrusted >= 2
            counts.untrusted = 0
            // Sooner than the 30 s health check, but after five tries that didn't help leave it to that.
            if tapLive {
                counts.retries = 0
                return (.none, back)
            }
            guard counts.retries < 5 else { return (.none, back) }
            counts.retries += 1
            return (.reinstall, back)
        }
        counts.untrusted += 1
        guard counts.untrusted >= 2 else { return (.none, false) }
        counts.retries = 0
        return (.drop(first: counts.untrusted == 2), false)
    }
}
