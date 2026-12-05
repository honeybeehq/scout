import AppKit
import Observation
import ScoutCore
import SwiftUI

struct PendingBatch: Equatable {
    var held: Set<String> = []
    var intent: ScoutEnvelope.Intent
    var started: Date
    var seconds: Double
    var automatic: Bool
}

@Observable
final class BasketSendModel {
    enum Phase: Equatable {
        case hidden
        case added(Int)
        case notice(String, symbol: String, action: String?, closable: Bool)
        case resolving(Int)
        case ready
        case sending
        case done(String, caution: Bool)
    }

    private(set) var phase: Phase = .hidden
    private(set) var targets: [ApiaryTarget] = []
    private(set) var groups: [BasketGroup] = []
    private(set) var leftOut: [BasketItem] = []
    private(set) var unsorted: [BasketItem] = []
    private(set) var finishing: [BasketItem] = []
    private(set) var saved: Set<String> = []
    private(set) var waiting = 0
    private(set) var retryable = false
    private(set) var released: Set<String> = []
    private(set) var pending: PendingBatch?
    private(set) var problem: String?
    private(set) var automaticSending = false
    var selection: String?
    var expanded: String?
    private(set) var finding = false
    private(set) var findQuery = ""
    private(set) var findSelection = 0
    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var holding: Task<Void, Never>?
    @ObservationIgnored var keystrokes = 0

    var immediateShortcut: () -> KeyShortcut = { .immediateSend }
    var onAssign: ((BasketItem, ApiaryTarget) -> Void)?
    var onRelease: (([BasketGroup], ScoutEnvelope.Intent, Bool) -> Void)?
    var onClose: (() -> Void)?
    var onReview: (() -> Void)?
    var onEmpty: (() -> Void)?
    var onDelete: ((BasketItem) -> Basket.Emptied?)?
    var onRestoreDeleted: ((Basket.Emptied) -> Bool)?
    var onRefuse: ((String) -> Void)?

    enum Undo {
        case leftOut(BasketItem)
        case deleted(BasketItem, Basket.Emptied)

        var id: String {
            switch self {
            case .leftOut(let item), .deleted(let item, _): item.id
            }
        }
    }

    @ObservationIgnored private var history: [Undo] = []
    @ObservationIgnored private var rank: [String: Int] = [:]
    @ObservationIgnored private var nextRank = 0

    private func rankLast(_ id: String) {
        rank[id] = nextRank
        nextRank += 1
    }
    var onNoticeAction: (() -> Void)?
    var onRetry: (() -> Void)?
    var onUndo: ((Set<String>) -> Void)?

    var items: [BasketItem] { groups.flatMap(\.items) }

    var selectable: [BasketItem] { items + unsorted }

    func contains(_ id: String) -> Bool {
        selectable.contains { $0.id == id } || leftOut.contains { $0.id == id }
    }

    var count: Int { items.count }

    var isCompact: Bool {
        switch phase {
        case .added, .notice, .done: true
        default: false
        }
    }

    var selectedItem: BasketItem? { selectable.first { $0.id == selection } }

    func isLocked(_ item: BasketItem) -> Bool {
        item.isAttempted && !unsorted.contains { $0.id == item.id }
    }

    var sendCount: Int { count + finishing.count }

    var summary: String {
        let captures = count == 1 ? "1 capture" : "\(count) captures"
        let places = groups.count == 1 ? "1 destination" : "\(groups.count) destinations"
        var parts = groups.isEmpty ? [] : ["\(captures) to \(places)"]
        let held = finishing.filter { isHeld($0.id) }.count
        if held > 0 { parts.append(groups.isEmpty ? (held == 1 ? "1 recording is still saving" : "\(held) recordings are still saving") : "\(held) still saving") }
        if finishing.count > held { parts.append("\(finishing.count - held) for the next send") }
        if !unsorted.isEmpty { parts.append("\(unsorted.count) without a destination") }
        return parts.isEmpty ? "Nothing to send" : parts.joined(separator: " · ")
    }

    func isHeld(_ id: String) -> Bool {
        if let pending { return pending.held.contains(id) }
        if phase == .sending { return released.contains(id) }
        return true
    }

    func setFinishing(_ items: [BasketItem]) {
        let listed = Set(items.map(\.id))
        let kept = finishing.filter { saved.contains($0.id) && !listed.contains($0.id) }
        finishing = kept + items.filter { !contains($0.id) }
        saved.formIntersection(finishing.map(\.id))
    }

    func dropFinishing(_ id: String) {
        finishing.removeAll { $0.id == id }
        saved.remove(id)
    }

    func markSaved(_ id: String) {
        guard finishing.contains(where: { $0.id == id }) else { return }
        saved.insert(id)
    }

    func adopt(_ item: BasketItem, to target: ApiaryTarget?) {
        guard editable else {
            markSaved(item.id)
            return
        }
        finishing.removeAll { $0.id == item.id }
        saved.remove(item.id)
        if rank[item.id] == nil { rankLast(item.id) }
        groups = groups.map { group in
            var group = group
            group.items.removeAll { $0.id == item.id }
            return group
        }.filter { !$0.items.isEmpty }
        unsorted.removeAll { $0.id == item.id }
        if let target {
            if !groups.contains(where: { $0.target.key == target.key }), !order.contains(target.key) { order.insert(target.key, at: min(groups.count, order.count)) }
            place(item, in: target)
        } else {
            unsorted.insert(item, at: slot(of: item, in: unsorted))
        }
        if selection == nil { selection = item.id }
    }

