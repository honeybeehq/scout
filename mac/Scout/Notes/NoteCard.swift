import AppKit
import ScoutCore
import SwiftUI

final class NoteCardPanel: NSPanel {
    var topEdge: CGFloat?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var frame = frameRect
        let growing = topEdge != nil && isVisible
        if let topEdge { frame.origin.y = topEdge - frame.height }
        let basis = growing ? self.frame : frame
        let home = NSScreen.screens.max { a, b in
            let x = a.frame.intersection(basis), y = b.frame.intersection(basis)
            return x.width * x.height < y.width * y.height
        }
        if let home, home.frame.intersects(basis) {
            let visible = home.visibleFrame
            frame.origin.x = min(max(frame.minX, visible.minX + 8), max(visible.minX + 8, visible.maxX - frame.width - 8))
            if frame.minY < visible.minY + 8 { frame.origin.y = visible.minY + 8 }
            if frame.maxY > visible.maxY - 8 { frame.origin.y = max(visible.minY + 8, visible.maxY - 8 - frame.height) }
        }
        super.setFrame(frame, display: flag)
    }
}

final class NoteCardController {
    static let width: CGFloat = 460

    var width: CGFloat { Self.width * (notes?.uiScale() ?? 1) }

    private var panel: NoteCardPanel?
    private var monitor: Any?
    weak var notes: WrittenFeedback?

    var isOpen: Bool { panel?.isVisible == true }
    var frame: CGRect? { panel?.frame }
    var isKey: Bool { panel?.isKeyWindow == true }

    func render() -> NSBitmapImageRep? {
        guard let view = panel?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    var contentSize: CGSize { panel?.contentViewController?.view.fittingSize ?? .zero }

    func moveTopLeft(to point: CGPoint) {
        guard let panel else { return }
        panel.topEdge = nil
        panel.setFrame(CGRect(x: point.x, y: point.y - panel.frame.height, width: panel.frame.width, height: panel.frame.height), display: true)
        panel.topEdge = panel.frame.maxY
    }

    func prepare(_ notes: WrittenFeedback) {
        self.notes = notes
        guard panel == nil else { return }
        let panel = NoteCardPanel(contentRect: CGRect(x: -10_000, y: -10_000, width: Self.width, height: 160), styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovableByWindowBackground = true
        panel.sharingType = SimulationMode.panelSharing
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let controller = NSHostingController(rootView: NoteCardView().environment(notes))
        controller.sizingOptions = [.preferredContentSize]
        panel.contentViewController = controller
        self.panel = panel
    }

    func show(anchor: NoteAnchor) {
        guard let panel, let notes else { return }
        let width = self.width
        let size = panel.contentViewController?.view.fittingSize ?? CGSize(width: width, height: 160)
        let height = max(size.height, 120)
        let origin = Self.place(anchor: anchor, width: width, height: height)
        panel.topEdge = nil
        panel.setFrame(CGRect(x: origin.x, y: origin.y, width: width, height: height), display: false)
        panel.topEdge = origin.y + height
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        panel.makeKey()
        listen()
        notes.focusToken += 1
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isKeyWindow else { return }
            if panel.firstResponder is NSTextView {
                self.caretToEnd()
            } else {
                self.notes?.focusToken += 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80)) { [weak self] in self?.caretToEnd() }
        }
    }

    private func caretToEnd() {
        guard let editor = panel?.firstResponder as? NSTextView else { return }
        let length = (editor.string as NSString).length
        let selected = editor.selectedRange()
        guard length > 0, selected.location == 0, selected.length == length else { return }
        editor.setSelectedRange(NSRange(location: length, length: 0))
    }

    var selection: [Int] {
        guard let editor = panel?.firstResponder as? NSTextView else { return [] }
        let range = editor.selectedRange()
        return [range.location, range.length, (editor.string as NSString).length]
    }

    func refocus() {
        guard let panel, panel.isVisible else { return }
        panel.makeKey()
        notes?.focusToken += 1
    }

    func setAboveAim(_ above: Bool) {
        panel?.level = above ? NSWindow.Level(rawValue: NoteAim.level.rawValue + 1) : .floating
    }

    func hide() {
        stopListening()
        panel?.orderOut(nil)
    }

