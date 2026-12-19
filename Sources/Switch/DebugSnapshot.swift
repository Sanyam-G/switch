#if DEBUG
import AppKit
import CoreImage
import SwiftUI

/// Debug builds only: `Switch -SwitchSnapshot <dir>` renders the picker and Settings offscreen, in light and dark,
/// with sample windows, writes PNGs to <dir> and exits. It opens no window on screen, posts no input and starts
/// none of the app's services, so it can run beside the installed Switch.
///
/// Offscreen, the picker's material samples nothing behind it, so each shot draws a sample wallpaper and, under
/// the panel, a stand-in for the material: the wallpaper blurred under a light or dark veil. Pass prefs as arguments (`-switch.verticalList YES`) so
/// nothing is written to the defaults.
@MainActor
enum DebugSnapshot {
    private static var busyWallpaper = false

    /// Set while shooting: the picker leaves out its material, which offscreen draws as flat grey, for a stand-in.
    static var isRendering = false
    static var previewID: CGWindowID?

    static func runIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-SwitchSnapshot"), args.indices.contains(i + 1) else { return }
        let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        let tag = args.firstIndex(of: "-SwitchSnapshotTag").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? "shot"
        // -SwitchSnapshotBusy: the picker alone, over a busy, colourful wallpaper that shows how much comes through.
        busyWallpaper = args.contains("-SwitchSnapshotBusy")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        isRendering = true
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let ap = NSAppearance(named: appearance)!
            write(renderPicker(appearance: ap), to: dir.appendingPathComponent("\(tag)-picker-\(name).png"))
            for tab in busyWallpaper ? [] : [SettingsTab.general, .picker, .appearance] {
                // cacheDisplay draws views only; the window's own background goes under them by hand.
                let settings = SettingsView(initialTab: tab).background(Color(nsColor: .windowBackgroundColor))
                write(render(settings, size: CGSize(width: 560, height: 640), appearance: ap),
                      to: dir.appendingPathComponent("\(tag)-settings-\(tab.rawValue)-\(name).png"))
            }
        }
        exit(0)
    }

    // MARK: - Picker

    private static func renderPicker(appearance: NSAppearance) -> NSImage? {
        let model = SwitchModel()
        let prefs = SwitchPreferences.shared
        var windows = sampleWindows()
        if prefs.markDialogs, !windows.isEmpty { windows[0].isDialog = true }
        if prefs.showFocusAge, windows.count > 1 {
            WindowMRU.touch(windows[1].id, at: Date().addingTimeInterval(-300))
        }
        if ProcessInfo.processInfo.arguments.contains("-SwitchSnapshotGroup"), windows.count > 1 {
            let app = windows[1]
            model.mode = .applications
            previewID = app.id
            for index in 1...3 {
                windows.append(WindowInfo(id: app.id + UInt32(index * 17), pid: app.pid, appName: app.appName,
                                          bounds: app.bounds, title: "Document \(index)", bundleID: app.bundleID))
            }
        }
        model.windows = windows
        for w in windows { model.thumbnails[w.id] = sampleThumbnail(seed: Int(w.id)) }
        model.selected = 1
        model.visible = true
        let isList = prefs.verticalList
        let size: CGSize
        if isList {
            let preview = prefs.showThumbnails && prefs.verticalShowPreview
            let row = PickerLayout.listRowHeight(preview: preview, icon: prefs.appIconSize)
            let rows = CGFloat(model.pickerCount)
            size = CGSize(width: 620,
                          height: (model.showsHeader ? PickerLayout.headerHeight : 0)
                              + PickerLayout.listTopPadding(showHeader: model.showsHeader)
                              + rows * row + (rows - 1) * PickerLayout.listRowSpacing + PickerLayout.listBottomPadding
                              + (prefs.showHintStrip ? PickerLayout.hintStripHeight : 0))
        } else {
            size = CGSize(width: 900, height: 560)
        }
        model.panelSize = size
        let margin: CGFloat = 40
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let full = CGSize(width: size.width + margin * 2, height: size.height + margin * 2)
        let wallpaper = sampleWallpaper(size: full, dark: dark)
        let veil: Double = switch prefs.backgroundBlur {
        case .light: dark ? 0.35 : 0.45
        case .medium: dark ? 0.55 : 0.65
        case .heavy: dark ? 0.75 : 0.82
        }
        let scene = ZStack {
            Image(nsImage: wallpaper.sharp)
            // The material's stand-in: the desktop behind the panel, blurred, under a light or dark veil.
            Image(nsImage: wallpaper.blurred)
                .overlay(dark ? Color.black.opacity(veil) : Color.white.opacity(veil))
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            SwitchView()
                .environmentObject(model)
        }
        .frame(width: full.width, height: full.height)
        return render(scene, size: full, appearance: appearance)
    }

    /// Bright and dark patches, so a shot shows the panel over both; and the same blurred, as the material sees it.
    private static func sampleWallpaper(size: CGSize, dark: Bool) -> (sharp: NSImage, blurred: NSImage) {
        let scale: CGFloat = 2
        let w = Int(size.width * scale), h = Int(size.height * scale)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let stops: [CGColor] = dark
            ? [CGColor(red: 0.10, green: 0.14, blue: 0.30, alpha: 1), CGColor(red: 0.30, green: 0.12, blue: 0.22, alpha: 1), CGColor(red: 0.55, green: 0.30, blue: 0.18, alpha: 1)]
            : [CGColor(red: 0.55, green: 0.72, blue: 0.95, alpha: 1), CGColor(red: 0.95, green: 0.70, blue: 0.62, alpha: 1), CGColor(red: 0.98, green: 0.88, blue: 0.55, alpha: 1)]
        let gradient = CGGradient(colorsSpace: cs, colors: stops as CFArray, locations: [0, 0.5, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: CGFloat(w), y: 0), options: [])
        let W = CGFloat(w), H = CGFloat(h)
        if busyWallpaper {
            drawBusy(in: ctx, width: W, height: H)
        } else {
        ctx.setFillColor(dark ? CGColor(red: 0.05, green: 0.35, blue: 0.40, alpha: 1) : CGColor(red: 0.20, green: 0.45, blue: 0.35, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: W * 0.8 - W * 0.225, y: H * 0.8 - W * 0.225, width: W * 0.45, height: W * 0.45))
        ctx.setFillColor(dark ? CGColor(red: 0.02, green: 0.02, blue: 0.05, alpha: 1) : CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: W * 0.15 - W * 0.175, y: H * 0.15 - W * 0.175, width: W * 0.35, height: W * 0.35))
        }
        let sharp = ctx.makeImage()!
        let ci = CIImage(cgImage: sharp).clampedToExtent()
            .applyingGaussianBlur(sigma: 30 * scale)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.4])
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        let blurred = CIContext().createCGImage(ci, from: ci.extent)!
        return (NSImage(cgImage: sharp, size: size), NSImage(cgImage: blurred, size: size))
    }

    /// Rainbow bands under a grid of black, white and coloured dots: the same in light and dark.
    private static func drawBusy(in ctx: CGContext, width W: CGFloat, height H: CGFloat) {
        let bands = 14
        for i in 0..<bands {
            ctx.setFillColor(NSColor(hue: CGFloat(i) / CGFloat(bands), saturation: 0.85, brightness: 0.95, alpha: 1).cgColor)
            ctx.fill(CGRect(x: W * CGFloat(i) / CGFloat(bands), y: 0, width: W / CGFloat(bands) + 1, height: H))
        }
        let step = W / 9
        var seed: UInt32 = 7
        for row in 0..<Int(H / step) + 1 {
            for col in 0..<10 {
                seed = seed &* 1_103_515_245 &+ 12_345
                let pick = Int((seed >> 16) % 4)
                let color: CGColor = switch pick {
                case 0: .black
                case 1: .white
                default: NSColor(hue: CGFloat((seed >> 8) % 360) / 360, saturation: 0.9, brightness: 0.7, alpha: 1).cgColor
                }
                ctx.setFillColor(color)
                let d = step * (0.35 + CGFloat((seed >> 4) % 40) / 100)
                ctx.fillEllipse(in: CGRect(x: CGFloat(col) * step + (step - d) / 2, y: CGFloat(row) * step + (step - d) / 2, width: d, height: d))
            }
        }
    }

    private static func sampleWindows() -> [WindowInfo] {
        // Apps that are running here, for real icons; titles are made up.
        let titles = ["Inbox", "Design notes.md", "switch-wt-1.0.2 — zsh", "Untitled", "Downloads", "Week plan", "Preview", "Music"]
        var seen = Set<String>()
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.localizedName != nil }
            .filter { seen.insert($0.bundleIdentifier!).inserted }
            .prefix(6)
        return apps.enumerated().map { i, app in
            var w = WindowInfo(id: CGWindowID(9000 + i), pid: app.processIdentifier, appName: app.localizedName!,
                               bounds: CGRect(x: 0, y: 0, width: 1200, height: 800), title: titles[i % titles.count])
            w.bundleID = app.bundleIdentifier
            if i == 4 { w.isMinimized = true }
            return w
        }
    }

    /// A made-up window: title bar, sidebar and a few lines of text.
    private static func sampleThumbnail(seed: Int) -> NSImage {
        let size = NSSize(width: 480, height: 300)
        return NSImage(size: size, flipped: true) { rect in
            let hues: [CGFloat] = [0.58, 0.08, 0.33, 0.95, 0.12, 0.5]
            let hue = hues[seed % hues.count]
            NSColor(white: 0.97, alpha: 1).setFill(); rect.fill()
            NSColor(white: 0.90, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: rect.width, height: 28).fill()
            NSColor(hue: hue, saturation: 0.35, brightness: 0.92, alpha: 1).setFill()
            NSRect(x: 0, y: 28, width: 120, height: rect.height - 28).fill()
            NSColor(white: 0.75, alpha: 1).setFill()
            for row in 0..<7 {
                NSRect(x: 140, y: 50 + CGFloat(row) * 30, width: CGFloat(260 - (row * 37 % 120)), height: 10).fill()
            }
            return true
        }
    }

    // MARK: - Rendering

    private static func render<V: View>(_ view: V, size: CGSize, appearance: NSAppearance) -> NSImage? {
        let host = NSHostingView(rootView: view)
        host.appearance = appearance
        host.frame = NSRect(origin: .zero, size: size)
        // Never ordered front: it only gives the view a window to lay out and draw in.
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        appearance.performAsCurrentDrawingAppearance { host.cacheDisplay(in: host.bounds, to: rep) }
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    private static func write(_ image: NSImage?, to url: URL) {
        guard let rep = image?.representations.first as? NSBitmapImageRep,
              let data = rep.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write("failed: \(url.lastPathComponent)\n".data(using: .utf8)!)
            return
        }
        try? data.write(to: url)
        print(url.path)
    }
}

#endif
