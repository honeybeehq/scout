import AppKit
import Carbon.HIToolbox
import Observation
import ScoutCore
import SwiftUI

@Observable
final class AimController {
    struct Pulse: Identifiable, Equatable {
        let id: Int
        let point: CGPoint
    }

    private(set) var isAiming = false
    private(set) var hovered: Target?
    private(set) var pulses: [Pulse] = []
    private(set) var isAvailable = false
    private(set) var unavailable: String?
    private(set) var secureInputApp: String?

    var notice: String? {
        if let unavailable { return unavailable }
        guard isAiming, let secureInputApp else { return nil }
        return "Secure input is on in \(secureInputApp) · ⌥-click still pins"
    }

    let ink = CaptureInk()

    var onPin: ((Mark) -> Void)?
    var onStroke: ((Stroke) -> Void)?
    var onAimChanged: ((Bool) -> Void)?
    var enrich: ((Mark, Date) async -> Target?)?
    var measure: ((String, TimeInterval) -> Void)?

    static let activationDelay: Duration = .milliseconds(200)
    static let strokeThreshold: CGFloat = 6

    private let clock: SessionClock
    private var tap: PinEventTap?
    private var pendingActivation: Task<Void, Never>?
    private var hoverLoop: Task<Void, Never>?
    private var optionHeld = false
    private var suppressedUntilRelease = false
    private var pinCount = 0
    private var strokeCount = 0
    private var press: (point: CGPoint, at: SessionTime, date: Date, pin: Int)?
    private var strokePoints: [StrokePoint] = []
    private var panels: [NSPanel] = []
    private var panelFrames: [CGRect] = []
    private var delivering: Task<Void, Never>?
    private var generation = 0
    private var stopping = false
    private var hitTests: [Double] = []
    private var counts: [String: Int] = [:]

    init(clock: SessionClock) {
        self.clock = clock
    }

