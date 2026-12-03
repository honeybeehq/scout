import AppKit
import Carbon.HIToolbox

final class CanvasSurface: NSView, NSTextFieldDelegate {
    let model: CanvasModel
    var origin: CGPoint
    var zoom: CGFloat = 1
    var showsGrid = false
    var onPan: ((CGSize) -> Void)?
    var onZoom: ((CGFloat, CGPoint) -> Void)?
    var onModifiers: ((NSEvent.ModifierFlags) -> Void)?
    var onFirstPaint: (() -> Void)?

    private var textField: NSTextField?
    private var spaceHeld = false
    private var panning: CGPoint?
    private var drawing = false
    private var tracking: NSTrackingArea?

    init(model: CanvasModel, origin: CGPoint, frame: CGRect) {
        self.model = model
        self.origin = origin
        super.init(frame: frame)
        wantsLayer = true
        layer?.drawsAsynchronously = false
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    nonisolated override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isOpaque: Bool { false }

    func toGlobal(_ local: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + local.x / zoom, y: origin.y + local.y / zoom)
    }

    func toLocal(_ global: CGPoint) -> CGPoint {
        CGPoint(x: (global.x - origin.x) * zoom, y: (global.y - origin.y) * zoom)
    }

    func localRect(_ global: CGRect) -> CGRect {
        let o = toLocal(global.origin)
        return CGRect(x: o.x, y: o.y, width: global.width * zoom, height: global.height * zoom)
    }

    var globalBounds: CGRect {
        CGRect(origin: origin, size: CGSize(width: bounds.width / zoom, height: bounds.height / zoom))
    }

    func invalidate(_ global: CGRect?) {
        guard let global else {
            needsDisplay = true
            return
        }
        let local = localRect(global).intersection(bounds)
        if !local.isNull { setNeedsDisplay(local) }
    }

