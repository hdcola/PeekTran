import CoreGraphics
import Foundation
import OSLog
import PeekTranCore

/// A listen-only key-down tap that lives on its own thread.
///
/// Why not `NSEvent.addGlobalMonitorForEvents`: it delivers on the main thread
/// and key presses that arrive while the main thread is busy are dropped, not
/// queued (measured: with the main thread blocked for 3 s right after launch,
/// every ⌘C pressed in that window was lost, and the app kept ignoring presses
/// for as long as launch work — model/OCR warm-up, SwiftUI scene setup — held
/// the main thread). A tap serviced by a dedicated run loop keeps hearing keys
/// whatever the main thread is doing; only the final "translate" hops to main.
///
/// Creating the tap needs Input Monitoring; until it is granted the thread
/// retries every couple of seconds, so a late grant works without a restart.
/// The system disables a tap whose callback is too slow or on some user-input
/// events; that is detected (callback type and a periodic check) and undone.
final class CopyKeyEventTap: @unchecked Sendable {
    /// Called on the tap's thread for every key-down that is not auto-repeat
    /// and carries no modifier but ⌘ and friends: `(isPlainCommandC, eventTimeSeconds)`.
    typealias Handler = @Sendable (_ isCopy: Bool, _ time: TimeInterval) -> Void

    private static let log = Logger(subsystem: "org.hdcola.peektran", category: "doublecopy")
    private static let relevantModifiers: CGEventFlags = [.maskCommand, .maskShift, .maskControl, .maskAlternate]

    private let handler: Handler
    private let lock = NSLock()
    private var runLoop: CFRunLoop?
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var stopped = false
    private var failureLogged = false

    /// How many taps exist right now (normally 0 or 1). Read from any thread.
    private static let activeCount = LockedCounter()
    /// Whether a key tap is installed — i.e. the listener really hears keys,
    /// whatever `CGPreflightListenEventAccess()` says.
    static var isListening: Bool { activeCount.value > 0 }

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    /// Whether the tap currently exists and is enabled.
    var isActive: Bool {
        lock.withLock { port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
    }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "org.hdcola.peektran.copy-key-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func stop() {
        let loop: CFRunLoop? = lock.withLock {
            stopped = true
            return runLoop
        }
        if let loop { CFRunLoopStop(loop) }
    }

    /// Tries to install the tap now instead of at the next 2 s tick (the app
    /// came forward, or the permission was just changed). No-op if installed.
    func retryNow() {
        let loop = lock.withLock { runLoop }
        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [self] in
            if lock.withLock({ port == nil && !stopped }) { installIfPossible() }
        }
        CFRunLoopWakeUp(loop)
    }

    private func run() {
        lock.withLock { runLoop = CFRunLoopGetCurrent() }
        installIfPossible()
        // Retry creation until Input Monitoring is granted; re-enable a tap the
        // system switched off.
        let timer = Timer(timeInterval: 2, repeats: true) { [self] _ in
            let current = lock.withLock { port }
            if let current {
                if !CGEvent.tapIsEnabled(tap: current) {
                    Self.log.notice("tap was disabled; re-enabling")
                    CGEvent.tapEnable(tap: current, enable: true)
                }
            } else {
                installIfPossible()
            }
        }
        RunLoop.current.add(timer, forMode: .common)
        while !lock.withLock({ stopped }) {
            CFRunLoopRunInMode(.defaultMode, 1, false)
        }
        timer.invalidate()
        lock.withLock {
            if let source { CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes) }
            if let port { CFMachPortInvalidate(port) }
            if port != nil { Self.activeCount.decrement() }
            source = nil
            port = nil
            runLoop = nil
        }
    }

    private func installIfPossible() {
        guard lock.withLock({ port == nil }) else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            if let info {
                Unmanaged<CopyKeyEventTap>.fromOpaque(info).takeUnretainedValue().receive(type: type, event: event)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            // Logged once per streak of failures, not every 2 s retry.
            if !lock.withLock({ let was = failureLogged; failureLogged = true; return was }) {
                Self.log.error("could not create the key tap (Input Monitoring not granted?); retrying every 2 s")
            }
            return
        }
        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        lock.withLock {
            port = tap
            source = runLoopSource
            failureLogged = false
        }
        Self.activeCount.increment()
        Self.log.notice("key tap installed")
    }

    private func receive(type: CGEventType, event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let port = lock.withLock({ port }) {
                Self.log.notice("tap disabled by system (\(type.rawValue, privacy: .public)); re-enabling")
                CGEvent.tapEnable(tap: port, enable: true)
            }
        case .keyDown:
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0 else { return }
            let flags = event.flags.intersection(Self.relevantModifiers)
            var length = 0
            var buffer = [UniChar](repeating: 0, count: 4)
            event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &buffer)
            let characters = String(utf16CodeUnits: buffer, count: length)
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            let isCopy = flags == .maskCommand && CopyKey.matches(characters: characters, keyCode: keyCode)
            handler(isCopy, TimeInterval(event.timestamp) / 1_000_000_000)
        default:
            break
        }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
    func decrement() { lock.withLock { count = max(0, count - 1) } }
}
