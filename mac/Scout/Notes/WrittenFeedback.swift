import AppKit
import Carbon.HIToolbox
import Observation
@preconcurrency import ScreenCaptureKit
import ScoutCore
import UniformTypeIdentifiers

struct NoteProblem: Equatable {
    enum Action: Equatable {
        case screenRecording
        case changeShortcut
    }

    var message: String
    var action: Action?
}

extension NoteProblem.Action {
    var title: String {
        switch self {
        case .screenRecording: "Allow…"
        case .changeShortcut: "Change…"
        }
    }
}

nonisolated struct NoteCaptureInput: Sendable {
    var image: URL
    var attachments: [URL] = []
    var label: String?
    var mark: CGRect?
    var kind: NoteCapture.Kind = .canvas
    var targets: [Target] = []
    var crop: Walkthrough.Box?
    var scale: Double?
}

struct NoteSendRequest {
    var finished: FinishedWalkthrough
    var immediate: Bool
    var near: CGPoint
    var pressedAt: ContinuousClock.Instant
}

@Observable
final class WrittenFeedback {
    enum HotkeyState: Equatable {
        case on
        case taken(Int32)
        case off
    }

    static let defaultShortcut = KeyShortcut.writtenMode
    private static let shortcutKey = "shortcut.writtenNote"
    private static let movedKey = "shortcut.writtenNote.movedOffOptionCommandX"
    private static let movedToQKey = "shortcut.writtenNote.movedToControlOptionQ"

    let aim = NoteAim()
    @ObservationIgnored let card = NoteCardController()
    private(set) var draft: NoteDraft?
    private(set) var shortcut: KeyShortcut
    private(set) var hotkeyState: HotkeyState = .off
    private(set) var problem: NoteProblem?
    private(set) var pendingCaptures = 0 {
        didSet {
            guard pendingCaptures == 0, let immediate = queuedSend else { return }
            queuedSend = nil
            Task { [weak self] in self?.send(immediate: immediate) }
        }
    }
    private(set) var queuedSend: Bool?
    private(set) var isSending = false
    private(set) var lastTimings: [String: Double] = [:]
    var focusToken = 0

    @ObservationIgnored var present: ((NoteSendRequest) -> Void)?
    @ObservationIgnored var dropIntoBasket: ((FinishedWalkthrough) -> Bool)?
    @ObservationIgnored var basketIsOn: () -> Bool = { false }
    @ObservationIgnored var pointAtApiary: ((CGPoint, pid_t) async -> [JSONValue]?)?
    @ObservationIgnored var openScreenRecordingAccess: (() -> Void)?
    @ObservationIgnored var openShortcutSettings: (() -> Void)?
    @ObservationIgnored var clashes: ((KeyShortcut) -> String?)?
    @ObservationIgnored var onShortcutChange: () -> Void = {}
    @ObservationIgnored var uiScale: () -> CGFloat = { 1 }
    @ObservationIgnored var immediateShortcut: () -> KeyShortcut = { .immediateSend }
    @ObservationIgnored var drawShortcut: () -> String? = { nil }

    @ObservationIgnored private var hotkey: GlobalHotkey?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var previousApp: NSRunningApplication?
    @ObservationIgnored private var pressedAt: ContinuousClock.Instant = .now
    @ObservationIgnored private var thumbnails: [String: NSImage] = [:]
    @ObservationIgnored private var sending: [String: (draft: String, pressedAt: ContinuousClock.Instant, sentAt: ContinuousClock.Instant)] = [:]
    @ObservationIgnored private var content: SCShareableContent?
    @ObservationIgnored private var lastAnchor: NoteAnchor?
    @ObservationIgnored private var sendToken: UUID?
    private var inFlight: Set<String> = []
    private var dropped: Set<String> = []
    @ObservationIgnored private var laterAdjust: [String: NoteAimMark] = [:]
    @ObservationIgnored private var revisions: [String: Int] = [:]
    @ObservationIgnored private var slots: [String] = []
    @ObservationIgnored private var slotsDraft: String?
    @ObservationIgnored private var yieldedToCanvas = false
    @ObservationIgnored private var parkedMarks: [NoteAimMark]?
    private static let saveFailed = "Scout can't save this draft to disk, so it would be lost on quit. Keep the card open and copy the text somewhere safe."
    private static let interrupted = "Scout quit while this note was being sent, so it may have arrived already. Check before you send it again."

