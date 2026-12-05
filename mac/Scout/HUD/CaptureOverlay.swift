import AppKit
import Observation
import ScoutCore
import SwiftUI

@Observable
final class CaptureInk {
    struct PinMarker: Identifiable, Equatable {
        let id: Int
        let point: CGPoint
    }

    static let color = "#FF6A3D"
    static let width = 3.5

    private(set) var pins: [PinMarker] = []
    private(set) var strokes: [Stroke] = []
    private(set) var live: [CGPoint] = []

    func addPin(_ number: Int, at point: CGPoint) {
        pins.append(PinMarker(id: number, point: point))
    }

    func removePin(_ number: Int) {
        pins.removeAll { $0.id == number }
    }

    func extend(to point: CGPoint) {
        live.append(point)
    }

    func begin(at point: CGPoint) {
        live = [point]
    }

    func finish(_ stroke: Stroke) {
        live = []
        strokes.append(stroke)
    }

    func cancelLive() {
        live = []
    }
}

final class CaptureOverlayController {
    private var panels: [(screen: CGRect, panel: NSPanel)] = []

    static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)) - 1)

    func prepare(follower: CaptureFollower?, ink: CaptureInk?) {
        let screens = NSScreen.screens.map(\.frame)
        if panels.map(\.screen) != screens {
            panels.forEach { $0.panel.orderOut(nil) }
            panels = NSScreen.screens.map { ($0.frame, Self.makePanel(for: $0)) }
        }
        for (_, panel) in panels {
            (panel.contentView as? NSHostingView<CaptureOverlayRoot>)?.rootView.source.update(follower: follower, ink: ink)
        }
    }

    func show(follower: CaptureFollower, ink: CaptureInk) {
        prepare(follower: follower, ink: ink)
        panels.forEach { $0.panel.orderFrontRegardless() }
    }

    func hide() {
        panels.forEach { $0.panel.orderOut(nil) }
        prepare(follower: nil, ink: nil)
    }

    private static func makePanel(for screen: NSScreen) -> NSPanel {
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = level
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.sharingType = SimulationMode.panelSharing
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.maxY
        let frame = CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
        let host = NSHostingView(rootView: CaptureOverlayRoot(source: OverlaySource(), screen: frame))
        host.sizingOptions = []
        panel.contentView = host
        panel.setFrame(screen.frame, display: false)
        return panel
    }
}

@Observable
final class OverlaySource {
    private(set) var follower: CaptureFollower?
    private(set) var ink: CaptureInk?

    func update(follower: CaptureFollower?, ink: CaptureInk?) {
        if self.follower !== follower { self.follower = follower }
        if self.ink !== ink { self.ink = ink }
    }
}

struct CaptureOverlayRoot: View {
    let source: OverlaySource
    let screen: CGRect

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let follower = source.follower {
                CaptureFrame(follower: follower, screen: screen)
            }
            if let ink = source.ink {
                InkLayer(ink: ink, screen: screen)
            }
        }
        .ignoresSafeArea()
    }
}

private struct CaptureFrame: View {
    let follower: CaptureFollower
    let screen: CGRect
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let glide = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.12)

    var body: some View {
        let local = follower.bounds.map(localRect)
        let onThisScreen = local.map { CGRect(origin: .zero, size: screen.size).intersects($0) } ?? false
        ZStack(alignment: .topLeading) {
            if let local, onThisScreen {
                CaptureOutline(hole: local)
            } else if local != nil {
                Palette.scrim
            }
            if let suggestion = follower.suggestion.map(localRect), CGRect(origin: .zero, size: screen.size).intersects(suggestion) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Palette.accent.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .frame(width: suggestion.width + 12, height: suggestion.height + 12)
                    .offset(x: suggestion.minX - 6, y: suggestion.minY - 6)
                    .transition(.opacity)
                KeepBothBubble()
                    .scaledToLiveUISize()
                    .position(x: suggestion.midX, y: max(24, suggestion.maxY - 30))
                    .transition(.opacity.combined(with: .offset(y: 4)))
            }
        }
        .animation(reduceMotion ? nil : Self.glide, value: local)
        .animation(.easeOut(duration: 0.1), value: follower.suggestion)
    }

    private func localRect(_ rect: CGRect) -> CGRect {
        rect.offsetBy(dx: -screen.minX, dy: -screen.minY)
    }
}

