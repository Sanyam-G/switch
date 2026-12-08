import Foundation

final class WindowStore {
    static let shared = WindowStore()

    struct Snapshot {
        let windows: WindowEnumerator.FullSnapshot
        let takenAt: Date

        var age: TimeInterval { Date().timeIntervalSince(takenAt) }
    }

    private let lock = NSLock()
    private var latest: Snapshot?
    private var inFlight = false
    private var rerunRequested = false
    private var completions: [(Snapshot) -> Void] = []

    var current: Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        return latest
    }

    func refresh(_ completion: ((Snapshot) -> Void)? = nil) {
        lock.lock()
        if let completion { completions.append(completion) }
        if inFlight {
            // A completion queued mid-run must see a snapshot taken after the request.
            rerunRequested = true
            lock.unlock()
            return
        }
        inFlight = true
        lock.unlock()
        enumerateOnce()
    }

    private func enumerateOnce() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let sweep = Perf.begin("Sweep")
            let snap = Snapshot(windows: WindowEnumerator.fullSnapshot(), takenAt: Date())
            if let sweep {
                Perf.signposter.endInterval("Sweep", sweep, "\(snap.windows.activeSpace.count) here, \(snap.windows.crossSpace.count) elsewhere")
            }
            lock.lock()
            latest = snap
            if rerunRequested {
                rerunRequested = false
                lock.unlock()
                enumerateOnce()
                return
            }
            let pending = completions
            completions = []
            inFlight = false
            lock.unlock()
            if !pending.isEmpty {
                DispatchQueue.main.async {
                    pending.forEach { $0(snap) }
                }
            }
        }
    }
}
