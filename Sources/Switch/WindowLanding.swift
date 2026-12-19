import Foundation
import CoreGraphics

extension WindowFocuser {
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
}
