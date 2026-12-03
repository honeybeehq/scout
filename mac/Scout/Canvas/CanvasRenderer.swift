import AppKit
import CoreText

nonisolated enum CanvasRenderer {
    nonisolated(unsafe) static let labelFont = NSFont.systemFont(ofSize: 15, weight: .semibold)
    static let labelPadding = CGSize(width: 9, height: 5)

    static func draw(_ items: [CanvasItem], in context: CGContext, selection: Set<String> = [], editing: String? = nil) {
        for item in items where item.id != editing {
            draw(item, in: context)
        }
        for item in items where selection.contains(item.id) {
            drawSelection(item, in: context)
        }
    }

    static func draw(_ item: CanvasItem, in context: CGContext) {
        let color = NSColor(hex: item.ink)
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch item.tool {
        case .highlighter:
            drawHighlighter(item, color: color, in: context)
            return
        case .text:
            drawLabel(item, color: color, in: context)
            return
        default:
            break
        }
        context.setShadow(offset: CGSize(width: 0, height: 1), blur: 3, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        context.setLineWidth(item.width)
        switch item.tool {
        case .pen:
            drawInk(item, in: context)
        case .arrow:
            drawArrow(from: item.start, to: item.end, width: item.width, in: context)
        case .box:
            let r = item.rect
            guard r.width > 0 || r.height > 0 else { return }
            context.addPath(CGPath(roundedRect: r, cornerWidth: min(6, r.width / 2), cornerHeight: min(6, r.height / 2), transform: nil))
            context.strokePath()
        case .ellipse:
            context.strokeEllipse(in: item.rect)
        default:
            break
        }
    }

    private static func drawInk(_ item: CanvasItem, in context: CGContext) {
        let points = item.points
        guard let first = points.first else { return }
        if points.count == 1 {
            let r = item.width * first.p / 2 + 0.5
            context.fillEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: r * 2, height: r * 2))
            return
        }
        let varies = points.contains { abs($0.p - 1) > 0.02 }
        guard varies else {
            context.addPath(smoothPath(points.map(\.cg)))
            context.strokePath()
            return
        }
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setShadow(offset: .zero, blur: 0, color: nil)
        for (a, b) in zip(points, points.dropFirst()) {
            context.setLineWidth(max(0.8, item.width * (0.35 + 0.9 * (a.p + b.p) / 2)))
            context.move(to: a.cg)
            context.addLine(to: b.cg)
            context.strokePath()
        }
        context.endTransparencyLayer()
    }

    private static func drawHighlighter(_ item: CanvasItem, color: NSColor, in context: CGContext) {
        guard item.points.count > 0 else { return }
        context.setStrokeColor(color.withAlphaComponent(0.4).cgColor)
        context.setLineWidth(item.width)
        context.setLineCap(.butt)
        context.setLineJoin(.round)
        if item.points.count == 1 {
            context.addRect(CGRect(x: item.start.x - item.width / 4, y: item.start.y - item.width / 2, width: item.width / 2, height: item.width))
            context.setFillColor(color.withAlphaComponent(0.4).cgColor)
            context.fillPath()
            return
        }
        context.addPath(smoothPath(item.points.map(\.cg)))
        context.strokePath()
    }

    static func drawArrow(from start: CGPoint, to end: CGPoint, width: CGFloat, in context: CGContext) {
        let length = hypot(end.x - start.x, end.y - start.y)
        guard length > 0.5 else { return }
        let angle = atan2(end.y - start.y, end.x - start.x)
        let head = min(max(width * 4.2, 14), length * 0.6)
        let spread = CGFloat.pi / 7.2
        let back = CGPoint(x: end.x - cos(angle) * head * 0.82, y: end.y - sin(angle) * head * 0.82)
        context.move(to: start)
        context.addLine(to: back)
        context.strokePath()
        let left = CGPoint(x: end.x - cos(angle - spread) * head, y: end.y - sin(angle - spread) * head)
        let right = CGPoint(x: end.x - cos(angle + spread) * head, y: end.y - sin(angle + spread) * head)
        context.setLineWidth(max(1.5, width * 0.6))
        context.move(to: end)
        context.addLine(to: left)
        context.addQuadCurve(to: right, control: CGPoint(x: back.x + (end.x - back.x) * 0.15, y: back.y + (end.y - back.y) * 0.15))
        context.closePath()
        context.drawPath(using: .fillStroke)
    }

    static func labelText(on fill: NSColor) -> NSColor {
        let dark = NSColor(hex: "#0B0B0D")
        return contrast(.white, fill) >= contrast(dark, fill) ? .white : dark
    }

    static func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let la = a.relativeLuminance, lb = b.relativeLuminance
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static func labelFrame(for item: CanvasItem) -> CGRect {
        let size = labelSize(item.text ?? "")
        return CGRect(origin: item.start, size: size)
    }

    static func labelSize(_ text: String) -> CGSize {
        let shown = text.isEmpty ? " " : text
        let bounds = (shown as NSString).boundingRect(with: CGSize(width: 420, height: 2000), options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: labelFont])
        return CGSize(width: ceil(max(bounds.width, 8)) + labelPadding.width * 2, height: ceil(bounds.height) + labelPadding.height * 2)
    }

    private static func drawLabel(_ item: CanvasItem, color: NSColor, in context: CGContext) {
        let frame = labelFrame(for: item)
        let ink = NSColor(hex: item.ink)
        let textColor = labelText(on: ink)
        context.setShadow(offset: CGSize(width: 0, height: 1), blur: 4, color: NSColor.black.withAlphaComponent(0.3).cgColor)
        context.setFillColor(color.cgColor)
        context.addPath(CGPath(roundedRect: frame, cornerWidth: 6, cornerHeight: 6, transform: nil))
        context.fillPath()
        context.setShadow(offset: .zero, blur: 0, color: nil)
        if ink.luminance > 0.9 {
            context.setStrokeColor(NSColor.black.withAlphaComponent(0.18).cgColor)
            context.setLineWidth(1)
            context.addPath(CGPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6, cornerHeight: 6, transform: nil))
            context.strokePath()
        }
        let attributed = NSAttributedString(string: item.text ?? "", attributes: [.font: labelFont, .foregroundColor: textColor])
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        attributed.draw(with: CGRect(x: frame.minX + labelPadding.width, y: frame.minY + labelPadding.height, width: frame.width - labelPadding.width * 2 + 1, height: frame.height), options: [.usesLineFragmentOrigin, .usesFontLeading])
        NSGraphicsContext.restoreGraphicsState()
    }

    static func drawSelection(_ item: CanvasItem, in context: CGContext) {
        let frame = item.bounds.insetBy(dx: -6, dy: -6)
        context.saveGState()
        context.setLineWidth(1.5)
        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineDash(phase: 0, lengths: [])
        context.addPath(CGPath(roundedRect: frame, cornerWidth: 4, cornerHeight: 4, transform: nil))
        context.strokePath()
        context.setStrokeColor(NSColor(hex: "#1C1C1E").cgColor)
        context.setLineDash(phase: 0, lengths: [4, 3])
        context.addPath(CGPath(roundedRect: frame, cornerWidth: 4, cornerHeight: 4, transform: nil))
        context.strokePath()
        context.restoreGState()
    }

    static func drawElementHint(_ rect: CGRect, in context: CGContext) {
        context.saveGState()
        let frame = rect.insetBy(dx: -3, dy: -3)
        context.setFillColor(NSColor(hex: "#FF5A3C").withAlphaComponent(0.08).cgColor)
        context.addPath(CGPath(roundedRect: frame, cornerWidth: 5, cornerHeight: 5, transform: nil))
        context.fillPath()
        context.setStrokeColor(NSColor(hex: "#FF5A3C").cgColor)
        context.setLineWidth(1.5)
        context.setLineDash(phase: 0, lengths: [5, 3])
        context.addPath(CGPath(roundedRect: frame, cornerWidth: 5, cornerHeight: 5, transform: nil))
        context.strokePath()
        context.restoreGState()
    }

    static func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        guard points.count > 2 else {
            points.dropFirst().forEach { path.addLine(to: $0) }
            return path
        }
        for i in 1..<(points.count - 1) {
            let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
            path.addQuadCurve(to: mid, control: points[i])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }

    static func image(of items: [CanvasItem], over base: CGImage?, region: CGRect, scale: CGFloat, background: NSColor? = nil) -> CGImage? {
        let width = Int((region.width * scale).rounded())
        let height = Int((region.height * scale).rounded())
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        if let background {
            context.setFillColor(background.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        if let base {
            context.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -region.minX, y: -region.minY)
        draw(items.filter { $0.bounds.intersects(region) }, in: context)
        return context.makeImage()
    }
}
