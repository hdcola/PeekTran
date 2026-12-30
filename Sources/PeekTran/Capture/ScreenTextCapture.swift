import AppKit
import OSLog
import PeekTranCore
import QuartzCore
import ScreenCaptureKit
import Vision

// Screen freezing, region selection and text recognition for ⌃⌥S screenshot
// translation — ported (and restyled without Cida's design system) from
// Cida (https://github.com/Xuanwo/cida, Apache-2.0):
// `Sources/Cida/ScreenCapture.swift`, `CaptureOverlay.swift` and
// `TextRecognition.swift`.

enum ScreenCaptureError: Error {
    case displayUnavailable
}

/// Freezes the whole of a display at its native pixel size, without the
/// pointer, through ScreenCaptureKit. Needs the Screen Recording permission
/// — the same one "包含系统声音" already asks for.
enum ScreenFreezer {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    private static var hasRequested = false

    /// Shows the system prompt the first time; afterwards macOS only lets
    /// the user flip the switch in System Settings themselves. Asked at most
    /// once per launch and never when already granted, so a repeated ⌥S or a
    /// second "Grant" click can't stack system dialogs.
    static func requestPermission() {
        guard !hasPermission, !hasRequested else { return }
        hasRequested = true
        CGRequestScreenCaptureAccess()
    }

    static func capture(_ screen: NSScreen) async throws -> CGImage {
        guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            throw ScreenCaptureError.displayUnavailable
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenCaptureError.displayUnavailable
        }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(screen.frame.width * screen.backingScaleFactor)
        configuration.height = Int(screen.frame.height * screen.backingScaleFactor)
        configuration.showsCursor = false
        configuration.captureResolution = .best
        return try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: display, excludingWindows: []),
            configuration: configuration
        )
    }
}

/// The full-screen layer ⌥S puts over a frozen screen: a veil over the
/// frozen image, a hint naming what to do, and the dragged frame shown
/// un-veiled. Escape, a right click, or a click without a drag cancels.
@MainActor
enum CaptureOverlay {
    /// Shows `image` over `screen` and returns the part of it the user
    /// framed, or nil when they cancelled.
    static func selectRegion(of image: CGImage, on screen: NSScreen) async -> CGImage? {
        let panel = CaptureOverlayPanel(screen: screen)
        let view = CaptureOverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), image: image)
        panel.contentView = view
        defer { panel.orderOut(nil) }
        return await withCheckedContinuation { continuation in
            view.onFinish = { selection in
                view.onFinish = nil
                guard let selection else {
                    continuation.resume(returning: nil)
                    return
                }
                let pixelRect = CaptureGeometry.pixelRect(
                    for: selection, in: view.bounds.size,
                    imageSize: CGSize(width: image.width, height: image.height)
                )
                continuation.resume(returning: image.cropping(to: pixelRect))
            }
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view)
        }
    }
}

/// Maps a selection in the overlay (points, origin bottom-left) onto the
/// frozen image (pixels, origin top-left).
enum CaptureGeometry {
    /// A drag shorter than this on either side is a click, which cancels.
    static let minimumSelectionSide: CGFloat = 4

    static func pixelRect(for selection: CGRect, in viewSize: CGSize, imageSize: CGSize) -> CGRect {
        let scaleX = imageSize.width / viewSize.width
        let scaleY = imageSize.height / viewSize.height
        let rect = CGRect(
            x: selection.minX * scaleX,
            y: (viewSize.height - selection.maxY) * scaleY,
            width: selection.width * scaleX,
            height: selection.height * scaleY
        ).integral
        return rect.intersection(CGRect(origin: .zero, size: imageSize))
    }

    static func selection(from start: CGPoint, to end: CGPoint, within bounds: CGRect) -> CGRect {
        CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: abs(end.x - start.x), height: abs(end.y - start.y)
        ).intersection(bounds)
    }

    /// The part of the layer's contents a sheet over `selection` shows. The
    /// unit square has its origin at the bottom-left, like the view.
    static func contentsRect(for selection: CGRect, in viewSize: CGSize) -> CGRect {
        CGRect(
            x: selection.minX / viewSize.width, y: selection.minY / viewSize.height,
            width: selection.width / viewSize.width, height: selection.height / viewSize.height
        )
    }
}

final class CaptureOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = true
        hasShadow = false
        animationBehavior = .none
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        title = String(localized: "Screenshot selection")
    }
}

