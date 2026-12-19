import AppKit
import Combine
import SwiftUI

final class SwitcherWindow: NSPanel {
    private let model: SwitchModel
    private var resizeSink: AnyCancellable?
    private let outline = WindowOutline()
    private var outlineSink: AnyCancellable?
    private var outlineRecheckSink: AnyCancellable?

    init(model: SwitchModel) {
        self.model = model
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 880, height: 560),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false

        let host = NSHostingView(rootView: SwitchView().environmentObject(model))
        host.wantsLayer = true
        host.layer?.cornerRadius = 12
        host.layer?.cornerCurve = .continuous
        host.layer?.masksToBounds = true
        contentView = host
        // The count changes under an open picker: the fresh sweep lands, ⌘W closes a row (#134).
        // The header comes and goes with the filter in a header-less list. Settings can change under a sticky picker.
        resizeSink = model.$windows.map { _ in }
            .merge(with: model.$filterText.map(\.isEmpty).removeDuplicates().map { _ in },
                   SwitchPreferences.shared.objectWillChange.map { _ in })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self, self.isVisible else { return }
                self.layout(on: self.screen)
            }
        // Published before the change lands, so read the selection a pass later, like the view does.
        outlineSink = model.$selected.map { _ in }
            .merge(with: model.$windows.map { _ in }, model.$filterText.map { _ in },
                   SwitchPreferences.shared.objectWillChange.map { _ in })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self, self.isVisible else { return }
                self.updateOutline()
            }
        // A window zoomed or minimized from the picker, a Space change or a display change under an open picker
        // moves what the outline marks without touching the list.
        outlineRecheckSink = model.pickerResizedWindow
            .handleEvents(receiveOutput: { [weak self] in if $0.minimized { self?.outline.windowMinimized($0.id) } })
            .map { _ in }
            .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification).map { _ in },
                   NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification).map { _ in })
            .sink { [weak self] in self?.recheckOutline() }
    }

    /// Again once the zoom or Space animation has run, which the window server reports as it goes.
    private func recheckOutline() {
        guard isVisible, SwitchPreferences.shared.outlineSelectedWindow else { return }
        for delay in [0.0, 0.3, 0.7] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.isVisible else { return }
                self.updateOutline()
            }
        }
    }

    /// Off (the default), a selection change costs only this check.
    private func updateOutline() {
        guard SwitchPreferences.shared.outlineSelectedWindow, model.mode != .spaces else { return outline.hide() }
        outline.show(model.selectedWindow)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private var swipe = PickerSwipe()

    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel, event.hasPreciseScrollingDeltas, model.visible,
           !SwitchPreferences.shared.disableMouse, !event.phase.isEmpty || !event.momentumPhase.isEmpty {
            let x = event.scrollingDeltaX, y = event.scrollingDeltaY
            let steps = swipe.steps(x: -x, y: y, began: event.phase.contains(.began),
                                    ended: !event.phase.intersection([.ended, .cancelled]).isEmpty,
                                    momentum: !event.momentumPhase.isEmpty)
            for _ in 0..<abs(steps) { model.advance(reverse: steps < 0, clamp: true) }
            if abs(x) > abs(y) { return }
        }
        if event.type == .otherMouseUp, event.buttonNumber == 2, model.visible,
           model.mode != .spaces,
           !UserDefaults.standard.bool(forKey: SwitchPreferences.disableMouseKey),
           let wid = model.pointerWindowID {
            model.closeWindow(withWindowID: wid)
            return
        }
        super.sendEvent(event)
    }

    /// Sized to the unfiltered count, so typing doesn't resize the panel on every key.
    private func layout(on screen: NSScreen?) {
        let fitted = SwitcherPanelSize.current(
            mode: model.mode,
            itemCount: model.pickerCount,
            showHeader: model.showsHeader,
            screen: screen
        )
        // Every publish re-runs the whole SwitchView body, so an unchanged size isn't published.
        if model.panelSize != fitted { model.panelSize = fitted }
        setContentSize(fitted)
        if let screen {
            let visible = screen.visibleFrame
            setFrameOrigin(NSPoint(
                x: visible.midX - frame.width / 2,
                y: visible.midY - frame.height / 2
            ))
        }
    }

    /// Run at arm: sizing the panel and laying out its SwiftUI content happen during the activation delay,
    /// so present() usually finds nothing left to do but order it front.
    func prepare() {
        let interval = Perf.begin("Prepare")
        layout(on: model.panelScreen())
        contentView?.layoutSubtreeIfNeeded()
        Perf.end("Prepare", interval)
    }

    func present() {
        let interval = Perf.begin("Present")
        // Re-asserted every present so the panel migrates across Spaces.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = SwitchPreferences.shared.disableAnimations ? .none : .default
        // Again, for a list, setting or screen that changed since prepare().
        layout(on: model.panelScreen())
        orderFrontRegardless()
        updateOutline()
        Perf.end("Present", interval)
        if Perf.on {
            // Main gets here after this pass of the run loop, whose Core Animation commit lays out the first frame.
            DispatchQueue.main.async { Perf.event("Present committed") }
        }
    }

    func dismiss() {
        swipe = PickerSwipe()
        orderOut(nil)
        outline.hide()
    }

    /// The box, in points, every layout the current settings allow fits a thumbnail inside.
    static func largestThumbnailBox() -> CGSize { SwitcherPanelSize.largestThumbnailBox() }

    static func pickerScreen() -> NSScreen? {
        switch SwitchPreferences.shared.pickerDisplay {
        case .mouse:
            return mouseScreen() ?? NSScreen.main
        case .active:
            // Likely cause, untested: NSScreen.main follows Switch's own key window on any Space, so an open Settings window wins (#214).
            let ownWindowOpen = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
            return ownWindowOpen ? frontmostWindowScreen() ?? mouseScreen() ?? NSScreen.main : NSScreen.main
        case .primary:
            return NSScreen.screens.first
        }
    }

    private static func mouseScreen() -> NSScreen? {
        let cursor = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(cursor, $0.frame, false) }
    }

    /// The screen showing most of the frontmost app's topmost window.
    private static func frontmostWindowScreen() -> NSScreen? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let pids = [app.processIdentifier] + WindowEnumerator.helperPIDs(hostedBy: app.bundleIdentifier)
        // Front to back; invisible and tiny helper windows don't count.
        let front = list.lazy.compactMap { d -> CGRect? in
            guard let pid = d[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid), d[kCGWindowLayer as String] as? Int == 0,
                  (d[kCGWindowAlpha as String] as? Double ?? 0) > 0,
                  let b = (d[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
                  b.width >= 100, b.height >= 80 else { return nil }
            return b
        }.first
        let screens = NSScreen.screens
        return front.flatMap { mostOverlap(cgRect: $0, frames: screens.map(\.frame)) }.map { screens[$0] }
    }

    /// Index of the frame covering most of a kCGWindowBounds rect. CG's origin is the primary display's top-left, NSScreen's its bottom-left.
    static func mostOverlap(cgRect: CGRect, frames: [CGRect]) -> Int? {
        guard let primaryMaxY = frames.first?.maxY else { return nil }
        let r = CGRect(x: cgRect.minX, y: primaryMaxY - cgRect.maxY, width: cgRect.width, height: cgRect.height)
        let areas = frames.map { f -> CGFloat in let i = f.intersection(r); return i.isNull ? 0 : i.width * i.height }
        guard let best = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[best] > 0 else { return nil }
        return best
    }
}