    static func place(anchor: NoteAnchor, width: CGFloat = NoteCardController.width, height: CGFloat) -> CGPoint {
        let primary = NoteAim.primaryHeight
        let gap: CGFloat = 12
        switch anchor {
        case .mark(let rect, let window):
            let cocoaMark = CGRect(x: rect.minX, y: primary - rect.maxY, width: rect.width, height: rect.height)
            let screen = NSScreen.screens.first { $0.frame.intersects(cocoaMark) } ?? NSScreen.main
            let visible = screen?.visibleFrame ?? .zero
            var bounds = visible
            if let window {
                let cocoaWindow = CGRect(x: window.minX, y: primary - window.maxY, width: window.width, height: window.height)
                let inside = cocoaWindow.intersection(visible)
                if inside.width >= width + 16, inside.height >= height + 16 { bounds = inside }
            }
            var x = cocoaMark.minX
            var y = cocoaMark.minY - gap - height
            if y < bounds.minY + 8 { y = cocoaMark.maxY + gap }
            if y + height > bounds.maxY - 8 { y = bounds.minY + 48 }
            x = min(max(x, bounds.minX + 8), bounds.maxX - width - 8)
            y = min(max(y, bounds.minY + 8), bounds.maxY - height - 8)
            return CGPoint(x: x, y: y)
        case .window(let rect):
            let cocoa = CGRect(x: rect.minX, y: primary - rect.maxY, width: rect.width, height: rect.height)
            let screen = NSScreen.screens.first { $0.frame.intersects(cocoa) } ?? NSScreen.main
            let visible = screen?.visibleFrame ?? .zero
            let bounds = cocoa.intersection(visible).isEmpty ? visible : cocoa.intersection(visible)
            let x = min(max(bounds.midX - width / 2, visible.minX + 8), visible.maxX - width - 8)
            let y = min(max(bounds.minY + 48, visible.minY + 8), visible.maxY - height - 8)
            return CGPoint(x: x, y: y)
        case .pointer(let point):
            let screen = NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main
            let visible = screen?.visibleFrame ?? .zero
            let x = min(max(point.x - width / 2, visible.minX + 8), visible.maxX - width - 8)
            let y = min(max(point.y - height - 24, visible.minY + 8), visible.maxY - height - 8)
            return CGPoint(x: x, y: y)
        }
    }

    func snapshot() -> NSBitmapImageRep? {
        if let panel, panel.isVisible, let image = SnapshotMode.windowImage(CGWindowID(panel.windowNumber)) {
            return NSBitmapImageRep(cgImage: image)
        }
        guard let view = panel?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    var windowState: [String: Any] {
        guard let panel else { return ["panel": "none"] }
        return [
            "visible": panel.isVisible,
            "frame": [panel.frame.minX, panel.frame.minY, panel.frame.width, panel.frame.height],
            "key": panel.isKeyWindow,
            "onActiveSpace": panel.isOnActiveSpace,
            "level": panel.level.rawValue,
            "firstResponder": panel.firstResponder.map { String(describing: type(of: $0)) } ?? "",
        ]
    }

    func post(_ key: PickerKey) {
        guard let panel else { return }
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: key.modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, characters: key.characters, charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code)
        if let event { NSApp.postEvent(event, atStart: false) }
    }

    private func listen() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, let notes = self.notes, event.window === panel || event.windowNumber == panel.windowNumber else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if notes.immediateShortcut().matches(event) {
                notes.send(immediate: true)
                return nil
            }
            switch Int(event.keyCode) {
            case 53:
                notes.close()
                return nil
            case 36, 76:
                if flags.contains(.shift) || flags.contains(.option) { return event }
                notes.send(immediate: false)
                return nil
            case 9 where flags.contains(.command):
                return notes.pasteImages() ? nil : event
            case 51 where flags.contains(.command) && notes.text.isEmpty:
                notes.removeLastCapture()
                return nil
            default:
                return event
            }
        }
    }

    private func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

enum NoteAnchor {
    case mark(CGRect, window: CGRect?)
    case window(CGRect)
    case pointer(CGPoint)
}

struct NoteCardView: View {
    @Environment(WrittenFeedback.self) private var notes
    @FocusState private var fieldFocused: Bool