    func waitFor(_ count: Int) {
        waiting = count
    }

    func showAdded(_ total: Int) {
        guard pending == nil else { return }
        phase = .added(total)
    }

    func showNotice(_ text: String, symbol: String, action: String? = nil, closable: Bool = false, run: (() -> Void)? = nil) {
        guard pending == nil else { return }
        onNoticeAction = run
        phase = .notice(text, symbol: symbol, action: action, closable: closable)
    }

    var showsAction: Bool {
        if case .notice(_, _, let action, _) = phase { return action != nil }
        return false
    }

    func begin(_ count: Int) {
        holding?.cancel()
        holding = nil
        pending = nil
        problem = nil
        automaticSending = false
        finding = false
        findQuery = ""
        groups = []
        leftOut = []
        history = []
        rank = [:]
        nextRank = 0
        unsorted = []
        finishing = []
        saved = []
        waiting = 0
        retryable = false
        released = []
        selection = nil
        keystrokes = 0
        phase = .resolving(count)
    }

    func load(_ groups: [BasketGroup], targets: [ApiaryTarget], unsorted: [BasketItem] = []) {
        self.targets = targets.filter { $0.kind != TargetPickerModel.clipboardKind }
        self.groups = groups
        self.unsorted = unsorted
        let landed = Set((groups.flatMap(\.items) + unsorted).map(\.id))
        finishing.removeAll { landed.contains($0.id) }
        var seen = Set<String>()
        order = (groups.map(\.target) + self.targets).map(\.key).filter { seen.insert($0).inserted }
        rank = Dictionary((groups.flatMap(\.items) + unsorted).enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        nextRank = rank.count
        selection = (selectable.first { $0.problem != nil } ?? selectable.first)?.id
        phase = .ready
    }

    var editable: Bool { phase == .ready && pending == nil }

    var destinations: [ApiaryTarget] {
        let known = Dictionary((groups.map(\.target) + targets).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return order.compactMap { known[$0] }
    }

    var others: [ApiaryTarget] {
        let used = Set(groups.map(\.target.key))
        return destinations.prefix(9).filter { !used.contains($0.key) }
    }

    func moveSelection(_ delta: Int) {
        let ids = selectable.map(\.id)
        guard !ids.isEmpty, editable else { return }
        let index = selection.flatMap { ids.firstIndex(of: $0) } ?? 0
        selection = ids[(index + delta + ids.count) % ids.count]
    }

    func moveSelected(to number: Int) {
        guard editable, let item = selectedItem, number >= 1, number <= min(9, destinations.count) else { return }
        guard !isLocked(item) else {
            NSSound.beep()
            return
        }
        let target = destinations[number - 1]
        guard !(groups.first { $0.items.contains { $0.id == item.id } }?.target.key == target.key) else { return }
        move(item, to: target)
    }

    var found: [ApiaryTarget] {
        TargetPickerModel.search(destinations, query: findQuery)
    }

    var foundTarget: ApiaryTarget? {
        let rows = found
        return rows.indices.contains(findSelection) ? rows[findSelection] : nil
    }

    func startFind(_ text: String = "") {
        guard editable, let item = selectedItem else { return }
        guard !isLocked(item) else {
            NSSound.beep()
            return
        }
        finding = true
        findQuery = text
        findSelection = 0
    }

    func typeFind(_ text: String) {
        guard finding else { return }
        findQuery += text
        findSelection = 0
    }

    func eraseFind(all: Bool = false) {
        guard finding, !findQuery.isEmpty else { return }
        if all { findQuery = "" } else { findQuery.removeLast() }
        findSelection = 0
    }

    func moveFind(_ delta: Int) {
        let count = min(found.count, 8)
        guard finding, count > 0 else { return }
        findSelection = (findSelection + delta + count) % count
    }

    func chooseFound() {
        guard finding, let item = selectedItem, let target = foundTarget else {
            NSSound.beep()
            return
        }
        finding = false
        findQuery = ""
        guard !(groups.first { $0.items.contains { $0.id == item.id } }?.target.key == target.key) else { return }
        move(item, to: target)
    }

    func cancelFind() {
        finding = false
        findQuery = ""
    }

    func number(of target: ApiaryTarget) -> Int? {
        destinations.prefix(9).firstIndex { $0.key == target.key }.map { $0 + 1 }
    }

    func reassign(_ delta: Int) {
        guard editable, let item = selectedItem, !isLocked(item), let current = groups.first(where: { $0.items.contains { $0.id == item.id } }) else { return }
        let rows = destinations
        guard rows.count > 1, let index = rows.firstIndex(where: { $0.key == current.target.key }) else { return }
        move(item, to: rows[(index + delta + rows.count) % rows.count])
    }

    func move(_ item: BasketItem, to target: ApiaryTarget) {
        guard editable, !isLocked(item) else {
            NSSound.beep()
            return
        }
        let frozen = destinations
        unsorted.removeAll { $0.id == item.id }
        var moved = item
        if moved.isAttempted { moved.release() }
        moved.assignment = .init(destination: BasketRouter.destination(target), reason: .user)
        var next = groups.map { group in
            var group = group
            group.items.removeAll { $0.id == item.id }
            return group
        }
        if let index = next.firstIndex(where: { $0.target.key == target.key }) {
            next[index].items.append(moved)
        } else {
            next.append(BasketGroup(target: target, items: [moved]))
        }
        let order = frozen.map(\.key)
        groups = next.filter { !$0.items.isEmpty }.sorted { (order.firstIndex(of: $0.target.key) ?? .max) < (order.firstIndex(of: $1.target.key) ?? .max) }
        rankLast(moved.id)
        selection = item.id
        onAssign?(moved, target)
    }

    func leaveOut() {
        guard editable, let item = selectedItem else { return }
        guard !isLocked(item) else {
            NSSound.beep()
            return
        }
        take(item)
        leftOut.append(item)
        history.append(.leftOut(item))
    }

    func deleteSelected() {
        if phase == .sending || pending != nil {
            onRefuse?("Can't delete while the basket is sending")
            return
        }
        guard let item = selectedItem else {
            if !finishing.isEmpty { onRefuse?(finishing.count == 1 ? "Can't delete a recording that's still saving" : "Can't delete recordings that are still saving") }
            return
        }
        delete(item)
    }

    func delete(_ item: BasketItem) {
        guard editable, selectable.contains(where: { $0.id == item.id }), let emptied = onDelete?(item) else { return }
        take(item)
        history.append(.deleted(item, emptied))
    }

    private func take(_ item: BasketItem) {
        let ids = selectable.map(\.id)
        let index = ids.firstIndex(of: item.id) ?? 0
        let wasSelected = selection == item.id
        groups = groups.map { group in
            var group = group
            group.items.removeAll { $0.id == item.id }
            return group
        }.filter { !$0.items.isEmpty }
        unsorted.removeAll { $0.id == item.id }
        guard wasSelected || selection.map({ id in !selectable.contains { $0.id == id } }) ?? true else { return }
        let remaining = selectable.map(\.id)
        selection = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)]
    }

