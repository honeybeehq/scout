import AppKit
import ScoutCore

nonisolated enum CanvasTool: String, Codable, CaseIterable, Sendable {
    case pen
    case highlighter
    case arrow
    case box
    case ellipse
    case text
    case select
    case eraser

    var key: String {
        switch self {
        case .pen: "P"
        case .highlighter: "H"
        case .arrow: "A"
        case .box: "R"
        case .ellipse: "O"
        case .text: "T"
        case .select: "V"
        case .eraser: "E"
        }
    }

    var title: String {
        switch self {
        case .pen: "Pen"
        case .highlighter: "Highlight"
        case .arrow: "Arrow"
        case .box: "Box"
        case .ellipse: "Ellipse"
        case .text: "Text"
        case .select: "Select"
        case .eraser: "Eraser"
        }
    }

    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .highlighter: "highlighter"
        case .arrow: "arrow.up.right"
        case .box: "rectangle"
        case .ellipse: "circle"
        case .text: "textformat"
        case .select: "cursorarrow"
        case .eraser: "eraser"
        }
    }

    var snapsToElements: Bool {
        switch self {
        case .arrow, .box, .ellipse, .text: true
        default: false
        }
    }

    static func forKey(_ characters: String) -> CanvasTool? {
        allCases.first { $0.key.lowercased() == characters.lowercased() }
    }
}

nonisolated struct CanvasInk: Codable, Hashable, Sendable {
    var name: String
    var hex: String

    static let all: [CanvasInk] = [
        CanvasInk(name: "Red", hex: "#E0245E"),
        CanvasInk(name: "Amber", hex: "#FFB224"),
        CanvasInk(name: "Green", hex: "#2FC46B"),
        CanvasInk(name: "Blue", hex: "#2F7BFF"),
        CanvasInk(name: "Violet", hex: "#A35CFF"),
        CanvasInk(name: "Black", hex: "#111113"),
        CanvasInk(name: "White", hex: "#FFFFFF"),
    ]

    var color: NSColor { NSColor(hex: hex) }
    var isLight: Bool { color.luminance > 0.6 }
}

nonisolated struct CanvasPoint: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
    var p: Double

    init(_ point: CGPoint, pressure: Double = 1) {
        x = point.x
        y = point.y
        p = pressure
    }

    var cg: CGPoint { CGPoint(x: x, y: y) }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        x = try container.decode(Double.self)
        y = try container.decode(Double.self)
        p = (try? container.decode(Double.self)) ?? 1
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode((x * 10).rounded() / 10)
        try container.encode((y * 10).rounded() / 10)
        try container.encode((p * 100).rounded() / 100)
    }
}

nonisolated struct CanvasItem: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var tool: CanvasTool
    var points: [CanvasPoint]
    var ink: String
    var width: Double
    var text: String?
    var target: Target?
    var createdAt: Date
    var unresolved: Bool?

    var isExportable: Bool {
        guard unresolved != true else { return false }
        switch tool {
        case .box, .ellipse, .arrow: return hypot(rect.width, rect.height) >= 4
        case .text: return !(text ?? "").isEmpty
        default: return !points.isEmpty
        }
    }

    var start: CGPoint { points.first?.cg ?? .zero }
    var end: CGPoint { points.last?.cg ?? .zero }

    var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    var bounds: CGRect {
        switch tool {
        case .text:
            return CanvasRenderer.labelFrame(for: self)
        default:
            let xs = points.map(\.x)
            let ys = points.map(\.y)
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .zero }
            let pad = width * (tool == .arrow ? 3 : 1)
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -pad, dy: -pad)
        }
    }

    func translated(by delta: CGSize) -> CanvasItem {
        var moved = self
        moved.points = points.map { CanvasPoint(CGPoint(x: $0.x + delta.width, y: $0.y + delta.height), pressure: $0.p) }
        return moved
    }

    func hit(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        switch tool {
        case .text:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        case .box:
            let outer = rect.insetBy(dx: -tolerance, dy: -tolerance)
            let inner = rect.insetBy(dx: tolerance, dy: tolerance)
            return outer.contains(point) && (inner.isNull || !inner.contains(point))
        case .ellipse:
            let r = rect
            guard r.width > 0, r.height > 0 else { return false }
            let nx = (point.x - r.midX) / (r.width / 2)
            let ny = (point.y - r.midY) / (r.height / 2)
            let d = sqrt(nx * nx + ny * ny)
            return abs(d - 1) * min(r.width, r.height) / 2 <= tolerance
        case .arrow:
            return CanvasGeometry.distance(from: point, toSegment: start, end) <= tolerance + width
        default:
            let reach = tolerance + width / 2
            for (a, b) in zip(points, points.dropFirst()) where CanvasGeometry.distance(from: point, toSegment: a.cg, b.cg) <= reach {
                return true
            }
            return points.count == 1 && hypot(points[0].x - point.x, points[0].y - point.y) <= reach
        }
    }
}

nonisolated enum CanvasKind: String, Codable, Sendable {
    case screen
    case board
}

nonisolated struct CanvasDocument: Codable, Hashable, Sendable {
    var id: String
    var kind: CanvasKind
    var items: [CanvasItem]
    var updatedAt: Date
    var context: AppContext?
    var stashed: [CanvasItem]?

    static func empty(_ kind: CanvasKind) -> CanvasDocument {
        CanvasDocument(id: UUID().uuidString.lowercased(), kind: kind, items: [], updatedAt: Date(), context: nil, stashed: nil)
    }
}

