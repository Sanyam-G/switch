import ApplicationServices
import Foundation

/// Without Screen Recording, AX may be the only source of a title. Some apps
/// omit their other Spaces from AXWindows. Never make a sweep wait for a scan.
enum OtherSpaceTitles {
    private struct Key: Hashable {
        let pid: pid_t
        let id: CGWindowID
        init(_ w: WindowInfo) { pid = w.pid; id = w.id }
    }

    private static let lock = NSLock()
    private static let queue = DispatchQueue(label: "switch.other-space-titles", qos: .utility)
    private static var titles: [Key: String] = [:]
    private static var nextScan: [Key: TimeInterval] = [:]
    private static var busy = false

    static func lookup(_ windows: [WindowInfo]) -> [CGWindowID: String] {
        let keys = Set(windows.map(Key.init))
        lock.lock()
        defer { lock.unlock() }
        titles = titles.filter { keys.contains($0.key) }
        nextScan = nextScan.filter { keys.contains($0.key) }
        if !busy && !windows.isEmpty {
            busy = true
            let now = ProcessInfo.processInfo.systemUptime
            let eligible = keys.filter { (nextScan[$0] ?? 0) <= now }
            queue.async { resolve(windows, eligible: eligible) }
        }
        return Dictionary(titles.map { ($0.key.id, $0.value) }, uniquingKeysWith: { first, _ in first })
    }

    private static func resolve(_ windows: [WindowInfo], eligible: Set<Key>) {
        var updated: [Key: String] = [:]
        var missing: [pid_t: Set<CGWindowID>] = [:]
        for window in windows {
            if let element = AXHelpers.cachedElement(for: window) {
                let title = AXHelpers.title(of: element)
                if !title.isEmpty {
                    updated[Key(window)] = title
                    continue
                }
            }
            if eligible.contains(Key(window)) {
                missing[window.pid, default: []].insert(window.id)
            }
        }
        for (pid, ids) in missing {
            for (id, element) in AXHelpers.scanForWindows(pid: pid, ids: ids) {
                AXWindowCache.store(element, for: id)
                guard let window = windows.first(where: { $0.pid == pid && $0.id == id }) else { continue }
                let title = AXHelpers.title(of: element)
                if !title.isEmpty { updated[Key(window)] = title }
            }
        }
        lock.lock()
        let retry = ProcessInfo.processInfo.systemUptime + 60
        for key in eligible where missing[key.pid]?.contains(key.id) == true { nextScan[key] = retry }
        let changed = titles != updated
        titles = updated
        busy = false
        lock.unlock()
        if changed {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: didChange, object: nil)
            }
        }
    }

    static func fillMissing(_ windows: [WindowInfo]) -> [WindowInfo] {
        lock.lock()
        defer { lock.unlock() }
        return windows.map { window in
            guard window.isCrossSpace, window.title.isEmpty,
                  let title = titles[Key(window)] else { return window }
            var copy = window
            copy.title = title
            return copy
        }
    }

    static let didChange = Notification.Name("SwitchOtherSpaceTitlesDidChange")
}