@MainActor
private enum SwitcherPanelSize {
    private static let maxScreenFraction: CGFloat = 0.92
    private static var prefs: SwitchPreferences { .shared }

    static func current(mode: HotkeyManager.Mode, itemCount: Int, showHeader: Bool, screen: NSScreen?) -> NSSize {
        let widthScale = CGFloat(SwitchPreferences.clampedPanelWidthScale(prefs.panelWidthScale))
        let count = max(itemCount, 1)
        // Every mode sizes to the window count; a fixed panel leaves rows of empty backdrop (#134).
        let header = showHeader ? PickerLayout.headerHeight : 0
        let size = (mode == .spaces || prefs.verticalList)
            ? listSize(count: count, header: header, showHeader: showHeader, widthScale: widthScale, screen: screen)
            : gridSize(count: count, header: header, widthScale: widthScale, screen: screen)
        return fit(size, on: screen)
    }

    private static var hintHeight: CGFloat { prefs.showHintStrip ? PickerLayout.hintStripHeight : 0 }

    // Whole rows only: a screen-capped height leaves a clipped row at the bottom (#132).
    // minHeight only pads when every row is visible; padding a capped panel shows part of the next row.
    private static func wholeRowsHeight(rows: Int, maxRows: Int, rowHeight: CGFloat, gap: CGFloat, chrome: CGFloat, minHeight: CGFloat, screen: NSScreen?) -> CGFloat {
        let fitting = screen.map { Int(($0.visibleFrame.height * maxScreenFraction - chrome + gap) / (rowHeight + gap)) } ?? maxRows
        let visible = max(1, min(rows, maxRows, fitting))
        let height = chrome + CGFloat(visible) * rowHeight + CGFloat(visible - 1) * gap
        return visible < rows ? height : max(minHeight, height)
    }