    private var painted = false

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        if showsGrid { drawGrid(in: context, dirty: dirtyRect) }
        context.saveGState()
        context.scaleBy(x: zoom, y: zoom)
        context.translateBy(x: -origin.x, y: -origin.y)
        let visible = CGRect(x: origin.x + dirtyRect.minX / zoom, y: origin.y + dirtyRect.minY / zoom, width: dirtyRect.width / zoom, height: dirtyRect.height / zoom)
        if model.kind == .screen, let target = model.hovered, let frame = target.frame?.cgRect, model.tool.snapsToElements, frame.intersects(visible) {
            CanvasRenderer.drawElementHint(frame, in: context)
        }
        let shown = model.items.filter { model.bounds(of: $0).insetBy(dx: -20, dy: -20).intersects(visible) }
        CanvasRenderer.draw(shown, in: context, selection: model.selection, editing: model.editingID)
        if let live = model.live {
            CanvasRenderer.draw(live, in: context)
        }
        context.restoreGState()
        if !painted, model.live != nil {
            painted = true
            onFirstPaint?()
        }
    }

    func resetFirstPaint() {
        painted = false
    }

    private func drawGrid(in context: CGContext, dirty: CGRect) {
        let spacing: CGFloat = 24 * zoom
        guard spacing >= 6 else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        context.setFillColor((dark ? NSColor.white.withAlphaComponent(0.09) : NSColor.black.withAlphaComponent(0.11)).cgColor)
        let startX = (floor((origin.x * zoom + dirty.minX) / spacing) * spacing) - origin.x * zoom
        let startY = (floor((origin.y * zoom + dirty.minY) / spacing) * spacing) - origin.y * zoom
        var y = startY
        while y <= dirty.maxY {
            var x = startX
            while x <= dirty.maxX {
                context.fillEllipse(in: CGRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8))
                x += spacing
            }
            y += spacing
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func cursorUpdate(with event: NSEvent) {
        cursor.set()
    }

    override func mouseEntered(with event: NSEvent) {
        cursor.set()
    }

    override func mouseExited(with event: NSEvent) {
        model.clearHover()
    }

    var cursor: NSCursor {
        if spaceHeld { return panning == nil ? .openHand : .closedHand }
        return CanvasCursors.cursor(for: model.tool, ink: model.ink)
    }

    override func mouseMoved(with event: NSEvent) {
        cursor.set()
        model.pointerMoved(to: toGlobal(convert(event.locationInWindow, from: nil)))
    }

    override func mouseDown(with event: NSEvent) {
        if let window, !window.isKeyWindow, window.canBecomeKey { window.makeKey() }
        window?.makeFirstResponder(self)
        let local = convert(event.locationInWindow, from: nil)
        if spaceHeld || (model.kind == .board && event.modifierFlags.contains(.option) && model.tool == .select) {
            panning = local
            cursor.set()
            return
        }
        drawing = true
        model.pressedAt = event.timestamp
        model.begin(at: toGlobal(local), pressure: Self.pressure(of: event), shift: event.modifierFlags.contains(.shift), clickCount: event.clickCount)
    }

    override func mouseDragged(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        if let panning {
            onPan?(CGSize(width: (local.x - panning.x) / zoom, height: (local.y - panning.y) / zoom))
            self.panning = local
            return
        }
        guard drawing else { return }
        model.extend(to: toGlobal(local), pressure: Self.pressure(of: event), shift: event.modifierFlags.contains(.shift))
    }

    override func mouseUp(with event: NSEvent) {
        if panning != nil {
            panning = nil
            cursor.set()
            return
        }
        guard drawing else { return }
        drawing = false
        model.end(at: toGlobal(convert(event.locationInWindow, from: nil)), shift: event.modifierFlags.contains(.shift))
        model.finishedGesture()
        cursor.set()
    }

    override func tabletPoint(with event: NSEvent) {
        if drawing { model.extend(to: toGlobal(convert(event.locationInWindow, from: nil)), pressure: Double(event.pressure), shift: event.modifierFlags.contains(.shift)) }
    }

    static func pressure(of event: NSEvent) -> Double {
        guard event.subtype == .tabletPoint else { return 1 }
        return Double(max(0.05, min(1, event.pressure)))
    }

    override func rightMouseDown(with event: NSEvent) {
        let point = toGlobal(convert(event.locationInWindow, from: nil))
        guard model.topItem(at: point) != nil else { return }
        model.tool = .select
        model.begin(at: point, pressure: 1, shift: false, clickCount: 1)
        model.end(at: point, shift: false)
    }

    override func scrollWheel(with event: NSEvent) {
        guard model.kind == .board else { return }
        if event.modifierFlags.contains(.command) {
            let factor = 1 + event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)
            onZoom?(factor, convert(event.locationInWindow, from: nil))
            return
        }
        onPan?(CGSize(width: event.scrollingDeltaX / zoom, height: event.scrollingDeltaY / zoom))
    }

    override func magnify(with event: NSEvent) {
        guard model.kind == .board else { return }
        onZoom?(1 + event.magnification, convert(event.locationInWindow, from: nil))
    }

    override func flagsChanged(with event: NSEvent) {
        onModifiers?(event.modifierFlags.intersection(.deviceIndependentFlagsMask))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        return handleCommand(event)
    }

    private func handleCommand(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags.contains(.command) else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        switch (key, flags.contains(.shift)) {
        case ("z", false): model.undo()
        case ("z", true): model.redo()
        case ("y", false): model.redo()
        case ("c", false): model.onCommand?(.copy)
        case ("a", false): model.selectAll()
        default:
            if Int(event.keyCode) == kVK_Delete { model.onCommand?(.clear) } else if Int(event.keyCode) == kVK_Return { model.onCommand?(.send) } else { return false }
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if handleCommand(event) { return }
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        let code = Int(event.keyCode)
        switch code {
        case kVK_Escape:
            if !model.clearSelection() { model.onCommand?(.leave) }
            return
        case kVK_Return, kVK_ANSI_KeypadEnter:
            model.onCommand?(.send)
            return
        case kVK_Delete, kVK_ForwardDelete:
            let pointer = window.map { toGlobal(convert($0.mouseLocationOutsideOfEventStream, from: nil)) }
            model.deleteMark(near: pointer)
            return
        case kVK_Tab:
            if model.kind == .screen { model.onCommand?(.passThrough) }
            return
        case kVK_Space:
            if model.kind == .board, !event.isARepeat {
                spaceHeld = true
                cursor.set()
            }
            return
        case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let delta: CGSize = switch code {
            case kVK_LeftArrow: CGSize(width: -step, height: 0)
            case kVK_RightArrow: CGSize(width: step, height: 0)
            case kVK_UpArrow: CGSize(width: 0, height: -step)
            default: CGSize(width: 0, height: step)
            }
            model.nudge(delta)
            return
        default:
            break
        }
        guard flags.isEmpty, let characters = event.charactersIgnoringModifiers?.lowercased(), !characters.isEmpty else { return }
        if let digit = Int(characters), (1...CanvasInk.all.count).contains(digit) {
            model.setInk(digit - 1)
            cursor.set()
            return
        }
        switch characters {
        case "?", "/": model.onCommand?(.help)
        case "[": model.setWidthStep(model.widthStep - 1)
        case "]": model.setWidthStep(model.widthStep + 1)
        default:
            guard let tool = CanvasTool.forKey(characters) else { return }
            model.toolKeyDown(characters, tool: tool, isRepeat: event.isARepeat, at: event.timestamp)
            cursor.set()
        }
    }

    override func keyUp(with event: NSEvent) {
        if Int(event.keyCode) == kVK_Space {
            spaceHeld = false
            panning = nil
            cursor.set()
            return
        }
        guard let characters = event.charactersIgnoringModifiers?.lowercased(), CanvasTool.forKey(characters) != nil else { return }
        model.toolKeyUp(characters, at: event.timestamp)
        cursor.set()
    }

    func showTextField(for item: CanvasItem?) {
        guard let item else {
            textField?.removeFromSuperview()
            textField = nil
            window?.makeFirstResponder(self)
            return
        }
        guard globalBounds.contains(item.start) else { return }
        let field = textField ?? NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: CanvasRenderer.labelFont.pointSize * zoom, weight: .semibold)
        let ink = NSColor(hex: item.ink)
        field.textColor = CanvasRenderer.labelText(on: ink)
        field.wantsLayer = true
        field.layer?.backgroundColor = ink.cgColor
        field.layer?.cornerRadius = 6 * zoom
        field.layer?.borderWidth = ink.luminance > 0.9 ? 1 : 0
        field.layer?.borderColor = NSColor.black.withAlphaComponent(0.18).cgColor
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.stringValue = item.text ?? ""
        field.delegate = self
        field.placeholderAttributedString = NSAttributedString(string: "Type a label", attributes: [.font: field.font as Any, .foregroundColor: CanvasRenderer.labelText(on: ink).withAlphaComponent(0.6)])
        textField = field
        if field.superview !== self { addSubview(field) }
        layoutTextField(for: item)
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectedRange = NSRange(location: field.stringValue.count, length: 0)
    }

    private func layoutTextField(for item: CanvasItem) {
        guard let field = textField else { return }
        let text = field.stringValue.isEmpty ? "Type a label" : field.stringValue
        let size = CanvasRenderer.labelSize(text)
        let local = toLocal(item.start)
        let pad = CanvasRenderer.labelPadding
        field.frame = CGRect(x: local.x + (pad.width - 2) * zoom, y: local.y + (pad.height - 1) * zoom, width: (size.width - pad.width * 2 + 8) * zoom, height: (size.height - pad.height * 2 + 2) * zoom)
        needsDisplay = true
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = textField else { return }
        model.updateText(field.stringValue)
        if let item = model.editingItem { layoutTextField(for: item) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)):
            model.updateText(textField?.stringValue ?? "")
            model.finishText()
            return true
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            textView.insertText("\n", replacementRange: textView.selectedRange())
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard model.editingID != nil, textField != nil else { return }
        model.updateText(textField?.stringValue ?? "")
        model.finishText()
    }
}