    func undoLast() {
        guard editable, let last = history.popLast() else { return }
        switch last {
        case .leftOut(let item):
            leftOut.removeAll { $0.id == item.id }
            put(item)
        case .deleted(let item, let emptied):
            if onRestoreDeleted?(emptied) == true { put(item) } else { history.append(last) }
        }
    }

    func wasDeleted(_ id: String) -> Bool {
        history.contains { if case .deleted(let item, _) = $0 { item.id == id } else { false } }
    }

    func restored(_ ids: Set<String>) {
        let back = history.compactMap { entry -> BasketItem? in
            if case .deleted(let item, _) = entry, ids.contains(item.id) { return item }
            return nil
        }
        history.removeAll { if case .deleted(let item, _) = $0 { ids.contains(item.id) } else { false } }
        guard editable else { return }
        back.forEach(put)
    }

    private func put(_ item: BasketItem) {
        guard !selectable.contains(where: { $0.id == item.id }) else { return }
        let key = item.isAttempted ? item.batchKey : item.assignment?.key
        if let target = destinations.first(where: { $0.key == key }) {
            place(item, in: target)
        } else {
            unsorted.insert(item, at: slot(of: item, in: unsorted))
        }
        selection = item.id
    }

    private func slot(of item: BasketItem, in list: [BasketItem]) -> Int {
        guard let mine = rank[item.id] else { return list.count }
        return list.firstIndex { (rank[$0.id] ?? .max) > mine } ?? list.count
    }

    private func place(_ item: BasketItem, in target: ApiaryTarget) {
        if let index = groups.firstIndex(where: { $0.target.key == target.key }) {
            groups[index].items.insert(item, at: slot(of: item, in: groups[index].items))
        } else {
            let position = order.firstIndex(of: target.key) ?? .max
            let at = groups.firstIndex { (order.firstIndex(of: $0.target.key) ?? .max) > position } ?? groups.count
            groups.insert(BasketGroup(target: target, items: [item]), at: at)
        }
    }

    func send(intent: ScoutEnvelope.Intent = .polish, automatic: Bool = false, seconds: Double = TargetPickerModel.undoSeconds) {
        guard phase == .ready, pending == nil, !groups.isEmpty || !finishing.isEmpty else { return }
        pending = PendingBatch(held: Set(finishing.map(\.id)), intent: intent, started: Date(), seconds: seconds, automatic: automatic)
        problem = nil
        hold(seconds)
    }

    func upgrade() {
        guard var pending, pending.intent != .immediate else { return }
        pending.intent = .immediate
        pending.started = Date()
        self.pending = pending
        hold(pending.seconds)
    }

    private func hold(_ seconds: Double) {
        holding?.cancel()
        holding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.release()
        }
    }

    func release() {
        guard let pending else { return }
        holding?.cancel()
        holding = nil
        self.pending = nil
        released = pending.held
        automaticSending = pending.automatic
        phase = .sending
        onRelease?(groups, pending.intent, pending.automatic)
    }

    func undo() {
        guard let pending else { return }
        holding?.cancel()
        holding = nil
        self.pending = nil
        if pending.automatic { onClose?() } else { onUndo?(saved) }
    }

    func finish(_ text: String, caution: Bool, retry: Bool = false) {
        retryable = retry
        phase = .done(text, caution: caution)
    }

    func refuse(_ message: String) {
        problem = message
        phase = .ready
    }

    func hide() {
        phase = .hidden
    }
}

