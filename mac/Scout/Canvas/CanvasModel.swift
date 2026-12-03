import AppKit
import Observation
import ScoutCore

@Observable
final class CanvasModel {
    enum Command {
        case send
        case leave
        case copy
        case passThrough
        case help
        case clear
        case escape
    }

    let kind: CanvasKind
    private(set) var document: CanvasDocument {
        didSet { boundsCache = [:] }
    }
    var tool: CanvasTool = .pen {
        didSet { if tool != oldValue { toolChanged() } }
    }
    private(set) var inkIndex = 0
    private(set) var widthStep = 1
    private(set) var selection: Set<String> = []
    private(set) var editingID: String?
    private(set) var live: CanvasItem?
    private(set) var hovered: Target?
    private(set) var restoredDraft = false
    private(set) var canUndo = false
    private(set) var canRedo = false

    @ObservationIgnored var onCommand: ((Command) -> Void)?
    @ObservationIgnored var onChange: (([CanvasItem]) -> Void)?
    @ObservationIgnored var onRedraw: ((CGRect?) -> Void)?
    @ObservationIgnored var onEditText: ((CanvasItem?) -> Void)?
    @ObservationIgnored var resolveTarget: ((CGPoint) async -> Target?)?
    @ObservationIgnored var measure: ((String) -> Void)?
    @ObservationIgnored var pressedAt: TimeInterval?

    @ObservationIgnored private var history = CanvasHistory()
    @ObservationIgnored private var springTool: (key: String, previous: CanvasTool, used: Bool, at: TimeInterval)?
    @ObservationIgnored private var pendingRevert: CanvasTool?
    @ObservationIgnored private var drag: (origin: CGPoint, items: [CanvasItem], moved: Bool)?
    @ObservationIgnored private var editing: (id: String, snapshot: [CanvasItem], original: String?)?
    @ObservationIgnored private var hoverTask: Task<Void, Never>?
    @ObservationIgnored private var hoverPoint: CGPoint?
    @ObservationIgnored private var hoverGeneration = 0
    @ObservationIgnored private var erasedDuringDrag = false
    @ObservationIgnored private var eraseSnapshot: [CanvasItem]?
    @ObservationIgnored private var lastCheckpoint = 0
    @ObservationIgnored private var boundsCache: [String: CGRect] = [:]
    @ObservationIgnored private var lookups = 0
    @ObservationIgnored private var finalized: [CanvasItem: CanvasItem?] = [:]
    @ObservationIgnored private var outsideHistory: CanvasHistory?

    func settleTargets() async {
        var waited = 0
        while lookups > 0, waited < 200 {
            try? await Task.sleep(for: .milliseconds(10))
            waited += 1
        }
    }

    func frozen() -> [CanvasItem] {
        document.items
    }

    func finalize(_ items: [CanvasItem]) -> [CanvasItem] {
        let resolved: [CanvasItem] = items.compactMap { item in
            var current: CanvasItem? = item
            var steps = 0
            while let known = current, let next = finalized[known], steps < 8 {
                current = next
                steps += 1
            }
            return current
        }
        return resolved.filter(\.isExportable)
    }

    func dropPending() {
        let gone = document.items.filter { $0.unresolved == true }
        guard !gone.isEmpty else { return }
        document.items.removeAll { $0.unresolved == true }
        gone.forEach { history.replace($0, with: nil) }
        persist()
        redraw()
    }

    private func automatic(_ base: CanvasItem, _ update: (inout CanvasItem) -> Void) {
        var item = base
        update(&item)
        finalized[base] = item
        history.replace(base, with: item)
        outsideHistory?.replace(base, with: item)
        if let index = document.items.firstIndex(of: base) {
            document.items[index] = item
        } else if let index = document.stashed?.firstIndex(of: base) {
            document.stashed?[index] = item
        } else {
            return
        }
        persist()
        redraw()
    }

