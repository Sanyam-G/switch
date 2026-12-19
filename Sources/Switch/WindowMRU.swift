import CoreGraphics
import Foundation

/// In-memory most-recently-used tracking for windows.
/// Touched on any focus change, from Switch or FocusTracker. Sorted output puts most recent first.
enum WindowMRU {
    private static let lock = NSLock()
    private static var stamps: [CGWindowID: Date] = [:]
    /// Sheet → parent, from the last sweep. A sheet takes focus while it's open, but the tile is its parent's.
    private static var sheetParents: [CGWindowID: CGWindowID] = [:]

    static func touch(_ id: CGWindowID) {
        lock.lock(); defer { lock.unlock() }
        stamps[sheetParents[id] ?? id] = Date()
    }

    /// Stamps the time something happened rather than now, never moving a stamp back:
    /// an answer that arrives late can't outrank a focus change recorded after the event.
    static func touch(_ id: CGWindowID, at: Date) {
        lock.lock(); defer { lock.unlock() }
        let id = sheetParents[id] ?? id
        stamps[id] = max(stamps[id] ?? at, at)
    }

    /// Moves a sheet's stamp, from focus that landed before the sweep saw the sheet, to its parent.
    static func foldSheets(into parents: [CGWindowID: CGWindowID]) {
        lock.lock(); defer { lock.unlock() }
        sheetParents = parents
        for (sheet, parent) in parents {
            guard let stamp = stamps.removeValue(forKey: sheet) else { continue }
            stamps[parent] = max(stamps[parent] ?? stamp, stamp)
        }
    }

    /// Returns `windows` sorted by MRU descending. If `frontmost` is provided, it is pinned to position 0.
    /// Windows with no MRU stamp fall back to their original enumeration order.
    static func sorted(_ windows: [WindowInfo], frontmost: WindowInfo?) -> [WindowInfo] {
        lock.lock()
        let snapshot = stamps
        lock.unlock()

        let rest = windows.filter { $0.id != frontmost?.id }
        let originalIndex = Dictionary(uniqueKeysWithValues: windows.enumerated().map { ($1.id, $0) })
        let sorted = rest.sorted { (a, b) in
            let ta = snapshot[a.id]
            let tb = snapshot[b.id]
            switch (ta, tb) {
            case let (a?, b?): return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil):
                return (originalIndex[a.id] ?? 0) < (originalIndex[b.id] ?? 0)
            }
        }
        if let front = frontmost {
            return [front] + sorted
        }
        return sorted
    }

    static func ageLabel(since date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "now" }
        if minutes < 60 { return "\(minutes)m" }
        if minutes < 1440 { return "\(minutes / 60)h" }
        return "\(minutes / 1440)d"
    }

    static func lastUsed(_ id: CGWindowID) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return stamps[id]
    }

    /// A game Switch hid keeps its place alongside visible windows (#216).
    static func quickTarget(from order: [WindowInfo], mixSpaces: Bool) -> WindowInfo? {
        guard !mixSpaces else { return order.first }
        return order.first { $0.isSwitchHidden || (!$0.isCrossSpace && !$0.isHidden && !$0.isMinimized && !$0.isWindowless) }
            ?? order.first
    }

    static func mostRecent(in windows: [WindowInfo]) -> WindowInfo? {
        lock.lock()
        let snapshot = stamps
        lock.unlock()
        return windows
            .compactMap { w in snapshot[w.id].map { (w, $0) } }
            .max { $0.1 < $1.1 }?.0
    }

    /// The last focused window anywhere, listed or not: a window opened since the last sweep counts.
    static var mostRecentID: CGWindowID? {
        lock.lock(); defer { lock.unlock() }
        return stamps.max { $0.value < $1.value }?.key
    }

    /// Stamps newer than `since` survive: a window focused while the sweep ran isn't in its list yet.
    static func purge(keeping ids: Set<CGWindowID>, since: Date) {
        lock.lock(); defer { lock.unlock() }
        stamps = stamps.filter { ids.contains($0.key) || $0.value >= since }
    }
}
