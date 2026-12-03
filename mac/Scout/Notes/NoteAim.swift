import AppKit
import Observation
import ScoutCore
import SwiftUI

nonisolated struct NoteElement: Sendable, Equatable {
    var rect: CGRect
    var role: String?
    var label: String?
    var identifier: String?
    var ancestry: [String]

    var title: String {
        guard let label, !label.isEmpty else { return role ?? "Element" }
        return "\(role ?? "Element") “\(label.count > 48 ? String(label.prefix(47)) + "…" : label)”"
    }
}

enum NoteAimResult {
    case element(NoteElement, window: NoteWindow?)
    case region(CGRect, window: NoteWindow?)
    case window(NoteWindow)
    case write
}

@Observable
final class NoteAim {
    enum Mode: String, CaseIterable {
        case element
        case region
        case window

        var title: String {
            switch self {
            case .element: "Element"
            case .region: "Area"
            case .window: "Window"
            }
        }

        var key: String {
            switch self {
            case .element: "E"
            case .region: "R"
            case .window: "W"
            }
        }

        var hint: String {
            switch self {
            case .element: "Click an element · ↑↓ wider or narrower"
            case .region: "Drag over an area"
            case .window: "Click a window"
            }
        }
    }

    static let minimumDrag: CGFloat = 6
    private static let modeKey = "ScoutNoteAimMode"