struct CaptureOutline: View {
    var hole: CGRect

    var body: some View {
        let outer = hole.insetBy(dx: -3, dy: -3)
        ZStack(alignment: .topLeading) {
            Cutout(hole: outer, dimsOutside: true)
                .fill(Palette.scrim, style: FillStyle(eoFill: true))
            Cutout(hole: outer, dimsOutside: false)
                .stroke(Palette.accent, lineWidth: 2)
            CornerTicks(rect: outer)
                .stroke(Palette.accent, style: StrokeStyle(lineWidth: 4, lineCap: .square))
        }
    }
}

nonisolated private struct CornerTicks: Shape {
    var rect: CGRect
    var length: CGFloat = 16

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(rect.minX, rect.minY), AnimatablePair(rect.width, rect.height)) }
        set { rect = CGRect(x: newValue.first.first, y: newValue.first.second, width: newValue.second.first, height: newValue.second.second) }
    }

    func path(in _: CGRect) -> Path {
        var path = Path()
        let r = rect.insetBy(dx: -1, dy: -1)
        let l = min(length, r.width / 3, r.height / 3)
        for (corner, dx, dy) in [(CGPoint(x: r.minX, y: r.minY), 1.0, 1.0), (CGPoint(x: r.maxX, y: r.minY), -1.0, 1.0), (CGPoint(x: r.minX, y: r.maxY), 1.0, -1.0), (CGPoint(x: r.maxX, y: r.maxY), -1.0, -1.0)] {
            path.move(to: CGPoint(x: corner.x + l * dx, y: corner.y))
            path.addLine(to: corner)
            path.addLine(to: CGPoint(x: corner.x, y: corner.y + l * dy))
        }
        return path
    }
}

nonisolated private struct Cutout: Shape {
    var hole: CGRect
    var dimsOutside: Bool

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(AnimatablePair(hole.minX, hole.minY), AnimatablePair(hole.width, hole.height)) }
        set { hole = CGRect(x: newValue.first.first, y: newValue.first.second, width: newValue.second.first, height: newValue.second.second) }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if dimsOutside { path.addRect(rect) }
        path.addRoundedRect(in: hole, cornerSize: CGSize(width: 4, height: 4), style: .continuous)
        return path
    }
}

struct KeepBothBubble: View {
    var body: some View {
        HStack(spacing: 6) {
            Text("You keep moving between these.")
                .foregroundStyle(Palette.textSecondary)
            Text("Keep both in view")
                .fontWeight(.bold)
                .foregroundStyle(Palette.text)
            KeyHint(KeyShortcut.widenCapture.label)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Palette.hud, in: .rect(cornerRadius: Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.stroke).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
        .fixedSize()
    }
}

private struct InkLayer: View {
    let ink: CaptureInk
    let screen: CGRect

    var body: some View {
        let lines = ink.strokes.map { $0.points.map { CGPoint(x: $0.x, y: $0.y) } } + (ink.live.count > 1 ? [ink.live] : [])
        let origin = screen.origin
        let style = StrokeStyle(lineWidth: CaptureInk.width, lineCap: .round, lineJoin: .round)
        ZStack(alignment: .topLeading) {
            Canvas { @Sendable context, _ in
                for line in lines {
                    context.stroke(InkLayer.path(line, from: origin), with: .color(Palette.accent), style: style)
                }
            }
            PinBadge(number: 0)
                .opacity(0)
                .accessibilityHidden(true)
            ForEach(ink.pins) { pin in
                PinBadge(number: pin.id)
                    .position(x: pin.point.x - screen.minX, y: pin.point.y - screen.minY)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.16), value: ink.pins)
    }

    nonisolated static func path(_ points: [CGPoint], from origin: CGPoint) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: CGPoint(x: first.x - origin.x, y: first.y - origin.y))
        for point in points.dropFirst() {
            path.addLine(to: CGPoint(x: point.x - origin.x, y: point.y - origin.y))
        }
        return path
    }
}
