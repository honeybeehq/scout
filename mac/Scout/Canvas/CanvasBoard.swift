import AppKit
import ScoutCore
import SwiftUI

final class CanvasBoard: NSObject, NSWindowDelegate {
    let model = CanvasModel(kind: .board)
    let chrome = CanvasChrome()
    var onSend: ((CanvasExport.Output) -> Void)?
    var onMeasure: ((String, Double) -> Void)?
    weak var app: AppModel?

    private var window: NSWindow?
    private var surface: CanvasSurface?
    private var previousApp: NSRunningApplication?
    private weak var previousWindow: NSWindow?
    private var sentItems: [String: [CanvasItem]] = [:]
    private var toolbarHost: NSView?
    private var sending = false

    private func layoutToolbar() {
        guard let toolbarHost, let container = toolbarHost.superview else { return }
        let scale = app?.preferences.uiSize.scale ?? 1
        let measured = chrome.contentSize
        let width = measured == .zero ? container.bounds.width : min(ceil(measured.width * scale), container.bounds.width)
        let height = measured == .zero ? (chrome.showsHelp ? 470 : 120) : min(ceil(measured.height * scale), container.bounds.height)
        toolbarHost.frame = CGRect(x: (container.bounds.width - width) / 2, y: 0, width: width, height: height)
    }

    var isOpen: Bool { window?.isVisible == true }

    override init() {
        super.init()
        model.onRedraw = { [weak self] rect in self?.surface?.invalidate(rect) }
        model.onChange = { [weak self] _ in
            guard let self, self.clearToken != nil, !self.model.isEmpty else { return }
            self.clearToken = nil
            if self.chrome.toastAction == "Undo" { self.chrome.dismissToast() }
        }
        model.onCommand = { [weak self] command in
            switch command {
            case .send: self?.send()
            case .leave: self?.close()
            case .copy: self?.copy()
            case .passThrough: break
            case .clear: self?.clear()
            case .escape:
                guard let self else { return }
                if self.model.clearSelection() { return }
                if self.chrome.toast != nil { self.chrome.dismissToast() } else { self.close() }
            case .help:
                self?.chrome.showsHelp.toggle()
                self?.layoutToolbar()
            }
        }
        model.onEditText = { [weak self] item in self?.surface?.showTextField(for: item) }
        chrome.drawShortcut = KeyShortcut.whiteboard.label
        chrome.pinnable = false
        chrome.onSend = { [weak self] in self?.send() }
        chrome.onClear = { [weak self] in self?.clear() }
        chrome.onClose = { [weak self] in self?.close() }
        chrome.onResize = { [weak self] in self?.layoutToolbar() }
        chrome.onRefocus = { [weak self] in
            guard let self, let surface, model.editingID == nil else { return }
            window?.makeFirstResponder(surface)
        }
    }

    func toggle(input: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if isOpen, window?.isKeyWindow == true { close() } else { open(input: input) }
    }