    private static func listSize(count: Int, header: CGFloat, showHeader: Bool, widthScale: CGFloat, screen: NSScreen?) -> NSSize {
        let height = wholeRowsHeight(
            rows: count,
            maxRows: prefs.maxListRows,
            rowHeight: PickerLayout.listRowHeight(preview: prefs.showThumbnails && prefs.verticalShowPreview, icon: prefs.appIconSize),
            gap: PickerLayout.listRowSpacing,
            chrome: header + PickerLayout.listTopPadding(showHeader: showHeader) + PickerLayout.listBottomPadding + hintHeight,
            minHeight: 260,
            screen: screen
        )
        // Floor: the default hint strip (411pt) keeps its padding and narrow rows keep room for text.
        return NSSize(width: max(SwitchPreferences.minListPanelWidth, SwitchPreferences.defaultListPanelWidth * widthScale), height: height)
    }

    /// Before the screen fit, which only narrows it.
    private static func gridWidth(count: Int, widthScale: CGFloat) -> CGFloat {
        let configuredColumns = max(prefs.gridColumns, 1)
        let columns = PickerLayout.gridColumns(configured: configuredColumns, count: count)
        let baseWidth: CGFloat = CGFloat(SwitchPreferences.defaultGridPanelWidth) * widthScale
        let horizontalPadding = PickerLayout.gridHorizontalPadding * 2
        let usable = baseWidth - horizontalPadding - CGFloat(configuredColumns - 1) * PickerLayout.gridSpacing
        let scale = PickerLayout.tileScale(configured: configuredColumns, count: count)
        let columnWidth = usable / CGFloat(configuredColumns) * scale
        let width = horizontalPadding + CGFloat(columns) * columnWidth + CGFloat(columns - 1) * PickerLayout.gridSpacing
        return max(560, width)
    }

    private static func gridSize(count: Int, header: CGFloat, widthScale: CGFloat, screen: NSScreen?) -> NSSize {
        let tileThumb = prefs.showThumbnails ? prefs.thumbnailHeight : SwitchPreferences.compactThumbnailHeight
        let configuredColumns = max(prefs.gridColumns, 1)
        let columns = PickerLayout.gridColumns(configured: configuredColumns, count: count)
        let scale = PickerLayout.tileScale(configured: configuredColumns, count: count)

        let height = wholeRowsHeight(
            rows: Int(ceil(Double(count) / Double(columns))),
            maxRows: prefs.maxGridRows,
            rowHeight: CGFloat(tileThumb) * scale + PickerLayout.tileExtraHeight,
            gap: PickerLayout.gridSpacing,
            chrome: header + PickerLayout.gridTopPadding + PickerLayout.gridBottomPadding + hintHeight,
            minHeight: 320,
            screen: screen
        )
        return NSSize(width: gridWidth(count: count, widthScale: widthScale), height: height)
    }

    /// A list row's preview, or a grid tile's image: its column, which the 560pt floor can widen past the
    /// configured width, by its scaled thumbnail height, both less the insets. Spaces always use the list.
    static func largestThumbnailBox() -> CGSize {
        var box = PickerLayout.listPreviewSize
        guard !prefs.verticalList else { return box }
        let widthScale = CGFloat(SwitchPreferences.clampedPanelWidthScale(prefs.panelWidthScale))
        let tileThumb = CGFloat(prefs.showThumbnails ? prefs.thumbnailHeight : SwitchPreferences.compactThumbnailHeight)
        let configuredColumns = max(prefs.gridColumns, 1)
        let inset = PickerLayout.thumbnailInset * 2
        // More windows than columns lay out like a full row.
        for count in 1...configuredColumns {
            let columns = CGFloat(PickerLayout.gridColumns(configured: configuredColumns, count: count))
            let tileWidth = (gridWidth(count: count, widthScale: widthScale) - PickerLayout.gridHorizontalPadding * 2
                - (columns - 1) * PickerLayout.gridSpacing) / columns
            box.width = max(box.width, tileWidth - PickerLayout.tilePadding * 2 - inset)
            box.height = max(box.height, tileThumb * PickerLayout.tileScale(configured: configuredColumns, count: count) - inset)
        }
        return box
    }

    private static func fit(_ size: NSSize, on screen: NSScreen?) -> NSSize {
        guard let screen else { return size }
        let visible = screen.visibleFrame
        return NSSize(
            width: min(size.width, visible.width * maxScreenFraction),
            height: min(size.height, visible.height * maxScreenFraction)
        )
    }
}
