import AppKit
import Combine
import SwiftUI

@MainActor
final class SwitchModel: ObservableObject {
    @Published var windows: [WindowInfo] = [] { didSet { refilter() } }
    @Published var selected: Int = 0 { didSet { announceSelection() } }
    @Published var mode: HotkeyManager.Mode = .allWindows
    @Published var visible: Bool = false { didSet { if visible && !oldValue { announcedID = nil; announceSelection() } } }
    @Published var thumbnails: [CGWindowID: NSImage] = [:]
    /// Bundle ID to the badge on that app's Dock icon, read once per arm (#92).
    @Published var dockBadges: [String: String] = [:]
    @Published var filterText: String = "" { didSet { refilter() } }
    /// `windows` narrowed and ranked by `filterText`. Stored: the view reads it several times per pass.
    private(set) var filteredWindows: [WindowInfo] = []
    /// App names and titles romanized for the filter, so only the first keystroke pays for the transliteration.
    /// Keyed by the raw string, so a changed title gets its own entry. Emptied when the picker closes.
    private var normCache: [String: String] = [:]
    @Published var panelSize = CGSize(width: 880, height: 560)
    /// Effective sticky for this invocation: global pref or a dedicated sticky binding (#131).
    @Published var stickySession = false
    private var currentSpaceOnly = false
    /// Picker display captured at arm, in CGWindow coordinates. Nil when the display filter is off.
    private var armDisplay: (id: NSNumber?, frame: CGRect)?
    private var armFrontWindowID: CGWindowID?
    private var armReverse = false
    /// Each listed window's position in the snapshot's z-order, for ranking unstamped windows by recency.
    private var zOrder: [CGWindowID: Int] = [:]

    /// Set by AppDelegate so the view can request a commit + window dismiss from a click or a direct pick.
    var commitAndDismiss: (() -> Void)?
    /// Set by AppDelegate so the model can request a dismiss after a close empties the list, or after hiding an app.
    var cancelAndDismiss: (() -> Void)?

    private var refreshTimer: Timer?
    private var prewarmTimer: Timer?
    private var armGeneration = 0
    private var match: LeagueMatch?
    private enum MatchPhase { case idle, loading, commitOnLoad, hiding }
    private var matchPhase = MatchPhase.idle
    private var pendingFocus: Task<Void, Never>?
    private var armFrontmostPID: pid_t?
    private var armFrontmostBundleID: String?
    private var armSelfHadKeyWindow = false
    private var quitPIDs: Set<pid_t> = []
    private var thumbnailTask: Task<Void, Never>?
    /// The refresh timer's round in flight. A tick skips while one runs; cancel() stops it.
    private var refreshTask: Task<Void, Never>?
    private var refreshRound = 0
    var pointerWindowID: CGWindowID?
    /// The picker's own minimize and zoom buttons change a window with no sweep to say so. The outline listens (#87).
    let pickerResizedWindow = PassthroughSubject<(id: CGWindowID, minimized: Bool), Never>()
    /// Uptime at the last arm, for the perf log's first list and first thumbnail lines.
    private var armStartedAt: UInt64 = 0
    private var firstListLogged = true
    private var firstThumbnailLogged = true
    #if DEBUG
    private var changeCounter: AnyCancellable?
    #endif