    func open(input: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if window?.isVisible != true {
            let front = NSWorkspace.shared.frontmostApplication
            let ours = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            previousApp = ours ? nil : front
            previousWindow = ours ? NSApp.keyWindow : nil
        }
        let window = window ?? makeWindow()
        self.window = window
        if !window.isVisible {
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                let size = CGSize(width: min(1180, visible.width - 80), height: min(780, visible.height - 80))
                window.setFrame(CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height), display: false)
            }
            if !model.isEmpty { centerContent() }
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if let surface { window.makeFirstResponder(surface) }
        let shown = (ProcessInfo.processInfo.systemUptime - input) * 1000
        onMeasure?("boardShown", shown)
        if model.restoredDraft {
            chrome.show(toast: "Your sketch is back · ⌘⌫ clears it")
            model.markDraftSeen()
        }
    }

    func clear() {
        model.finishText()
        guard !model.isEmpty else { return }
        let cleared = model.document.items
        guard CanvasStore.archiveNow(model.document, into: CanvasStore.clearedFolder) else {
            chrome.show(toast: "Scout couldn't keep a copy, so the sketch stays.", seconds: 5)
            return
        }
        model.clearAll()
        let token = UUID()
        clearToken = token
        pendingClear = cleared
        let depth = model.undoDepth
        let count = cleared.count
        chrome.show(toast: "Sketch cleared.", seconds: 6, action: "Undo") { [weak self] in
            guard let self, self.clearToken == token else { return }
            self.clearToken = nil
            if self.model.isEmpty, self.model.undoDepth == depth, self.pendingClear.count == count {
                self.model.undo()
            } else {
                self.model.restore(self.pendingClear)
            }
        }
    }

    private var clearToken: UUID?
    private var pendingClear: [CanvasItem] = []

    private func subtractDelivered(_ sent: [CanvasItem]) {
        guard clearToken != nil else { return }
        let delivered = Set(sent)
        pendingClear = pendingClear.filter { item in !delivered.contains(item) && !(CanvasStore.roundTrip(item).map(delivered.contains) ?? false) }
        guard pendingClear.isEmpty else { return }
        clearToken = nil
        if chrome.toastAction == "Undo" { chrome.dismissToast() }
    }

    func removeDelivered(_ sent: [CanvasItem]) {
        subtractDelivered(sent)
        model.removeDelivered(CanvasController.matching(sent, in: model.everything))
    }

    func close() {
        model.finishText()
        chrome.showsHelp = false
        layoutToolbar()
        window?.orderOut(nil)
        if let previousWindow, previousWindow.isVisible {
            previousWindow.makeKeyAndOrderFront(nil)
        } else if let previousApp, !previousApp.isTerminated {
            previousApp.activate()
        }
    }

    func windowWillClose(_ notification: Notification) {
        model.finishText()
    }

    func windowDidResize(_ notification: Notification) {
        chrome.compact = (window?.frame.width ?? 1000) < 900
        layoutToolbar()
    }

    func send() {
        model.finishText()
        guard !model.isEmpty else {
            chrome.show(toast: "Draw something first")
            return
        }
        guard !sending, isOpen else { return }
        sending = true
        let document = model.document
        let dark = window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let shot = CanvasExport.boardShot(for: document.items, dark: dark)
        Task {
            defer { sending = false }
            do {
                let output = try await Task.detached(priority: .userInitiated) { try CanvasExport.write(document, shots: [shot]) }.value
                sentItems[output.walkthrough.id] = document.items
                close()
                onSend?(output)
            } catch {
                chrome.show(toast: "Couldn't save the sketch to send. It's still here.")
            }
        }
    }

    func delivered(_ walkthroughID: String) -> Bool {
        guard let items = sentItems.removeValue(forKey: walkthroughID) else { return false }
        var sent = model.document
        sent.items = items
        if !CanvasStore.archiveNow(sent, into: CanvasStore.sentFolder) { NSLog("[scout-canvas] couldn't copy the sent sketch to Canvas/Sent; it stays in walkthrough %@", walkthroughID) }
        subtractDelivered(items)
        model.removeDelivered(items)
        return true
    }

    private func copy() {
        let dark = window?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let shot = CanvasExport.boardShot(for: model.items, dark: dark)
        guard let image = CanvasRenderer.image(of: model.items, over: nil, region: shot.region, scale: shot.scale, background: shot.background) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([NSImage(cgImage: image, size: shot.region.size)])
        chrome.show(toast: "Copied the sketch")
    }

    private func centerContent() {
        guard let surface else { return }
        let content = model.items.reduce(CGRect.null) { $0.union($1.bounds) }
        guard !content.isNull else { return }
        let size = CGSize(width: surface.bounds.width / surface.zoom, height: surface.bounds.height / surface.zoom)
        surface.origin = CGPoint(x: content.midX - size.width / 2, y: content.midY - size.height / 2)
        surface.needsDisplay = true
    }

    private func pan(by delta: CGSize) {
        guard let surface else { return }
        surface.origin.x -= delta.width
        surface.origin.y -= delta.height
        surface.needsDisplay = true
    }

    private func zoom(by factor: CGFloat, around local: CGPoint) {
        guard let surface else { return }
        let anchor = surface.toGlobal(local)
        surface.zoom = max(0.25, min(4, surface.zoom * factor))
        surface.origin = CGPoint(x: anchor.x - local.x / surface.zoom, y: anchor.y - local.y / surface.zoom)
        surface.needsDisplay = true
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 780), styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Whiteboard"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = CGSize(width: 720, height: 460)
        window.collectionBehavior = [.fullScreenPrimary, .moveToActiveSpace]
        window.backgroundColor = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(hex: "#0A0A0C") : NSColor(hex: "#F6F6F4")
        }
        let container = NSView(frame: window.contentLayoutRect)
        container.autoresizingMask = [.width, .height]
        let surface = CanvasSurface(model: model, origin: .zero, frame: container.bounds)
        surface.autoresizingMask = [.width, .height]
        surface.showsGrid = true
        surface.onPan = { [weak self] delta in self?.pan(by: delta) }
        surface.onZoom = { [weak self] factor, point in self?.zoom(by: factor, around: point) }
        container.addSubview(surface)
        let toolbar = CanvasToolbarHost(rootView: AnyView(CanvasToolbar(model: model, chrome: chrome).scaledToUISize().environment(app)))
        toolbar.chrome = chrome
        toolbar.scale = { [weak self] in self?.app?.preferences.uiSize.scale ?? 1 }
        toolbar.sizingOptions = []
        toolbar.frame = CGRect(x: 0, y: 0, width: container.bounds.width, height: 120)
        toolbarHost = toolbar
        toolbar.autoresizingMask = [.minXMargin, .maxXMargin, .maxYMargin]
        container.addSubview(toolbar)
        window.contentView = container
        self.surface = surface
        return window
    }
}