enum CanvasCursors {
    private static var cache: [String: NSCursor] = [:]

    static func cursor(for tool: CanvasTool, ink: CanvasInk) -> NSCursor {
        switch tool {
        case .select: return .arrow
        case .text: return .iBeam
        case .arrow, .box, .ellipse: return .crosshair
        case .pen, .highlighter, .eraser:
            let key = "\(tool.rawValue)-\(ink.hex)"
            if let cached = cache[key] { return cached }
            let cursor = make(tool: tool, ink: ink)
            cache[key] = cursor
            return cursor
        }
    }

    private static func make(tool: CanvasTool, ink: CanvasInk) -> NSCursor {
        let size: CGFloat = tool == .eraser ? 22 : (tool == .highlighter ? 20 : 12)
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let inset = rect.insetBy(dx: 1.5, dy: 1.5)
            switch tool {
            case .eraser:
                NSColor.white.withAlphaComponent(0.6).setFill()
                NSBezierPath(ovalIn: inset).fill()
                NSColor.black.withAlphaComponent(0.75).setStroke()
                let path = NSBezierPath(ovalIn: inset)
                path.lineWidth = 1.5
                path.stroke()
            case .highlighter:
                ink.color.withAlphaComponent(0.45).setFill()
                NSBezierPath(roundedRect: CGRect(x: rect.midX - 4, y: inset.minY, width: 8, height: inset.height), xRadius: 2, yRadius: 2).fill()
                NSColor.black.withAlphaComponent(0.55).setStroke()
                let path = NSBezierPath(roundedRect: CGRect(x: rect.midX - 4, y: inset.minY, width: 8, height: inset.height), xRadius: 2, yRadius: 2)
                path.lineWidth = 1
                path.stroke()
            default:
                NSColor.white.setFill()
                NSBezierPath(ovalIn: inset).fill()
                ink.color.setFill()
                NSBezierPath(ovalIn: inset.insetBy(dx: 1.5, dy: 1.5)).fill()
            }
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: size / 2, y: size / 2))
    }
}