    private func settle(placeholder: CanvasItem, as placed: CanvasItem?) {
        func merged(_ current: CanvasItem) -> CanvasItem? {
            guard let placed else { return nil }
            var item = current
            item.points = placed.points
            item.target = placed.target
            item.unresolved = nil
            return item
        }
        func swap(_ items: inout [CanvasItem]) -> Bool {
            guard let index = items.firstIndex(where: { $0.id == placeholder.id && $0.unresolved == true }) else { return false }
            let current = items[index]
            let result = merged(current)
            finalized[current] = .some(result)
            history.replace(current, with: result)
            outsideHistory?.replace(current, with: result)
            if let result { items[index] = result } else { items.remove(at: index) }
            return true
        }
        var swapped = swap(&document.items)
        if !swapped, var stashed = document.stashed, swap(&stashed) {
            document.stashed = stashed
            swapped = true
        }
        history.settle(placeholder.id) { merged($0) }
        outsideHistory?.settle(placeholder.id) { merged($0) }
        guard swapped else { return }
        persist()
        redraw()
    }

    static let widths: [CanvasTool: [Double]] = [
        .pen: [2.5, 4, 7],
        .highlighter: [14, 22, 34],
        .arrow: [3, 4.5, 7],
        .box: [2.5, 3.5, 6],
        .ellipse: [2.5, 3.5, 6],
    ]

    init(kind: CanvasKind) {
        self.kind = kind
        if var draft = CanvasStore.load(kind) {
            if let stashed = draft.stashed {
                draft.items = stashed + draft.items
                draft.stashed = nil
            }
            draft.items.removeAll { $0.unresolved == true }
            document = draft
            restoredDraft = !draft.items.isEmpty
        } else {
            document = .empty(kind)
        }
    }

    var ink: CanvasInk { CanvasInk.all[inkIndex] }
    var items: [CanvasItem] { document.items }
    var undoDepth: Int { history.undoStack.count }
    var everything: [CanvasItem] {
        let saved = outsideHistory.map { $0.undoStack.flatMap { $0 } + $0.redoStack.flatMap { $0 } } ?? []
        return document.items + (document.stashed ?? []) + history.undoStack.flatMap { $0 } + history.redoStack.flatMap { $0 } + saved
    }
    var isEmpty: Bool { document.items.isEmpty }
    var width: Double { Self.widths[tool]?[widthStep] ?? 3.5 }
    private var snaps: Bool { kind == .screen }

    func bounds(of item: CanvasItem) -> CGRect {
        if let cached = boundsCache[item.id] { return cached }
        let value = item.bounds
        boundsCache[item.id] = value
        return value
    }

    func setContext(_ context: AppContext?) {
        guard document.items.isEmpty || document.context == nil else { return }
        document.context = context
    }

    func markDraftSeen() {
        restoredDraft = false
    }

    func setInk(_ index: Int) {
        guard CanvasInk.all.indices.contains(index) else { return }
        inkIndex = index
        guard !selection.isEmpty else { return }
        change { items in
            for i in items.indices where selection.contains(items[i].id) { items[i].ink = CanvasInk.all[index].hex }
        }
    }

    func setWidthStep(_ step: Int) {
        widthStep = max(0, min(2, step))
    }

    private static func newID(_ prefix: String) -> String {
        prefix + UUID().uuidString.prefix(8).lowercased()
    }

    func begin(at point: CGPoint, pressure: Double, shift: Bool, clickCount: Int) {
        defer { pressedAt = nil }
        if editingID != nil { finishText() }
        if let spring = springTool { springTool = (spring.key, spring.previous, true, spring.at) }
        switch tool {
        case .select:
            if let hit = topItem(at: point) {
                if shift {
                    if selection.contains(hit.id) { selection.remove(hit.id) } else { selection.insert(hit.id) }
                } else if !selection.contains(hit.id) {
                    selection = [hit.id]
                }
                if clickCount == 2, hit.tool == .text {
                    editText(hit.id)
                    return
                }
                drag = (point, document.items, false)
            } else {
                selection = []
            }
            redraw()
        case .eraser:
            eraseSnapshot = document.items
            erasedDuringDrag = false
            erase(at: point)
        case .text:
            if let hit = topItem(at: point), hit.tool == .text {
                editText(hit.id)
                return
            }
            selection = []
            startText(at: point)
        default:
            selection = []
            let first = CanvasPoint(point, pressure: tool == .pen ? pressure : 1)
            live = CanvasItem(id: Self.newID("c"), tool: tool, points: [first], ink: ink.hex, width: width, text: nil, target: nil, createdAt: Date())
            lastCheckpoint = 0
            measure?("ink")
            redraw(live?.bounds)
        }
    }

