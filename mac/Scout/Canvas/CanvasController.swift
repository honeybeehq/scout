import AppKit
import Observation
import ScoutCore
import SwiftUI
import Synchronization

final class CanvasPanel: NSPanel {
    var acceptsKey = true
    override var canBecomeKey: Bool { acceptsKey }
    override var canBecomeMain: Bool { false }
}

@Observable
final class CanvasController {
    enum Mode: Equatable {
        case off
        case drawing
        case pinned
    }

    let model = CanvasModel(kind: .screen)
    let board = CanvasBoard()
    let chrome = CanvasChrome()
    private(set) var mode: Mode = .off {
        didSet { chrome.pinned = mode == .pinned }
    }
    private(set) var sending = false
    var inSession: Bool { session != nil }

    @ObservationIgnored weak var app: AppModel? {
        didSet { board.app = app }
    }
    @ObservationIgnored var onSend: ((CanvasExport.Output) -> Void)?
    @ObservationIgnored var openNote: () -> String? = { nil }
    @ObservationIgnored var onAddToNote: ((CanvasExport.Output, [CanvasItem], String) -> Bool)?
    @ObservationIgnored var onLeave: () -> Void = {}
    @ObservationIgnored var onNoteEnter: () -> Void = {}
    @ObservationIgnored var reserveNote: () -> ((Bool) -> Void)? = { nil }
    @ObservationIgnored private var noteID: String?
    @ObservationIgnored var onMeasure: ((String, Double) -> Void)?
    @ObservationIgnored weak var session: ScoutingSession? {
        didSet {
            guard session !== oldValue else { return }
            chrome.sendTitle = session == nil ? "Send" : "Keep"
            sessionChanged(from: oldValue)
        }
    }

    @ObservationIgnored private var panels: [(screen: CGRect, panel: CanvasPanel, surface: CanvasSurface, display: CGDirectDisplayID)] = []
    @ObservationIgnored private var toolbar: NSPanel?
    @ObservationIgnored private var toolbarScreen: CGRect?
    @ObservationIgnored private var previousApp: NSRunningApplication?
    @ObservationIgnored private weak var previousWindow: NSWindow?
    @ObservationIgnored private var enteredAt: TimeInterval = 0
    @ObservationIgnored private var synced: [String: CanvasItem] = [:]
    @ObservationIgnored private var sessionBaseline: Set<String> = []
    @ObservationIgnored var keepsDrawingAfterSession = false
    @ObservationIgnored private var sessionSync = false
    @ObservationIgnored private var sentItems: [String: [CanvasItem]] = [:]
    @ObservationIgnored private var blankAllowed = false
    @ObservationIgnored private var partialAllowed = false
    @ObservationIgnored private var inkPressedAt: TimeInterval?

