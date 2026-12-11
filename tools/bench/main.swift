// Times Switch's window sweep and its type to filter over the windows open right now.
// Built by tools/bench/run.sh from the app's own sources. Prints counts and timings only, never titles.
import AppKit
import ApplicationServices

let sweepRuns = 30
let filterRuns = 30

func milliseconds(_ body: () -> Void) -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
}

func median(_ xs: [Double]) -> Double {
    let s = xs.sorted()
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}

/// Nearest rank.
func p95(_ xs: [Double]) -> Double {
    let s = xs.sorted()
    return s[max(0, Int((0.95 * Double(s.count)).rounded(.up)) - 1)]
}

func fmt(_ ms: Double) -> String { ms < 1 ? String(format: "%.1f µs", ms * 1000) : String(format: "%.2f ms", ms) }

func summary(_ xs: [Double]) -> String {
    "median \(fmt(median(xs))), p95 \(fmt(p95(xs))), min \(fmt(xs.min() ?? 0)), max \(fmt(xs.max() ?? 0))"
}

// The non-prompting check. Every AX call below waits for it.
guard AXIsProcessTrusted() else {
    FileHandle.standardError.write(Data("""
    Accessibility is not granted to the app this runs in (the terminal, or whatever started it), so the sweep would see no windows.
    Grant it in System Settings > Privacy & Security > Accessibility and run again.

    """.utf8))
    exit(2)
}
// Same as Switch at launch.
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)

let version = ProcessInfo.processInfo.operatingSystemVersion
print("Switch bench, \(ISO8601DateFormatter().string(from: Date())), macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")
print("Accessibility granted. Screen Recording \(CGPreflightScreenCaptureAccess() ? "granted" : "not granted, so CG window titles are empty").")
print("Switch's own settings are not read; the sweep runs with default settings.")
print("")

// Sweep: the call WindowStore makes on every refresh.
var snapshot: WindowEnumerator.FullSnapshot?
let firstRun = milliseconds { snapshot = WindowEnumerator.fullSnapshot() }
var sweepTimes: [Double] = []
for _ in 0..<sweepRuns {
    sweepTimes.append(milliseconds { snapshot = WindowEnumerator.fullSnapshot() })
}
let last = snapshot!
let all = last.allWindows
print("Sweep (WindowEnumerator.fullSnapshot), first run, then \(sweepRuns) more:")
print("  windows: \(all.count) (\(last.activeSpace.count) on this Space, \(last.crossSpace.count) elsewhere), \(last.spaceRepresentatives.count) Space\(last.spaceRepresentatives.count == 1 ? "" : "s") with windows")
print("  first run: \(fmt(firstRun))")
print("  \(summary(sweepTimes))")
print("")

// Filter: what refilter() runs on each key typed into the picker.
let strings = all.flatMap { [$0.appName, $0.title] }.filter { !$0.isEmpty }
print("Filter over \(all.count) windows (\(strings.count) app names and titles):")
guard !all.isEmpty else {
    print("  no windows, skipped")
    exit(0)
}

var sink = 0
var normTimes: [Double] = []
for _ in 0..<filterRuns {
    normTimes.append(milliseconds { for s in strings { sink &+= WindowFilter.norm(s).utf8.count } })
}
print("  norm, every name and title once: \(summary(normTimes))")

let normalized = strings.map(WindowFilter.norm)
// The most common app name, so queries match like a user's would.
let counts = Dictionary(grouping: all.map { WindowFilter.norm($0.appName) }.filter { !$0.isEmpty }, by: { $0 })
let common = counts.max { $0.value.count < $1.value.count }?.key ?? "a"
let queries = (1...4).map { String(common.prefix($0)) } + ["zqxj"]

var scoreTimes: [Double] = []
for _ in 0..<filterRuns {
    scoreTimes.append(milliseconds {
        for q in queries { for t in normalized { sink &+= WindowFilter.fuzzyScore(pattern: q, target: t) ?? 0 } }
    })
}
print("  fuzzyScore, \(queries.count) queries against every normalized string: \(summary(scoreTimes))")

for q in queries {
    var times: [Double] = []
    var shown = 0
    for _ in 0..<filterRuns {
        times.append(milliseconds { shown = WindowFilter.ranked(all, by: q).count })
    }
    let label = q == "zqxj" ? "4 characters, no match" : "\(q.count) character\(q.count == 1 ? "" : "s")"
    print("  ranked (one keystroke), \(label), \(shown) shown: \(summary(times))")
}
// What SwitchModel.refilter runs once the first keystroke has filled its cache of normalized strings.
var normCache: [String: String] = [:]
func cachedNorm(_ s: String) -> String {
    if let hit = normCache[s] { return hit }
    let n = WindowFilter.norm(s)
    normCache[s] = n
    return n
}
_ = WindowFilter.ranked(all, by: queries[0], normalize: cachedNorm)
for q in queries {
    var times: [Double] = []
    var shown = 0
    for _ in 0..<filterRuns {
        times.append(milliseconds { shown = WindowFilter.ranked(all, by: q, normalize: cachedNorm).count })
    }
    let label = q == "zqxj" ? "4 characters, no match" : "\(q.count) character\(q.count == 1 ? "" : "s")"
    print("  ranked with a warm cache, \(label), \(shown) shown: \(summary(times))")
}
if sink == 42 { print("") }  // Keeps the optimizer from dropping the timed work.
