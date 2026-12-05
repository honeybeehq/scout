import AppKit
import Observation
import SwiftUI

@Observable
final class CanvasChrome {
    var pinned = false
    var toast: String?
    var showsHelp = false
    var sendTitle = "Send"
    var drawShortcut = KeyShortcut.canvas.label
    var compact = false
    var pinnable = true
    @ObservationIgnored var onSend: () -> Void = {}
    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored var onDraw: () -> Void = {}
    @ObservationIgnored var onPin: () -> Void = {}
    var toastAction: String?
    var toastOnly = false
    @ObservationIgnored var contentSize: CGSize = .zero
    @ObservationIgnored var hitFrames: [String: CGRect] = [:]
    @ObservationIgnored var onResize: () -> Void = {}
    @ObservationIgnored var onRefocus: () -> Void = {}
    @ObservationIgnored var onClear: () -> Void = {}
    @ObservationIgnored var onToastExpired: () -> Void = {}
    @ObservationIgnored private var toastRun: (() -> Void)?
    @ObservationIgnored private var toastTask: Task<Void, Never>?

    func show(toast text: String, seconds: Double = 3.2, action: String? = nil, run: (() -> Void)? = nil) {
        toastTask?.cancel()
        toastRun = run
        withAnimation(Motion.snappy) {
            toast = text
            toastAction = action
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.dismissToast()
        }
    }

    func runToastAction() {
        let run = toastRun
        hideToast()
        run?()
    }

    func dismissToast() {
        let shown = toast != nil
        hideToast()
        if shown { onToastExpired() }
    }

    private func hideToast() {
        toastTask?.cancel()
        toastRun = nil
        withAnimation(.easeOut(duration: 0.2)) {
            toast = nil
            toastAction = nil
        }
    }
}


struct CanvasToolbar: View {
    let model: CanvasModel
    let chrome: CanvasChrome
    @Environment(AppModel.self) private var app

    static let tools: [CanvasTool] = [.pen, .highlighter, .arrow, .box, .ellipse, .text, .select, .eraser]