final class BasketPanelController {
    let model = BasketSendModel()
    let keyable: Bool
    var onClosed: () -> Void = {}
    private var panel: PickerPanel?

    let offset: CGFloat
    var anchor: () -> CGRect? = { nil }

    var frame: CGRect? { panel?.isVisible == true ? panel?.frame : nil }

    var contentFit: CGSize { panel?.contentView?.fittingSize ?? .zero }

    func render() -> NSBitmapImageRep? {
        guard let view = panel?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func reserve(below height: CGFloat) {
        guard let panel, panel.isVisible, let visible = panel.screen?.visibleFrame, panel.frame.minY - height < visible.minY, visible.minY + height + panel.frame.height <= visible.maxY else { return }
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX, y: visible.minY + height))
    }

    init(keyable: Bool = true, offset: CGFloat = 0) {
        self.keyable = keyable
        self.offset = offset
    }
    private var monitor: Any?
    private var closing: Task<Void, Never>?

    var isOpen: Bool { panel?.isVisible == true }

    var isKey: Bool { panel?.isKeyWindow == true }

    private var size: CGSize {
        if model.pending?.automatic == true || (model.phase == .sending && model.automaticSending) { return LiveUIScale.scaled(CGSize(width: 460, height: 64)) }
        return switch model.phase {
        case .added, .notice, .done: LiveUIScale.scaled(CGSize(width: 480, height: 52))
        default: LiveUIScale.scaled(CGSize(width: 460, height: 580))
        }
    }

    private func prepare() {
        guard panel == nil else { return }
        let frame = CGRect(origin: CGPoint(x: -10_000, y: -10_000), size: size)
        let style: NSWindow.StyleMask = [.nonactivatingPanel, .borderless, .fullSizeContentView]
        let panel = keyable
            ? PickerPanel(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
            : NoticePanel(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.becomesKeyOnlyIfNeeded = false
        panel.sharingType = SimulationMode.panelSharing
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        NotificationCenter.default.addObserver(forName: LiveUIScale.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.resize()
                DispatchQueue.main.async { self?.resize() }
            }
        }
        let host = FirstMouseHostingView(rootView: BasketPanelView().environment(model))
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
    }

    private func placement(on screen: NSScreen?) -> CGPoint {
        let visible = screen?.visibleFrame ?? CGRect(origin: .zero, size: size)
        var origin = CGPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - visible.height * 0.18 - offset)
        if let anchor = anchor() {
            let home = (NSScreen.screens.first { $0.frame.intersects(anchor) } ?? screen)?.visibleFrame ?? visible
            let x = min(max(anchor.midX - size.width / 2, home.minX + 8), home.maxX - size.width - 8)
            if anchor.minY - 8 - size.height >= home.minY {
                origin = CGPoint(x: x, y: anchor.minY - 8 - size.height)
            } else if anchor.maxY + 8 + size.height <= home.maxY {
                origin = CGPoint(x: x, y: anchor.maxY + 8)
            } else if anchor.maxX + 8 + size.width <= home.maxX {
                origin = CGPoint(x: anchor.maxX + 8, y: anchor.maxY - size.height)
            } else if anchor.minX - 8 - size.width >= home.minX {
                origin = CGPoint(x: anchor.minX - 8 - size.width, y: anchor.maxY - size.height)
            } else {
                origin = CGPoint(x: x, y: home.minY + 8)
            }
            return origin
        }
        return clamped(CGRect(origin: origin, size: size), in: visible).origin
    }

    private func clamped(_ frame: CGRect, in visible: CGRect) -> CGRect {
        var frame = frame
        if frame.height > visible.height - 16 {
            frame.origin.y += frame.height - (visible.height - 16)
            frame.size.height = visible.height - 16
        }
        frame.origin.x = min(max(frame.minX, visible.minX + 8), max(visible.minX + 8, visible.maxX - frame.width - 8))
        frame.origin.y = max(min(frame.minY, visible.maxY - frame.height - 8), visible.minY + 8)
        if frame.maxY > visible.maxY - 8 { frame.origin.y = visible.maxY - 8 - frame.height }
        return frame
    }

    func open(takingKeys: Bool) {
        prepare()
        guard let panel else { return }
        closing?.cancel()
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        var frame = CGRect(origin: placement(on: screen), size: size)
        if anchor() == nil, let visible = screen?.visibleFrame { frame = clamped(frame, in: visible) }
        panel.setFrame(frame, display: false)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        if takingKeys, keyable { panel.makeKey() }
        listen()
    }

    func resize() {
        guard let panel, panel.isVisible else { return }
        if anchor() != nil {
            panel.setFrame(CGRect(origin: placement(on: panel.screen), size: size), display: true)
            return
        }
        var frame = panel.frame
        frame.origin.y += frame.height - size.height
        frame.origin.x += (frame.width - size.width) / 2
        frame.size = size
        if let visible = panel.screen?.visibleFrame { frame = clamped(frame, in: visible) }
        panel.setFrame(frame, display: true)
    }

    func close(after delay: Duration = .zero) {
        closing?.cancel()
        closing = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self, let panel = self.panel else { return }
            if delay > .zero {
                await NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.18
                    panel.animator().alphaValue = 0
                }
                guard !Task.isCancelled else {
                    panel.alphaValue = 1
                    return
                }
            }
            panel.orderOut(nil)
            panel.alphaValue = 1
            self.stopListening()
            if self.model.pending == nil, self.model.phase != .sending { self.model.hide() }
            self.onClosed()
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

    func post(_ key: PickerKey) {
        guard let panel else { return }
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: key.modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: panel.windowNumber,
            context: nil,
            characters: key.characters,
            charactersIgnoringModifiers: key.characters,
            isARepeat: false,
            keyCode: key.code
        )
        if let event { NSApp.postEvent(event, atStart: false) }
    }

    private func listen() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, event.window === panel || event.windowNumber == panel.windowNumber else { return event }
            self.handle(event)
            return nil
        }
    }

    private func handle(_ event: NSEvent) {
        let model = self.model
        model.keystrokes += 1
        let shift = event.modifierFlags.contains(.shift)
        if model.pending != nil {
            switch event.keyCode {
            case 53: model.undo()
            case 6 where event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command: model.undo()
            case _ where model.immediateShortcut().matches(event):
                if model.pending?.intent == .immediate { model.release() } else { model.upgrade() }
            case 36, 76: model.release()
            case 51, 117: model.deleteSelected()
            default: break
            }
            return
        }
        let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        let chord = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if model.finding {
            let command = event.modifierFlags.contains(.command)
            switch event.keyCode {
            case 53: model.cancelFind()
            case 36, 76: model.chooseFound()
            case 125: model.moveFind(1)
            case 126: model.moveFind(-1)
            case 51, 117: model.eraseFind(all: command)
            case 9 where command:
                if let text = NSPasteboard.general.string(forType: .string)?.replacingOccurrences(of: "\n", with: " ") { model.typeFind(text) }
            default:
                if event.modifierFlags.intersection([.command, .control]).isEmpty, let text = event.characters, Self.isText(text) {
                    model.typeFind(text)
                } else {
                    model.keystrokes -= 1
                }
            }
            return
        }
        if model.phase == .ready, model.immediateShortcut().matches(event) {
            model.send(intent: .immediate)
            return
        }
        if plain, let text = event.charactersIgnoringModifiers, text == "/" || (text.count == 1 && text.unicodeScalars.allSatisfy { CharacterSet.letters.contains($0) }) {
            model.startFind(text == "/" ? "" : (event.characters ?? text))
            return
        }
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty, let digit = event.charactersIgnoringModifiers.flatMap(Int.init), (1...9).contains(digit) {
            model.moveSelected(to: digit)
            return
        }
        switch event.keyCode {
        case 49: model.expanded = model.expanded == model.selection ? nil : model.selection
        case 125: model.moveSelection(1)
        case 126: model.moveSelection(-1)
        case 48: model.reassign(shift ? -1 : 1)
        case 124: model.reassign(1)
        case 123: model.reassign(-1)
        case 51 where event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command: model.onEmpty?()
        case 51 where chord == .option, 117 where chord == .option: model.leaveOut()
        case 51 where chord.isEmpty, 117 where chord.isEmpty: model.deleteSelected()
        case 6 where chord == .command: model.undoLast()
        case 36, 76: model.send()
        case 53: model.onClose?()
        default: model.keystrokes -= 1
        }
    }

    private static func isText(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
        }
    }

    private func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