    func extend(to point: CGPoint, pressure: Double, shift: Bool) {
        switch tool {
        case .select:
            guard var drag else { return }
            let delta = CGSize(width: point.x - drag.origin.x, height: point.y - drag.origin.y)
            if !drag.moved, hypot(delta.width, delta.height) < 2 { return }
            drag.moved = true
            self.drag = drag
            document.items = drag.items.map { selection.contains($0.id) ? $0.translated(by: delta) : $0 }
            redraw()
        case .eraser:
            erase(at: point)
        default:
            guard var item = live else { return }
            switch item.tool {
            case .pen, .highlighter:
                if shift, item.tool == .highlighter {
                    item.points = [item.points[0], CanvasPoint(CGPoint(x: point.x, y: item.points[0].y), pressure: 1)]
                } else if shift {
                    item.points = [item.points[0], CanvasPoint(CanvasGeometry.constrained(point, from: item.start, square: false), pressure: pressure)]
                } else {
                    item.points.append(CanvasPoint(point, pressure: item.tool == .pen ? pressure : 1))
                }
            case .arrow:
                let end = shift ? CanvasGeometry.constrained(point, from: item.start, square: false) : point
                item.points = [item.points[0], CanvasPoint(end)]
            case .box, .ellipse:
                let end = shift ? CanvasGeometry.constrained(point, from: item.start, square: true) : point
                item.points = [item.points[0], CanvasPoint(end)]
            default:
                break
            }
            let previous = live
            live = item
            if (item.tool == .pen || item.tool == .highlighter), !shift, item.points.count > 2 {
                redraw(Self.tailRect(item))
                if item.points.count - lastCheckpoint >= 90 {
                    lastCheckpoint = item.points.count
                    checkpoint(including: item)
                }
            } else {
                redraw((previous?.bounds ?? item.bounds).union(item.bounds))
            }
            if tool.snapsToElements, snaps { hover(at: point) }
        }
    }

    private static func tailRect(_ item: CanvasItem) -> CGRect {
        var rect = CGRect.null
        for point in item.points.suffix(3) { rect = rect.union(CGRect(x: point.x, y: point.y, width: 0, height: 0)) }
        let pad = item.width * 2 + 4
        return rect.insetBy(dx: -pad, dy: -pad)
    }

    func end(at point: CGPoint, shift: Bool) {
        switch tool {
        case .select:
            if let drag, drag.moved {
                history.record(drag.items)
                let moved = selection
                for index in document.items.indices where moved.contains(document.items[index].id) && document.items[index].target != nil {
                    document.items[index].target = nil
                }
                persist()
                for item in document.items where moved.contains(item.id) { resolveNear(item) }
            }
            drag = nil
            updateUndoState()
        case .eraser:
            eraseSnapshot = nil
            erasedDuringDrag = false
            updateUndoState()
        default:
            guard var item = live else { return }
            live = nil
            measure?("ended")
            let span = item.rect
            let isClick = item.points.count <= 2 && hypot(span.width, span.height) < 5
            let element = snapTarget(at: point)
            switch item.tool {
            case .pen, .highlighter:
                item.points = CanvasGeometry.simplified(item.tool == .pen ? CanvasGeometry.smoothed(item.points) : item.points)
            case .arrow where isClick, .box where isClick, .ellipse where isClick:
                if let element, let placed = Self.placed(item, on: element, at: point) {
                    commit(placed, probe: point)
                } else if snaps, let resolveTarget {
                    lookups += 1
                    var placeholder = item
                    placeholder.unresolved = true
                    history.record(document.items)
                    document.items.append(placeholder)
                    updateUndoState()
                    persist()
                    redraw()
                    Task { [weak self] in
                        let found = await resolveTarget(point)
                        guard let self else { return }
                        self.lookups -= 1
                        self.settle(placeholder: placeholder, as: found.flatMap { Self.placed(item, on: $0, at: point) })
                    }
                } else {
                    redraw()
                }
                return
            case .arrow:
                if let element, let frame = element.frame?.cgRect {
                    let tip = CanvasGeometry.borderPoint(of: frame.insetBy(dx: -2, dy: -2), toward: item.start, through: item.end)
                    item.points = [item.points[0], CanvasPoint(tip)]
                    item.target = element
                }
            case .box, .ellipse:
                if snaps, let target = hovered, let frame = target.frame?.cgRect, CanvasGeometry.overlap(frame, span) > 0.6 {
                    item.points = Self.wrap(frame, ellipse: item.tool == .ellipse)
                    item.target = target
                }
            default:
                break
            }
            commit(item, probe: item.target == nil ? nil : item.tool == .arrow ? point : CGPoint(x: item.rect.midX, y: item.rect.midY))
        }
    }