    var body: some View {
        VStack(spacing: 8) {
            if chrome.showsHelp, !chrome.pinned {
                CanvasShortcutCard(chrome: chrome, board: model.kind == .board)
                    .hitArea("card", chrome)
                    .transition(.opacity.combined(with: .offset(y: 6)))
            }
            if let toast = chrome.toast {
                HStack(spacing: 10) {
                    Text(toast)
                        .font(Typography.callout.weight(.medium))
                        .foregroundStyle(Palette.text)
                        .multilineTextAlignment(.center)
                    if let action = chrome.toastAction {
                        Button(action: chrome.runToastAction) {
                            HStack(spacing: 5) {
                                Text(action).font(Typography.headline)
                                if action == "Undo" { KeyHint("⌘Z") }
                            }
                            .foregroundStyle(Palette.text)
                            .padding(.horizontal, 8)
                            .frame(height: 28)
                            .background(Palette.fillRaised, in: .rect(cornerRadius: Radius.control, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(action == "Undo" ? KeyboardShortcut("z", modifiers: .command) : nil)
                        .accessibilityLabel(action)
                        Button(action: chrome.dismissToast) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Palette.textSecondary)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        .help("Dismiss  esc")
                        .accessibilityLabel("Dismiss")
                    }
                }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(minHeight: 28)
                    .background(Palette.hud, in: .rect(cornerRadius: Radius.control, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(Palette.stroke).allowsHitTesting(false))
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                    .hitArea("toast", chrome)
                    .frame(maxWidth: 560)
                    .transition(.opacity.combined(with: .offset(y: 4)))
            }
            if chrome.toastOnly {
                EmptyView()
            } else if chrome.pinned {
                pinnedBar.hitArea("bar", chrome)
            } else {
                bar.hitArea("bar", chrome)
            }
        }
        .fixedSize()
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 4, trailing: 12))
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
            chrome.contentSize = size
            DispatchQueue.main.async { chrome.onResize() }
        }
        .onChange(of: app.preferences.uiSize) {
            DispatchQueue.main.async { chrome.onResize() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .coordinateSpace(.named(CanvasToolbarHost.space))
        .opacity(model.live == nil ? 1 : 0.35)
        .animation(.easeOut(duration: 0.12), value: model.live == nil)
        .animation(Motion.snappy, value: chrome.showsHelp)
    }

    private var bar: some View {
        HStack(spacing: 2) {
            ForEach(Self.tools, id: \.self) { tool in
                ToolButton(tool: tool, selected: model.tool == tool, compact: chrome.compact) {
                    model.tool = tool
                    chrome.onRefocus()
                }
            }
            divider
            HStack(spacing: chrome.compact ? 0 : 2) {
                ForEach(Array(CanvasInk.all.enumerated()), id: \.offset) { index, ink in
                    InkSwatch(ink: ink, number: index + 1, selected: model.inkIndex == index) {
                        model.setInk(index)
                        chrome.onRefocus()
                    }
                }
            }
            divider
            IconButton(symbol: "arrow.uturn.backward", help: "Undo  ⌘Z", enabled: model.canUndo) {
                model.undo()
                chrome.onRefocus()
            }
            IconButton(symbol: "arrow.uturn.forward", help: "Redo  ⇧⌘Z", enabled: model.canRedo) {
                model.redo()
                chrome.onRefocus()
            }
            LabeledKey(title: "Clear", key: "⌘⌫", help: "Clear the drawing. ⌘Z brings it back") {
                chrome.onClear()
                chrome.onRefocus()
            }
            .disabled(model.isEmpty)
            .opacity(model.isEmpty ? 0.45 : 1)
            .accessibilityLabel("Clear the drawing")
            IconButton(symbol: "questionmark", help: "Shortcuts  ?", enabled: true, selected: chrome.showsHelp) {
                model.onCommand?(.help)
                chrome.onRefocus()
            }
            divider
            if chrome.pinnable {
                LabeledKey(title: "Pin", key: chrome.drawShortcut, help: "Keep the drawing on screen and use your app", action: chrome.onPin)
            }
            LabeledKey(title: "Done", key: "esc", help: "Put the drawing away. It comes back next time", action: chrome.onClose)
            Button(action: chrome.onSend) {
                HStack(spacing: 6) {
                    Text(chrome.sendTitle).font(Typography.headline)
                    KeyHint("↩", emphasized: true)
                }
                .padding(.leading, 11)
                .padding(.trailing, 6)
                .frame(height: 28)
                .foregroundStyle(Palette.onAccent)
                .background(Palette.accent, in: .rect(cornerRadius: Radius.control, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 2)
        }
        .padding(5)
        .background(Palette.hud, in: .rect(cornerRadius: Radius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(Palette.stroke).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.22), radius: 8, y: 2)
        .fixedSize()
    }

    private var pinnedBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "pin.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.textSecondary)
            Text("Drawing on screen")
                .font(Typography.callout.weight(.medium))
                .foregroundStyle(Palette.text)
            LabeledKey(title: "Edit", key: chrome.drawShortcut, help: "Draw on it again", filled: true, action: chrome.onDraw)
            Button(action: chrome.onClear) {
                HStack(spacing: 5) {
                    Image(systemName: "trash").font(.system(size: 11, weight: .semibold))
                    Text("Clear").font(Typography.headline)
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
                .foregroundStyle(Palette.text)
                .background(Palette.fillRaised, in: .rect(cornerRadius: Radius.control, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove the drawing. Undo brings it back")
            .accessibilityLabel("Clear the drawing")
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(Palette.hud, in: .rect(cornerRadius: Radius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(Palette.stroke).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.18), radius: 6, y: 1)
        .fixedSize()
    }

    private var divider: some View {
        Rectangle().fill(Palette.hairline).frame(width: 1, height: 20).padding(.horizontal, chrome.compact ? 2 : 4)
    }
}

private struct CanvasShortcutCard: View {
    let chrome: CanvasChrome
    let board: Bool

    private var rows: [(String, String)] {
        var rows: [(String, String)] = [
            ("P H A R O T", "Pen, highlight, arrow, box, ellipse, text"),
            ("V  E", "Select and move, erase"),
            ("hold a key", "Use that tool once, then go back"),
            ("1 – 7", "Colour; recolours the selection"),
            ("[  ]", "Thinner or thicker"),
            ("⇧", "Straight lines, squares and circles"),
            ("⌘Z  ⇧⌘Z", "Undo and redo"),
            ("⌘C", "Copy the image"),
            ("⌫", "Delete the selected mark, or the one under the pointer"),
            ("⌘⌫", "Clear the drawing (⌘Z brings it back)"),
        ]
        if board {
            rows.append(("space-drag", "Move around; pinch or ⌘-scroll zooms"))
        } else {
            rows.insert(("click an element", "Box or arrow snaps to it"), at: 6)
            rows.append((chrome.drawShortcut + "  ⇥", "Keep the drawing and use your app"))
        }
        rows.append(("↩", chrome.sendTitle == "Send" ? "Send with a screenshot" : "Keep it in this recording"))
        rows.append(("esc", "Put it away; it comes back next time"))
        return rows
    }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    KeyHint(row.0)
                        .gridColumnAlignment(.trailing)
                    Text(row.1)
                        .font(Typography.callout)
                        .foregroundStyle(Palette.textSecondary)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Palette.hud, in: .rect(cornerRadius: Radius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(Palette.stroke).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.2), radius: 8, y: 2)
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Canvas shortcuts")
    }
}

private struct ToolButton: View {
    let tool: CanvasTool
    let selected: Bool
    var compact = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Image(systemName: tool.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(height: 16)
                Text(tool.key)
                    .font(.system(size: 9.5, weight: .semibold).monospaced())
                    .foregroundStyle(selected ? Palette.onInk.opacity(0.8) : Palette.textSecondary)
            }
            .frame(width: compact ? 28 : 32, height: 34)
            .foregroundStyle(selected ? Palette.onInk : Palette.text)
            .background(selected ? Palette.ink : hovering ? Palette.fillRaised : .clear, in: .rect(cornerRadius: Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(tool.title)  \(tool.key) · hold to use once")
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct InkSwatch: View {
    let ink: CanvasInk
    let number: Int
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Circle()
                    .fill(Color(nsColor: ink.color))
                    .overlay(Circle().strokeBorder(Palette.stroke, lineWidth: 1).allowsHitTesting(false))
                    .frame(width: 13, height: 13)
                    .padding(2)
                    .overlay(Circle().strokeBorder(selected ? Palette.ink : .clear, lineWidth: 1.5).allowsHitTesting(false))
                    .frame(height: 17)
                Text("\(number)")
                    .font(.system(size: 9.5, weight: .semibold).monospaced())
                    .foregroundStyle(selected ? Palette.text : Palette.textTertiary)
            }
            .frame(width: max(21, LiveUIScale.smallestHit), height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(ink.name)  \(number)")
        .accessibilityLabel(ink.name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct LabeledKey: View {
    let title: String
    let key: String
    let help: String
    var filled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title).font(Typography.headline)
                KeyHint(key)
            }
            .padding(.horizontal, 7)
            .frame(height: 28)
            .foregroundStyle(Palette.text)
            .background(filled || hovering ? Palette.fillRaised : .clear, in: .rect(cornerRadius: Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

private struct IconButton: View {
    let symbol: String
    let help: String
    let enabled: Bool
    var selected = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .foregroundStyle(selected ? Palette.onInk : enabled ? Palette.textSecondary : Palette.textQuaternary)
                .background(selected ? Palette.ink : hovering && enabled ? Palette.fillRaised : .clear, in: .rect(cornerRadius: Radius.control, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

struct CanvasClearChip: View {
    let action: () -> Void
    @State private var hovering = false

    static let size: CGFloat = 32

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(hovering ? Palette.onInk : Palette.textSecondary)
                .frame(width: 28, height: 28)
                .background(hovering ? Palette.ink : Palette.hud, in: Circle())
                .overlay(Circle().strokeBorder(Palette.stroke).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(width: Self.size, height: Self.size)
        .onHover { hovering = $0 }
        .help("Clear the drawing. Undo brings it back")
        .accessibilityLabel("Clear the drawing")
    }
}

final class CanvasToolbarHost: NSHostingView<AnyView> {
    static let space = "canvas-toolbar"
    var chrome: CanvasChrome?
    var scale: () -> CGFloat = { 1 }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        guard hit === self, let chrome else { return hit }
        var local = convert(point, from: superview)
        if !isFlipped { local.y = bounds.height - local.y }
        let unscaled = CGPoint(x: local.x / scale(), y: local.y / scale())
        return chrome.hitFrames.values.contains { $0.contains(unscaled) } ? hit : nil
    }
}

private struct HitArea: ViewModifier {
    let name: String
    let chrome: CanvasChrome

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(CanvasToolbarHost.space)) }) { chrome.hitFrames[name] = $0 }
            .onDisappear { chrome.hitFrames[name] = nil }
    }
}

extension View {
    func hitArea(_ name: String, _ chrome: CanvasChrome) -> some View {
        modifier(HitArea(name: name, chrome: chrome))
    }
}