    private(set) var isActive = false
    var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: NoteAim.modeKey) ?? "") ?? .element {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey)
            hoverSignature = nil
        }
    }
    private(set) var chain: [NoteElement] = []
    private(set) var level = 0
    private(set) var hoveredWindow: NoteWindow?
    private(set) var drag: CGRect?
    private(set) var pointer: CGPoint = .zero
    private(set) var capturing = false
    var adding = false

    var onFinish: ((NoteAimResult?) -> Void)?

    @ObservationIgnored private var panels: [NoteAimPanel] = []
    @ObservationIgnored private var screenKey: [CGRect] = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var dragStart: CGPoint?
    @ObservationIgnored private var dragBounds: CGRect = .infinite
    @ObservationIgnored private var hoverSignature: String?
    @ObservationIgnored var modeFrames: [Mode: CGRect] = [:]
    @ObservationIgnored var cancelFrame: CGRect?

    var hovered: NoteElement? { chain.indices.contains(level) ? chain[level] : chain.last }

    var highlight: CGRect? {
        if let drag { return drag }
        switch mode {
        case .element: return hovered?.rect ?? hoveredWindow?.frame
        case .window: return hoveredWindow?.frame
        case .region: return nil
        }
    }

    var highlightLabel: String? {
        if let drag { return "\(Int(drag.width.rounded())) × \(Int(drag.height.rounded()))" }
        switch mode {
        case .element: return hovered?.title ?? hoveredWindow.map { $0.title ?? $0.owner ?? "Window" }
        case .window: return hoveredWindow.map { [$0.owner, $0.title].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ") }
        case .region: return nil
        }
    }

    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func topLeft(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    func begin(adding: Bool) {
        self.adding = adding
        guard !isActive else { return }
        isActive = true
        capturing = false
        chain = []
        level = 0
        hoveredWindow = nil
        drag = nil
        dragStart = nil
        hoverSignature = nil
        pointer = Self.topLeft(NSEvent.mouseLocation)
        showPanels()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.track()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    func end() {
        guard isActive else { return }
        isActive = false
        loop?.cancel()
        loop = nil
        drag = nil
        dragStart = nil
        panels.forEach { $0.orderOut(nil) }
        NSCursor.arrow.set()
    }

    func cancel() {
        end()
        onFinish?(nil)
    }

    func finish(_ result: NoteAimResult) {
        capturing = true
        end()
        onFinish?(result)
    }

    private func track() async {
        let point = Self.topLeft(NSEvent.mouseLocation)
        if pointer != point { pointer = point }
        guard dragStart == nil, !capturing else { return }
        let signature = "\(mode.rawValue):\(Int(point.x)),\(Int(point.y))"
        guard signature != hoverSignature else { return }
        hoverSignature = signature
        let wantsElement = mode == .element
        let (window, elements) = await Self.resolve(at: point, elements: wantsElement)
        guard isActive, dragStart == nil, hoverSignature == signature else { return }
        if hoveredWindow != window { hoveredWindow = window }
        if elements != chain {
            let previous = hovered
            chain = elements
            level = previous.flatMap { old in elements.firstIndex { $0.rect == old.rect } } ?? 0
        }
    }

    @concurrent
    nonisolated private static func resolve(at point: CGPoint, elements: Bool) async -> (NoteWindow?, [NoteElement]) {
        let window = NoteShooter.window(at: point)
        guard elements else { return (window, []) }
        return (window, chain(at: point, inside: window))
    }

    nonisolated static func chain(at point: CGPoint, inside window: NoteWindow?, inWindowApp: Bool = false) -> [NoteElement] {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let pid = inWindowApp ? window?.pid : NoteShooter.ownerPID(at: point) ?? window?.pid, pid != own,
              var element = AXElement.application(pid).element(at: point), element.processID != own
        else { return [] }
        var links: [NoteElement] = []
        var seen: Set<String> = []
        for _ in 0..<12 {
            let role = element.role ?? "AXUnknown"
            if role == "AXApplication" || role == "AXWindow" { break }
            if let frame = element.frame, frame.width >= 4, frame.height >= 4 {
                let key = "\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))"
                if !seen.contains(key) {
                    seen.insert(key)
                    let label = element.label
                    links.append(NoteElement(rect: frame, role: TargetResolver.readableRole(role, description: element.roleDescription), label: label, identifier: element.identifier, ancestry: []))
                }
            }
            guard let parent = element.parent else { break }
            element = parent
        }
        if links.first.map({ !$0.rect.insetBy(dx: -1, dy: -1).contains(point) }) ?? true {
            guard !inWindowApp, window != nil else { return [] }
            return chain(at: point, inside: window, inWindowApp: true)
        }
        for index in links.indices {
            links[index].ancestry = links.dropFirst(index + 1).prefix(4).map { link in
                [link.role, link.label.map { "“\($0.prefix(40))”" }].compactMap { $0 }.joined(separator: " ")
            }
        }
        if let first = links.first, first.label == nil, links.count > 1, let labelled = links.prefix(3).firstIndex(where: { $0.label != nil }), links[labelled].rect.area < first.rect.area * 4 {
            return Array(links[labelled...])
        }
        return links
    }

    func widen(_ delta: Int) {
        guard mode == .element, !chain.isEmpty else { return }
        level = min(max(level + delta, 0), chain.count - 1)
    }

    func pickMode(at point: CGPoint) -> Bool {
        if let cancelFrame, cancelFrame.insetBy(dx: -2, dy: -2).contains(point) {
            cancel()
            return true
        }
        guard let hit = modeFrames.first(where: { $0.value.insetBy(dx: -2, dy: -2).contains(point) })?.key else { return false }
        mode = hit
        return true
    }

    func press(at point: CGPoint) {
        guard !capturing else { return }
        dragStart = point
        drag = nil
        let primary = Self.primaryHeight
        dragBounds = NSScreen.screens.map { CGRect(x: $0.frame.minX, y: primary - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }.first { $0.contains(point) } ?? .infinite
    }

    func dragged(to point: CGPoint) {
        guard let start = dragStart else { return }
        let rect = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y)).intersection(dragBounds)
        if drag != nil || rect.width >= Self.minimumDrag || rect.height >= Self.minimumDrag {
            drag = rect
        }
    }

    func released(at point: CGPoint) {
        guard let start = dragStart else { return }
        dragStart = nil
        if let drag, drag.width >= Self.minimumDrag, drag.height >= Self.minimumDrag {
            let window = NoteShooter.window(at: CGPoint(x: drag.midX, y: drag.midY))
            finish(.region(drag, window: window))
            return
        }
        drag = nil
        hoverSignature = nil
        capture(at: start)
    }

    func capture(at point: CGPoint? = nil) {
        switch mode {
        case .region:
            return
        case .window:
            guard let window = point.flatMap(NoteShooter.window(at:)) ?? hoveredWindow else { return }
            finish(.window(window))
        case .element:
            if let hovered, point.map({ hovered.rect.insetBy(dx: -2, dy: -2).contains($0) }) ?? true {
                finish(.element(hovered, window: hoveredWindow))
            } else if let point, let window = NoteShooter.window(at: point) {
                let elements = Self.chain(at: point, inside: window)
                if let first = elements.first {
                    finish(.element(first, window: window))
                } else {
                    finish(.window(window))
                }
            } else if let hoveredWindow {
                finish(.window(hoveredWindow))
            }
        }
    }

    func key(_ event: NSEvent) -> Bool {
        let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        switch Int(event.keyCode) {
        case 53:
            cancel()
        case 48:
            let all = Mode.allCases
            let index = all.firstIndex(of: mode) ?? 0
            mode = all[(index + (event.modifierFlags.contains(.shift) ? all.count - 1 : 1)) % all.count]
        case 36, 76:
            capture()
        case 126:
            widen(1)
        case 125:
            widen(-1)
        case 49 where plain:
            finish(.write)
        default:
            guard plain, let character = event.charactersIgnoringModifiers?.lowercased() else { return false }
            switch character {
            case "e": mode = .element
            case "r": mode = .region
            case "w": mode = .window
            default: return true
            }
        }
        return true
    }

    private func showPanels() {
        let frames = NSScreen.screens.map(\.frame)
        if frames != screenKey {
            panels.forEach { $0.orderOut(nil) }
            panels = NSScreen.screens.map(makePanel)
            screenKey = frames
        }
        let mouse = NSEvent.mouseLocation
        for panel in panels {
            panel.orderFrontRegardless()
        }
        let keyPanel = panels.first { NSMouseInRect(mouse, $0.frame, false) } ?? panels.first
        keyPanel?.makeKey()
        keyPanel?.makeFirstResponder(keyPanel?.contentView)
    }

    private func makePanel(for screen: NSScreen) -> NoteAimPanel {
        let panel = NoteAimPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isFloatingPanel = true
        panel.sharingType = SimulationMode.panelSharing
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let origin = CGPoint(x: screen.frame.minX, y: Self.primaryHeight - screen.frame.maxY)
        let view = NoteAimView(aim: self)
        view.frame = CGRect(origin: .zero, size: screen.frame.size)
        let host = NoteAimHost(rootView: NoteAimOverlay(aim: self, screenOrigin: origin, screenSize: screen.frame.size))
        host.sizingOptions = []
        host.frame = view.bounds
        host.autoresizingMask = [.width, .height]
        view.addSubview(host)
        panel.contentView = view
        panel.setFrame(screen.frame, display: false)
        return panel
    }
}

final class NoteAimPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class NoteAimHost<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class NoteAimView: NSView {
    let aim: NoteAim

    init(aim: NoteAim) {
        self.aim = aim
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private func global(_ event: NSEvent) -> CGPoint {
        let screen = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        return NoteAim.topLeft(screen)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        let point = global(event)
        if aim.pickMode(at: point) { return }
        aim.press(at: point)
    }

    override func mouseDragged(with event: NSEvent) {
        aim.dragged(to: global(event))
    }

    override func mouseUp(with event: NSEvent) {
        aim.released(at: global(event))
    }

    override func rightMouseDown(with event: NSEvent) {
        aim.cancel()
    }

    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > 2 else { return }
        aim.widen(event.scrollingDeltaY > 0 ? 1 : -1)
    }

    override func keyDown(with event: NSEvent) {
        if !aim.key(event) { super.keyDown(with: event) }
    }
}

private struct NoteAimOverlay: View {
    let aim: NoteAim
    let screenOrigin: CGPoint
    let screenSize: CGSize

    private var onThisScreen: Bool {
        CGRect(origin: screenOrigin, size: screenSize).contains(aim.pointer)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.001)
            if let drag = aim.drag {
                let local = drag.offsetBy(dx: -screenOrigin.x, dy: -screenOrigin.y)
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: screenSize))
                    path.addRect(local)
                }
                .fill(Color.black.opacity(0.32), style: FillStyle(eoFill: true))
                Rectangle()
                    .strokeBorder(Palette.accent, lineWidth: 2)
                    .frame(width: local.width, height: local.height)
                    .offset(x: local.minX, y: local.minY)
            } else if let rect = aim.highlight {
                let local = rect.offsetBy(dx: -screenOrigin.x, dy: -screenOrigin.y)
                AimOutline()
                    .frame(width: local.width + 6, height: local.height + 6)
                    .offset(x: local.minX - 3, y: local.minY - 3)
                    .animation(Motion.snappy, value: local)
            }
            if let rect = aim.drag ?? aim.highlight, let label = aim.highlightLabel {
                let local = rect.offsetBy(dx: -screenOrigin.x, dy: -screenOrigin.y)
                AimChip(role: aim.drag == nil && aim.mode == .element && aim.chain.count > 1 ? "\(aim.level + 1)/\(aim.chain.count)" : nil, label: label)
                    .offset(x: max(4, local.minX - 3), y: local.minY > 32 ? local.minY - 28 : min(screenSize.height - 26, local.maxY + 6))
                    .animation(Motion.snappy, value: local)
            }
            if onThisScreen {
                NoteModeStrip(aim: aim, screenOrigin: screenOrigin)
                    .frame(width: screenSize.width)
                    .offset(y: 50)
            }
        }
        .frame(width: screenSize.width, height: screenSize.height, alignment: .topLeading)
        .ignoresSafeArea()
    }
}

