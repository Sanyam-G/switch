import AppKit
import QuartzCore

/// An accent-colored outline around the selected window's real frame, so a covered window shows where it is (#87).
/// Opt-in. Click-through and never key; one level above normal windows and below the picker.
/// Nothing animates, so Reduce Motion needs no case of its own.
final class WindowOutline: NSPanel {
    static let lineWidth: CGFloat = 4
    /// Room around the stroke for its shadow, which keeps it readable on light and dark windows alike.
    private static let shadowMargin: CGFloat = 4
    /// Close to a standard window's corners, measured from the window's edge.
    private static var windowCornerRadius: CGFloat {
        if #available(macOS 26, *) { return 16 }
        return 10
    }

    private let stroke = CAShapeLayer()
    /// What's drawn now, so the sweep republishing the same list costs nothing.
    private var shown: (id: CGWindowID, frame: CGRect, accent: SwitchPreferences.AccentChoice)?
    /// Minimized with the picker's own button since it opened. The window server shows them through the
    /// minimize animation and the sweep doesn't know yet, so without this the outline would come back around one.
    private var minimizedHere: Set<CGWindowID> = []

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isMovable = false
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none

        let view = NSView()
        view.wantsLayer = true
        view.setAccessibilityElement(false)
        stroke.fillColor = nil
        stroke.lineWidth = Self.lineWidth
        stroke.shadowColor = NSColor.black.cgColor
        stroke.shadowOpacity = 0.35
        stroke.shadowRadius = 2
        stroke.shadowOffset = .zero
        view.layer?.addSublayer(stroke)
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Outlines `window` where it is now, or hides for nil or a window that isn't on screen here.
    /// The sweep's flags rule out other Spaces, minimized, hidden and windowless rows without a call.
    /// The rest pay one CGWindowList lookup per selection change, no AX: the sweep's frame can be seconds old.
    func show(_ window: WindowInfo?) {
        guard let window, !window.isCrossSpace, !window.isMinimized, !window.isHidden, !window.isWindowless,
              !minimizedHere.contains(window.id),
              let live = Self.onScreenBounds(of: window.id),
              let geometry = Self.geometry(cgBounds: live, screens: NSScreen.screens.map { ($0.frame, $0.visibleFrame) })
        else { return clear() }
        let accent = SwitchPreferences.shared.accent
        if let shown, shown.id == window.id, shown.frame == geometry.panel, shown.accent == accent, isVisible { return }
        shown = (window.id, geometry.panel, accent)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let radius = Self.windowCornerRadius + Self.lineWidth / 2
        stroke.frame = CGRect(origin: .zero, size: geometry.panel.size)
        stroke.path = CGPath(roundedRect: geometry.line, cornerWidth: radius, cornerHeight: radius, transform: nil)
        // Mono is dynamic; resolve it for the appearance the picker uses.
        effectiveAppearance.performAsCurrentDrawingAppearance {
            stroke.strokeColor = NSColor(accent.color).cgColor
        }
        CATransaction.commit()
        setFrame(geometry.panel, display: false)
        orderFrontRegardless()
    }

    /// The picker minimized this window: drop its outline now rather than after the animation.
    func windowMinimized(_ id: CGWindowID) {
        minimizedHere.insert(id)
        if shown?.id == id { clear() }
    }

    /// For the picker closing: off screen, and a fresh start for the next open.
    func hide() {
        minimizedHere = []
        clear()
    }

    private func clear() {
        shown = nil
        if isVisible { orderOut(nil) }
    }

    /// The window's frame now, in CG coordinates, or nil when the window server isn't drawing it on this Space.
    private static func onScreenBounds(of id: CGWindowID) -> CGRect? {
        guard let d = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              d[kCGWindowIsOnscreen as String] as? Bool == true else { return nil }
        return (d[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) }
    }

    /// The panel's frame in Cocoa screen coordinates and the stroke's centerline inside it, for a kCGWindowBounds rect.
    /// The outline sits just outside the window, on the display showing most of it. Where the window meets that
    /// display's edge, the menu bar or the Dock, the stroke moves inside it rather than off screen or under them.
    static func geometry(cgBounds: CGRect, screens: [(frame: CGRect, visible: CGRect)]) -> (panel: CGRect, line: CGRect)? {
        let frames = screens.map(\.frame)
        guard let primaryMaxY = frames.first?.maxY,
              let index = SwitcherWindow.mostOverlap(cgRect: cgBounds, frames: frames) else { return nil }
        let window = CGRect(x: cgBounds.minX, y: primaryMaxY - cgBounds.maxY, width: cgBounds.width, height: cgBounds.height)
        let (frame, visible) = screens[index]
        // Clear of the menu bar and the Dock, except where the window itself covers their place, as a full screen window does.
        let minX = max(frame.minX, min(visible.minX, window.minX)), maxX = min(frame.maxX, max(visible.maxX, window.maxX))
        let minY = max(frame.minY, min(visible.minY, window.minY)), maxY = min(frame.maxY, max(visible.maxY, window.maxY))
        let clip = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        let w = lineWidth
        let line = window.insetBy(dx: -w, dy: -w).intersection(clip).insetBy(dx: w / 2, dy: w / 2)
        // Too small to outline: nothing left after the clip, or a sliver.
        guard !line.isNull, line.width >= w * 4, line.height >= w * 4 else { return nil }
        let pad = w / 2 + shadowMargin
        let panel = line.insetBy(dx: -pad, dy: -pad).intersection(clip).integral
        return (panel, line.offsetBy(dx: -panel.minX, dy: -panel.minY))
    }
}