struct CanvasHistory {
    private(set) var undoStack: [[CanvasItem]] = []
    private(set) var redoStack: [[CanvasItem]] = []

    mutating func record(_ items: [CanvasItem]) {
        undoStack.append(items)
        if undoStack.count > 200 { undoStack.removeFirst() }
        redoStack = []
    }

    mutating func undo(from current: [CanvasItem]) -> [CanvasItem]? {
        guard let previous = undoStack.popLast() else { return nil }
        redoStack.append(current)
        return previous
    }

    mutating func redo(from current: [CanvasItem]) -> [CanvasItem]? {
        guard let next = redoStack.popLast() else { return nil }
        undoStack.append(current)
        return next
    }

    mutating func replace(_ old: CanvasItem, with new: CanvasItem?) {
        func swap(_ stack: [[CanvasItem]]) -> [[CanvasItem]] {
            stack.map { snapshot in snapshot.contains { $0.id == old.id } ? snapshot.compactMap { $0.id == old.id && $0 == old ? new : $0 } : snapshot }
        }
        undoStack = swap(undoStack)
        redoStack = swap(redoStack)
    }

    mutating func settle(_ id: String, _ resolve: (CanvasItem) -> CanvasItem?) {
        func fix(_ stack: [[CanvasItem]]) -> [[CanvasItem]] {
            stack.map { snapshot in snapshot.contains { $0.id == id } ? snapshot.compactMap { $0.id == id && $0.unresolved == true ? resolve($0) : $0 } : snapshot }
        }
        undoStack = fix(undoStack)
        redoStack = fix(redoStack)
    }

    mutating func appendToAll(_ items: [CanvasItem]) {
        guard !items.isEmpty else { return }
        undoStack = undoStack.map { $0 + items }
        redoStack = redoStack.map { $0 + items }
    }

    mutating func forget(_ delivered: Set<CanvasItem>) {
        let ids = Set(delivered.map(\.id))
        undoStack = undoStack.map { snapshot in snapshot.contains { ids.contains($0.id) } ? snapshot.filter { !(ids.contains($0.id) && delivered.contains($0)) } : snapshot }
        redoStack = redoStack.map { snapshot in snapshot.contains { ids.contains($0.id) } ? snapshot.filter { !(ids.contains($0.id) && delivered.contains($0)) } : snapshot }
    }

    mutating func reset() {
        undoStack = []
        redoStack = []
    }
}

nonisolated enum CanvasGeometry {
    static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let length = dx * dx + dy * dy
        guard length > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    static func constrained(_ end: CGPoint, from start: CGPoint, square: Bool) -> CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        if square {
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
        }
        let angle = atan2(dy, dx)
        let step = CGFloat.pi / 4
        let snapped = (angle / step).rounded() * step
        let length = hypot(dx, dy)
        return CGPoint(x: start.x + cos(snapped) * length, y: start.y + sin(snapped) * length)
    }

    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        guard !i.isNull else { return 0 }
        let union = a.width * a.height + b.width * b.height - i.width * i.height
        return union > 0 ? i.width * i.height / union : 0
    }

    static func borderPoint(of rect: CGRect, toward from: CGPoint, through pointer: CGPoint) -> CGPoint {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let dx = from.x - center.x
        let dy = from.y - center.y
        guard dx != 0 || dy != 0, !rect.contains(from) else { return pointer }
        let sx = dx == 0 ? CGFloat.infinity : (rect.width / 2) / abs(dx)
        let sy = dy == 0 ? CGFloat.infinity : (rect.height / 2) / abs(dy)
        let s = min(sx, sy)
        return CGPoint(x: center.x + dx * s, y: center.y + dy * s)
    }

    static func smoothed(_ points: [CanvasPoint]) -> [CanvasPoint] {
        guard points.count > 2 else { return points }
        var out: [CanvasPoint] = [points[0]]
        for i in 1..<(points.count - 1) {
            let a = points[i - 1], b = points[i], c = points[i + 1]
            out.append(CanvasPoint(CGPoint(x: (a.x + 2 * b.x + c.x) / 4, y: (a.y + 2 * b.y + c.y) / 4), pressure: (a.p + 2 * b.p + c.p) / 4))
        }
        out.append(points[points.count - 1])
        return out
    }

    static func simplified(_ points: [CanvasPoint], minimumGap: CGFloat = 0.75) -> [CanvasPoint] {
        guard var last = points.first else { return points }
        var out = [last]
        for point in points.dropFirst() where hypot(point.x - last.x, point.y - last.y) >= minimumGap {
            out.append(point)
            last = point
        }
        if let final = points.last, out.last != final { out.append(final) }
        return out
    }
}

nonisolated extension NSColor {
    convenience init(hex: String) {
        let value = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0xFF4A2E
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    var relativeLuminance: CGFloat {
        guard let rgb = usingColorSpace(.sRGB) else { return 0 }
        func linear(_ c: CGFloat) -> CGFloat { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }

    var luminance: CGFloat {
        guard let rgb = usingColorSpace(.sRGB) else { return 0 }
        return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
    }
}
