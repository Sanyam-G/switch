import Foundation
import CoreGraphics

struct WindowInfo: Identifiable, Hashable {
    let id: CGWindowID
    let pid: pid_t
    let appName: String
    let bounds: CGRect
    var title: String
    var spaceID: Int?
    var isCrossSpace: Bool = false
    var isMinimized: Bool = false
    var isHidden: Bool = false
    var spaceLabel: String?
    var isFullscreenSpace: Bool = false
    var isWindowless: Bool = false
    var bundleID: String?
    /// Drawn by a helper for another app, like Steam's (#206). Set by the sweep, so reading it costs no LaunchServices lookup.
    var isHosted = false
    var isSwitchHidden = false
    var isDialog = false

    func isPinned(in pinned: Set<String>) -> Bool {
        bundleID.map { pinned.contains($0) } ?? false
    }

    /// The id of an app's row when it has no window to list: outside the real window id range, one per process.
    static func appRowID(_ pid: pid_t) -> CGWindowID {
        CGWindowID(0xF0000000) | CGWindowID(UInt32(bitPattern: Int32(pid)))
    }
}

extension WindowInfo {
    enum AppKey: Hashable {
        case bundle(String)
        case process(pid_t)
    }

    var appKey: AppKey {
        guard let bundleID, !bundleID.isEmpty else { return .process(pid) }
        return .bundle(bundleID)
    }

    /// Keep app order (including pins) independent of which window represents it.
    static func representatives(_ ranked: [WindowInfo], searching: Bool) -> [WindowInfo] {
        let groups = Dictionary(grouping: ranked, by: \.appKey)
        var seen = Set<AppKey>()
        return ranked.compactMap { window in
            guard seen.insert(window.appKey).inserted else { return nil }
            guard !searching, let group = groups[window.appKey], group.count > 1 else { return window }
            return WindowMRU.mostRecent(in: group) ?? window
        }
    }
}