    private static func wrap(_ frame: CGRect, ellipse: Bool) -> [CanvasPoint] {
        let outer = frame.insetBy(dx: ellipse ? -frame.width * 0.18 - 10 : -4, dy: ellipse ? -frame.height * 0.3 - 10 : -4)
        return [CanvasPoint(outer.origin), CanvasPoint(CGPoint(x: outer.maxX, y: outer.maxY))]
    }

    private static func placed(_ item: CanvasItem, on element: Target, at point: CGPoint) -> CanvasItem? {
        guard let frame = element.frame?.cgRect, frame.insetBy(dx: -8, dy: -8).contains(point) else { return nil }
        var placed = item
        placed.target = element
        if item.tool == .arrow {
            let tip = CGPoint(x: frame.minX - 2, y: frame.midY)
            placed.points = [CanvasPoint(CGPoint(x: tip.x - 90, y: tip.y + 60)), CanvasPoint(tip)]
        } else {
            placed.points = wrap(frame, ellipse: item.tool == .ellipse)
        }
        return placed
    }

    private func commit(_ item: CanvasItem, probe: CGPoint?) {
        history.record(document.items)
        document.items.append(item)
        persist()
        updateUndoState()
        redraw()
        if let probe {
            confirmTarget(of: item, at: probe)
        } else if item.target == nil {
            resolveNear(item)
        }
    }

    private func confirmTarget(of item: CanvasItem, at point: CGPoint) {
        guard let resolveTarget else { return }
        let points = item.points
        lookups += 1
        Task { [weak self] in
            let actual = await resolveTarget(point)
            self?.lookups -= 1
            guard let self, let base = (self.document.items + (self.document.stashed ?? [])).first(where: { $0.id == item.id }),
                  base.points == points, actual?.id != item.target?.id
            else { return }
            self.automatic(base) { fixed in
            if let actual, let frame = actual.frame?.cgRect, frame.insetBy(dx: -8, dy: -8).contains(point) {
                fixed.target = actual
                switch fixed.tool {
                case .arrow:
                    fixed.points = [fixed.points[0], CanvasPoint(CanvasGeometry.borderPoint(of: frame.insetBy(dx: -2, dy: -2), toward: fixed.start, through: point))]
                case .box, .ellipse:
                    fixed.points = Self.wrap(frame, ellipse: fixed.tool == .ellipse)
                default:
                    break
                }
            }
            }
        }
    }

    private func snapTarget(at point: CGPoint) -> Target? {
        guard snaps, let target = hovered, let frame = target.frame?.cgRect, frame.insetBy(dx: -8, dy: -8).contains(point) else { return nil }
        return target
    }

    func cancelLive() {
        guard live != nil else { return }
        live = nil
        persist()
        redraw()
    }

    func pointerMoved(to point: CGPoint) {
        guard tool.snapsToElements, snaps else {
            if hovered != nil { clearHover() }
            return
        }
        hover(at: point)
    }