    static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
    static let toolbarLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)) + 2)
    nonisolated static let windowNumbers = Mutex<Set<Int>>([])

    init() {
        model.onRedraw = { [weak self] rect in self?.panels.forEach { $0.surface.invalidate(rect) } }
        model.onCommand = { [weak self] command in self?.perform(command) }
        model.onEditText = { [weak self] item in self?.editText(item) }
        model.onChange = { [weak self] _ in
            self?.scheduleSessionSync()
            self?.retireUndo()
        }
        model.resolveTarget = { point in await Self.target(at: point) }
        model.measure = { [weak self] event in
            if event == "ink" { self?.armInkMeasurement() } else { self?.gestureEnded() }
        }
        board.onSend = { [weak self] output in self?.onSend?(output) }
        chrome.onSend = { [weak self] in self?.send() }
        chrome.onClose = { [weak self] in self?.perform(.leave) }
        chrome.onDraw = { [weak self] in self?.enter() }
        chrome.onClear = { [weak self] in self?.clearDrawing() }
        chrome.onToastExpired = { [weak self] in self?.toastExpired() }
        chrome.onResize = { [weak self] in
            guard let self, let toolbar = self.toolbar, toolbar.isVisible, let screen = self.toolbarScreen else { return }
            self.showToolbar(on: screen)
            if self.mode == .pinned { self.showChip() }
        }
        chrome.onPin = { [weak self] in self?.pin() }
        chrome.onRefocus = { [weak self] in self?.refocus() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
    }

    func prepare() {
        let screens = NSScreen.screens
        guard panels.map(\.screen) != screens.map(\.frame) || panels.map(\.display) != screens.map(Self.displayID) else { return }
        let primaryHeight = screens.first?.frame.height ?? 0
        var next: [(screen: CGRect, panel: CanvasPanel, surface: CanvasSurface, display: CGDirectDisplayID)] = []
        for screen in screens {
            let display = Self.displayID(of: screen)
            if let existing = panels.first(where: { $0.display == display }) {
                existing.panel.setFrame(screen.frame, display: false)
                existing.surface.origin = CGPoint(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY)
                existing.surface.needsDisplay = true
                next.append((screen.frame, existing.panel, existing.surface, display))
            } else {
                let made = makePanel(for: screen)
                next.append((made.0, made.1, made.2, display))
            }
        }
        for gone in panels where !next.contains(where: { $0.display == gone.display }) { gone.panel.orderOut(nil) }
        let added = next.contains { entry in !panels.contains { $0.panel === entry.panel } }
        panels = next
        if added, let recorder = session?.recorder { Task { await recorder.refreshFilter() } }
        let numbers = Set(panels.map { $0.panel.windowNumber })
        Self.windowNumbers.withLock { $0 = numbers }
        if toolbar == nil, app != nil { toolbar = makeToolbar() }
    }

    private func screensChanged() {
        let previous = mode
        prepare()
        switch previous {
        case .drawing:
            mode = .off
            enter()
        case .pinned:
            for entry in panels {
                entry.panel.ignoresMouseEvents = true
                entry.panel.acceptsKey = false
                entry.panel.orderFrontRegardless()
            }
            showToolbar(on: currentScreen)
        case .off:
            break
        }
    }

    func toggle(input: TimeInterval) {
        switch mode {
        case .off, .pinned: enter(input: input)
        case .drawing: pin()
        }
    }

    func enter(input: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        prepare()
        enteredAt = input
        if mode == .off {
            let front = NSWorkspace.shared.frontmostApplication
            let ours = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            previousApp = ours ? nil : front
            previousWindow = ours ? NSApp.keyWindow.flatMap { $0 is CanvasPanel ? nil : $0 } : nil
        } else if mode == .pinned {
            let front = NSWorkspace.shared.frontmostApplication
            let ours = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            previousApp = ours ? nil : front
            previousWindow = ours ? NSApp.keyWindow.flatMap { $0 is CanvasPanel ? nil : $0 } : nil
        }
        if mode == .off {
            noteID = session == nil ? openNote() : nil
            if noteID != nil { onNoteEnter() }
            chrome.sendTitle = session != nil ? "Keep" : noteID != nil ? "Add to note" : "Send"
        }
        let reopened = mode == .off && !model.isEmpty && !sending
        undoWindowOpen = false
        chrome.toastOnly = false
        hideChip()
        mode = .drawing
        let pointer = NSEvent.mouseLocation
        let active = panels.first { $0.screen.contains(pointer) } ?? panels.first
        for entry in panels {
            entry.panel.ignoresMouseEvents = false
            entry.panel.acceptsKey = true
            entry.surface.resetFirstPaint()
            entry.panel.orderFrontRegardless()
        }
        if let active {
            active.panel.makeKey()
            active.panel.makeFirstResponder(active.surface)
            showToolbar(on: active.screen)
        }
        model.onRedraw?(nil)
        let shown = (ProcessInfo.processInfo.systemUptime - input) * 1000
        onMeasure?("hotkeyToShown", shown)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            CATransaction.flush()
            let drawable = (ProcessInfo.processInfo.systemUptime - input) * 1000
            NSLog("[scout-canvas] hotkey to drawable %.1f ms (shown %.1f ms, key %@)", drawable, shown, (active?.panel.isKeyWindow ?? false) ? "yes" : "no")
            onMeasure?("hotkeyToDrawable", drawable)
        }
        if reopened {
            chrome.show(toast: "Your last drawing is back.", seconds: 5, action: "Clear") { [weak self] in self?.clearDrawing() }
        }
        model.markDraftSeen()
        if model.isEmpty || model.document.context == nil {
            Task.detached(priority: .userInitiated) {
                let context = CanvasContext.capture()
                await MainActor.run { [weak self] in self?.model.setContext(context) }
            }
        }
    }

    func clearDrawing() {
        model.finishText()
        model.cancelLive()
        guard !model.isEmpty else {
            if mode == .pinned { leave() }
            return
        }
        let cleared = model.document
        guard CanvasStore.archiveNow(cleared, into: CanvasStore.clearedFolder) else {
            chrome.show(toast: "Scout couldn't keep a copy, so the drawing stays.", seconds: 5)
            return
        }
        let wasPinned = mode == .pinned
        blankAllowed = false
        partialAllowed = false
        model.clearAll()
        let token = UUID()
        clearToken = token
        clearedIDs = Set(cleared.items.map(\.id))
        if wasPinned {
            mode = .off
            hideChip()
            panels.forEach { $0.panel.orderOut(nil) }
            undoWindowOpen = true
            chrome.toastOnly = true
            if let toolbar = toolbar as? CanvasPanel {
                toolbar.acceptsKey = true
                toolbar.makeKey()
            }
        }
        pendingClear = cleared.items
        clearDepth = model.undoDepth
        chrome.show(toast: "Drawing cleared.", seconds: 6, action: "Undo") { [weak self] in
            guard let self else { return }
            self.undoClear(self.pendingClear, repin: wasPinned, token: token)
        }
    }

    @ObservationIgnored private var clearToken: UUID?
    @ObservationIgnored private var clearedIDs: Set<String> = []
    @ObservationIgnored private var pendingClear: [CanvasItem] = []
    @ObservationIgnored private var clearDepth = 0

    private func undoClear(_ items: [CanvasItem], repin: Bool, token: UUID) {
        guard clearToken == token else { return }
        clearToken = nil
        endUndoWindow()
        if model.isEmpty, model.undoDepth == clearDepth, items.count == clearedIDs.count {
            model.undo()
        } else {
            model.restore(items)
        }
        guard repin, mode == .off, !model.isEmpty else { return }
        mode = .pinned
        showPinned()
    }

    private func retireUndo() {
        guard clearToken != nil, !model.isEmpty else { return }
        clearToken = nil
        if chrome.toastAction == "Undo" { chrome.dismissToast() }
        endUndoWindow()
    }

    private func endUndoWindow() {
        let wasOpen = undoWindowOpen
        undoWindowOpen = false
        chrome.toastOnly = false
        (toolbar as? CanvasPanel)?.acceptsKey = false
        if wasOpen, mode == .off { toolbar?.orderOut(nil) }
    }

    private func toastExpired() {
        clearToken = nil
        endUndoWindow()
    }

    @ObservationIgnored private var undoWindowOpen = false

    private func showPinned() {
        for entry in panels {
            entry.panel.ignoresMouseEvents = true
            entry.panel.acceptsKey = false
            entry.panel.orderFrontRegardless()
        }
        showToolbar(on: currentScreen)
        showChip()
    }

    func pin() {
        guard mode != .off else { return }
        model.finishText()
        if model.isEmpty {
            leave()
            return
        }
        mode = .pinned
        model.clearHover()
        for entry in panels {
            entry.panel.ignoresMouseEvents = true
            entry.panel.acceptsKey = false
            entry.panel.orderOut(nil)
            entry.panel.orderFrontRegardless()
        }
        restoreFocus()
        showToolbar(on: currentScreen)
        showChip()
    }

    func leave() {
        guard mode != .off else { return }
        model.finishText()
        model.cancelLive()
        model.clearHover()
        chrome.showsHelp = false
        mode = .off
        hideChip()
        panels.forEach { $0.panel.orderOut(nil) }
        toolbar?.orderOut(nil)
        restoreFocus()
        onLeave()
    }

    private func restoreFocus() {
        if let previousWindow, previousWindow.isVisible {
            previousWindow.makeKeyAndOrderFront(nil)
            return
        }
        guard NSApp.isActive, let previousApp, !previousApp.isTerminated else { return }
        previousApp.activate()
    }

    private func refocus() {
        guard mode == .drawing, model.editingID == nil else { return }
        let entry = panels.first { $0.panel.isKeyWindow } ?? panels.first { $0.screen.contains(NSEvent.mouseLocation) }
        guard let entry else { return }
        entry.panel.makeKey()
        entry.panel.makeFirstResponder(entry.surface)
    }

    private var currentScreen: CGRect {
        let pointer = NSEvent.mouseLocation
        return panels.first { $0.screen.contains(pointer) }?.screen ?? panels.first?.screen ?? .zero
    }

    private func perform(_ command: CanvasModel.Command) {
        switch command {
        case .leave:
            blankAllowed = false
            partialAllowed = false
            chrome.dismissToast()
            leave()
        case .escape:
            if model.clearSelection() { return }
            if chrome.toast != nil {
                chrome.dismissToast()
                return
            }
            perform(.leave)
        case .passThrough: pin()
        case .copy: copy()
        case .send: send()
        case .clear:
            clearDrawing()
        case .help:
            chrome.showsHelp.toggle()
            if mode != .off { showToolbar(on: currentScreen) }
        }
    }

    func send() {
        model.finishText()
        if inSession {
            syncSession()
            chrome.show(toast: "Kept in this recording")
            pin()
            return
        }
        guard !sending else { return }
        sending = true
        var document = model.document
        document.items = model.frozen()
        document.stashed = nil
        let sendBlank = blankAllowed
        let sendPartial = partialAllowed
        let toNote = noteID
        let release = toNote == nil ? nil : reserveNote()
        leave()
        Task {
            var added = false
            defer {
                sending = false
                release?(added)
            }
            await model.settleTargets()
            let hadMarks = document.items.count
            document.items = model.finalize(document.items)
            if hadMarks > 0, document.items.isEmpty {
                enter()
                chrome.show(toast: "Scout is still finding what you pointed at. Try ↩ again in a moment.", seconds: 4)
                return
            }
            let held = hadMarks - document.items.count
            if held > 0, !sendPartial {
                enter()
                partialAllowed = true
                chrome.show(toast: held == 1 ? "One mark is still finding what you pointed at. Press ↩ to send without it." : "\(held) marks are still finding what you pointed at. Press ↩ to send without them.", seconds: 5)
                return
            }
            let started = ProcessInfo.processInfo.systemUptime
            let shots = sendBlank ? CanvasExport.drawingOnly(for: document.items) : await CanvasExport.screenShots(for: document.items)
            if !sendBlank, shots.contains(where: \.captureFailed) {
                enter()
                blankAllowed = true
                chrome.show(toast: "Scout couldn't take the screenshot. Check Screen Recording, or press ↩ to send just the drawing.", seconds: 6)
                return
            }
            do {
                let snapshot = document
                let output = try await Task.detached(priority: .userInitiated) { try CanvasExport.write(snapshot, shots: shots) }.value
                sentItems[output.walkthrough.id] = document.items
                onMeasure?("sendToBundle", (ProcessInfo.processInfo.systemUptime - started) * 1000)
                NSLog("[scout-canvas] wrote %@ with %d drawings and %d element refs", output.directory.path, output.walkthrough.drawings.count, output.walkthrough.pointers.count)
                if let toNote {
                    guard openNote() == toNote else {
                        sentItems[output.walkthrough.id] = nil
                        try? FileManager.default.removeItem(at: output.directory)
                        enter()
                        noteID = nil
                        chrome.sendTitle = "Send"
                        chrome.show(toast: "The note closed. Press ↩ to send the drawing on its own.", seconds: 5)
                        return
                    }
                    guard onAddToNote?(output, document.items, toNote) == true else {
                        sentItems[output.walkthrough.id] = nil
                        try? FileManager.default.removeItem(at: output.directory)
                        enter()
                        chrome.show(toast: "Couldn't add the drawing to the note. It's still here.", seconds: 5)
                        return
                    }
                    added = true
                    blankAllowed = false
                    partialAllowed = false
                    delivered(output.walkthrough.id)
                    try? FileManager.default.removeItem(at: output.directory)
                } else {
                    blankAllowed = false
                    partialAllowed = false
                    onSend?(output)
                }
            } catch {
                NSLog("[scout-canvas] couldn't write the canvas bundle: %@", error.localizedDescription)
                enter()
                chrome.show(toast: "Couldn't save the drawing to send. It's still here.")
            }
        }
    }

    func delivered(_ walkthroughID: String) {
        if board.delivered(walkthroughID) { return }
        if let items = sentItems.removeValue(forKey: walkthroughID) {
            var sent = model.document
            sent.items = items
            keepSent(sent, bundle: walkthroughID)
            retireClear(delivering: items)
            model.removeDelivered(items)
            closeIfEmptyPin()
            return
        }
        let vectors = WalkthroughBundle.defaultRoot().appendingPathComponent(walkthroughID).appendingPathComponent(CanvasExport.documentName)
        guard let data = try? Data(contentsOf: vectors), let sent = try? CanvasStore.decode(data) else { return }
        keepSent(sent, bundle: walkthroughID)
        if sent.kind == .board {
            board.removeDelivered(sent.items)
            return
        }
        retireClear(delivering: sent.items)
        model.removeDelivered(CanvasController.matching(sent.items, in: model.everything))
        closeIfEmptyPin()
    }

    static func matching(_ delivered: [CanvasItem], in candidates: [CanvasItem]) -> [CanvasItem] {
        let set = Set(delivered)
        return candidates.filter { item in CanvasStore.roundTrip(item).map(set.contains) ?? false }
    }

    private func keepSent(_ document: CanvasDocument, bundle: String) {
        guard !CanvasStore.archiveNow(document, into: CanvasStore.sentFolder) else { return }
        NSLog("[scout-canvas] couldn't copy the sent drawing to Canvas/Sent; it stays in walkthrough %@", bundle)
    }

    private func retireClear(delivering sent: [CanvasItem]) {
        guard clearToken != nil, !clearedIDs.isDisjoint(with: sent.map(\.id)) else { return }
        let delivered = Set(sent)
        pendingClear = pendingClear.filter { item in !delivered.contains(item) && !(CanvasStore.roundTrip(item).map(delivered.contains) ?? false) }
        guard pendingClear.isEmpty else { return }
        clearToken = nil
        if chrome.toastAction == "Undo" { chrome.dismissToast() }
    }

    private func closeIfEmptyPin() {
        guard mode == .pinned, model.isEmpty else { return }
        leave()
    }

    func copy() {
        model.finishText()
        let document = model.document
        Task {
            let shots = await CanvasExport.screenShots(for: document.items)
            guard let shot = shots.first, let image = CanvasRenderer.image(of: document.items, over: shot.image, region: shot.region, scale: shot.scale, background: shot.background) else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([NSImage(cgImage: image, size: shot.region.size)])
            chrome.show(toast: shot.captureFailed ? "Copied the drawing without the screen. Check Screen Recording." : "Copied the annotated screenshot")
        }
    }

    private func scheduleSessionSync() {
        guard session != nil, !sessionSync else { return }
        sessionSync = true
        DispatchQueue.main.async { [weak self] in
            self?.sessionSync = false
            self?.syncSession()
        }
    }

    private func syncSession() {
        guard let session else { return }
        let owned = model.items.filter { !sessionBaseline.contains($0.id) && $0.unresolved != true }
        let changed = owned.filter { synced[$0.id] != $0 }
        let removed = Set(synced.keys).subtracting(owned.map(\.id))
        guard !changed.isEmpty || !removed.isEmpty else { return }
        session.syncCanvas(changed: changed, removed: removed)
        for item in changed { synced[item.id] = item }
        for id in removed { synced[id] = nil }
    }

    private func sessionChanged(from old: ScoutingSession?) {
        if clearToken != nil {
            clearToken = nil
            if chrome.toastAction == "Undo" { chrome.dismissToast() }
        }
        if session != nil {
            synced = [:]
            keepsDrawingAfterSession = false
            if mode != .off { leave() }
            model.stashForRecording()
            sessionBaseline = Set(model.items.map(\.id))
            return
        }
        guard old != nil else { return }
        let ids = Set(synced.keys)
        let keep = keepsDrawingAfterSession
        synced = [:]
        sessionBaseline = []
        keepsDrawingAfterSession = false
        if mode != .off { leave() }
        if !keep, !ids.isEmpty { model.removeDelivered(model.items.filter { ids.contains($0.id) }) }
        model.restoreStash()
    }

    private func editText(_ item: CanvasItem?) {
        guard let item else {
            panels.forEach { $0.surface.showTextField(for: nil) }
            return
        }
        guard let entry = panels.first(where: { $0.surface.globalBounds.contains(item.start) }) else { return }
        if !entry.panel.isKeyWindow { entry.panel.makeKey() }
        entry.surface.showTextField(for: item)
    }

    private func armInkMeasurement() {
        let pressed = model.pressedAt ?? ProcessInfo.processInfo.systemUptime
        model.pressedAt = nil
        inkPressedAt = pressed
        let point = model.live?.start
        for entry in panels {
            let owns = point.map { entry.surface.globalBounds.contains($0) } ?? true
            entry.surface.onFirstPaint = owns ? { [weak self] in
                guard let self, inkPressedAt == pressed else { return }
                inkPressedAt = nil
                let now = ProcessInfo.processInfo.systemUptime
                onMeasure?("pressToInk", (now - pressed) * 1000)
                if enteredAt > 0 {
                    onMeasure?("hotkeyToFirstInk", (now - enteredAt) * 1000)
                    enteredAt = 0
                }
            } : nil
            entry.surface.resetFirstPaint()
        }
    }

    private func gestureEnded() {
        inkPressedAt = nil
    }

    func show(toast text: String) {
        chrome.show(toast: text)
    }

    private func makePanel(for screen: NSScreen) -> (CGRect, CanvasPanel, CanvasSurface) {
        let panel = CanvasPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = Self.level
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.acceptsMouseMovedEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.sharingType = .readOnly
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.maxY
        let origin = CGPoint(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY)
        let surface = CanvasSurface(model: model, origin: origin, frame: CGRect(origin: .zero, size: screen.frame.size))
        surface.autoresizingMask = [.width, .height]
        panel.contentView = surface
        panel.setFrame(screen.frame, display: false)
        return (screen.frame, panel, surface)
    }

    private func makeToolbar() -> NSPanel {
        let panel = CanvasPanel(contentRect: CGRect(x: 0, y: 0, width: 640, height: 120), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.acceptsKey = false
        panel.level = Self.toolbarLevel
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.sharingType = SimulationMode.panelSharing
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = CanvasToolbarHost(rootView: AnyView(CanvasToolbar(model: model, chrome: chrome).scaledToUISize().environment(app)))
        host.chrome = chrome
        host.scale = { [weak self] in self?.app?.preferences.uiSize.scale ?? 1 }
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        return panel
    }

    private func showToolbar(on screen: CGRect) {
        guard let toolbar else { return }
        let scale = app?.preferences.uiSize.scale ?? 1
        let visible = NSScreen.screens.first { $0.frame == screen }?.visibleFrame ?? screen
        toolbarScreen = screen
        chrome.compact = 900 * scale + 40 > visible.width
        let measured = chrome.contentSize
        let size = measured == .zero
            ? CGSize(width: min(900 * scale + 40, visible.width), height: (chrome.showsHelp ? 360 : 92) * scale)
            : CGSize(width: min(ceil(measured.width * scale), visible.width), height: ceil(measured.height * scale))
        toolbar.setFrame(CGRect(x: visible.midX - size.width / 2, y: visible.minY + 12, width: size.width, height: size.height), display: false)
        toolbar.orderFrontRegardless()
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }

    @ObservationIgnored private var chip: NSPanel?
    @ObservationIgnored private var chipTimer: Timer?

    private func showChip() {
        guard mode == .pinned else { return }
        chipBounds = nil
        let side = CanvasClearChip.size * (app?.preferences.uiSize.scale ?? 1)
        if let chip, abs(chip.frame.width - side) > 0.5 {
            chip.orderOut(nil)
            self.chip = nil
        }
        if chip == nil { chip = makeChip() }
        chipTimer?.invalidate()
        chipTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateChip() }
        }
        updateChip()
    }

    private func hideChip() {
        chipTimer?.invalidate()
        chipTimer = nil
        chip?.orderOut(nil)
    }

    @ObservationIgnored private var chipBounds: (count: Int, rect: CGRect)?

    private func updateChip() {
        guard mode == .pinned, let chip else {
            hideChip()
            return
        }
        if chipBounds?.count != model.items.count {
            chipBounds = (model.items.count, model.items.reduce(CGRect.null) { $0.union(model.bounds(of: $1)) })
        }
        let bounds = chipBounds?.rect ?? .null
        guard !bounds.isNull else {
            chip.orderOut(nil)
            return
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let appkit = CGRect(x: bounds.minX, y: primaryHeight - bounds.maxY, width: bounds.width, height: bounds.height)
        let size = chip.frame.size
        var origin = CGPoint(x: appkit.maxX - size.width / 2, y: appkit.maxY - size.height / 2)
        let corner = CGPoint(x: appkit.maxX, y: appkit.maxY)
        if let screen = (NSScreen.screens.first { $0.frame.contains(corner) } ?? NSScreen.screens.first { $0.frame.intersects(appkit) }) {
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX), visible.maxX - size.width)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - size.height)
        }
        let near = appkit.insetBy(dx: -48, dy: -48).contains(NSEvent.mouseLocation) || chip.frame.contains(NSEvent.mouseLocation)
        if near {
            if chip.frame.origin != origin { chip.setFrameOrigin(origin) }
            if !chip.isVisible { chip.orderFrontRegardless() }
        } else if chip.isVisible {
            chip.orderOut(nil)
        }
    }

    private func makeChip() -> NSPanel {
        let side = CanvasClearChip.size * (app?.preferences.uiSize.scale ?? 1)
        let panel = CanvasPanel(contentRect: CGRect(x: 0, y: 0, width: side, height: side), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.acceptsKey = false
        panel.level = Self.toolbarLevel
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.sharingType = SimulationMode.panelSharing
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: AnyView(CanvasClearChip { [weak self] in self?.clearDrawing() }.scaledToUISize().environment(app)))
        host.sizingOptions = []
        host.frame = panel.contentLayoutRect
        panel.contentView = host
        return panel
    }

    @concurrent
    nonisolated private static func target(at point: CGPoint) async -> Target? {
        guard AXIsProcessTrusted() else { return nil }
        return TargetResolver.target(at: point)
    }
}

nonisolated enum CanvasContext {
    static func capture() -> AppContext? {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != own else { return nil }
        let identity = AppIdentity(bundleID: app.bundleIdentifier, name: app.localizedName ?? "App", processID: app.processIdentifier)
        guard AXIsProcessTrusted() else { return AppContext(app: identity) }
        let window = AXElement.application(app.processIdentifier).child(kAXFocusedWindowAttribute)
        let url: URL? = window?.firstDescendant(maxDepth: 14, where: { $0.role == "AXWebArea" })?.attribute("AXURL")
        return AppContext(app: identity, windowTitle: window?.title, location: url.flatMap(ContextTracker.displayLocation))
    }
}