/// The frozen image is the view's layer contents and never redraws. The
/// veil covers it; a drag only moves the selection layer, which shows the
/// same image un-veiled through `contentsRect`.
final class CaptureOverlayView: NSView {
    private let image: CGImage
    private var dragStart: CGPoint?
    private var selection: CGRect?
    var onFinish: ((CGRect?) -> Void)?

    private let veilLayer = CALayer()
    private let selectionLayer = CALayer()
    private let hint = NSTextField(labelWithString: String(localized: "Drag to select the text to translate · Esc to cancel"))

    init(frame: NSRect, image: CGImage) {
        self.image = image
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize

        veilLayer.backgroundColor = NSColor.black.withAlphaComponent(0.35).cgColor
        selectionLayer.contents = image
        selectionLayer.contentsGravity = .resize
        selectionLayer.borderWidth = 1.5
        selectionLayer.borderColor = NSColor.controlAccentColor.cgColor
        selectionLayer.masksToBounds = true
        layer?.addSublayer(veilLayer)
        layer?.addSublayer(selectionLayer)

        hint.font = .systemFont(ofSize: 14, weight: .medium)
        hint.textColor = .white
        hint.alignment = .center
        hint.wantsLayer = true
        hint.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        hint.layer?.cornerRadius = 8
        hint.layer?.zPosition = 10
        addSubview(hint)

        updateLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.contents = image
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The hint is only a label; every press belongs to the overlay.
    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func layout() {
        super.layout()
        let size = hint.fittingSize
        let width = size.width + 28
        let height = size.height + 14
        hint.frame = NSRect(x: floor((bounds.width - width) / 2), y: bounds.height - height - 72, width: width, height: height)
        updateLayers()
    }

    private func updateLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        veilLayer.frame = bounds
        selectionLayer.frame = selection ?? .zero
        selectionLayer.isHidden = selection == nil
        if let selection, bounds.width > 0, bounds.height > 0 {
            selectionLayer.contentsRect = CaptureGeometry.contentsRect(for: selection, in: bounds.size)
        }
        CATransaction.commit()
        // The hint never covers what's being framed.
        hint.isHidden = selection.map { $0.intersects(hint.frame) } ?? false
    }

    override func mouseDown(with event: NSEvent) {
        dragStart = convert(event.locationInWindow, from: nil)
        selection = nil
        updateLayers()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStart else { return }
        selection = CaptureGeometry.selection(from: dragStart, to: convert(event.locationInWindow, from: nil), within: bounds)
        updateLayers()
    }

    override func mouseUp(with event: NSEvent) {
        guard let selection,
              selection.width >= CaptureGeometry.minimumSelectionSide,
              selection.height >= CaptureGeometry.minimumSelectionSide
        else {
            onFinish?(nil)
            return
        }
        onFinish?(selection)
    }

    override func rightMouseDown(with event: NSEvent) {
        onFinish?(nil)
    }

    override func cancelOperation(_ sender: Any?) {
        onFinish?(nil)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onFinish?(nil)
        } else {
            super.keyDown(with: event)
        }
    }
}

/// Recognizes the text in a captured part of the screen, on this Mac —
/// nothing is uploaded; only the recognized text goes on to the translation
/// backend.
enum ScreenTextRecognizer {
    private static let log = Logger(subsystem: "org.hdcola.peektran", category: "ocr")

    /// The recognized text as paragraphs (see `RecognizedTextLayout`), or
    /// nil when the image holds none. `languageCodes` (the user's two
    /// selection languages) are added to Chinese and English, the pair Cida
    /// found recognizes best by default.
    ///
    /// Vision compiles its text model into a per-app cache on first use (~30 s
    /// on a cold machine). If the app is quit during that compile, the cache
    /// is left half-written and every later request *silently returns no
    /// text* — so an empty result is only believed once a known-good canary
    /// image reads back; otherwise the cache is cleared and the request redone.
    static func recognizeText(in image: CGImage, languageCodes: [String]) async throws -> String? {
        // A launch-time warm-up may still be compiling the model; two cold
        // requests at once must not race on the same cache.
        await warmUpTask?.value
        log.info("recognize: image \(image.width)x\(image.height)")
        saveDebugImage(image, name: "crop")
        if let text = try await readWithFallbacks(image, languageCodes: languageCodes) { return text }
        let healthy = await visionReadsText(like: image)
        log.error("recognize: no text after all attempts; canary healthy=\(healthy, privacy: .public)")
        if healthy { return nil }
        log.error("Vision failed its canary; clearing the model cache and retrying")
        clearVisionCache()
        guard await visionReadsText(like: image) else { throw RecognitionError.visionUnavailable }
        return try await readWithFallbacks(image, languageCodes: languageCodes)
    }