    private func hover(at point: CGPoint) {
        hoverPoint = point
        guard hoverTask == nil else { return }
        let generation = hoverGeneration
        hoverTask = Task { [weak self] in
            var looked: CGPoint?
            while let self, generation == self.hoverGeneration, let point = self.hoverPoint, point != looked {
                looked = point
                let target = await self.resolveTarget?(point)
                guard generation == self.hoverGeneration else { break }
                if target?.id != self.hovered?.id {
                    let rects = [self.hovered?.frame?.cgRect, target?.frame?.cgRect].compactMap { $0 }
                    self.hovered = target
                    self.redraw(rects.isEmpty ? nil : rects.dropFirst().reduce(rects[0]) { $0.union($1) }.insetBy(dx: -140, dy: -40))
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
            if let self, generation == self.hoverGeneration { self.hoverTask = nil }
        }
    }

    func clearHover() {
        hoverGeneration += 1
        hoverPoint = nil
        hoverTask?.cancel()
        hoverTask = nil
        guard hovered != nil else { return }
        hovered = nil
        redraw()
    }

    private func resolveNear(_ item: CanvasItem) {
        guard snaps, item.target == nil, let resolveTarget else { return }
        let probe: CGPoint
        switch item.tool {
        case .pen, .highlighter, .box, .ellipse: probe = CGPoint(x: item.bounds.midX, y: item.bounds.midY)
        case .arrow: probe = item.end
        case .text: probe = item.start
        default: return
        }
        let points = item.points
        lookups += 1
        Task { [weak self] in
            let found = await resolveTarget(probe)
            self?.lookups -= 1
            guard let target = found, let self,
                  let base = (self.document.items + (self.document.stashed ?? [])).first(where: { $0.id == item.id }),
                  base.target == nil, base.points == points
            else { return }
            self.automatic(base) { $0.target = target }
        }
    }

    private func erase(at point: CGPoint) {
        let before = document.items.count
        document.items.removeAll { $0.hit(point, tolerance: 8) }
        guard document.items.count != before else { return }
        if !erasedDuringDrag, let eraseSnapshot { history.record(eraseSnapshot) }
        erasedDuringDrag = true
        selection = selection.intersection(Set(document.items.map(\.id)))
        persist()
        redraw()
    }

    private func startText(at point: CGPoint) {
        var item = CanvasItem(id: Self.newID("t"), tool: .text, points: [CanvasPoint(point)], ink: ink.hex, width: 0, text: "", target: nil, createdAt: Date())
        if let element = snapTarget(at: point), element.frame?.cgRect.contains(point) == true {
            item.target = element
        }
        editing = (item.id, document.items, nil)
        document.items.append(item)
        editingID = item.id
        onEditText?(item)
        redraw()
        if snaps { confirmTarget(of: item, at: point) }
    }

    func editText(_ id: String) {
        guard let item = document.items.first(where: { $0.id == id }) else { return }
        editing = (id, document.items, item.text)
        editingID = id
        selection = []
        onEditText?(item)
        redraw()
    }

    func updateText(_ text: String) {
        guard let editingID, let index = document.items.firstIndex(where: { $0.id == editingID }) else { return }
        document.items[index].text = text
        persist()
    }

    func finishText() {
        guard let id = editingID else { return }
        let session = editing
        editingID = nil
        editing = nil
        onEditText?(nil)
        if let index = document.items.firstIndex(where: { $0.id == id }) {
            let text = document.items[index].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.isEmpty {
                document.items.remove(at: index)
            } else {
                document.items[index].text = text
            }
            if text != (session?.original ?? ""), let snapshot = session?.snapshot { history.record(snapshot) }
        }
        persist()
        updateUndoState()
        redraw()
    }

    var editingItem: CanvasItem? {
        editingID.flatMap { id in document.items.first { $0.id == id } }
    }

    func undo() {
        if editingID != nil { finishText() }
        guard let previous = history.undo(from: document.items) else { return }
        document.items = previous
        selection = selection.intersection(Set(previous.map(\.id)))
        persist()
        updateUndoState()
        redraw()
    }

    func redo() {
        guard let next = history.redo(from: document.items) else { return }
        document.items = next
        persist()
        updateUndoState()
        redraw()
    }

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        change { items in items.removeAll { selection.contains($0.id) } }
        selection = []
        redraw()
    }

    func deleteMark(near point: CGPoint?) {
        if !selection.isEmpty {
            deleteSelection()
            return
        }
        guard let target = point.flatMap(topItem(at:)) else { return }
        change { items in items.removeAll { $0.id == target.id } }
        redraw()
    }

    func restore(_ items: [CanvasItem]) {
        let present = Set(document.items.map(\.id))
        let missing = items.filter { !present.contains($0.id) }
        guard !missing.isEmpty else { return }
        change { $0 = missing + $0 }
    }

    func clearAll() {
        guard !document.items.isEmpty else { return }
        change { $0 = [] }
        selection = []
    }

    func selectAll() {
        tool = .select
        selection = Set(document.items.map(\.id))
        redraw()
    }

    func nudge(_ delta: CGSize) {
        guard !selection.isEmpty else { return }
        change { items in
            for i in items.indices where selection.contains(items[i].id) {
                items[i] = items[i].translated(by: delta)
                items[i].target = nil
            }
        }
        for item in document.items where selection.contains(item.id) { resolveNear(item) }
    }

    func clearSelection() -> Bool {
        if editingID != nil {
            finishText()
            return true
        }
        if live != nil {
            cancelLive()
            return true
        }
        guard !selection.isEmpty else { return false }
        selection = []
        redraw()
        return true
    }

    func reset() {
        finalized = [:]
        document = .empty(kind)
        history.reset()
        selection = []
        editingID = nil
        editing = nil
        live = nil
        restoredDraft = false
        persist()
        updateUndoState()
        redraw()
    }

    func stashForRecording() {
        if editingID != nil { finishText() }
        cancelLive()
        outsideHistory = history
        history.reset()
        document.stashed = (document.stashed ?? []) + document.items
        document.items = []
        selection = []
        updateUndoState()
        persist()
        redraw()
    }

    func restoreStash() {
        guard let stashed = document.stashed else { return }
        if editingID != nil { finishText() }
        dropPending()
        let kept = document.items
        var restored = outsideHistory ?? CanvasHistory()
        restored.appendToAll(kept)
        history = restored
        outsideHistory = nil
        document.items = stashed + kept
        document.stashed = nil
        updateUndoState()
        persist()
        redraw()
    }

    func removeDelivered(_ sent: [CanvasItem]) {
        let delivered = Set(sent).filter { $0.id != editingID }
        finalized = finalized.filter { entry in !delivered.contains(entry.key) && !(entry.value.map(delivered.contains) ?? false) }
        history.forget(delivered)
        outsideHistory?.forget(delivered)
        if let stashed = document.stashed {
            let kept = stashed.filter { !delivered.contains($0) }
            if kept.count != stashed.count {
                document.stashed = kept
                persist()
            }
        }
        if let editing { self.editing = (editing.id, editing.snapshot.filter { !delivered.contains($0) }, editing.original) }
        if let drag { self.drag = (drag.origin, drag.items.filter { !delivered.contains($0) }, drag.moved) }
        eraseSnapshot = eraseSnapshot?.filter { !delivered.contains($0) }
        updateUndoState()
        let remaining = document.items.filter { !delivered.contains($0) }
        guard remaining.count != document.items.count else { return }
        if remaining.isEmpty, editingID == nil, live == nil, document.stashed == nil {
            reset()
            return
        }
        document.items = remaining
        selection = selection.intersection(Set(remaining.map(\.id)))
        persist()
        redraw()
    }

    func toolKeyDown(_ key: String, tool newTool: CanvasTool, isRepeat: Bool, at time: TimeInterval) {
        guard !isRepeat else { return }
        if newTool == tool, springTool == nil { return }
        springTool = (key, tool, false, time)
        tool = newTool
    }

    func toolKeyUp(_ key: String, at time: TimeInterval) {
        guard let spring = springTool, spring.key == key else { return }
        springTool = nil
        guard spring.used || time - spring.at > 0.45 else { return }
        if live == nil { tool = spring.previous } else { pendingRevert = spring.previous }
    }

    func finishedGesture() {
        guard let revert = pendingRevert else { return }
        pendingRevert = nil
        tool = revert
    }

    private func toolChanged() {
        if tool != .select { selection = [] }
        if !tool.snapsToElements { clearHover() }
        redraw()
    }

    private func change(_ mutate: (inout [CanvasItem]) -> Void) {
        history.record(document.items)
        mutate(&document.items)
        persist()
        updateUndoState()
        redraw()
    }

    private func updateUndoState() {
        canUndo = !history.undoStack.isEmpty
        canRedo = !history.redoStack.isEmpty
    }

    func persist() {
        document.updatedAt = Date()
        CanvasStore.save(document)
        onChange?(document.items)
    }

    private func checkpoint(including item: CanvasItem) {
        var draft = document
        draft.items.append(item)
        draft.updatedAt = Date()
        CanvasStore.save(draft)
    }

    func topItem(at point: CGPoint) -> CanvasItem? {
        document.items.last { $0.hit(point, tolerance: 6) }
    }

    private func redraw(_ rect: CGRect? = nil) {
        onRedraw?(rect.map { $0.insetBy(dx: -40, dy: -40) })
    }
}