    init() {
        let defaults = UserDefaults.standard
        func load(_ key: String) -> KeyShortcut? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(KeyShortcut.self, from: $0) }
        }
        func same(_ a: KeyShortcut?, _ b: KeyShortcut) -> Bool {
            a?.keyCode == b.keyCode && a?.carbonModifiers == b.carbonModifiers
        }
        var saved = load(Self.shortcutKey)
        if !defaults.bool(forKey: Self.movedToQKey) {
            let upgrading = saved != nil || defaults.bool(forKey: Self.movedKey)
            let current = saved ?? (defaults.bool(forKey: Self.movedKey) ? KeyShortcut.previousWrittenMode : KeyShortcut.retiredWrittenMode)
            if same(current, .previousWrittenMode) || same(current, .retiredWrittenMode) {
                let others = (["shortcut.startScouting"] + SlotHotkeys.Slot.allCases.map(\.defaultsKey)).map(load)
                if others.contains(where: { same($0, Self.defaultShortcut) }) {
                    if let data = try? JSONEncoder().encode(current) { defaults.set(data, forKey: Self.shortcutKey) }
                    saved = current
                    NSLog("[scout-note] kept written notes on %@: another Scout shortcut uses %@", current.label, Self.defaultShortcut.label)
                } else {
                    defaults.removeObject(forKey: Self.shortcutKey)
                    saved = nil
                    if upgrading { NSLog("[scout-note] moved written notes from %@ to %@", current.label, Self.defaultShortcut.label) }
                }
            }
            defaults.set(true, forKey: Self.movedKey)
            defaults.set(true, forKey: Self.movedToQKey)
        }
        shortcut = saved ?? Self.defaultShortcut
    }

    var text: String {
        get { draft?.text ?? "" }
        set {
            guard !isSending else { return }
            ensureDraft()
            if draft?.text != newValue { draft?.lastBundle = nil }
            draft?.text = newValue
            persist()
        }
    }

    var captures: [NoteCapture] { draft?.captures ?? [] }

    var isEmpty: Bool { draft?.isEmpty ?? true }

    var isOpen: Bool { card.isOpen || aim.isActive }

    var capturing: Bool { pendingCaptures > 0 }

    var isShortcutTaken: Bool {
        if case .taken = hotkeyState { return true }
        return false
    }

    var waitingDraft: NoteDraft? {
        guard let draft, !draft.isEmpty, !isOpen else { return nil }
        return draft
    }

    var placeLine: String? {
        let place = captures.last?.place ?? draft?.place
        return place?.summary
    }

    var proofLine: String? {
        let place = draft?.proofCapture?.place ?? (draft?.place?.proofID != nil ? draft?.place : nil)
        guard let place, let id = place.proofID else { return nil }
        let proof = place.proofTitle.map { "“\($0)”" } ?? id
        let project = place.projectTitle ?? place.projectID
        return ["Proof \(proof)", project.map { "Project \($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    func start(unsent: Set<String>) {
        card.prepare(self)
        for stored in NoteStore.loadAll() {
            guard let bundle = stored.sending else { continue }
            if unsent.contains(bundle) {
                NoteStore.remove(stored.id)
                NSLog("[scout-note] %@ was handed to delivery before quit; it is listed under not delivered", stored.id)
            } else {
                var restored = stored
                restored.sending = nil
                restored.interrupted = true
                restored.lastBundle = FileManager.default.fileExists(atPath: WalkthroughBundle(id: bundle).directory.appendingPathComponent(WalkthroughBundle.entryName).path) ? bundle : nil
                NoteStore.save(restored)
                NSLog("[scout-note] %@ was being sent when Scout quit; restored as the draft", stored.id)
            }
        }
        restoreDraft()
        let hotkey = GlobalHotkey { [weak self] in self?.hotkeyPressed() }
        self.hotkey = hotkey
        register()
    }

    private func register() {
        guard let hotkey else { return }
        let status = hotkey.registerStatus(shortcut, exclusive: true)
        if status == noErr {
            if case .taken = hotkeyState { NSLog("[scout-note] %@ is free now; written notes are on it", shortcut.label) }
            hotkeyState = .on
            retry?.cancel()
            retry = nil
            if problem?.action == .changeShortcut { problem = nil }
            return
        }
        if hotkeyState != .taken(status) {
            NSLog("[scout-note] couldn't claim %@ for written notes (OSStatus %d): another app holds it. Change it in Settings → General", shortcut.label, status)
        }
        hotkeyState = .taken(status)
        guard retry == nil else { return }
        retry = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard let self, !Task.isCancelled, case .taken = self.hotkeyState else { return }
                self.register()
            }
        }
    }

    func retryHotkey() {
        if case .taken = hotkeyState { register() }
    }

    func updateShortcut(_ newShortcut: KeyShortcut) -> String? {
        if let clash = clashes?(newShortcut) {
            register()
            return clash
        }
        shortcut = newShortcut
        if let data = try? JSONEncoder().encode(newShortcut) { UserDefaults.standard.set(data, forKey: Self.shortcutKey) }
        retry?.cancel()
        retry = nil
        hotkey?.unregister()
        onShortcutChange()
        register()
        if case .taken = hotkeyState { return "\(newShortcut.label) is taken by another app too." }
        return nil
    }

    func suspendShortcut() {
        hotkey?.unregister()
    }

    func resumeShortcut() {
        register()
    }

    func simulateHotkey() {
        if hotkey?.sendPressedEvent() != noErr { hotkeyPressed() }
    }

    func hotkeyPressed() {
        if aim.isActive, aim.keyless {
            aim.takeKeys()
            return
        }
        if aim.isActive, aim.returnsToCard {
            aim.yieldKeys()
            card.refocus()
            return
        }
        if aim.isActive {
            aim.cancel()
            return
        }
        if card.isOpen {
            addCapture()
            return
        }
        let uptime = GlobalHotkey.lastPressTime
        let age = max(0, ProcessInfo.processInfo.systemUptime - uptime)
        pressedAt = .now - .seconds(uptime > 0 && age < 5 ? age : 0)
        open()
    }

    func open() {
        rememberFocus()
        restoreDraft()
        problem = hotkeyProblem ?? interruptedProblem
        if let draft, !draft.isEmpty {
            showCard(anchor: lastAnchor ?? anchor(for: draft))
            resumeSelection()
        } else {
            startAim(adding: false)
        }
    }

    func openCard() {
        rememberFocus()
        restoreDraft()
        problem = hotkeyProblem ?? interruptedProblem
        showCard(anchor: lastAnchor ?? draft.map(anchor(for:)) ?? .pointer(NSEvent.mouseLocation))
    }

    private var interruptedProblem: NoteProblem? {
        draft?.interrupted == true ? NoteProblem(message: Self.interrupted) : nil
    }

    private var hotkeyProblem: NoteProblem? {
        guard case .taken = hotkeyState else { return nil }
        return NoteProblem(message: (hotkeyState == .taken(GlobalHotkey.systemShortcutErr) ? "macOS uses \(shortcut.label) for a keyboard shortcut, so Scout can't." : "\(shortcut.label) is taken by another app, so Scout can't use it."), action: .changeShortcut)
    }

    func addCapture() {
        guard !aim.isActive, !isSending else { return }
        startAim(adding: true, keyless: card.isOpen)
    }

    func yieldToCanvas() {
        guard aim.isActive else { return }
        yieldedToCanvas = true
        parkedMarks = aim.marks
        aim.end()
        card.setAboveAim(false)
    }

    func reserve() -> (Bool) -> Void {
        pendingCaptures += 1
        var released = false
        return { [weak self] added in
            guard let self, !released else { return }
            released = true
            if !added, self.queuedSend != nil {
                self.queuedSend = nil
                self.problem = NoteProblem(message: "The drawing wasn't added, so the note wasn't sent. It's still in Canvas.")
            }
            self.pendingCaptures -= 1
        }
    }

    func canvasLeft() {
        guard yieldedToCanvas else { return }
        yieldedToCanvas = false
        resumeSelection()
    }

    private func startAim(adding: Bool, keyless: Bool = false) {
        guard NoteShooter.canCapture else {
            problem = NoteProblem(message: "Captures need Screen Recording for Scout. You can still write the note.", action: .screenRecording)
            showCard(anchor: lastAnchor ?? .pointer(NSEvent.mouseLocation))
            return
        }
        content = nil
        Task { [weak self] in
            let fetched = try? await NoteShooter.shareable()
            self?.content = fetched
        }
        aim.onFinish = { [weak self] result in self?.aimFinished(result) }
        aim.onAdd = { [weak self] mark in self?.added(mark) }
        aim.onClose = { [weak self] in self?.close() }
        aim.onReturn = { [weak self] in self?.card.refocus() }
        aim.onHold = { [weak self] id, window in self?.holdSlot(id, window: window) }
        aim.onRelease = { [weak self] id, captured in self?.releaseSlot(id, captured: captured) }
        aim.onNotice = { [weak self] message in self?.problem = NoteProblem(message: message) }
        aim.onAdjust = { [weak self] mark in self?.reshoot(mark) }
        aim.onRemove = { [weak self] id in
            guard let self else { return }
            if let capture = self.captures.first(where: { $0.id == id }) {
                self.remove(capture)
            } else if self.inFlight.contains(id) {
                self.dropped.insert(id)
                self.laterAdjust[id] = nil
                self.renumberMarks()
            }
        }
        aim.cardFrame = { [weak self] in
            guard let self, self.card.isOpen, let frame = self.card.frame else { return nil }
            return CGRect(x: frame.minX, y: NoteAim.primaryHeight - frame.maxY, width: frame.width, height: frame.height)
        }
        if card.isOpen, !keyless { card.hide() }
        aim.begin(adding: adding, existing: captures.count, keyless: keyless)
        if keyless { card.setAboveAim(true) }
    }

    private func added(_ mark: NoteAimMark) {
        aim.yieldKeys()
        card.setAboveAim(true)
        if !card.isOpen {
            let frame = mark.window?.frame ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }.map { CGRect(x: $0.frame.minX, y: NoteAim.primaryHeight - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
            if let frame { showCard(anchor: .window(frame)) }
        }
        capture(mark.result, id: mark.id, show: true, moveCard: false)
        Task { [weak self] in
            let fetched = try? await NoteShooter.shareable()
            if let fetched { self?.content = fetched }
        }
    }

    private func holdSlot(_ id: String, window: NoteWindow?) {
        ensureDraft()
        _ = orderedIDs()
        inFlight.insert(id)
        if !slots.contains(id) { slots.append(id) }
        pendingCaptures += 1
        aim.yieldKeys()
        card.setAboveAim(true)
        if !card.isOpen {
            let frame = window?.frame ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }.map { CGRect(x: $0.frame.minX, y: NoteAim.primaryHeight - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
            if let frame { showCard(anchor: .window(frame)) }
        } else {
            card.refocus()
        }
        renumberMarks()
    }

    private func releaseSlot(_ id: String, captured: Bool) {
        if !captured {
            inFlight.remove(id)
            slots.removeAll { $0 == id }
            if queuedSend != nil {
                queuedSend = nil
                problem = NoteProblem(message: "The selection was cancelled before it was ready, so the note wasn't sent.")
            }
            renumberMarks()
        }
        pendingCaptures -= 1
    }

    private func reshoot(_ mark: NoteAimMark) {
        if inFlight.contains(mark.id), !captures.contains(where: { $0.id == mark.id }) {
            laterAdjust[mark.id] = mark
            return
        }
        guard let draftID = draft?.id, captures.contains(where: { $0.id == mark.id }) else { return }
        let revision = (revisions[mark.id] ?? 0) + 1
        revisions[mark.id] = revision
        pendingCaptures += 1
        let fallback = previousApp?.processIdentifier
        let rect = mark.rect
        let window = mark.window
        let id = mark.id
        Task {
            defer { pendingCaptures -= 1 }
            do {
                async let placed = Self.resolvePlace(window: window, fallback: fallback)
                let shot = try await NoteShooter.capture(mark: rect, window: window, includeWindow: true, content: nil)
                let stamp = String(UUID().uuidString.lowercased().prefix(6))
                let file = "\(id)-\(stamp).png"
                let windowFile = shot.window == nil ? nil : "\(id)-\(stamp)-window.png"
                guard await NoteShooter.writePNG(shot.crop, to: NoteStore.file(file, in: draftID)) else { throw NoteShotError.failed("couldn't write the image") }
                if let image = shot.window, let windowFile, !(await NoteShooter.writePNG(image, to: NoteStore.file(windowFile, in: draftID))) {
                    NoteStore.removeFile(file, in: draftID)
                    NoteStore.removeFile(windowFile, in: draftID)
                    throw NoteShotError.failed("couldn't write the image")
                }
                var place = await placed
                var stack: [JSONValue]?
                if place.isApiary, let window, let pointAtApiary {
                    stack = await pointAtApiary(CGPoint(x: rect.midX, y: rect.midY), window.pid)
                    if let stack { NoteShooter.apply(stack: stack, to: &place) }
                }
                guard revisions[id] == revision, !isSending, draft?.id == draftID, let at = draft?.captures.firstIndex(where: { $0.id == id }) else {
                    NoteStore.removeFile(file, in: draftID)
                    if let windowFile { NoteStore.removeFile(windowFile, in: draftID) }
                    return
                }
                let previous = draft!.captures[at]
                var item = previous
                let stale = [item.file, item.windowFile].compactMap { $0 }.filter { $0 != file && $0 != windowFile }
                item.kind = .region
                item.file = file
                item.label = nil
                item.role = nil
                item.ancestry = []
                item.stack = stack
                item.place = place
                item.mark = Walkthrough.Box(x: rect.minX, y: rect.minY, w: rect.width, h: rect.height)
                item.crop = Walkthrough.Box(x: shot.cropRect.minX, y: shot.cropRect.minY, w: shot.cropRect.width, h: shot.cropRect.height)
                item.scale = shot.scale
                item.windowFile = windowFile
                item.windowBox = shot.windowRect.map { Walkthrough.Box(x: $0.minX, y: $0.minY, w: $0.width, h: $0.height) }
                item.windowScale = shot.windowScale
                item.capturedAt = Date()
                draft?.captures[at] = item
                draft?.lastBundle = nil
                guard persist() else {
                    queuedSend = nil
                    draft?.captures[at] = previous
                    NoteStore.removeFile(file, in: draftID)
                    if let windowFile { NoteStore.removeFile(windowFile, in: draftID) }
                    if let box = previous.mark { aim.restoreRect(id, CGRect(x: box.x, y: box.y, width: box.w, height: box.h)) }
                    return
                }
                thumbnails[item.id] = nil
                stale.forEach { NoteStore.removeFile($0, in: draftID) }
                NSLog("[scout-note] adjusted %@ to %@", item.id, item.title)
            } catch {
                queuedSend = nil
                if revisions[id] == revision, let box = captures.first(where: { $0.id == id })?.mark {
                    aim.restoreRect(id, CGRect(x: box.x, y: box.y, width: box.w, height: box.h))
                }
                problem = NoteProblem(message: "The capture failed: \(error.localizedDescription)")
            }
        }
    }

    private func aimFinished(_ result: NoteAimResult?) {
        switch result {
        case nil:
            if aim.adding || !isEmpty {
                showCard(anchor: lastAnchor ?? .pointer(NSEvent.mouseLocation))
            } else {
                close()
            }
        case .write:
            showCard(anchor: lastAnchor ?? .pointer(NSEvent.mouseLocation))
        case .some(let result):
            capture(result)
        }
    }

    private func capture(_ result: NoteAimResult, id: String? = nil, show: Bool = true, moveCard: Bool = true) {
        switch result {
        case .element(let element, let window):
            capture(.element, mark: element.rect, window: window, element: element, id: id, show: show, moveCard: moveCard)
        case .region(let rect, let window):
            capture(.region, mark: rect, window: window, element: nil, id: id, show: show, moveCard: moveCard)
        case .window(let window):
            capture(.window, mark: window.frame, window: window, element: nil, id: id, show: show, moveCard: moveCard)
        case .write:
            break
        }
    }

    private func capture(_ kind: NoteCapture.Kind, mark: CGRect, window: NoteWindow?, element: NoteElement?, id: String?, show: Bool, moveCard: Bool) {
        ensureDraft()
        guard let draftID = draft?.id else { return }
        pendingCaptures += 1
        problem = nil
        if show {
            if moveCard || !card.isOpen {
                showCard(anchor: kind == .window ? .window(mark) : .mark(mark, window: window?.frame))
            } else {
                card.refocus()
            }
        }
        let content = content
        let fallback = previousApp?.processIdentifier
        let started = ContinuousClock.now
        let id = id ?? NoteAim.newID()
        _ = orderedIDs()
        inFlight.insert(id)
        if !slots.contains(id) { slots.append(id) }
        renumberMarks()
        Task {
            defer {
                pendingCaptures -= 1
                inFlight.remove(id)
                laterAdjust[id] = nil
            }
            do {
                async let placed = Self.resolvePlace(window: window, fallback: fallback)
                let shot = if kind == .window, let window {
                    try await NoteShooter.capture(window: window, content: content)
                } else {
                    try await NoteShooter.capture(mark: mark, window: window, includeWindow: true, content: content)
                }
                let file = "\(id).png"
                var windowFile = shot.window == nil ? nil : "\(id)-window.png"
                guard await NoteShooter.writePNG(shot.crop, to: NoteStore.file(file, in: draftID)) else { throw NoteShotError.failed("couldn't write the image") }
                if let image = shot.window, let name = windowFile, !(await NoteShooter.writePNG(image, to: NoteStore.file(name, in: draftID))) {
                    NoteStore.removeFile(name, in: draftID)
                    windowFile = nil
                }
                var place = await placed
                var stack: [JSONValue]?
                if place.isApiary, let window, let pointAtApiary {
                    stack = await pointAtApiary(CGPoint(x: mark.midX, y: mark.midY), window.pid)
                    if let stack { NoteShooter.apply(stack: stack, to: &place) }
                }
                let item = NoteCapture(
                    id: id,
                    kind: kind,
                    file: file,
                    windowFile: windowFile,
                    capturedAt: Date(),
                    mark: Walkthrough.Box(x: mark.minX, y: mark.minY, w: mark.width, h: mark.height),
                    crop: Walkthrough.Box(x: shot.cropRect.minX, y: shot.cropRect.minY, w: shot.cropRect.width, h: shot.cropRect.height),
                    scale: shot.scale,
                    windowBox: shot.windowRect.map { Walkthrough.Box(x: $0.minX, y: $0.minY, w: $0.width, h: $0.height) },
                    windowScale: shot.windowScale,
                    label: element?.title,
                    role: element?.role,
                    ancestry: element?.ancestry ?? [],
                    stack: stack,
                    place: place
                )
                if dropped.remove(id) != nil {
                    NoteStore.removeFile(file, in: draftID)
                    if let windowFile { NoteStore.removeFile(windowFile, in: draftID) }
                    NSLog("[scout-note] dropped %@: removed before its picture was ready", id)
                    return
                }
                append(item, to: draftID)
                NSLog("[scout-note] captured %@ %@ in %.0f ms", kind.rawValue, item.title, (ContinuousClock.now - started).seconds * 1000)
                if let later = laterAdjust.removeValue(forKey: id) { reshoot(later) }
            } catch let error as NoteShotError {
                aim.removeMark(id)
                dropped.remove(id)
                queuedSend = nil
                if case .noPermission = error {
                    problem = NoteProblem(message: "Captures need Screen Recording for Scout. You can still write the note.", action: .screenRecording)
                } else {
                    problem = NoteProblem(message: error.localizedDescription)
                }
            } catch {
                aim.removeMark(id)
                dropped.remove(id)
                queuedSend = nil
                problem = NoteProblem(message: "The capture failed: \(error.localizedDescription)")
            }
        }
    }

    @concurrent
    nonisolated private static func resolvePlace(window: NoteWindow?, fallback: pid_t?) async -> NotePlace {
        NoteShooter.place(of: window, fallback: fallback)
    }

    private func append(_ capture: NoteCapture, to draftID: String) {
        if draft?.id == draftID {
            let order = orderedIDs()
            let rank = order.firstIndex(of: capture.id) ?? Int.max
            let current = captures
            let index = min(current.filter { (order.firstIndex(of: $0.id) ?? Int.max) < rank }.count, current.count)
            draft?.captures.insert(capture, at: index)
            draft?.lastBundle = nil
            if draft?.place == nil { draft?.place = capture.place }
            persist()
            renumberMarks()
        } else if var stored = NoteStore.loadAll().first(where: { $0.id == draftID }) {
            stored.captures.append(capture)
            stored.updatedAt = Date()
            NoteStore.save(stored)
        }
    }

    func remove(_ capture: NoteCapture) {
        guard let draftID = draft?.id, !isSending else { return }
        draft?.captures.removeAll { $0.id == capture.id }
        draft?.lastBundle = nil
        persist()
        NoteStore.removeFile(capture.file, in: draftID)
        if let windowFile = capture.windowFile { NoteStore.removeFile(windowFile, in: draftID) }
        thumbnails[capture.id] = nil
        revisions[capture.id] = nil
        if aim.isActive {
            aim.removeMark(capture.id)
            renumberMarks()
        }
        if !aim.returnsToCard { card.refocus() }
    }

    func removeLastCapture() {
        guard let last = captures.last else { return }
        remove(last)
    }

    func thumbnail(_ capture: NoteCapture) -> NSImage? {
        if let cached = thumbnails[capture.id] { return cached }
        guard let draftID = draft?.id, let image = NSImage(contentsOf: NoteStore.file(capture.file, in: draftID)) else { return nil }
        thumbnails[capture.id] = image
        return image
    }

    func pasteImages(from board: NSPasteboard = .general) -> Bool {
        guard !isSending else { return true }
        var images: [(NoteImage, String?)] = []
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true, .urlReadingContentsConformToTypes: [UTType.image.identifier]]
        if let urls = board.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            for url in urls {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
                images.append((NoteImage(image: image), url.lastPathComponent))
            }
        } else if let types = board.types, !types.contains(.string), types.contains(.png) || types.contains(.tiff),
                  let image = NSImage(pasteboard: board)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            images.append((NoteImage(image: image), nil))
        }
        guard !images.isEmpty else { return false }
        ensureDraft()
        guard let draftID = draft?.id else { return false }
        pendingCaptures += 1
        Task {
            defer { pendingCaptures -= 1 }
            for (image, name) in images {
                let id = "c" + String(UUID().uuidString.lowercased().prefix(8))
                let file = "\(id).png"
                guard await NoteShooter.writePNG(image, to: NoteStore.file(file, in: draftID)) else {
                    queuedSend = nil
                    problem = NoteProblem(message: "Scout couldn't save a pasted image, so the note wasn't sent.")
                    continue
                }
                let size = Walkthrough.Box(x: 0, y: 0, w: Double(image.image.width), h: Double(image.image.height))
                append(NoteCapture(id: id, kind: .pasted, file: file, capturedAt: Date(), crop: size, scale: 1, label: name ?? "Pasted image"), to: draftID)
            }
            NSLog("[scout-note] pasted %d image(s)", images.count)
        }
        return true
    }

    func compose(_ inputs: [NoteCaptureInput], place: NotePlace? = nil, text: String? = nil) {
        rememberFocus()
        restoreDraft()
        ensureDraft()
        guard let draftID = draft?.id else { return }
        let manager = FileManager.default
        try? manager.createDirectory(at: NoteStore.folder(draftID), withIntermediateDirectories: true)
        for input in inputs {
            let id = "c" + String(UUID().uuidString.lowercased().prefix(8))
            let file = "\(id).\(input.image.pathExtension.isEmpty ? "png" : input.image.pathExtension)"
            guard (try? manager.copyItem(at: input.image, to: NoteStore.file(file, in: draftID))) != nil else { continue }
            let attachments = input.attachments.compactMap { url -> String? in
                let name = "\(id)-\(url.lastPathComponent)"
                return (try? manager.copyItem(at: url, to: NoteStore.file(name, in: draftID))) == nil ? nil : name
            }
            let mark = input.mark.map { Walkthrough.Box(x: $0.minX, y: $0.minY, w: $0.width, h: $0.height) }
            var capture = NoteCapture(id: id, kind: input.kind, file: file, attachments: attachments, capturedAt: Date(), mark: mark, label: input.label, place: place, targets: input.targets.isEmpty ? nil : input.targets)
            capture.crop = input.crop
            capture.scale = input.scale
            draft?.captures.append(capture)
        }
        if let place, draft?.place == nil { draft?.place = place }
        if let text, !text.isEmpty {
            let existing = draft?.trimmed ?? ""
            draft?.text = existing.isEmpty ? text : existing + "\n" + text
        }
        persist()
        if basketIsOn() {
            send(immediate: false)
            return
        }
        let mark = inputs.first?.mark
        showCard(anchor: mark.map { .mark($0, window: nil) } ?? .pointer(NSEvent.mouseLocation))
    }

    var openDraftID: String? {
        guard card.isOpen, !isSending else { return nil }
        ensureDraft()
        return draft?.id
    }

    func attach(_ inputs: [NoteCaptureInput], text: String?, to draftID: String) -> Bool {
        guard card.isOpen, !isSending, var staged = draft, staged.id == draftID, !inputs.isEmpty else { return false }
        let manager = FileManager.default
        try? manager.createDirectory(at: NoteStore.folder(draftID), withIntermediateDirectories: true)
        var written: [String] = []
        func undo() -> Bool {
            written.forEach { NoteStore.removeFile($0, in: draftID) }
            return false
        }
        for input in inputs {
            let id = "c" + String(UUID().uuidString.lowercased().prefix(8))
            let file = "\(id).\(input.image.pathExtension.isEmpty ? "png" : input.image.pathExtension)"
            guard (try? manager.copyItem(at: input.image, to: NoteStore.file(file, in: draftID))) != nil else { return undo() }
            written.append(file)
            var attachments: [String] = []
            for url in input.attachments {
                let name = "\(id)-\(url.lastPathComponent)"
                guard (try? manager.copyItem(at: url, to: NoteStore.file(name, in: draftID))) != nil else { return undo() }
                written.append(name)
                attachments.append(name)
            }
            let mark = input.mark.map { Walkthrough.Box(x: $0.minX, y: $0.minY, w: $0.width, h: $0.height) }
            var capture = NoteCapture(id: id, kind: input.kind, file: file, attachments: attachments, capturedAt: Date(), mark: mark, label: input.label, targets: input.targets.isEmpty ? nil : input.targets)
            capture.crop = input.crop
            capture.scale = input.scale
            staged.captures.append(capture)
        }
        if let text, !text.isEmpty {
            let existing = staged.trimmed
            staged.text = existing.isEmpty ? text : existing + "\n" + text
        }
        staged.lastBundle = nil
        staged.updatedAt = Date()
        guard NoteStore.save(staged) else { return undo() }
        draft = staged
        return true
    }

    func perform(_ action: NoteProblem.Action) {
        switch action {
        case .screenRecording:
            close()
            openScreenRecordingAccess?()
        case .changeShortcut:
            close()
            openShortcutSettings?()
        }
    }

    func send(immediate: Bool) {
        if capturing, !isSending, card.isOpen {
            queuedSend = immediate
            return
        }
        queuedSend = nil
        guard var draft, !draft.isEmpty, !capturing, !isSending else {
            NSSound.beep()
            return
        }
        draft.immediate = immediate
        draft.interrupted = nil
        self.draft = draft
        persist()
        isSending = true
        if aim.isActive { parkedMarks = aim.marks }
        aim.end()
        card.setAboveAim(false)
        let token = UUID()
        sendToken = token
        let near = card.frame.map { CGPoint(x: $0.minX - 12, y: $0.maxY + 12) } ?? NSEvent.mouseLocation
        let pressedAt = pressedAt
        let started = ContinuousClock.now
        Task {
            defer { isSending = false }
            do {
                let reused = await NoteBundle.reuse(draft.lastBundle)
                let (directory, walkthrough) = if let reused { reused } else { try await NoteBundle.write(draft) }
                if reused != nil { NSLog("[scout-note] %@ resends %@ unchanged, so delivery can recognise it", draft.id, walkthrough.id) }
                guard sendToken == token else {
                    if reused == nil { try? FileManager.default.removeItem(at: directory) }
                    NSLog("[scout-note] %@ closed while it was being written; kept as the draft", draft.id)
                    return
                }
                sendToken = nil
                let finished = FinishedWalkthrough(directory: directory, walkthrough: walkthrough, timings: [:])
                var handed = draft
                handed.sending = walkthrough.id
                guard NoteStore.save(handed) else {
                    try? FileManager.default.removeItem(at: directory)
                    problem = NoteProblem(message: Self.saveFailed)
                    card.refocus()
                    return
                }
                sending[walkthrough.id] = (handed.id, pressedAt, .now)
                self.draft = nil
                thumbnails = [:]
                problem = nil
                lastAnchor = nil
                card.hide()
                aim.end()
                lastTimings = ["hotkeyToSend": (started - pressedAt).seconds * 1000, "bundleWrite": (ContinuousClock.now - started).seconds * 1000]
                NSLog("[scout-note] %@ written as %@ with %d capture(s) in %.0f ms%@", handed.id, walkthrough.id, handed.captures.count, (ContinuousClock.now - started).seconds * 1000, immediate ? ", immediate" : "")
                if basketIsOn(), let dropIntoBasket, dropIntoBasket(finished) {
                    settled(walkthrough.id, delivered: true)
                    restoreFocus()
                    return
                }
                present?(NoteSendRequest(finished: finished, immediate: immediate, near: near, pressedAt: pressedAt))
            } catch {
                problem = NoteProblem(message: "The note couldn't be saved for sending: \(error.localizedDescription)")
                card.refocus()
            }
        }
    }

    func owns(_ walkthroughID: String?) -> Bool {
        walkthroughID.map { sending[$0] != nil } ?? false
    }

    func immediate(_ walkthroughID: String?) -> Bool {
        guard let walkthroughID, let entry = sending[walkthroughID] else { return false }
        return NoteStore.loadAll().first { $0.id == entry.draft }?.immediate ?? false
    }

    func returnFromPicker(_ walkthroughID: String, directory: URL?) {
        guard let entry = sending.removeValue(forKey: walkthroughID), var stored = NoteStore.loadAll().first(where: { $0.id == entry.draft }) else { return }
        stored.sending = nil
        NoteStore.save(stored)
        if let directory { try? FileManager.default.removeItem(at: directory) }
        draft = stored
        showCard(anchor: lastAnchor ?? anchor(for: stored))
        resumeSelection()
    }

    func settled(_ walkthroughID: String, delivered: Bool) {
        guard let entry = sending.removeValue(forKey: walkthroughID) else { return }
        NoteStore.remove(entry.draft)
        let total = (ContinuousClock.now - entry.pressedAt).seconds * 1000
        lastTimings["hotkeyToSent"] = total
        lastTimings["sendToSent"] = (ContinuousClock.now - entry.sentAt).seconds * 1000
        NSLog("[scout-note] %@ %@ %.0f ms after the hotkey", walkthroughID, delivered ? "sent" : "not delivered, kept in the menu", total)
    }

    func close() {
        sendToken = nil
        queuedSend = nil
        parkedMarks = nil
        aim.end()
        card.hide()
        if let draft, draft.isEmpty, inFlight.subtracting(dropped).isEmpty {
            NoteStore.remove(draft.id)
            self.draft = nil
            thumbnails = [:]
            lastAnchor = nil
        } else {
            persist()
        }
        restoreFocus()
    }

    func discardDraft() {
        guard let draft else { return }
        NoteStore.remove(draft.id)
        self.draft = nil
        thumbnails = [:]
        problem = nil
        if card.isOpen { close() }
    }

    private func showCard(anchor: NoteAnchor) {
        card.prepare(self)
        lastAnchor = anchor
        card.setAboveAim(aim.isActive && aim.keyless)
        card.show(anchor: anchor)
    }

    private func anchor(for draft: NoteDraft) -> NoteAnchor {
        guard let mark = draft.captures.last(where: { $0.kind != .pasted })?.mark else { return .pointer(NSEvent.mouseLocation) }
        return .mark(CGRect(x: mark.x, y: mark.y, width: mark.w, height: mark.h), window: nil)
    }

    private func ensureDraft() {
        guard draft == nil else { return }
        draft = NoteDraft()
    }

    private func restoreDraft() {
        guard draft == nil else { return }
        draft = NoteStore.loadAll().first { $0.sending == nil && !$0.isEmpty }
    }

    @discardableResult
    private func persist() -> Bool {
        guard var current = draft else { return false }
        current.updatedAt = Date()
        draft = current
        guard !current.isEmpty || FileManager.default.fileExists(atPath: NoteStore.folder(current.id).path) else { return true }
        if NoteStore.save(current) {
            if problem?.message == Self.saveFailed { problem = nil }
            return true
        }
        problem = NoteProblem(message: Self.saveFailed)
        return false
    }

    func orderedIDs() -> [String] {
        if slotsDraft != draft?.id {
            slots = captures.map(\.id)
            slotsDraft = draft?.id
        }
        let live = Set(captures.map(\.id)).union(inFlight.subtracting(dropped))
        slots.removeAll { !live.contains($0) }
        for capture in captures where !slots.contains(capture.id) { slots.append(capture.id) }
        return slots
    }

    private func renumberMarks() {
        guard aim.isActive else { return }
        aim.renumber(orderedIDs())
    }

    private func recentMarks() -> [NoteAimMark] {
        let since = Date().addingTimeInterval(-600)
        return captures.compactMap { capture in
            guard capture.capturedAt > since, let box = capture.mark else { return nil }
            let rect = CGRect(x: box.x, y: box.y, width: box.w, height: box.h)
            switch capture.kind {
            case .element:
                return NoteAimMark(id: capture.id, kind: .element(NoteElement(rect: rect, role: capture.role, label: capture.label, identifier: nil, ancestry: capture.ancestry)), rect: rect, window: NoteShooter.window(at: CGPoint(x: rect.midX, y: rect.midY)))
            case .region, .window:
                return NoteAimMark(id: capture.id, kind: .region, rect: rect, window: NoteShooter.window(at: CGPoint(x: rect.midX, y: rect.midY)))
            case .pasted, .canvas:
                return nil
            }
        }
    }

    func resumeSelection() {
        guard card.isOpen, !isSending, !aim.isActive, NoteShooter.canCapture else { return }
        startAim(adding: true, keyless: true)
        let ids = Set(captures.map(\.id))
        aim.restore(parkedMarks.map { $0.filter { ids.contains($0.id) } } ?? recentMarks())
        parkedMarks = nil
        renumberMarks()
        card.refocus()
    }

    private func rememberFocus() {
        guard !isOpen else { return }
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? previousApp : front
    }

    private func restoreFocus() {
        guard let previousApp, !previousApp.isTerminated, NSApp.isActive else { return }
        previousApp.activate()
    }

    var focusState: [String: Any] {
        [
            "frontmost": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "",
            "previous": previousApp?.bundleIdentifier ?? "",
            "scoutActive": NSApp.isActive,
        ]
    }
}