    /// The normal request first; an empty answer is not believed until
    /// differently configured requests (no language detection, no language
    /// correction, and a padded, enlarged copy (factor by height) — small or tightly cropped text can
    /// come back empty from the default one) also find nothing.
    private static func readWithFallbacks(_ image: CGImage, languageCodes: [String]) async throws -> String? {
        let attempts: [(name: String, image: CGImage, detect: Bool, correct: Bool)] = [
            ("default", image, true, true),
            ("fixed-languages", image, false, true),
            ("no-correction", image, false, false),
            ("padded-upscaled", paddedUpscaled(image), true, true),
        ]
        for attempt in attempts {
            let lines = try await recognizeLines(
                in: attempt.image, languageCodes: languageCodes, detectLanguage: attempt.detect, languageCorrection: attempt.correct)
            log.info("attempt \(attempt.name, privacy: .public): \(lines.count, privacy: .public) lines")
            if let text = RecognizedTextLayout.text(from: lines) { return text }
        }
        return nil
    }

    enum RecognitionError: Error { case visionUnavailable }

    /// Chinese and English plus the user's two languages, as far as Vision
    /// can read them.
    static func recognitionLanguages(for languageCodes: [String], supported: [Locale.Language], detectLanguage: Bool = true) -> [Locale.Language] {
        var languages = [Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US")]
        // Only languages Vision can actually read — asking for one it
        // can't (Hindi, say) fails the whole request, not just that language.
        for code in languageCodes {
            guard !languages.contains(where: { SelectionLanguageDirection.isSameLanguage($0.minimalIdentifier, code) }),
                  let language = supported.first(where: { SelectionLanguageDirection.isSameLanguage($0.minimalIdentifier, code) })
            else { continue }
            languages.append(language)
        }
        // Without detection, English first keeps Latin text from being read as Chinese.
        return detectLanguage ? languages : languages.reversed()
    }

    static func recognizeLines(
        in image: CGImage, languageCodes: [String], detectLanguage: Bool = true, languageCorrection: Bool = true
    ) async throws -> [RecognizedLine] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        let languages = recognitionLanguages(for: languageCodes, supported: request.supportedRecognitionLanguages, detectLanguage: detectLanguage)
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = languageCorrection
        // With a fixed zh-Hans-first order, English lines come back with
        // full-width punctuation and misread words ("（job", "iob");
        // detecting the language per line reads both scripts as they are.
        request.automaticallyDetectsLanguage = detectLanguage
        let observations: [RecognizedTextObservation]
        do {
            observations = try await request.perform(on: Self.normalized(image))
        } catch {
            logVisionError(error, during: "recognize \(image.width)x\(image.height)")
            throw error
        }
        log.info("vision: languages=\(languages.map(\.minimalIdentifier).joined(separator: ","), privacy: .public) observations=\(observations.count, privacy: .public)")
        return observations.compactMap { observation -> RecognizedLine? in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            let box = observation.boundingBox.cgRect
            // Vision measures from the bottom-left; the layout reads top-down.
            return RecognizedLine(text: text, frame: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
        }
    }

    /// `image` at twice the size inside a margin of its own average-ish
    /// background (the top-left pixel's colour).
    private static func paddedUpscaled(_ image: CGImage) -> CGImage {
        let source = normalized(image)
        let margin = 40
        let factor = OCRImageGeometry.upscaleFactor(width: source.width, height: source.height)
        let width = source.width * factor + margin * 2, height = source.height * factor + margin * 2
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return image }
        if let corner = source.cropping(to: CGRect(x: 0, y: 0, width: 1, height: 1)),
           let probe = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
           let pixels = probe.data?.assumingMemoryBound(to: UInt8.self) {
            probe.draw(corner, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            context.setFillColor(CGColor(srgbRed: CGFloat(pixels[2]) / 255, green: CGFloat(pixels[1]) / 255, blue: CGFloat(pixels[0]) / 255, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: margin, y: margin, width: source.width * factor, height: source.height * factor))
        return context.makeImage() ?? image
    }

    /// `defaults write org.hdcola.peektran org.hdcola.peektran.debugOCR -bool YES`
    /// keeps the image handed to Vision in ~/Library/Caches/<bundle id>/ocr-debug.
    private static func saveDebugImage(_ image: CGImage, name: String) {
        guard UserDefaults.standard.bool(forKey: "org.hdcola.peektran.debugOCR"),
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier else { return }
        let directory = caches.appendingPathComponent(bundleID).appendingPathComponent("ocr-debug")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        try? data?.write(to: directory.appendingPathComponent("\(name).png"))
    }

    /// Redraws `image` into a plain 8-bit sRGB bitmap. Screenshots arrive in
    /// the display's own ICC profile; handing Vision a standard sRGB bitmap
    /// avoids a conversion path that misbehaves.
    static func normalized(_ image: CGImage) -> CGImage {
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return image }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }

    // MARK: - Health

    /// Whether Vision can read *this kind of image*: a copy of `image` with a
    /// known line of text stamped on it must give that line back. A generic
    /// canary isn't enough — with a half-written model cache, a plain canary
    /// reads fine while real screenshots still come back empty.
    static func visionReadsText(like image: CGImage) async -> Bool {
        let stamped = stampCanary(on: normalized(image))
        do {
            let lines = try await recognizeLines(in: stamped, languageCodes: [])
            return lines.contains { $0.text.localizedCaseInsensitiveContains("Peek") }
        } catch {
            logVisionError(error, during: "canary")
            return false
        }
    }

    /// Vision's own error, never any recognized text.
    private static func logVisionError(_ error: Error, during step: String) {
        let ns = error as NSError
        log.error("vision error during \(step, privacy: .public): \(ns.domain, privacy: .public) \(ns.code, privacy: .public) \(ns.localizedDescription, privacy: .public)")
    }

    private static func stampCanary(on image: CGImage) -> CGImage {
        // A short crop is extended downward so the stamp always fits whole.
        let layout = OCRImageGeometry.canaryLayout(width: image.width, height: image.height)
        guard let context = CGContext(
            data: nil, width: image.width, height: layout.canvasHeight, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return image }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: image.width, height: layout.canvasHeight))
        context.draw(image, in: CGRect(x: 0, y: layout.canvasHeight - image.height, width: image.width, height: image.height))
        let fontSize = layout.fontSize
        let box = layout.box
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(box)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("PeekTran text check" as NSString).draw(
            at: CGPoint(x: 8, y: fontSize * 0.3),
            withAttributes: [.font: NSFont.systemFont(ofSize: fontSize * 0.8), .foregroundColor: NSColor.black])
        NSGraphicsContext.current = previous
        return context.makeImage() ?? image
    }

    /// Reads a rendered line of text back through Vision. Used at launch to pay
    /// the first-use model compile before the user ever presses the shortcut.
    static func visionIsHealthy() async -> Bool {
        guard let canary = canaryImage() else { return true }
        do {
            let lines = try await recognizeLines(in: canary, languageCodes: [])
            return lines.contains { $0.text.localizedCaseInsensitiveContains("Peek") }
        } catch {
            logVisionError(error, during: "warm-up")
            return false
        }
    }

    /// Warms text recognition in the background, so the ~30 s first-use model
    /// compile isn't spent (or interrupted by quitting) during the first ⌥S.
    /// Repair of a broken cache happens on demand in `recognizeText`.
    nonisolated(unsafe) static var warmUpTask: Task<Void, Never>?

    static func warmUp() {
        warmUpTask = Task.detached(priority: .utility) { _ = await visionIsHealthy() }
    }

    /// Where Vision keeps this app's compiled text model.
    static func visionCacheURL() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let bundleID = Bundle.main.bundleIdentifier
        else { return nil }
        return caches.appendingPathComponent(bundleID).appendingPathComponent("com.apple.e5rt.e5bundlecache")
    }

    static func clearVisionCache() {
        guard let url = visionCacheURL() else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func canaryImage() -> CGImage? {
        let width = 640, height = 120
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("PeekTran text check" as NSString).draw(
            at: CGPoint(x: 24, y: CGFloat(height) / 2 - 22),
            withAttributes: [.font: NSFont.systemFont(ofSize: 44, weight: .regular), .foregroundColor: NSColor.black]
        )
        NSGraphicsContext.current = previous
        return context.makeImage()
    }
}
