import AppKit
import ScreenCaptureKit

/// Window previews through ScreenCaptureKit (needs Screen Recording). Small images, a small LRU cache,
/// captured in parallel and only while the panel is open. Nothing runs when it is closed.
final class PreviewStore {
    static let shared = PreviewStore()
    private struct Entry { var image: NSImage; var date: Date; var bytes: Int }
    private var cache: [UInt32: Entry] = [:]
    private let lock = NSLock()

    func image(for id: UInt32) -> NSImage? {
        lock.lock(); defer { lock.unlock() }
        guard let e = cache[id], Date().timeIntervalSince(e.date) < Config.previewMaxAge else { return nil }
        return e.image
    }

    private func store(_ id: UInt32, _ img: NSImage) {
        lock.lock(); defer { lock.unlock() }
        let px = img.representations.first.map { $0.pixelsWide * $0.pixelsHigh * 4 } ?? Int(img.size.width * img.size.height * 4)
        cache[id] = Entry(image: img, date: Date(), bytes: px)
        var total = cache.values.reduce(0) { $0 + $1.bytes }
        for (k, v) in cache.sorted(by: { $0.value.date < $1.value.date }) where total > Config.previewCacheBytes && k != id {
            cache[k] = nil; total -= v.bytes
        }
    }

    func remove(_ ids: [UInt32]) {
        lock.lock(); defer { lock.unlock() }
        for k in ids { cache[k] = nil }
    }

    /// Pixel width of the cached image, to tell whether a sharper capture is worth it.
    func pixelWidth(for id: UInt32) -> Int? {
        lock.lock(); defer { lock.unlock() }
        return cache[id]?.image.representations.first?.pixelsWide
    }

    /// Drops previews of windows that no longer exist.
    func prune(keeping ids: Set<UInt32>) {
        lock.lock(); defer { lock.unlock() }
        for k in cache.keys where !ids.contains(k) { cache[k] = nil }
    }

    struct Outcome { var ok = 0; var failed = 0; var blank = 0 }

    /// Captures the given windows (up to 6 at a time). `onImage` is called on the main queue per finished window.
    @discardableResult
    /// `target`: size in PIXELS of the preview area on screen. Each window is captured at least that sharp in both
    /// directions (the card crops to its aspect, so a wide window needs more width than the card has), up to the
    /// window's native pixel size and a cap that keeps memory in check.
    func refresh(_ items: [WindowItem], target: CGSize = CGSize(width: 640, height: 400), onImage: @escaping (UInt32, NSImage) -> Void) async -> Outcome {
        var out = Outcome()
        guard CGPreflightScreenCaptureAccess(), !items.isEmpty else { return out }
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) } catch { return out }
        let byID = Dictionary(content.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
        await withTaskGroup(of: (UInt32, NSImage?, Bool).self) { group in
            var it = items.makeIterator()
            var running = 0
            func next() -> Bool {
                guard let w = it.next() else { return false }
                guard let sc = byID[w.id] else { out.failed += 1; return true }
                running += 1
                group.addTask { await Self.capture(sc, id: w.id, target: target) }
                return true
            }
            while running < 6, next() {}
            for await (id, img, blank) in group {
                running -= 1
                if let img {
                    if blank { out.blank += 1 } else {
                        out.ok += 1
                        store(id, img)
                        DispatchQueue.main.async { onImage(id, img) }
                    }
                } else { out.failed += 1 }
                while running < 6, next() {}
            }
        }
        return out
    }

    /// Pixel size to request for a window: sharp enough for the card in both dimensions, never above native, capped.
    static func requestSize(windowPoints: CGSize, scale: CGFloat, target: CGSize, cap: CGFloat = 2600) -> CGSize {
        let aspect = max(0.2, min(5, windowPoints.height / max(1, windowPoints.width)))
        let needW = max(target.width, target.height / aspect)
        let native = max(1, windowPoints.width * max(1, scale))
        let w = min(max(480, needW), min(native, cap))
        return CGSize(width: w.rounded(.up), height: (w * aspect).rounded(.up))
    }

    private static func capture(_ w: SCWindow, id: UInt32, target: CGSize) async -> (UInt32, NSImage?, Bool) {
        let cfg = SCStreamConfiguration()
        let filter = SCContentFilter(desktopIndependentWindow: w)
        let scale = CGFloat(filter.pointPixelScale)
        let size = requestSize(windowPoints: w.frame.size, scale: scale > 0 ? scale : 2, target: target)
        cfg.width = Int(size.width)
        cfg.height = Int(size.height)
        // native pixels when that fits the cap; otherwise the requested (smaller) size is honoured
        cfg.captureResolution = size.width >= w.frame.width * (scale > 0 ? scale : 2) - 1 ? .best : .automatic
        cfg.showsCursor = false
        cfg.ignoreShadowsSingleWindow = true
        let cg: CGImage? = await withTaskGroup(of: CGImage?.self) { g in
            g.addTask { try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) }
            g.addTask { try? await Task.sleep(nanoseconds: 3_000_000_000); return nil }
            let first = await g.next() ?? nil
            g.cancelAll()
            return first
        }
        guard var cg else { return (id, nil, false) }
        // ScreenCaptureKit may deliver native pixels whatever was asked; bring oversized images down to the requested
        // size with high-quality interpolation (memory stays bounded, no JPEG or other lossy step anywhere).
        if ProcessInfo.processInfo.environment["CHROMESCOPE_DEBUG_CAPTURE"] != nil { print("capture: requested \(Int(size.width))x\(Int(size.height)) px, delivered \(cg.width)x\(cg.height), window \(Int(w.frame.width))x\(Int(w.frame.height)) pt, scale \(scale)") }
        if CGFloat(cg.width) > size.width * 1.05, let r = resized(cg, to: size) { cg = r }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))   // pixel size; drawn scaled
        return (id, img, isBlank(cg))
    }

    static func resized(_ cg: CGImage, to size: CGSize) -> CGImage? {
        let w = Int(size.width), h = max(1, Int(size.height))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cg.colorSpace ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// True when the image is (nearly) uniform, which is what a failed capture of a hidden window looks like.
    static func isBlank(_ cg: CGImage) -> Bool {
        let w = 16, h = 16
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var lo = 255, hi = 0, alpha = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            let l = (Int(px[i]) + Int(px[i + 1]) + Int(px[i + 2])) / 3
            lo = min(lo, l); hi = max(hi, l); alpha += Int(px[i + 3])
        }
        return alpha == 0 || hi - lo < 2
    }
}