    var body: some View {
        @Bindable var notes = notes
        VStack(alignment: .leading, spacing: 0) {
            if !notes.captures.isEmpty || notes.capturing {
                captures
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
            }
            TextField("", text: $notes.text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(Palette.text)
                .lineLimit(1...6)
                .focused($fieldFocused)
                .disabled(notes.isSending)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .overlay(alignment: .topLeading) {
                    if notes.text.isEmpty {
                        Text(notes.captures.isEmpty ? "What should change? One line is enough" : "What's wrong here? One line is enough")
                            .font(.system(size: 15))
                            .foregroundStyle(Palette.textTertiary)
                            .lineLimit(1)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(notes.captures.isEmpty ? "What should change?" : "What's wrong here?")
            if let problem = notes.problem {
                problemLine(problem)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            footer
        }
        .frame(width: NoteCardController.width, alignment: .topLeading)
        .background(Palette.hud, in: .rect(cornerRadius: Radius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1).allowsHitTesting(false))
        .clipShape(.rect(cornerRadius: Radius.panel, style: .continuous))
        .fixedSize(horizontal: false, vertical: true)
        .scaled(by: notes.uiScale())
        .onChange(of: notes.focusToken, initial: true) { fieldFocused = true }
    }

    private var captures: some View {
        HStack(alignment: .center, spacing: 8) {
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        let order = notes.orderedIDs()
                        ForEach(Array(order.enumerated()), id: \.element) { index, id in
                            if let capture = notes.captures.first(where: { $0.id == id }) {
                                NoteThumb(capture: capture, number: index + 1, image: notes.thumbnail(capture)) {
                                    notes.remove(capture)
                                }
                                .id(id)
                            } else {
                                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                    .fill(Palette.fillRaised)
                                    .frame(width: 64, height: 42)
                                    .overlay(ProgressView().controlSize(.small))
                                    .overlay(alignment: .bottomLeading) {
                                        Text("\(index + 1)")
                                            .font(.system(size: 9.5, weight: .heavy).monospacedDigit())
                                            .foregroundStyle(Palette.onAccent)
                                            .frame(width: 15, height: 15)
                                            .background(Palette.accent, in: .rect(cornerRadius: 3, style: .continuous))
                                            .padding(3)
                                    }
                                    .id(id)
                            }
                        }
                        if notes.capturing, order.allSatisfy({ id in notes.captures.contains { $0.id == id } }) {
                            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                                .fill(Palette.fillRaised)
                                .frame(width: 64, height: 42)
                                .overlay(ProgressView().controlSize(.small))
                                .id("capturing")
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.trailing, 6)
                }
                .scrollClipDisabled(false)
                .frame(maxWidth: 4 * 72 + 6)
                .fixedSize(horizontal: true, vertical: false)
                .onChange(of: notes.captures.count) { reader.scrollTo(notes.capturing ? "capturing" : notes.captures.last?.id, anchor: .trailing) }
                .onChange(of: notes.capturing) { reader.scrollTo(notes.capturing ? "capturing" : notes.captures.last?.id, anchor: .trailing) }
            }
            if !notes.aim.isActive {
                Button { notes.addCapture() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 30, height: 42)
                }
                .buttonStyle(QuietButtonStyle())
                .help("Add a capture (\(notes.shortcut.label))")
                .accessibilityLabel("Add a capture")
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 3) {
                if let proof = notes.proofLine {
                    Text(proof)
                        .font(Typography.caption)
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let place = notes.placeLine {
                    Text(place)
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: 200, alignment: .trailing)
        }
    }

    private func problemLine(_ problem: NoteProblem) -> some View {
        HStack(spacing: 8) {
            StatusDot(tone: .caution)
            Text(problem.message)
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(2)
            Spacer(minLength: 4)
            if let action = problem.action {
                Button(action.title) { notes.perform(action) }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    private var footer: some View {
        HStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    hint(notes.immediateShortcut().label, "Immediate")
                    hint(notes.shortcut.label, notes.aim.isActive ? "Select" : "Capture")
                    if let draw = notes.drawShortcut() { hint(draw, "Draw") }
                }
                HStack(spacing: 12) {
                    hint(notes.shortcut.label, notes.aim.isActive ? "Select" : "Capture")
                    if let draw = notes.drawShortcut() { hint(draw, "Draw") }
                }
                HStack(spacing: 12) {
                    hint(notes.shortcut.label, notes.aim.isActive ? "Select" : "Capture")
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 6)
            CloseButton(probe: "note") { notes.close() }
            Button { notes.send(immediate: false) } label: {
                HStack(spacing: 6) {
                    Text(notes.queuedSend != nil ? "Sending…" : notes.basketIsOn() ? "Drop" : "Send…")
                    KeyHint("↩", emphasized: true)
                }
            }
            .buttonStyle(PrimaryButtonStyle(large: false))
            .disabled(notes.isEmpty && !notes.capturing)
            .fixedSize()
            .background { ScreenProbeAnchor(id: "note-send") }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 44)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            KeyHint(key)
            Text(label)
                .font(Typography.caption)
                .foregroundStyle(Palette.textTertiary)
                .lineLimit(1)
        }
        .fixedSize()
    }
}

private struct NoteThumb: View {
    let capture: NoteCapture
    let number: Int
    let image: NSImage?
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Palette.fillRaised
                }
            }
            .frame(width: 64, height: 42)
            .clipShape(.rect(cornerRadius: Radius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1).allowsHitTesting(false))
            .overlay(alignment: .bottomLeading) {
                Text("\(number)")
                    .font(.system(size: 9.5, weight: .heavy).monospacedDigit())
                    .foregroundStyle(Palette.onAccent)
                    .frame(width: 15, height: 15)
                    .background(Palette.accent, in: .rect(cornerRadius: 3, style: .continuous))
                    .padding(3)
            }
            if hovering {
                Button(action: remove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(Palette.onInk)
                        .frame(width: 16, height: 16)
                        .background(Palette.ink, in: Circle())
                        .frame(width: 28, height: 28, alignment: .topTrailing)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .offset(x: 5, y: -5)
                .accessibilityLabel("Remove capture \(number)")
            }
        }
        .onHover { hovering = $0 }
        .help(capture.title)
    }
}
