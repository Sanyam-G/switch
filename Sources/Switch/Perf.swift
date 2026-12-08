import Foundation
import os

/// Timing for Instruments (signposts) and for `log show` (two info lines per open), category "perf".
enum Perf {
    static let signposter = OSSignposter(subsystem: "com.sanyamgarg.switch", category: "perf")
    static let log = Logger(subsystem: "com.sanyamgarg.switch", category: "perf")

    // Signposts in a plain category are always on and cost about 0.3µs each even with nobody recording.
    // This category's are off until a tracer such as Instruments records Switch, so `on` is just a flag check.
    private static let tracing = OSLog(subsystem: "com.sanyamgarg.switch", category: .dynamicTracing)

    /// Every signpost call site checks this first, so nothing is built or allocated otherwise.
    static var on: Bool { tracing.signpostsEnabled }

    /// Nil when nobody records; end it with `end` or `signposter.endInterval` behind `if let`.
    static func begin(_ name: StaticString) -> OSSignpostIntervalState? {
        guard on else { return nil }
        return signposter.beginInterval(name, id: signposter.makeSignpostID())
    }

    static func end(_ name: StaticString, _ state: OSSignpostIntervalState?) {
        if let state { signposter.endInterval(name, state) }
    }

    static func event(_ name: StaticString) {
        if on { signposter.emitEvent(name) }
    }

    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    static func ms(since start: UInt64) -> Int { Int((max(now(), start) - start) / 1_000_000) }
}