private struct NoteModeStrip: View {
    let aim: NoteAim
    let screenOrigin: CGPoint

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(NoteAim.Mode.allCases, id: \.self) { mode in
                    HStack(spacing: 5) {
                        Text(mode.title)
                            .font(Typography.headline)
                        KeyHint(mode.key, emphasized: aim.mode == mode)
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .foregroundStyle(aim.mode == mode ? Palette.onInk : Palette.text)
                    .background(aim.mode == mode ? Palette.ink : Color.clear, in: .rect(cornerRadius: Radius.control, style: .continuous))
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { aim.modeFrames[mode] = $0.offsetBy(dx: screenOrigin.x, dy: screenOrigin.y) }
                }
            }
            .padding(2)
            .background(Palette.raised, in: .rect(cornerRadius: Radius.control + 2, style: .continuous))
            Text(aim.mode.hint)
                .font(Typography.callout)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
            HStack(spacing: 4) {
                if aim.mode != .region {
                    KeyHint("↩")
                    Text("capture").font(Typography.caption).foregroundStyle(Palette.textTertiary)
                }
                KeyHint("⇥")
                Text("mode").font(Typography.caption).foregroundStyle(Palette.textTertiary)
                KeyHint("Space")
                Text(aim.adding ? "back to note" : "just write").font(Typography.caption).foregroundStyle(Palette.textTertiary)
            }
            HStack(spacing: 5) {
                Text("Cancel").font(Typography.headline).foregroundStyle(Palette.text)
                KeyHint("esc")
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(Palette.fillRaised, in: .rect(cornerRadius: Radius.control, style: .continuous))
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { aim.cancelFrame = $0.offsetBy(dx: screenOrigin.x, dy: screenOrigin.y) }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Cancel")
            .accessibilityAction { aim.cancel() }
        }
        .padding(.leading, 6)
        .padding(.trailing, 12)
        .frame(height: 38)
        .background(Palette.hud, in: .rect(cornerRadius: Radius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .fixedSize()
        .frame(maxWidth: .infinity)
    }
}