    func start() {
        guard tap == nil else { return }
        guard AXIsProcessTrusted() else {
            unavailable = "⌥-click pinning needs Accessibility"
            NSLog("[scout-aim] tap off: no Accessibility")
            return
        }
        generation += 1
        let current = generation
        let tap = PinEventTap { [weak self] event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == current else { return }
                    self.handle(event)
                }
            }
        }
        isAvailable = tap.start()
        self.tap = isAvailable ? tap : nil
        unavailable = isAvailable ? nil : "⌥-click pinning is off · Scout couldn't watch the mouse"
        if isAvailable { optionChanged(PinEventTap.liveFlags) }
        NSLog("[scout-aim] tap %@", isAvailable ? "on" : "failed to start")
    }

    var tapDiagnostics: TapDiagnostics? { tap?.diagnostics }

    func stallTap(for seconds: TimeInterval) {
        tap?.stall(for: seconds)
    }

    func simulate(_ event: PinEventTap.Event) {
        handle(event)
    }

    func stop() async {
        logSummary()
        stopping = true
        await tap?.stop()
        tap = nil
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        generation += 1
        endInterruptedGesture()
        deactivate()
        panels.forEach { $0.orderOut(nil) }
        panels = []
        await delivering?.value
    }

    private func endInterruptedGesture() {
        guard let press else { return }
        release(at: strokePoints.last.map { CGPoint(x: $0.x, y: $0.y) } ?? press.point, input: InteractionTimings.now)
    }

    private func handle(_ event: PinEventTap.Event) {
        switch event {
        case .modifiers(let flags):
            optionChanged(flags)
        case .keyDown:
            if optionHeld {
                suppressedUntilRelease = true
                deactivate()
            }
        case .press(let point, let input):
            optionHeld = true
            suppressedUntilRelease = false
            if !stopping { activate() }
            begin(at: point, input: input)
        case .drag(let point, let input):
            drag(to: point, input: input)
        case .release(let point, let input):
            release(at: point, input: input)
        case .interrupted:
            endInterruptedGesture()
        case .passed(let reason):
            count("passed: \(reason.rawValue)")
            NSLog("[scout-aim] let an ⌥-click through: %@", reason.rawValue)
        case .recovered(let type):
            let name = type == .tapDisabledByTimeout ? "timeout" : type == .tapDisabledByUserInput ? "user input" : "the system (caught by the watchdog)"
            count("tap re-enabled after \(name)")
            NSLog("[scout-aim] the event tap was disabled by %@ and is back on", name)
        }
    }

    private func begin(at point: CGPoint, input: TimeInterval) {
        pinCount += 1
        press = (point, clock.now, Date(), pinCount)
        strokePoints = [StrokePoint(x: point.x, y: point.y, at: clock.now)]
        ink.addPin(pinCount, at: point)
        count("pins")
        measure?("pin", input)
    }

    private func drag(to point: CGPoint, input: TimeInterval) {
        guard let press else { return }
        strokePoints.append(StrokePoint(x: point.x, y: point.y, at: clock.now))
        if ink.live.isEmpty {
            guard hypot(point.x - press.point.x, point.y - press.point.y) >= Self.strokeThreshold else { return }
            ink.removePin(press.pin)
            pinCount -= 1
            ink.begin(at: press.point)
        }
        ink.extend(to: point)
        measure?("stroke", input)
    }

    private func release(at point: CGPoint, input: TimeInterval) {
        guard let press else { return }
        self.press = nil
        guard !ink.live.isEmpty else {
            pin(at: press.point, number: press.pin, time: press.at, date: press.date)
            return
        }
        strokePoints.append(StrokePoint(x: point.x, y: point.y, at: clock.now))
        strokeCount += 1
        let stroke = Stroke(id: "d\(strokeCount)", points: strokePoints, color: CaptureInk.color, width: CaptureInk.width)
        strokePoints = []
        ink.finish(stroke)
        onStroke?(stroke)
    }

    private func optionChanged(_ flags: CGEventFlags) {
        let optionDown = flags.contains(.maskAlternate)
        guard optionDown else {
            optionHeld = false
            suppressedUntilRelease = false
            deactivate()
            return
        }
        guard flags.isDisjoint(with: [.maskCommand, .maskControl, .maskShift]) else {
            suppressedUntilRelease = true
            deactivate()
            return
        }
        optionHeld = true
        guard !suppressedUntilRelease, !isAiming, pendingActivation == nil else { return }
        pendingActivation = Task { [weak self] in
            try? await Task.sleep(for: Self.activationDelay)
            guard !Task.isCancelled, let self else { return }
            self.pendingActivation = nil
            guard self.optionHeld, !self.suppressedUntilRelease else { return }
            self.activate()
        }
    }

    private func activate() {
        guard !isAiming, !stopping else { return }
        pendingActivation?.cancel()
        pendingActivation = nil
        isAiming = true
        secureInputApp = Self.secureInputOwner()
        if let secureInputApp { NSLog("[scout-aim] aiming with secure input on in %@", secureInputApp) }
        onAimChanged?(true)
        showPanels()
        hoverLoop = Task { [weak self] in
            var lastID: String?
            while !Task.isCancelled {
                let started = InteractionTimings.now
                let target = await Self.targetUnderPointer()
                self?.recordHitTest(since: started)
                if target?.id != lastID {
                    lastID = target?.id
                    self?.hovered = target
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    @concurrent
    nonisolated private static func targetUnderPointer() async -> Target? {
        guard let point = CGEvent(source: nil)?.location else { return nil }
        return TargetResolver.target(at: point)
    }

    nonisolated private static let resolving = DispatchQueue(label: "scout.aim-resolve", qos: .userInteractive, attributes: .concurrent)

    nonisolated private static func target(at point: CGPoint, within limit: TimeInterval) async -> Target? {
        let once = FirstAnswer<Target?>()
        return await withCheckedContinuation { continuation in
            once.wait(continuation)
            resolving.async {
                guard !once.isSettled else { return }
                once.answer(TargetResolver.target(at: point))
            }
            DispatchQueue.global(qos: .userInteractive).asyncAfter(deadline: .now() + limit) { once.answer(nil) }
        }
    }

    private static func secureInputOwner() -> String? {
        guard IsSecureEventInputEnabled() else { return nil }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let pid = (session?["kCGSSessionSecureInputPID"] as? NSNumber)?.int32Value
        return pid.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "another app"
    }

    private func recordHitTest(since started: TimeInterval) {
        hitTests.append((InteractionTimings.now - started) * 1000)
        if hitTests.count > 2000 { hitTests.removeFirst(1000) }
    }

    private func count(_ name: String) {
        counts[name, default: 0] += 1
    }

    private func logSummary() {
        guard tap != nil else { return }
        let sorted = hitTests.sorted()
        let latency = sorted.isEmpty ? "none" : String(format: "median %.0f ms, p95 %.0f ms, max %.0f ms over %d", sorted[sorted.count / 2], sorted[min(sorted.count - 1, sorted.count * 95 / 100)], sorted[sorted.count - 1], sorted.count)
        let tally = counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        let state = tap?.diagnostics
        NSLog("[scout-aim] session summary: %@; hit tests %@; tap %@", tally.isEmpty ? "no pins" : tally, latency, state.map { String(format: "enabled %@, disabled by timeout %d, by user input %d, re-armed by the watchdog %d, slowest ⌥-click decision %.1f ms", $0.enabled ? "true" : "false", $0.disabledByTimeout, $0.disabledByUserInput, $0.rearmed, $0.slowestDecisionMs) } ?? "off")
    }

    private func deactivate() {
        if !optionHeld { endInterruptedGesture() }
        pendingActivation?.cancel()
        pendingActivation = nil
        guard isAiming else { return }
        isAiming = false
        secureInputApp = nil
        onAimChanged?(false)
        hoverLoop?.cancel()
        hoverLoop = nil
        hovered = nil
        if pulses.isEmpty { hidePanels() }
    }

    private func pin(at point: CGPoint, number: Int, time: SessionTime, date pinnedAt: Date) {
        let hoveredTarget = hovered.flatMap { target in
            target.frame.map { Rect(x: $0.x, y: $0.y, width: $0.width, height: $0.height).contains(Point(x: point.x, y: point.y)) } == true ? target : nil
        }
        let previous = delivering
        delivering = Task { [weak self] in
            var target = hoveredTarget
            if target == nil {
                let started = InteractionTimings.now
                target = await Self.target(at: point, within: 0.4)
                self?.recordHitTest(since: started)
                if target == nil { self?.count("pins without a target") }
            }
            var mark = Mark(id: "pin-\(number)", at: time, point: Point(x: point.x, y: point.y), target: target)
            if let enrich = self?.enrich, let richer = await enrich(mark, pinnedAt) {
                mark.target = richer.merged(withAccessibility: mark.target)
            }
            await previous?.value
            self?.onPin?(mark)
        }

        let pulse = Pulse(id: number, point: point)
        withAnimation(Motion.bouncy) { pulses.append(pulse) }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard let self else { return }
            self.pulses.removeAll { $0 == pulse }
            if !self.isAiming, self.pulses.isEmpty { self.hidePanels() }
        }
    }

    private func showPanels() {
        let frames = NSScreen.screens.map(\.frame)
        if panels.isEmpty || frames != panelFrames {
            panels.forEach { $0.orderOut(nil) }
            panels = NSScreen.screens.map(makePanel)
            panelFrames = frames
        }
        panels.forEach { $0.orderFrontRegardless() }
    }

    private func hidePanels() {
        panels.forEach { $0.orderOut(nil) }
    }

    private func makePanel(for screen: NSScreen) -> NSPanel {
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.sharingType = SimulationMode.panelSharing
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.maxY
        let origin = CGPoint(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY)
        let host = NSHostingView(rootView: AimOverlay(aim: self, screenOrigin: origin))
        host.sizingOptions = []
        panel.contentView = host
        panel.setFrame(screen.frame, display: false)
        return panel
    }
}

nonisolated private final class FirstAnswer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    var isSettled: Bool { lock.withLock { continuation == nil } }

    func wait(_ continuation: CheckedContinuation<Value, Never>) {
        lock.withLock { self.continuation = continuation }
    }

    func answer(_ value: Value) {
        lock.withLock {
            let waiting = continuation
            continuation = nil
            return waiting
        }?.resume(returning: value)
    }
}

private struct AimOverlay: View {
    let aim: AimController
    let screenOrigin: CGPoint
    @State private var chipWidth: CGFloat = 0
    @State private var size: CGSize = .zero

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if aim.isAiming, let target = aim.hovered, let frame = target.frame {
                let local = CGRect(x: frame.x - screenOrigin.x, y: frame.y - screenOrigin.y, width: frame.width, height: frame.height)
                AimOutline()
                    .frame(width: local.width + 6, height: local.height + 6)
                    .offset(x: local.minX - 3, y: local.minY - 3)
                    .animation(Motion.snappy, value: local)

                if AimLabelPlacement.shows(CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height), onScreenAt: screenOrigin, size: size) {
                    AimChip(label: target.displayName)
                        .scaledToLiveUISize()
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { chipWidth = $0 }
                        .offset(x: max(4, min(local.minX - 3, size.width - chipWidth - 4)), y: max(4, local.minY - 28 * LiveUIScale.value))
                        .animation(Motion.snappy, value: local)
                }
            }
            ForEach(aim.pulses) { pulse in
                PinPulse()
                    .position(x: pulse.point.x - screenOrigin.x, y: pulse.point.y - screenOrigin.y)
            }
        }
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
        .ignoresSafeArea()
    }
}

private struct PinPulse: View {
    @State private var expanded = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(Palette.accent, lineWidth: 2)
                .frame(width: 44, height: 44)
                .scaleEffect(expanded ? 1.8 : 0.3)
                .opacity(expanded ? 0 : 1)
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Palette.accent)
                .frame(width: 16, height: 16)
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.white, lineWidth: 2).allowsHitTesting(false))
                .scaleEffect(expanded ? 1 : 0.3)
        }
        .onAppear {
            withAnimation(.easeOut(duration: 0.9)) { expanded = true }
        }
    }
}
