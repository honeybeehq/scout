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
    private(set) var pendingCaptures = 0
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
    @ObservationIgnored var immediateShortcut: () -> KeyShortcut = { .immediateSend }

    @ObservationIgnored private var hotkey: GlobalHotkey?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var previousApp: NSRunningApplication?
    @ObservationIgnored private var pressedAt: ContinuousClock.Instant = .now
    @ObservationIgnored private var thumbnails: [String: NSImage] = [:]
    @ObservationIgnored private var sending: [String: (draft: String, pressedAt: ContinuousClock.Instant, sentAt: ContinuousClock.Instant)] = [:]
    @ObservationIgnored private var content: SCShareableContent?
    @ObservationIgnored private var lastAnchor: NoteAnchor?
    @ObservationIgnored private var sendToken: UUID?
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
        startAim(adding: true)
    }

    private func startAim(adding: Bool) {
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
        if card.isOpen { card.hide() }
        aim.begin(adding: adding)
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
        case .element(let element, let window):
            capture(.element, mark: element.rect, window: window, element: element)
        case .region(let rect, let window):
            capture(.region, mark: rect, window: window, element: nil)
        case .window(let window):
            capture(.window, mark: window.frame, window: window, element: nil)
        }
    }

    private func capture(_ kind: NoteCapture.Kind, mark: CGRect, window: NoteWindow?, element: NoteElement?) {
        ensureDraft()
        guard let draftID = draft?.id else { return }
        pendingCaptures += 1
        problem = nil
        showCard(anchor: kind == .window ? .window(mark) : .mark(mark, window: window?.frame))
        let content = content
        let fallback = previousApp?.processIdentifier
        let started = ContinuousClock.now
        Task {
            defer { pendingCaptures -= 1 }
            do {
                async let placed = Self.resolvePlace(window: window, fallback: fallback)
                let shot = if kind == .window, let window {
                    try await NoteShooter.capture(window: window, content: content)
                } else {
                    try await NoteShooter.capture(mark: mark, window: window, includeWindow: true, content: content)
                }
                let id = "c" + String(UUID().uuidString.lowercased().prefix(8))
                let file = "\(id).png"
                let windowFile = shot.window == nil ? nil : "\(id)-window.png"
                guard await NoteShooter.writePNG(shot.crop, to: NoteStore.file(file, in: draftID)) else { throw NoteShotError.failed("couldn't write the image") }
                if let image = shot.window, let windowFile { _ = await NoteShooter.writePNG(image, to: NoteStore.file(windowFile, in: draftID)) }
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
                append(item, to: draftID)
                NSLog("[scout-note] captured %@ %@ in %.0f ms", kind.rawValue, item.title, (ContinuousClock.now - started).seconds * 1000)
            } catch let error as NoteShotError {
                if case .noPermission = error {
                    problem = NoteProblem(message: "Captures need Screen Recording for Scout. You can still write the note.", action: .screenRecording)
                } else {
                    problem = NoteProblem(message: error.localizedDescription)
                }
            } catch {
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
            draft?.captures.append(capture)
            draft?.lastBundle = nil
            if draft?.place == nil { draft?.place = capture.place }
            persist()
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
        card.refocus()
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
                guard await NoteShooter.writePNG(image, to: NoteStore.file(file, in: draftID)) else { continue }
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

    var openDraftID: String? { card.isOpen && !isSending ? draft?.id : nil }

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
        guard var draft, !draft.isEmpty, !capturing, !isSending else {
            NSSound.beep()
            return
        }
        draft.immediate = immediate
        draft.interrupted = nil
        self.draft = draft
        persist()
        isSending = true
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
        aim.end()
        card.hide()
        if let draft, draft.isEmpty {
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

    private func persist() {
        guard var current = draft else { return }
        current.updatedAt = Date()
        draft = current
        guard !current.isEmpty || FileManager.default.fileExists(atPath: NoteStore.folder(current.id).path) else { return }
        if NoteStore.save(current) {
            if problem?.message == Self.saveFailed { problem = nil }
        } else {
            problem = NoteProblem(message: Self.saveFailed)
        }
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
