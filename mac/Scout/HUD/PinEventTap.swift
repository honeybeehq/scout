import ApplicationServices
import CoreGraphics
import Foundation
import Synchronization

nonisolated final class PinEventTap: @unchecked Sendable {
    enum Event: Sendable {
        case modifiers(CGEventFlags)
        case keyDown
        case press(CGPoint, TimeInterval)
        case drag(CGPoint, TimeInterval)
        case release(CGPoint, TimeInterval)
        case interrupted
        case passed(PassReason)
        case recovered(CGEventType)
    }

    enum PassReason: String, Sendable {
        case scoutWindow = "Scout's own window"
        case otherModifiers = "another modifier held"
    }

    static let ownProcessID = ProcessInfo.processInfo.processIdentifier

    private let onEvent: @Sendable (Event) -> Void
    private let swallowingClick = Atomic<Bool>(false)
    private let optionSeen = Atomic<Bool>(false)
    private let disabledByTimeout = Atomic<Int>(0)
    private let disabledByUserInput = Atomic<Int>(0)
    private let rearmed = Atomic<Int>(0)
    private let slowestDecision = Atomic<Int>(0)
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var watchdog: CFRunLoopTimer?
    private var runLoop: CFRunLoop?
    private var thread: Thread?

    init(onEvent: @escaping @Sendable (Event) -> Void) {
        self.onEvent = onEvent
    }

    func start() -> Bool {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let events: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
            let mask = events.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
            let reference = Unmanaged.passUnretained(self).toOpaque()
            if let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: pinTapCallback, userInfo: reference) {
                let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
                CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
                let watchdog = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 0.25, 0.25, 0, 0) { [weak self] _ in self?.rearm() }
                CFRunLoopAddTimer(CFRunLoopGetCurrent(), watchdog, .commonModes)
                self.lock.withLock {
                    self.watchdog = watchdog
                    self.tap = tap
                    self.runLoop = CFRunLoopGetCurrent()
                }
                self.optionSeen.store(Self.liveFlags.contains(.maskAlternate), ordering: .releasing)
            }
            ready.signal()
            if self.withTap({ _ in true }) == true { CFRunLoopRun() }
        }
        thread.name = "scout.pin-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        self.thread = thread
        ready.wait()
        return withTap { _ in true } ?? false
    }

    private func withTap<Value>(_ body: (CFMachPort) -> Value) -> Value? {
        lock.withLock { tap.map(body) }
    }

    func stop() async {
        guard let runLoop = lock.withLock({ self.runLoop }) else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { [self] in
                lock.withLock {
                    if let watchdog { CFRunLoopTimerInvalidate(watchdog) }
                    if let tap {
                        CGEvent.tapEnable(tap: tap, enable: false)
                        CFMachPortInvalidate(tap)
                    }
                    watchdog = nil
                    tap = nil
                    self.runLoop = nil
                }
                CFRunLoopStop(CFRunLoopGetCurrent())
                continuation.resume()
            }
            CFRunLoopWakeUp(runLoop)
        }
        thread = nil
    }

    var diagnostics: TapDiagnostics {
        TapDiagnostics(
            enabled: withTap { CGEvent.tapIsEnabled(tap: $0) } ?? false,
            disabledByTimeout: disabledByTimeout.load(ordering: .relaxed),
            disabledByUserInput: disabledByUserInput.load(ordering: .relaxed),
            rearmed: rearmed.load(ordering: .relaxed),
            slowestDecisionMs: Double(slowestDecision.load(ordering: .relaxed)) / 1000
        )
    }

    func stall(for seconds: TimeInterval) {
        guard let runLoop = lock.withLock({ self.runLoop }) else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) { Thread.sleep(forTimeInterval: seconds) }
        CFRunLoopWakeUp(runLoop)
    }

    static var liveFlags: CGEventFlags {
        CGEventSource.flagsState(.combinedSessionState)
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if type == .tapDisabledByTimeout {
                disabledByTimeout.add(1, ordering: .relaxed)
            } else {
                disabledByUserInput.add(1, ordering: .relaxed)
            }
            recover(type)
            return false
        case .flagsChanged:
            optionSeen.store(event.flags.contains(.maskAlternate), ordering: .releasing)
            onEvent(.modifiers(event.flags))
            return false
        case .keyDown:
            onEvent(.keyDown)
            return false
        case .leftMouseDown:
            if swallowingClick.exchange(false, ordering: .acquiringAndReleasing) {
                onEvent(.interrupted)
            }
            var flags = event.flags
            if !flags.contains(.maskAlternate), optionSeen.load(ordering: .acquiring) { flags.formUnion(Self.liveFlags) }
            guard flags.contains(.maskAlternate) else { return false }
            guard flags.isDisjoint(with: [.maskCommand, .maskControl, .maskShift]) else {
                onEvent(.passed(.otherModifiers))
                return false
            }
            let started = DispatchTime.now().uptimeNanoseconds
            let own = Self.isOwnWindow(under: event)
            slowestDecision.max(Int((DispatchTime.now().uptimeNanoseconds - started) / 1000), ordering: .relaxed)
            guard !own else {
                onEvent(.passed(.scoutWindow))
                return false
            }
            swallowingClick.store(true, ordering: .releasing)
            onEvent(.press(event.location, ProcessInfo.processInfo.systemUptime))
            return true
        case .leftMouseDragged:
            guard swallowingClick.load(ordering: .acquiring) else { return false }
            onEvent(.drag(event.location, ProcessInfo.processInfo.systemUptime))
            return true
        case .leftMouseUp:
            guard swallowingClick.exchange(false, ordering: .acquiringAndReleasing) else { return false }
            onEvent(.release(event.location, ProcessInfo.processInfo.systemUptime))
            return true
        default:
            return false
        }
    }

    private func rearm() {
        guard withTap({ !CGEvent.tapIsEnabled(tap: $0) }) == true else { return }
        rearmed.add(1, ordering: .relaxed)
        recover(.null)
    }

    private func recover(_ type: CGEventType) {
        let enabled = withTap { tap in
            if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        }
        guard enabled == true else { return }
        if !CGEventSource.buttonState(.combinedSessionState, button: .left), swallowingClick.exchange(false, ordering: .acquiringAndReleasing) {
            onEvent(.interrupted)
        }
        let live = Self.liveFlags
        optionSeen.store(live.contains(.maskAlternate), ordering: .releasing)
        onEvent(.recovered(type))
        onEvent(.modifiers(live))
    }

    private static func isOwnWindow(under event: CGEvent) -> Bool {
        let window = event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)
        guard window > 0,
              let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(window)) as? [[String: Any]],
              let owner = info.first?[kCGWindowOwnerPID as String] as? pid_t
        else { return false }
        return owner == ownProcessID
    }
}

nonisolated struct TapDiagnostics: Sendable {
    var enabled: Bool
    var disabledByTimeout: Int
    var disabledByUserInput: Int
    var rearmed: Int
    var slowestDecisionMs: Double

    var json: [String: Any] {
        ["enabled": enabled, "disabledByTimeout": disabledByTimeout, "disabledByUserInput": disabledByUserInput, "rearmed": rearmed, "slowestDecisionMs": slowestDecisionMs]
    }
}

nonisolated private let pinTapCallback: CGEventTapCallBack = { _, type, event, reference in
    guard let reference else { return Unmanaged.passUnretained(event) }
    let tap = Unmanaged<PinEventTap>.fromOpaque(reference).takeUnretainedValue()
    return tap.handle(type, event) ? nil : Unmanaged.passUnretained(event)
}
