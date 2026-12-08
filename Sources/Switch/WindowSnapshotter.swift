import AppKit
import ScreenCaptureKit

actor WindowSnapshotter {
    static let shared = WindowSnapshotter()

    private var cache: [CGWindowID: NSImage] = [:]
    /// Windows being captured, each with the calls waiting for its image.
    private var inFlight: [CGWindowID: [CheckedContinuation<NSImage?, Never>]] = [:]
    private var shareableContent: SCShareableContent?
    private var shareableContentAt: Date = .distantPast
    private var shareableContentTask: Task<SCShareableContent?, Never>?

    /// One SCShareableContent enumeration per second, shared across every
    /// concurrent snapshot call. Per-window fetches were N full enumerations
    /// per refresh tick.
    private func currentShareableContent() async -> SCShareableContent? {
        if let c = shareableContent, Date().timeIntervalSince(shareableContentAt) < 1.0 { return c }
        if let task = shareableContentTask { return await task.value }
        let task = Task<SCShareableContent?, Never> {
            try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        }
        shareableContentTask = task
        let c = await task.value
        shareableContentTask = nil
        if let c {
            shareableContent = c
            shareableContentAt = Date()
        }
        return c
    }

    func snapshot(for id: CGWindowID, force: Bool = false) async -> NSImage? {
        let interval = Perf.begin("Snapshot")
        var outcome = "skipped"
        defer {
            if let interval { Perf.signposter.endInterval("Snapshot", interval, "\(outcome, privacy: .public), force \(force)") }
        }
        if !force, let img = cache[id] { outcome = "hit"; return img }
        // A closed picker cancels its rounds; their queued captures would only be thrown away.
        guard !Task.isCancelled else { outcome = "cancelled"; return cache[id] }
        // Services start without Screen Recording now (#198); skip captures that would come back blank.
        guard CGPreflightScreenCaptureAccess() else { return nil }
        // Another call is capturing this window: wait for its image rather than capture it twice.
        if inFlight[id] != nil {
            outcome = "joined"
            return await withCheckedContinuation { inFlight[id, default: []].append($0) }
        }
        inFlight[id] = []
        let img = await capture(id, outcome: &outcome)
        for waiter in inFlight.removeValue(forKey: id) ?? [] { waiter.resume(returning: img) }
        return img
    }

    private func capture(_ id: CGWindowID, outcome: inout String) async -> NSImage? {
        // The actor suspends while it waits here, so cache hits and other windows' bookkeeping never queue behind a capture.
        await acquireCaptureSlot()
        guard !Task.isCancelled else {
            releaseCaptureSlot()
            outcome = "cancelled"
            return cache[id]
        }
        let box = thumbBox
        let captured = await Self.offActor { () -> (shareable: Bool, image: CGImage?) in
            // Sharing state none = DRM or a window that opted out; the capture attempts are what players detect and block on.
            guard Self.isShareable(id) else { return (false, nil) }
            return (true, Self.captureViaCG(id: id, box: box))
        }
        releaseCaptureSlot()
        guard captured.shareable else { return nil }

        if let cg = captured.image {
            let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            store(img, for: id, capturedIn: box)
            outcome = "cg"
            return img
        }

        if let img = await captureViaSCK(id: id, box: box) {
            store(img, for: id, capturedIn: box)
            outcome = "sck"
            return img
        }
        outcome = "failed"
        return nil
    }

    /// An image taken before the box grew would draw upscaled, so it isn't kept.
    private func store(_ img: NSImage, for id: CGWindowID, capturedIn box: CGSize) {
        if box.width >= thumbBox.width, box.height >= thumbBox.height { cache[id] = img }
    }

    /// CG captures at once. Each blocks a thread for a WindowServer round trip and a resample, so a refresh
    /// round over every window shouldn't take every core.
    private static let maxConcurrentCaptures = 4
    private var capturesRunning = 0
    private var captureWaiters: [CheckedContinuation<Void, Never>] = []

    private func acquireCaptureSlot() async {
        if capturesRunning < Self.maxConcurrentCaptures {
            capturesRunning += 1
            return
        }
        // The releasing capture hands its slot straight to the next waiter, so the count stays put.
        await withCheckedContinuation { captureWaiters.append($0) }
    }

    private func releaseCaptureSlot() {
        if captureWaiters.isEmpty {
            capturesRunning -= 1
        } else {
            captureWaiters.removeFirst().resume()
        }
    }

    /// Runs blocking CG work on a global queue, not the actor or the shared concurrency pool.
    private nonisolated static func offActor<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: work()) }
        }
    }

    private func captureViaSCK(id: CGWindowID, box: CGSize) async -> NSImage? {
        do {
            guard let content = await currentShareableContent(),
                  let scWindow = content.windows.first(where: { $0.windowID == id }) else { return nil }
            var filter: SCContentFilter?
            var reason: NSString?
            _ = switch_try({ filter = SCContentFilter(desktopIndependentWindow: scWindow) }, &reason)
            guard let filter else { return nil }
            let cfg = SCStreamConfiguration()
            let scale = Self.thumbScale(scWindow.frame.size, box: box)
            cfg.width = max(1, Int((scWindow.frame.width * scale).rounded()))
            cfg.height = max(1, Int((scWindow.frame.height * scale).rounded()))
            cfg.showsCursor = false
            let cg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        } catch {
            return nil
        }
    }

    private nonisolated static func isShareable(_ id: CGWindowID) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let sharing = list.first?[kCGWindowSharingState as String] as? Int else {
            return true
        }
        return sharing != 0
    }

    private nonisolated static func captureViaCG(id: CGWindowID, box: CGSize) -> CGImage? {
        // CGWindowListCreateImage is deprecated in 14+ but the only path for off-Space windows.
        let interval = Perf.begin("CG capture")
        var source = (w: 0, h: 0), output = (w: 0, h: 0)
        defer {
            if let interval {
                Perf.signposter.endInterval("CG capture", interval, "\(source.w)x\(source.h) px to \(output.w)x\(output.h) px")
            }
        }
        let opts: CGWindowImageOption = [.boundsIgnoreFraming, .nominalResolution]
        guard let cg = CGWindowListCreateImage(.null, .optionIncludingWindow, id, opts) else {
            return nil
        }
        source = (cg.width, cg.height)
        guard cg.width > 0, cg.height > 0 else { return nil }
        let scale = thumbScale(CGSize(width: cg.width, height: cg.height), box: box)
        // Nearest, not truncated: the side that fills the box comes out exactly its size, not a pixel short.
        let w = max(1, Int((CGFloat(cg.width) * scale).rounded())), h = max(1, Int((CGFloat(cg.height) * scale).rounded()))
        guard scale < 1, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else {
            output = source
            return cg
        }
        let resample = Perf.begin("Resample")
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let made = ctx.makeImage()
        Perf.end("Resample", resample)
        guard let small = made else { return nil }
        output = (w, h)
        return small
    }

    // A full-size bitmap per window was ~6MB each, all held and recaptured every 1.5s while the picker shows.
    private nonisolated static let thumbMaxSide: CGFloat = 1000
    /// The picker's largest thumbnail area in pixels, set by the model from its layout. Until then only the 1000 px cap applies.
    private var thumbBox = CGSize(width: thumbMaxSide, height: thumbMaxSide)
    private var thumbBoxVersion = 0

    /// True when the box grew: the cache is emptied, since its images would draw upscaled.
    /// A version older than the last one set is ignored.
    func setThumbBox(_ box: CGSize, version: Int) -> Bool {
        guard version > thumbBoxVersion else { return false }
        thumbBoxVersion = version
        let grew = box.width > thumbBox.width || box.height > thumbBox.height
        thumbBox = box
        if grew { cache.removeAll() }
        return grew
    }

    /// Fit inside the box the way the view's aspect fit draws it, at most 1000 px on the long side, never enlarged.
    /// Sources are nominal resolution, so window points and source pixels match.
    private nonisolated static func thumbScale(_ size: CGSize, box: CGSize) -> CGFloat {
        let w = max(size.width, 1), h = max(size.height, 1)
        return min(1, thumbMaxSide / max(w, h), box.width / w, box.height / h)
    }

    /// Drop cached entries for windows no longer in `keep`. Used by the pre-warm path
    /// so live thumbs survive between panel opens but dead window IDs don't accumulate.
    func purge(keeping keep: Set<CGWindowID>) {
        cache = cache.filter { keep.contains($0.key) }
    }
}