    #if DEBUG
    init() {
        for (q, t) in [("memo", "メモ"), ("weixin", "微信"), ("cafe", "Café"), ("sa", "Safari")] {
            assert(WindowFilter.fuzzyScore(pattern: WindowFilter.norm(q), target: WindowFilter.norm(t)) != nil, "\(q) should match \(t)")
        }
        // Window 1-4 over window 5, two full rows, one row.
        for (from, count, to) in [(0, 5, 4), (1, 5, 4), (3, 5, 4), (4, 5, 4), (3, 8, 7), (5, 8, 5), (1, 4, 1), (0, 1, 0)] {
            assert(Self.gridDown(from: from, cols: 4, count: count) == to, "Down from \(from) of \(count) should be \(to)")
        }
        // Primary, a display to its right, one below.
        let frames = [CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 100, y: 20, width: 80, height: 80),
                      CGRect(x: 0, y: -60, width: 100, height: 60)]
        for (rect, screen) in [(CGRect(x: 10, y: 10, width: 50, height: 50), 0), (CGRect(x: 80, y: 10, width: 60, height: 30), 1),
                               (CGRect(x: 100, y: 0, width: 80, height: 80), 1), (CGRect(x: 10, y: 90, width: 50, height: 50), 2)] {
            assert(SwitcherWindow.mostOverlap(cgRect: rect, frames: frames) == screen, "\(rect) should be on screen \(screen)")
        }
        assert(SwitcherWindow.mostOverlap(cgRect: CGRect(x: 900, y: 900, width: 5, height: 5), frames: frames) == nil)
        // One event per change, so a trace counts the view passes between arm and first frame.
        changeCounter = objectWillChange.sink { _ in Perf.event("Model change") }
    }
    #endif

    private func logFirstList(cached: Bool) {
        guard !firstListLogged else { return }
        firstListLogged = true
        Perf.log.info("first list \(Perf.ms(since: self.armStartedAt), privacy: .public) ms after arm, \(self.windows.count, privacy: .public) windows, cached \(cached, privacy: .public)")
    }

    private func logFirstThumbnail() {
        guard !firstThumbnailLogged else { return }
        firstThumbnailLogged = true
        let ms = Perf.ms(since: armStartedAt)
        Perf.log.info("first thumbnail \(ms, privacy: .public) ms after arm")
        if Perf.on { Perf.signposter.emitEvent("First thumbnail", "\(ms) ms after arm") }
    }

    private func refilter() {
        let interval = Perf.begin("Refilter")
        defer {
            if let interval {
                Perf.signposter.endInterval("Refilter", interval, "\(self.windows.count) windows, filter \(self.filterText.count) characters, \(self.filteredWindows.count) shown")
            }
        }
        filteredWindows = WindowFilter.ranked(windows, by: filterText) { s in
            if let hit = normCache[s] { return hit }
            let n = WindowFilter.norm(s)
            normCache[s] = n
            return n
        }
    }

    /// Shared with the panel sizer so it reserves the header only when the view draws one.
    var showsHeader: Bool {
        let prefs = SwitchPreferences.shared
        return mode == .spaces || !prefs.verticalList || prefs.verticalShowHeader || !filterText.isEmpty
    }

    // The panel never takes focus, so VoiceOver's cursor never reaches it: speak the selection instead.
    // Once per window: the refresh timer reassigns the same selection.
    private var announcedID: CGWindowID?
    private func announceSelection() {
        guard visible, NSWorkspace.shared.isVoiceOverEnabled, let w = selectedWindow, w.id != announcedID else { return }
        announcedID = w.id
        let text = [w.appName, w.title, w.badgeText?.lowercased()].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    var selectedWindow: WindowInfo? {
        let list = filteredWindows
        return list.indices.contains(selected) ? list[selected] : nil
    }

    func arm(_ style: HotkeyManager.ArmStyle) {
        let interval = Perf.begin("Arm")
        armStartedAt = Perf.now()
        firstListLogged = false
        firstThumbnailLogged = false
        armGeneration &+= 1
        let gen = armGeneration
        cancelPendingFocus()
        WindowFocuser.cancelLanding()
        self.mode = style.mode
        stickySession = style.sticky
        currentSpaceOnly = style.currentSpaceOnly
        armDisplay = (style.currentDisplayOnly || SwitchPreferences.shared.currentDisplayOnly)
            ? SwitcherWindow.pickerScreen().map(Self.captured) : nil
        armReverse = style.reverse
        quitPIDs.removeAll()
        filterText = ""
        pointerWindowID = nil
        let frontApp = NSWorkspace.shared.frontmostApplication
        matchPhase = .idle
        if let match, match.app.isTerminated || !match.app.isHidden { self.match = nil }
        if style.commandTab, let game = LeagueMatch.frontmost(frontApp) {
            match = game
            WindowMRU.touch(game.window.id)
        }
        armFrontmostPID = frontApp?.processIdentifier
        armFrontmostBundleID = frontApp?.bundleIdentifier
        armSelfHadKeyWindow = NSApp.keyWindow != nil
        if let snap = WindowStore.shared.current {
            apply(snapshot: snap, initial: true)
            logFirstList(cached: true)
        } else {
            windows = []
            selected = 0
        }
        if let interval { Perf.signposter.endInterval("Arm", interval, "\(self.windows.count) windows") }
        visible = true
        // Choose from the pre-hide order. Hiding can activate an unrelated window and reorder the list.
        if let match, match.app == frontApp {
            if windows.isEmpty {
                // A quick tap can beat the launch sweep. Choose the target before asking League to hide.
                matchPhase = .loading
                WindowStore.shared.refresh { [weak self] snap in
                    guard let self, self.armGeneration == gen, self.visible else { return }
                    guard match.app.isActive else { self.cancel(); return }
                    let released = self.matchPhase == .commitOnLoad
                    self.apply(snapshot: snap, initial: true)
                    self.hideMatch(match)
                    if released { self.commit(stickyQuickTap: self.stickySession) }
                }
            } else {
                hideMatch(match)
            }
            return
        }
        WindowStore.shared.refresh { [weak self] snap in
            guard let self, self.armGeneration == gen, self.visible else { return }
            self.apply(snapshot: snap, initial: self.windows.isEmpty)
            if Perf.on {
                Perf.signposter.emitEvent("Fresh list", "\(Perf.ms(since: self.armStartedAt)) ms after arm, \(self.windows.count) windows")
            }
            self.logFirstList(cached: false)
        }
        startRefreshTimer()
        guard SwitchPreferences.shared.showDockBadges else { dockBadges = [:]; return }
        DispatchQueue.global(qos: .userInitiated).async {
            let badges = WindowEnumerator.dockBadges()
            Task { @MainActor [weak self] in
                guard let self, self.armGeneration == gen, self.dockBadges != badges else { return }
                self.dockBadges = badges
            }
        }
    }

    private func hideMatch(_ match: LeagueMatch) {
        matchPhase = .idle
        guard windows.contains(where: { $0.pid != match.window.pid }) else { return }
        matchPhase = .hiding
        match.app.hide()
    }

    private func apply(snapshot: WindowStore.Snapshot, initial: Bool) {
        let interval = Perf.begin("Apply")
        let previousSelectedID = initial ? nil : selectedWindow?.id
        zOrder = Dictionary(snapshot.windows.allWindows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })

        let final: [WindowInfo]
        if mode == .spaces {
            let active = Int(CGSGetActiveSpace(CGSMainConnectionID()))
            final = snapshot.windows.spaceRepresentatives.map { rep in
                var out = rep
                out.isCrossSpace = out.spaceID != active
                return out
            }
        } else {
            final = buildWindowList(from: snapshot.windows)
        }
        let changed = final != windows
        if changed { windows = final }

        if initial {
            // The front app's newest window, listed or not: one opened since the last sweep is the real front.
            // Other apps' stamps don't count: an accessory panel (Raycast) or a background window isn't where the user is.
            let front = armFrontmostPID
            // An unlisted alert, panel or overlay of the front app isn't one: its listed parent is the front.
            let listed = Set(snapshot.windows.allWindows.map(\.id))
            armFrontWindowID = WindowMRU.mostRecentID.flatMap { id in
                Self.cgInfo(of: id).flatMap { $0.pid == front && ($0.listable || listed.contains(id)) ? id : nil }
            }
                ?? front.flatMap { p in WindowMRU.mostRecent(in: snapshot.windows.allWindows.filter { $0.pid == p }) }?.id
                // Unstamped front-app windows, hosted ones too for Steam's helper (#206); a windowless front app leaves it nil.
                ?? snapshot.windows.activeSpace.first { front == nil || $0.pid == front || ($0.isHosted && $0.bundleID == armFrontmostBundleID) }?.id
            if let match, match.window.pid == front { armFrontWindowID = match.window.id }
            if mode == .spaces {
                let reps = filteredWindows
                if let current = reps.firstIndex(where: { !$0.isCrossSpace }), reps.count > 1 {
                    selected = (current + 1) % reps.count
                } else {
                    selected = 0
                }
            } else {
                // Own windows aren't listed, so with Switch frontmost the most recent listed window is already the previous one.
                // Only treat Switch as frontmost when it genuinely owns a visible key window (Settings/About/
                // onboarding); the picker panel can't become key, so keyWindow != nil rules out the stale
                // "still frontmost after closing a window" state behind #90.
                let list = filteredWindows
                selected = (stickySession || selfFront) ? mruIndex(in: list, skipping: nil) ?? 0
                    : armReverse ? max(list.count - 1, 0)
                    : mruIndex(in: list, skipping: armFrontWindowID) ?? 0
            }
        } else if changed {
            let list = filteredWindows
            if let previousSelectedID, let idx = list.firstIndex(where: { $0.id == previousSelectedID }) {
                selected = idx
            } else if selected >= list.count {
                selected = max(list.count - 1, 0)
            }
        }

        thumbnailTask?.cancel()
        let thumbTargets = final.filter { !$0.isWindowless }
        // Kept from the last open, so the first frame can already have them.
        if SwitchPreferences.shared.showThumbnails, thumbTargets.contains(where: { thumbnails[$0.id] != nil }) {
            logFirstThumbnail()
        }
        let gen = armGeneration
        // No purge here: a current-app or Spaces list would drop every other window's thumbnail; prewarm purges.
        thumbnailTask = Task {
            await fetchThumbnails(for: thumbTargets, force: false)
            guard !initial, armGeneration == gen, visible else { return }
            await fetchThumbnails(for: thumbTargets, force: true, batch: true)
        }
        if let interval { Perf.signposter.endInterval("Apply", interval, "\(final.count) windows, initial \(initial), changed \(changed)") }
    }

    // FocusTracker keeps WindowMRU current across all focus events (Switch-driven
    // and external clicks). MRU-sort active-Space too so that when an Arc window
    // is raised, all OTHER Arc windows don't cluster ahead of the previously-focused
    // window from a different app. CGWindowList z-order groups windows by app
    // when any one is raised, which is the wrong signal for a window switcher.
    private func buildWindowList(from full: WindowEnumerator.FullSnapshot) -> [WindowInfo] {
        var active = full.activeSpace
        var cross = full.crossSpace
        func drop(where rejected: (WindowInfo) -> Bool) {
            active.removeAll(where: rejected)
            cross.removeAll(where: rejected)
        }
        drop { quitPIDs.contains($0.pid) }
        if SwitchPreferences.shared.hideMinimizedWindows {
            drop { $0.isMinimized || $0.isHidden }
        }
        // A shield is absent from the layer-zero sweep. A match we hid must remain selectable
        // even with hidden windows filtered out. Replace any stale borderless row for that PID.
        if let match, !match.app.isTerminated {
            var row = match.window
            drop { $0.pid == row.pid }
            if !quitPIDs.contains(row.pid), !SwitchPreferences.shared.blacklist.contains(LeagueMatch.bundleID) {
                row.isHidden = match.app.isHidden
                row.isWindowless = row.isHidden
                active.append(row)
            }
        }
        let exclusions = SwitchPreferences.shared.titleExclusions.map { $0.lowercased() }
        if !exclusions.isEmpty {
            // Untitled windows match the app name the row shows: off-Space windows AX doesn't list (#210).
            // Titled windows match the title only, so existing entries never hide a whole app.
            drop { w in
                let t = w.title.lowercased(), a = w.appName.lowercased()
                return exclusions.contains { t.isEmpty ? a.contains($0) : t.contains($0) }
            }
        }
        if mode == .currentApp, let f = armFrontmostPID {
            // Hosted windows by bundle: Steam's belong to its helper's pid (#206). Other copies of the app stay out.
            drop { $0.pid != f && !($0.isHosted && $0.bundleID == armFrontmostBundleID) }
        }
        if !SwitchPreferences.shared.showCrossSpace || currentSpaceOnly {
            cross = cross.filter { !$0.isCrossSpace }
        }
        if let display = armDisplay?.frame {
            drop { !$0.bounds.intersects(display) }
        }
        let activeFront = WindowMRU.mostRecent(in: active) ?? active.first
        // Right after a cross-Space switch the cached snapshot still lists the
        // focused window as cross-Space; pin the frontmost app's MRU window from
        // either list so rows don't reshuffle under the selection when the fresh
        // sweep lands.
        let appFront = armFrontmostPID.flatMap { p in WindowMRU.mostRecent(in: (active + cross).filter { $0.pid == p }) }
        let ws: [WindowInfo]
        if SwitchPreferences.shared.staticOrder {
            let order = SwitchPreferences.shared.appOrder
            let rank: (String) -> Int = { order.firstIndex(of: $0) ?? Int.max }
            let stable: (WindowInfo, WindowInfo) -> Bool = {
                let ra = rank($0.appName), rb = rank($1.appName)
                if ra != rb { return ra < rb }
                if $0.appName.lowercased() != $1.appName.lowercased() {
                    return $0.appName.lowercased() < $1.appName.lowercased()
                }
                return $0.id < $1.id
            }
            ws = active.sorted(by: stable) + cross.sorted(by: stable)
        } else if SwitchPreferences.shared.mruMixSpaces {
            ws = WindowMRU.sorted(active + cross, frontmost: appFront ?? activeFront)
        } else if var front = appFront, front.isCrossSpace, let i = cross.firstIndex(of: front),
                  WindowEnumerator.isOnCurrentSpace(front.id) {
            // Same stale snapshot, unmixed: the focused window leads the current Space's rows.
            // Live check: a frontmost app whose only window really is elsewhere stays cross-Space.
            cross.remove(at: i)
            front.isCrossSpace = false
            ws = WindowMRU.sorted(active, frontmost: front) + WindowMRU.sorted(cross, frontmost: nil)
        } else {
            ws = WindowMRU.sorted(active, frontmost: activeFront) + WindowMRU.sorted(cross, frontmost: nil)
        }
        var final = ws
        if SwitchPreferences.shared.includeWindowlessApps && mode == .allWindows {
            var switchablePIDs = full.allPIDs
            if let match { switchablePIDs.insert(match.window.pid) }
            // Steam's windows are listed under its helper's pid (#206). Only such hosted
            // bundles count, so a second, windowless instance of an app still shows.
            let switchableBundles = Set(full.allWindows.filter(\.isHosted).compactMap(\.bundleID))
            let ownBundle = Bundle.main.bundleIdentifier
            let blacklist = SwitchPreferences.shared.blacklist
            let included = SwitchPreferences.shared.includedAppNames
            let hideFinder = SwitchPreferences.shared.hideWindowlessFinder
            let extras = NSWorkspace.shared.runningApplications
                .filter {
                    // Included names admit menu-bar apps, never faceless agents (.prohibited).
                    ($0.activationPolicy == .regular
                        || ($0.activationPolicy == .accessory && SwitchPreferences.isIncluded($0.localizedName ?? "", in: included)))
                        && !switchablePIDs.contains($0.processIdentifier)
                        && $0.bundleIdentifier.map(switchableBundles.contains) != true
                        && $0.bundleIdentifier != ownBundle
                        && $0.bundleIdentifier.map(blacklist.contains) != true
                        && !(hideFinder && $0.bundleIdentifier == "com.apple.finder")
                }
                .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
                .map { app in
                    WindowInfo(
                        id: CGWindowID(0xF0000000) | CGWindowID(UInt32(bitPattern: Int32(app.processIdentifier))),
                        pid: app.processIdentifier,
                        appName: app.localizedName ?? "",
                        bounds: .zero,
                        title: "",
                        isWindowless: true,
                        bundleID: app.bundleIdentifier
                    )
                }
            final += extras
        }
        let pinned = SwitchPreferences.shared.pinnedBundleIDs
        if !pinned.isEmpty {
            final.sort { $0.isPinned(in: pinned) && !$1.isPinned(in: pinned) }
        }
        return final
    }

    func closeSelected() { selectedWindow.map(close) }

    // Only this window, never a sibling. If no AX element resolves (cross-Space
    // Chromium, a windowless row), beep and keep the row.
    func close(_ target: WindowInfo) {
        guard mode != .spaces else { return }
        guard AXHelpers.press(kAXCloseButtonAttribute, of: target) else { NSSound.beep(); return }
        removeClosed(target)
    }

    func closeWindow(withWindowID id: CGWindowID) {
        windows.first { $0.id == id }.map(close)
    }

    /// Takes the tile out now and puts it back if the window is still listed a moment later:
    /// closing a document with unsaved changes opens a sheet and the window stays.
    private func removeClosed(_ target: WindowInfo) {
        guard let index = windows.firstIndex(where: { $0.id == target.id }) else { return }
        let wasSelected = selectedWindow?.id == target.id
        let thumbnail = thumbnails[target.id]
        let gen = armGeneration
        removeFromPicker { $0.id == target.id }
        let selectedAfterClose = selectedWindow?.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            // The refresh's completion sees a sweep that started after this request.
            WindowStore.shared.refresh { snap in
                guard let self, self.visible, self.armGeneration == gen, !self.quitPIDs.contains(target.pid) else { return }
                let listed = Set(snap.windows.allWindows.map(\.id))
                guard listed.contains(target.id) else {
                    // Gone. The arm's sweep, started before the close, can have listed the tile again: take it back out.
                    guard self.windows.contains(where: { $0.id == target.id }) else { return }
                    let keepID = self.selectedWindow?.id
                    self.removeFromPicker { $0.id == target.id }
                    if self.visible, let keepID, let i = self.filteredWindows.firstIndex(where: { $0.id == keepID }) { self.selected = i }
                    return
                }
                let restored = self.windows.restoring(target, at: index, live: listed)
                guard restored.count != self.windows.count else { return }
                // Back on the tile only if the selection hasn't moved since the close.
                let keep = wasSelected && self.selectedWindow?.id == selectedAfterClose ? target.id : self.selectedWindow?.id
                if let thumbnail, self.thumbnails[target.id] == nil { self.thumbnails[target.id] = thumbnail }
                self.windows = restored
                if let keep, let i = self.filteredWindows.firstIndex(where: { $0.id == keep }) { self.selected = i }
            }
        }
    }

    private func removeFromPicker(_ shouldRemove: (WindowInfo) -> Bool) {
        let selectedID = selectedWindow?.id
        windows.removeAll(where: shouldRemove)
        let liveIDs = Set(windows.map { $0.id })
        thumbnails = thumbnails.filter { liveIDs.contains($0.key) }
        let remaining = filteredWindows
        if remaining.isEmpty {
            cancelAndDismiss?()
            return
        }
        // Click only: closing another tile from under the pointer must not slide the selection onto its neighbour.
        if SwitchPreferences.shared.clickOnly, let idx = remaining.firstIndex(where: { $0.id == selectedID }) {
            selected = idx
        } else if selected >= remaining.count {
            selected = remaining.count - 1
        }
    }

    private func startRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.refreshTask == nil else { return }
                guard SwitchPreferences.shared.showThumbnails else { return }
                // Minimized windows and hidden apps can't repaint; they keep the thumbnail the open fetched.
                let ws = self.windows.filter { !$0.isWindowless && !$0.isMinimized && !$0.isHidden }
                guard !ws.isEmpty, self.visible else { return }
                self.refreshRound &+= 1
                let round = self.refreshRound
                self.refreshTask = Task {
                    let interval = Perf.begin("Refresh round")
                    await self.fetchThumbnails(for: ws, force: self.mode != .spaces, batch: true)
                    if let interval {
                        Perf.signposter.endInterval("Refresh round", interval, "\(ws.count) windows, cancelled \(Task.isCancelled)")
                    }
                    // A round cancelled by a close can finish after the next open has started its own.
                    if self.refreshRound == round { self.refreshTask = nil }
                }
            }
        }
    }

    private var thumbSizeSink: AnyCancellable?
    private var thumbBox: CGSize = .zero
    private var thumbBoxVersion = 0

    /// Thumbnails are captured at the largest size the current layout draws on the sharpest display.
    private func updateThumbnailSize() {
        let backingScale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        let points = SwitcherWindow.largestThumbnailBox()
        let box = CGSize(width: (points.width * backingScale).rounded(.up), height: (points.height * backingScale).rounded(.up))
        guard box != thumbBox else { return }
        thumbBox = box
        thumbBoxVersion += 1
        let version = thumbBoxVersion
        Task {
            guard await WindowSnapshotter.shared.setThumbBox(box, version: version) else { return }
            // Bigger than what's held: recapture rather than draw the old images upscaled.
            guard visible else { thumbnails = [:]; return }
            await fetchThumbnails(for: windows.filter { !$0.isWindowless }, force: false, batch: true)
        }
    }

    func startPrewarm() {
        updateThumbnailSize()
        if thumbSizeSink == nil {
            thumbSizeSink = SwitchPreferences.shared.objectWillChange.map { _ in }
                .merge(with: NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).map { _ in })
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.updateThumbnailSize() }
        }
        prewarmTimer?.invalidate()
        prewarmTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.visible { return } // arm-driven refresh handles the visible case
                self.prewarmCache()
            }
        }
    }

    private var eventRefreshPending = false

    /// After a window or Space event, so the next arm's first list is current instead of up to 3s old.
    /// The first event of a burst schedules one sweep, which lets a Space transition settle; later ones join it.
    /// WindowStore never runs two sweeps at once. While the picker is open its own refresh covers this.
    func refreshSoon() {
        guard !visible, !eventRefreshPending else { return }
        eventRefreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.eventRefreshPending = false
            if !self.visible { WindowStore.shared.refresh() }
        }
    }

    private func prewarmCache() {
        let started = Date()
        WindowStore.shared.refresh { [weak self] snap in
            let ws = snap.windows.allWindows
            let liveIDs = Set(ws.map { $0.id })
            // thumbnails outlives the picker (the snapshotter holds the same images); closed windows leave both.
            if let self, !self.visible, self.thumbnails.keys.contains(where: { !liveIDs.contains($0) }) {
                self.thumbnails = self.thumbnails.filter { liveIDs.contains($0.key) }
            }
            // By the sweep's whole CG list, not its listed windows: a window one sweep skips keeps its MRU place.
            var live = snap.windows.liveIDs
            if let match = self?.match, !match.app.isTerminated { live.insert(match.window.id) }
            Task.detached(priority: .utility) {
                AXWindowCache.purge(keeping: live)
                WindowMRU.purge(keeping: live, since: started)
            }
            guard SwitchPreferences.shared.showThumbnails else { return }
            Task {
                await WindowSnapshotter.shared.purge(keeping: liveIDs)
                await withTaskGroup(of: Void.self) { group in
                    for w in ws {
                        group.addTask {
                            _ = await WindowSnapshotter.shared.snapshot(for: w.id, force: false)
                        }
                    }
                }
            }
        }
    }

    /// Where Shift's step moved the selection from and to, so a chord like ⇧⌘W can take it back (#199).
    /// Window ids, not indices, so a list change in between (a removed window) can't restore a stale slot.
    private var shiftStep: (from: WindowInfo.ID, to: WindowInfo.ID)?

    func shiftStepBack() {
        let list = filteredWindows
        guard list.indices.contains(selected) else { return advance(reverse: true) }
        let from = list[selected].id
        advance(reverse: true)
        shiftStep = (from, list[selected].id)
    }

    /// Only if nothing (hover, arrows) moved the selection since, or the chord would hit a neighbor.
    func undoShiftStep() {
        defer { shiftStep = nil }
        let list = filteredWindows
        guard let step = shiftStep, list.indices.contains(selected), list[selected].id == step.to,
              let from = list.firstIndex(where: { $0.id == step.from }) else { return }
        selected = from
    }

    /// Taps wrap around; a held key (clamp) stops at the first and last window like native ⌘Tab (#200).
    func advance(reverse: Bool, clamp: Bool = false) {
        let list = filteredWindows
        guard !list.isEmpty else { return }
        let n = list.count
        if clamp {
            selected = reverse ? max(selected - 1, 0) : min(selected + 1, n - 1)
        } else {
            selected = reverse ? (selected - 1 + n) % n : (selected + 1) % n
        }
    }

    func navigate(direction: HotkeyManager.Direction) {
        let list = filteredWindows
        guard !list.isEmpty else { return }
        let n = list.count
        let cols = (SwitchPreferences.shared.verticalList || mode == .spaces) ? 1
            : PickerLayout.gridColumns(configured: SwitchPreferences.shared.gridColumns, count: windows.count)
        switch direction {
        case .left:  selected = (selected - 1 + n) % n
        case .right: selected = (selected + 1) % n
        // A list wraps; a grid stays in the column and stops at the edge, like Finder's icon view.
        case .up:    if cols == 1 { selected = (selected - 1 + n) % n } else if selected >= cols { selected -= cols }
        case .down:  selected = cols == 1 ? (selected + 1) % n : Self.gridDown(from: selected, cols: cols, count: n)
        case .first: selected = 0
        case .last:  selected = n - 1
        }
    }

    /// Down from a column the shorter last row doesn't reach lands on its last window (#213).
    nonisolated static func gridDown(from i: Int, cols: Int, count n: Int) -> Int {
        i / cols < (n - 1) / cols ? min(i + cols, n - 1) : i
    }

    func pickIndex(_ index: Int) {
        guard filteredWindows.indices.contains(index) else { return }
        selected = index
        commitAndDismiss?()
    }

    func selectIndex(_ index: Int) {
        guard filteredWindows.indices.contains(index) else { return }
        selected = index
    }

    func quitSelected() { selectedWindow.map(quit) }

    func quit(_ target: WindowInfo) {
        guard mode != .spaces else { return }
        let app = NSRunningApplication(processIdentifier: target.pid)
        // A Steam row quits Steam, not the helper that owns its windows (#206).
        let host = app?.bundleIdentifier == target.bundleID ? nil
            : target.bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }
        (host ?? app)?.terminate()
        quitPIDs.insert(target.pid)
        removeFromPicker { $0.pid == target.pid }
    }


    func hideSelected() {
        guard mode != .spaces, let target = selectedWindow else { return }
        if let app = NSRunningApplication(processIdentifier: target.pid) {
            app.hide()
        }
        cancelAndDismiss?()
    }

    func appendFilter(_ char: Character) {
        filterText.append(char)
        selected = 0
    }

    func backspaceFilter() {
        guard !filterText.isEmpty else { return }
        filterText.removeLast()
        selected = 0
    }

    private var selfFront: Bool {
        armFrontmostPID == ProcessInfo.processInfo.processIdentifier && armSelfHadKeyWindow
    }

    /// The most recently used listed window other than `skip`, by id: pinned apps and static order
    /// mean list position says nothing about recency. Unless Spaces are mixed, the current Space wins, like the list.
    private func mruIndex(in list: [WindowInfo], skipping skip: CGWindowID?) -> Int? {
        // Unstamped windows (all of them right after launch) fall back to z-order, not pinned or static position.
        let byZ = list.enumerated().sorted { (zOrder[$0.element.id] ?? Int.max, $0.offset) < (zOrder[$1.element.id] ?? Int.max, $1.offset) }.map(\.element)
        let order = WindowMRU.sorted(byZ, frontmost: nil).filter { $0.id != skip }
        // Only visible windows lead; hidden, minimized and cross-Space ones share the next block, windowless apps come last.
        let target = SwitchPreferences.shared.mruMixSpaces ? order.first
            : order.first { !$0.isCrossSpace && !$0.isHidden && !$0.isMinimized && !$0.isWindowless } ?? order.first
        return target.flatMap { t in list.firstIndex { $0.id == t.id } }
    }

    // listable: a layer-0 window the enumerator would list once it sweeps.
    private static func cgInfo(of id: CGWindowID) -> (pid: pid_t, listable: Bool)? {
        guard let d = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              let pid = d[kCGWindowOwnerPID as String] as? pid_t else { return nil }
        let bounds = (d[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
        let titled = !(d[kCGWindowName as String] as? String ?? "").isEmpty
        return (pid, d[kCGWindowLayer as String] as? Int == 0 && WindowEnumerator.meetsListSize(bounds.size, titled: titled))
    }

    // kCGWindowBounds has its origin at the top-left of the primary display; NSScreen at the bottom-left.
    private static func cgFrame(_ screen: NSScreen) -> CGRect {
        let f = screen.frame
        let primaryMaxY = NSScreen.screens.first?.frame.maxY ?? f.maxY
        return CGRect(x: f.minX, y: primaryMaxY - f.maxY, width: f.width, height: f.height)
    }

    private static func captured(_ screen: NSScreen) -> (id: NSNumber?, frame: CGRect) { (screen.displayID, cgFrame(screen)) }

    /// The display the list is limited to. Unplugged since arm, the panel and the next refresh move to a fresh pick together.
    func panelScreen() -> NSScreen? {
        guard let armed = armDisplay else { return SwitcherWindow.pickerScreen() }
        let screen = NSScreen.screens.first { $0.displayID == armed.id } ?? SwitcherWindow.pickerScreen()
        armDisplay = screen.map(Self.captured)
        return screen
    }

    /// For the close line in the log.
    var msSinceArm: Int { Perf.ms(since: armStartedAt) }

    func cancelPendingFocus() {
        pendingFocus?.cancel()
        pendingFocus = nil
    }

    func commit(stickyQuickTap: Bool = false) {
        if matchPhase == .loading {
            matchPhase = .commitOnLoad
            return
        }
        let list = filteredWindows
        // Sticky preselects the current window, so a quick tap flips to the previous one instead (#96).
        if stickyQuickTap, mode != .spaces, !selfFront, let front = armFrontWindowID,
           selectedWindow?.id == front, let previous = mruIndex(in: list, skipping: front) {
            selected = previous
        }
        if list.indices.contains(selected) {
            // A game holding the display would keep the target underneath it (#216).
            let target = list[selected]
            if matchPhase == .hiding, let match {
                focusAfterHide(target, from: match)
            } else {
                DisplayHolder.hideFrontmost(before: target) { panelScreen()?.displayID?.uint32Value }
                WindowFocuser.focus(target, bringHere: mode != .spaces)
            }
            // Warm the cache once the Space transition settles so an immediate
            // re-invoke doesn't arm from a pre-switch snapshot (3s prewarm gap).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                WindowStore.shared.refresh()
            }
        } else {
            WindowFocuser.log.notice("commit with nothing selected, \(list.count) windows listed")
        }
        clearPicker()
    }

    private func focusAfterHide(_ target: WindowInfo, from match: LeagueMatch) {
        pendingFocus = Task {
            guard await match.waitForHide() else { return }
            if target.pid == match.window.pid {
                guard !match.app.isTerminated else { return }
            } else if !target.isWindowless {
                guard Self.cgInfo(of: target.id)?.pid == target.pid else { return }
            }
            WindowFocuser.focus(target)
        }
    }

    func cancel(escape: Bool = false) {
        cancelPendingFocus()
        if escape, matchPhase == .hiding, let match {
            focusAfterHide(match.window, from: match)
        }
        clearPicker()
    }

    private func clearPicker() {
        matchPhase = .idle
        visible = false
        windows = []
        filterText = ""
        normCache = [:]
        refreshTimer?.invalidate()
        refreshTimer = nil
        thumbnailTask?.cancel()
        thumbnailTask = nil
        refreshTask?.cancel()
        refreshTask = nil
    }

    private func fetchThumbnails(for windows: [WindowInfo], force: Bool, batch: Bool = false) async {
        guard SwitchPreferences.shared.showThumbnails else {
            thumbnails = [:]
            return
        }
        var collected: [CGWindowID: NSImage] = [:]
        await withTaskGroup(of: (CGWindowID, NSImage?).self) { group in
            for w in windows {
                group.addTask {
                    // Includes the wait for the snapshotter actor, which "Snapshot" leaves out.
                    let interval = Perf.begin("Thumbnail")
                    let img = await WindowSnapshotter.shared.snapshot(for: w.id, force: force)
                    Perf.end("Thumbnail", interval)
                    return (w.id, img)
                }
            }
            for await (id, img) in group {
                guard !Task.isCancelled else { return }
                if let img {
                    if batch { collected[id] = img }
                    else if visible, thumbnails[id] !== img {
                        thumbnails[id] = img
                        logFirstThumbnail()
                    }
                }
            }
        }
        if batch, !collected.isEmpty, visible, !Task.isCancelled {
            thumbnails.merge(collected) { _, new in new }
            logFirstThumbnail()
        }
    }
}

private extension NSScreen {
    var displayID: NSNumber? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber }
}