struct BasketPanelView: View {
    @Environment(BasketSendModel.self) private var model
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.phase {
            case .hidden:
                EmptyView()
            case .added(let total):
                line(total == 1 ? "In the basket · 1 waiting" : "In the basket · \(total) waiting", tone: .positive, symbol: "tray.and.arrow.down.fill")
            case .notice(let text, let symbol, let action, let closable):
                line(text, tone: .neutral, symbol: symbol, closable: closable, action: action, probe: "basket-notice")
            case .done(let text, let caution):
                line(text, tone: model.retryable ? .negative : caution ? .caution : .positive, symbol: nil, retry: model.retryable, closable: caution || model.retryable)
            case .resolving(let count):
                header(resolving: count)
                Spacer()
            case .ready where model.pending?.automatic == true:
                if let pending = model.pending { notice(pending) }
            case .sending where model.automaticSending:
                line("Sending the basket…", tone: .neutral, symbol: "tray.and.arrow.up.fill")
            case .ready, .sending:
                header(resolving: nil)
                ZStack(alignment: .topLeading) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(model.groups) { group in
                                groupView(group)
                            }
                            if !model.unsorted.isEmpty {
                                section("No destination", detail: "Move with 1–9 or type to find") {
                                    ForEach(model.unsorted) { item in itemRow(item) }
                                }
                            }
                            if !model.finishing.isEmpty {
                                section("Finishing", detail: model.phase == .sending || model.pending != nil ? "Goes out as soon as it's saved" : "Send now to include it when it's ready") {
                                    ForEach(model.finishing) { item in finishingRow(item) }
                                }
                            }
                            if !model.others.isEmpty, model.pending == nil, !model.selectable.isEmpty {
                                othersView
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                    .onChange(of: model.selection) { _, id in
                        guard let id else { return }
                        withAnimation(Motion.snappy) { proxy.scrollTo(id, anchor: nil) }
                    }
                    .onChange(of: model.groups) {
                        guard let id = model.selection else { return }
                        DispatchQueue.main.async { withAnimation(Motion.snappy) { proxy.scrollTo(id, anchor: .center) } }
                    }
                }
                if model.finding {
                    chooser
                        .background(Palette.hud)
                }
                }
                Rectangle().fill(Palette.hairline).frame(height: 1)
                if let pending = model.pending {
                    undoBar(pending)
                } else if model.finding {
                    findFooter
                } else {
                    footer
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.hud, in: .rect(cornerRadius: Radius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1).allowsHitTesting(false))
        .clipShape(.rect(cornerRadius: Radius.panel, style: .continuous))
        .scaledToLiveUISize()
    }

    private func line(_ text: String, tone: Tone, symbol: String?, retry: Bool = false, closable: Bool = false, action: String? = nil, probe: String? = nil) -> some View {
        HStack(spacing: 8) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
            } else {
                StatusDot(tone: tone)
            }
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.text)
                .lineLimit(2)
                .background { if let probe { ScreenProbeAnchor(id: "\(probe)-text") } }
                .help(text)
            Spacer(minLength: 0)
            if retry {
                Button("Send again") { model.onRetry?() }
                    .buttonStyle(SecondaryButtonStyle())
                    .fixedSize()
            }
            if let action {
                Button(action) { model.onNoticeAction?() }
                    .buttonStyle(SecondaryButtonStyle())
                    .fixedSize()
                    .background { if let probe { ScreenProbeAnchor(id: "\(probe)-action") } }
            }
            if closable {
                CloseButton(label: "Dismiss", showsKey: false, probe: probe.map { "\($0)-close" }) { model.onClose?() }
            }
        }
        .padding(.horizontal, retry || closable || action != nil ? 14 : 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(resolving: Int?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text("Send basket")
                    .font(Typography.headline)
                    .foregroundStyle(Palette.text)
                Spacer(minLength: 8)
                if resolving != nil {
                    ProgressView().controlSize(.mini)
                }
                if model.pending == nil, !model.finding {
                    if model.phase != .sending {
                        Button { model.onEmpty?() } label: {
                            HStack(spacing: 5) {
                                Text("Empty")
                                if !model.immediateShortcut().isEmptyBasketKey { KeyHint("⌘⌫") }
                            }
                        }
                        .buttonStyle(QuietButtonStyle())
                        .help("Empty the basket. Undo brings it back")
                        .background { ScreenProbeAnchor(id: "basket-empty") }
                    }
                    CloseButton(probe: "basket") { model.onClose?() }
                        .padding(.trailing, -8)
                }
            }
            Text(resolving.map { "Sorting \($0) \($0 == 1 ? "capture" : "captures")…" } ?? (model.waiting > 0 ? (model.waiting == 1 ? "Waiting for 1 recording to finish saving…" : "Waiting for \(model.waiting) recordings to finish saving…") : model.summary))
                .font(Typography.callout)
                .monospacedDigit()
                .foregroundStyle(Palette.textSecondary)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 8)
    }

    private func groupView(_ group: BasketGroup) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                TargetIcon(target: group.target)
                Text(group.target.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Text(group.items.count == 1 ? "1 capture" : "\(group.items.count) captures")
                    .font(Typography.caption)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textTertiary)
                Spacer(minLength: 6)
                reasonTag(group)
                if let number = model.number(of: group.target) {
                    KeyHint("\(number)")
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 30)
            .contentShape(.rect)
            .onTapGesture {
                if let item = model.selectedItem, !group.items.contains(where: { $0.id == item.id }) { model.move(item, to: group.target) }
            }
            ForEach(group.items) { item in
                itemRow(item)
            }
        }
    }

    @ViewBuilder
    private func reasonTag(_ group: BasketGroup) -> some View {
        switch group.reason {
        case .suggestion:
            Text("Suggested")
                .font(Typography.label)
                .tracking(0.7)
                .textCase(.uppercase)
                .foregroundStyle(Palette.accentText)
        default:
            EmptyView()
        }
    }

    private func itemRow(_ item: BasketItem) -> some View {
        let selected = item.id == model.selection
        let muted = selected ? Palette.onInk.opacity(0.72) : Palette.textTertiary
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: item.capture.kind == .written ? "text.alignleft" : "waveform")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(muted)
                .frame(width: 14, height: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.expanded == item.id ? item.excerpt : item.lead)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(selected ? Palette.onInk : Palette.text)
                    .lineLimit(model.expanded == item.id ? nil : 2)
                    .fixedSize(horizontal: false, vertical: model.expanded == item.id)
                if let place = item.place {
                    Text(place)
                        .font(Typography.caption)
                        .foregroundStyle(muted)
                        .lineLimit(1)
                }
                if let problem = item.problem {
                    Text("Not sent last time: \(problem)")
                        .font(Typography.caption)
                        .foregroundStyle(selected ? Palette.onInk.opacity(0.8) : Palette.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if item.assignment?.reason == .user, !item.isAttempted {
                Text("Moved")
                    .font(Typography.label)
                    .tracking(0.7)
                    .textCase(.uppercase)
                    .foregroundStyle(selected ? Palette.onInk.opacity(0.8) : Palette.textTertiary)
            }
            if item.isAttempted {
                Text("Retry")
                    .font(Typography.label)
                    .tracking(0.7)
                    .textCase(.uppercase)
                    .foregroundStyle(selected ? Palette.onInk.opacity(0.8) : Palette.caution)
                    .help(item.problem.map { "Not confirmed last time: \($0). It's resent exactly as before, so the destination can tell it's the same message." } ?? "Resent exactly as before")
            }
            if (hovered == item.id || selected), model.editable {
                Button { model.delete(item) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: max(20, LiveUIScale.smallestHit), height: max(18, LiveUIScale.smallestHit))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(selected ? Palette.onInk.opacity(0.8) : Palette.textSecondary)
                .help(item.isAttempted ? "Waiting to resend under its batch, so it can't be deleted" : "Delete from the basket (⌫). Undo brings it back")
                .accessibilityLabel("Delete")
                .background { ScreenProbeAnchor(id: "basket-delete-\(item.id)") }
            }
        }
        .onHover { inside in
            if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .padding(.leading, 24)
        .background(selected ? Palette.ink : .clear, in: .rect(cornerRadius: Radius.control, style: .continuous))
        .contentShape(.rect)
        .onTapGesture { model.selection = item.id }
        .help(item.excerpt)
        .id(item.id)
    }

    private func section(_ title: String, detail: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(title).eyebrowStyle(Palette.textTertiary)
                Text(detail)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 24)
            rows()
        }
    }

    private func finishingRow(_ item: BasketItem) -> some View {
        let saved = model.saved.contains(item.id)
        let held = model.isHeld(item.id)
        return HStack(alignment: .top, spacing: 8) {
            Group {
                if saved {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.textTertiary)
                } else {
                    ProgressView().controlSize(.mini)
                }
            }
            .frame(width: 14, height: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.excerpt.isEmpty ? "Recording" : item.excerpt)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Palette.text)
                    .lineLimit(2)
                Text([saved ? "Saved" : "Finishing…", held ? nil : "Stays for the next send", item.place].compactMap { $0 }.joined(separator: " · "))
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .padding(.leading, 24)
        .help(!held ? "Recorded after you pressed Send, so it stays in the basket for the next send." : saved ? "Saved. It goes out with this batch." : "Still saving. It goes out with this batch as soon as it's saved.")
        .id(item.id)
    }

    private var othersView: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Move to another").eyebrowStyle(Palette.textTertiary)
                .padding(.horizontal, 6)
                .padding(.top, 4)
            ForEach(model.others, id: \.key) { target in
                HStack(spacing: 8) {
                    TargetIcon(target: target)
                    Text(target.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    if let number = model.number(of: target) {
                        KeyHint("\(number)")
                    }
                }
                .padding(.horizontal, 6)
                .frame(height: 30)
                .contentShape(.rect)
                .onTapGesture { if let item = model.selectedItem { model.move(item, to: target) } }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if model.selectable.isEmpty {
                hint(model.immediateShortcut().label, "Immediate")
            } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    hint("1–9", "Move to")
                    hint("A–Z", "Find")
                    hint("space", "Full text")
                    hint("⌫", "Delete")
                    hint(model.immediateShortcut().leaveOutLabel, "Leave out")
                }
                HStack(spacing: 12) {
                    hint("1–9", "Move to")
                    hint("A–Z", "Find")
                    hint("space", "Full text")
                    hint("⌫", "Delete")
                }
                HStack(spacing: 12) {
                    hint("1–9", "Move")
                    hint("⌫", "Delete")
                    hint(model.immediateShortcut().leaveOutLabel, "Leave out")
                }
                HStack(spacing: 12) {
                    hint("1–9", "Move")
                    hint("A–Z", "Find")
                    hint("space", "Text")
                    hint("⌫", "Delete")
                }
                HStack(spacing: 12) {
                    hint("1–9", "Move to")
                    hint("A–Z", "Find")
                    hint("⌫", "Delete")
                }
                HStack(spacing: 12) {
                    hint("1–9", "Move to")
                    hint("⌫", "Delete")
                    hint(model.immediateShortcut().label, "Immediate")
                }
                HStack(spacing: 12) {
                    hint("1–9", "Move to")
                    hint("⌫", "Delete")
                }
            }
            .layoutPriority(1)
            }
            Spacer(minLength: 6)
            if let problem = model.problem {
                HStack(spacing: 6) {
                    StatusDot(tone: .negative)
                    Text(problem).lineLimit(1)
                }
                .font(Typography.caption)
                .foregroundStyle(Palette.textSecondary)
                .help(problem)
            } else if !model.leftOut.isEmpty {
                Text("\(model.leftOut.count) stay")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .help("Left in the basket for later (\(model.immediateShortcut().leaveOutLabel)). ⌘Z puts the last one back.")
            }
            Button { model.send() } label: {
                HStack(spacing: 6) {
                    Text("Send \(model.sendCount)")
                    KeyHint("↩", emphasized: true)
                }
            }
            .buttonStyle(PrimaryButtonStyle(large: false))
            .fixedSize()
            .background { ScreenProbeAnchor(id: "basket-send") }
            .disabled(model.groups.isEmpty && model.finishing.isEmpty || model.phase != .ready)
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
    }

    private func undoBar(_ pending: PendingBatch) -> some View {
        TimelineView(.animation) { context in
            let left = max(0, pending.seconds - context.date.timeIntervalSince(pending.started))
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        if pending.intent == .immediate {
                            Text("Immediate")
                                .font(Typography.label)
                                .tracking(0.7)
                                .textCase(.uppercase)
                                .foregroundStyle(Palette.onAccent)
                                .padding(.horizontal, 5)
                                .frame(height: 16)
                                .background(Palette.accent, in: .rect(cornerRadius: Radius.tag, style: .continuous))
                        }
                        Text(pending.automatic ? "Quiet for a while: sending the basket" : "Sending \(model.summary)")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                    }
                    Text("Delivers in \(Int(left.rounded(.up))) s")
                        .font(Typography.caption)
                        .monospacedDigit()
                        .foregroundStyle(pending.intent == .immediate ? Palette.accentText : Palette.textTertiary)
                }
                Spacer(minLength: 6)
                if !pending.automatic {
                    hint("↩", "Send now")
                }
                Button { model.undo() } label: {
                    HStack(spacing: 6) {
                        Text("Undo")
                        if !pending.automatic { KeyHint("esc") }
                    }
                }
                .buttonStyle(PrimaryButtonStyle(large: false))
                .help("Undo (esc or ⌘Z)")
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            .overlay(alignment: .topLeading) {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(Palette.accent)
                        .frame(width: proxy.size.width * left / max(pending.seconds, 0.1), height: 2)
                }
                .frame(height: 2)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sending \(model.summary) in \(Int(pending.seconds)) seconds. Undo with escape.")
    }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let item = model.selectedItem {
                Text("Move “\(item.lead)” to")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.textTertiary)
                HStack(spacing: 1) {
                    Text(model.findQuery.isEmpty ? "Find a Champion, Project or session" : model.findQuery)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(model.findQuery.isEmpty ? Palette.textTertiary : Palette.text)
                        .lineLimit(1)
                    if !model.findQuery.isEmpty {
                        Rectangle().fill(Palette.accent).frame(width: 2, height: 17)
                    }
                }
                Spacer(minLength: 6)
                Text(model.found.count == 1 ? "1 match" : "\(model.found.count) matches")
                    .font(Typography.caption)
                    .monospacedDigit()
                    .foregroundStyle(Palette.textTertiary)
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Palette.raised, in: .rect(cornerRadius: Radius.control, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                let rows = Array(model.found.prefix(8).enumerated())
                ForEach(rows, id: \.element.key) { index, target in
                    let selected = index == model.findSelection
                    let current = model.groups.first { $0.items.contains { $0.id == model.selection } }?.target.key == target.key
                    HStack(spacing: 10) {
                        TargetIcon(target: target)
                        VStack(alignment: .leading, spacing: 1) {
                            HighlightText(text: target.title, query: model.findQuery, color: selected ? Palette.onInk : Palette.text, dim: selected ? Palette.onInk.opacity(0.72) : Palette.textSecondary)
                                .lineLimit(1)
                            if let detail = target.workspaceLabel ?? target.subtitle {
                                Text(detail)
                                    .font(Typography.caption)
                                    .foregroundStyle(selected ? Palette.onInk.opacity(0.72) : Palette.textTertiary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 6)
                        if current {
                            Text("Now")
                                .font(Typography.label)
                                .tracking(0.7)
                                .textCase(.uppercase)
                                .foregroundStyle(selected ? Palette.onInk.opacity(0.8) : Palette.textTertiary)
                        }
                        if selected { KeyHint("↩", emphasized: true) }
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 38)
                    .background(selected ? Palette.ink : .clear, in: .rect(cornerRadius: Radius.control, style: .continuous))
                    .contentShape(.rect)
                    .onTapGesture {
                        model.moveFind(index - model.findSelection)
                        model.chooseFound()
                    }
                }
                if model.found.isEmpty {
                    Text("No destination matches “\(model.findQuery)”")
                        .font(Typography.callout)
                        .foregroundStyle(Palette.textTertiary)
                        .padding(.horizontal, 8)
                        .padding(.top, 6)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var findFooter: some View {
        HStack(spacing: 12) {
            hint("↑↓", "Choose")
            hint("↩", "Move")
            hint("⌫", "Erase")
            Button { model.cancelFind() } label: {
                HStack(spacing: 5) {
                    KeyHint("esc")
                    Text("Back")
                }
            }
            .buttonStyle(QuietButtonStyle())
            .help("Leave Find (esc)")
            Spacer(minLength: 6)
        }
        .padding(.horizontal, 14)
        .frame(height: 48)
    }

    private func notice(_ pending: PendingBatch) -> some View {
        TimelineView(.animation) { context in
            let left = max(0, pending.seconds - context.date.timeIntervalSince(pending.started))
            HStack(spacing: 10) {
                Image(systemName: "tray.and.arrow.up.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.textSecondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Sending the basket by itself in \(Int(left.rounded(.up))) s")
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Text(model.groups.map { "\($0.target.title) (\($0.items.count))" }.joined(separator: ", "))
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                Button("Review…") { model.onReview?() }
                    .buttonStyle(SecondaryButtonStyle())
                    .fixedSize()
                Button("Undo") { model.undo() }
                    .buttonStyle(PrimaryButtonStyle(large: false))
                    .fixedSize()
                    .help("Undo (esc or ⌘Z)")
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(Palette.accent)
                        .frame(width: proxy.size.width * left / max(pending.seconds, 0.1), height: 2)
                }
                .frame(height: 2)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sending the basket by itself to \(model.groups.count) destinations. Undo or review.")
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
