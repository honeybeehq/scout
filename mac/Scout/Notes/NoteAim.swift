import AppKit
import Observation
import ScoutCore
import SwiftUI
import Synchronization

nonisolated struct NoteElement: Sendable, Equatable {
    var rect: CGRect
    var role: String?
    var label: String?
    var identifier: String?
    var ancestry: [String]

    var title: String {
        guard let label, !label.isEmpty else { return role ?? "Element" }
        return "\(role ?? "Element") “\(label.count > 48 ? String(label.prefix(47)) + "…" : label)”"
    }
}

enum NoteAimResult {
    case element(NoteElement, window: NoteWindow?)
    case region(CGRect, window: NoteWindow?)
    case window(NoteWindow)
    case write
}

struct NoteAimMark: Identifiable, Equatable {
    enum Kind: Equatable {
        case element(NoteElement)
        case region
        case window
    }

    var id: String
    var kind: Kind
    var rect: CGRect
    var window: NoteWindow?

    var result: NoteAimResult {
        switch kind {
        case .element(let element):
            var element = element
            element.rect = rect
            return .element(element, window: window)
        case .region:
            return .region(rect, window: window)
        case .window:
            if let window { return .window(window) }
            return .region(rect, window: nil)
        }
    }
}

nonisolated enum WebAccessibility {
    enum Family {
        case chromium
        case electron
    }

    static let chromiumBundlePrefixes = ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser", "com.vivaldi", "org.chromium", "com.operasoftware"]
    static let warmup: TimeInterval = 3.5
    private struct Entry {
        var since: TimeInterval = 0
        var done = false
        var attempts = 0
        var retryAt: TimeInterval = 0
        var family: Family?
        var familyKnown = false
    }

    private static let state = Mutex<[String: Entry]>([:])

    private static func key(_ pid: pid_t) -> String {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return "\(pid)" }
        let start = info.kp_proc.p_un.__p_starttime
        return "\(pid):\(start.tv_sec).\(start.tv_usec)"
    }

    @discardableResult
    static func enable(_ pid: pid_t, unknownToo: Bool = false) -> Bool {
        let key = key(pid)
        let now = ProcessInfo.processInfo.systemUptime
        let app = NSRunningApplication(processIdentifier: pid)
        guard var entry = state.withLock({ entries -> Entry? in
            if entries.count > 512 { entries = entries.filter { $0.value.retryAt > now || ($0.value.attempts > 0 && !$0.value.done && now - $0.value.retryAt < 30) || ($0.value.since > 0 && now - $0.value.since < warmup) } }
            var entry = entries[key] ?? Entry()
            if entry.done || entry.retryAt > now { return nil }
            if !entry.familyKnown {
                entry.family = app.flatMap(family(of:))
                entry.familyKnown = app != nil
            }
            guard entry.family != nil || unknownToo else {
                entries[key] = entry
                return nil
            }
            var claimed = entry
            claimed.retryAt = now + 1
            entries[key] = claimed
            return entry
        }) else { return false }
        let attribute = entry.family == .chromium ? "AXEnhancedUserInterface" : "AXManualAccessibility"
        let result = AXElement.application(pid).setBool(attribute, true)
        let name = app?.localizedName ?? "\(pid)"
        NSLog("[scout-note] web accessibility for %@%@: %@ → AXError %d", name, entry.family == nil ? " (not a known Chromium or Electron bundle)" : "", attribute, result.rawValue)
        let known = entry.family != nil
        switch result {
        case .cannotComplete where entry.attempts < 4:
            entry.attempts += 1
            entry.retryAt = now + 0.25 * Double(1 << entry.attempts)
        case .success:
            entry.done = true
            entry.since = now
        default:
            entry.done = true
            if known { entry.since = now }
        }
        state.withLock { $0[key] = entry }
        return entry.since == now
    }

    static func pending(_ pid: pid_t?) -> Bool {
        guard let pid, let entry = state.withLock({ $0[key(pid)] }) else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        return !entry.done && (entry.attempts > 0 || entry.retryAt > now)
    }

    static func warming(_ pid: pid_t?) -> Bool {
        guard let pid, let entry = state.withLock({ $0[key(pid)] }), entry.since > 0 else { return false }
        return ProcessInfo.processInfo.systemUptime - entry.since < warmup
    }

    static func family(of app: NSRunningApplication) -> Family? {
        if let bundleID = app.bundleIdentifier, chromiumBundlePrefixes.contains(where: bundleID.hasPrefix) { return .chromium }
        var bundles = [app.bundleURL].compactMap { $0 }
        var url = app.executableURL?.resolvingSymlinksInPath()
        while let current = url, current.path != "/" {
            if current.pathExtension == "app" { bundles.append(current) }
            url = current.deletingLastPathComponent()
        }
        return bundles.contains { FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path) } ? .electron : nil
    }
}

@Observable
final class NoteAim {
    enum Mode: String {
        case element
        case region
        case window
    }

    enum Grip: Equatable {
        case inside
        case move
        case remove
        case edge(minX: Bool, maxX: Bool, minY: Bool, maxY: Bool)
    }

    static let minimumDrag: CGFloat = 6

    private(set) var isActive = false
    var mode: Mode = .element {
        didSet { hoverSignature = nil }
    }
    private(set) var chain: [NoteElement] = []
    private(set) var level = 0
    private(set) var hoveredWindow: NoteWindow?
    @ObservationIgnored private var hoveredTop: CGWindowID?
    private(set) var drag: CGRect?
    private(set) var pointer: CGPoint = .zero
    private(set) var capturing = false
    private(set) var marks: [NoteAimMark] = []
    private(set) var focusedMark: String?
    private(set) var hoveredMark: String?
    private(set) var hoveredGrip: Grip?
    private(set) var numbers: [String: Int] = [:]
    private(set) var keyless = false
    private(set) var returnsToCard = false
    private(set) var overCard = false
    private(set) var holding = false
    @ObservationIgnored private var heldID: String?
    @ObservationIgnored private var holdTask: Task<Void, Never>?
    @ObservationIgnored private var session = UUID()
    var adding = false

    var onFinish: ((NoteAimResult?) -> Void)?
    var onAdd: ((NoteAimMark) -> Void)?
    var onAdjust: ((NoteAimMark) -> Void)?
    var onRemove: ((String) -> Void)?
    var onClose: (() -> Void)?
    var onReturn: (() -> Void)?
    var onHold: ((String, NoteWindow?) -> Void)?
    var onRelease: ((String, Bool) -> Void)?
    var onNotice: ((String) -> Void)?
    var cardFrame: () -> CGRect? = { nil }

    @ObservationIgnored private var panels: [NoteAimPanel] = []
    @ObservationIgnored private var screenKey: [CGRect] = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var dragStart: CGPoint?
    @ObservationIgnored private var dragBounds: CGRect = .infinite
    @ObservationIgnored private var hoverSignature: String?
    @ObservationIgnored private var adjusting: (id: String, grip: Grip, start: CGPoint, original: CGRect, moved: Bool)?
    @ObservationIgnored private var baseNumber = 0
    @ObservationIgnored var cancelFrame: CGRect?

    var hovered: NoteElement? { chain.indices.contains(level) ? chain[level] : chain.last }

    var showsHover: Bool {
        guard adjusting == nil, hoveredMark == nil || hoveredGrip == .inside, !overCard else { return false }
        guard let rect = mode == .element ? hovered?.rect ?? hoveredWindow?.frame : hoveredWindow?.frame else { return true }
        return !marks.contains { abs($0.rect.minX - rect.minX) < 2 && abs($0.rect.minY - rect.minY) < 2 && abs($0.rect.width - rect.width) < 3 && abs($0.rect.height - rect.height) < 3 }
    }

    var highlight: CGRect? {
        if let drag { return drag }
        guard showsHover else { return nil }
        switch mode {
        case .element: return hovered?.rect ?? hoveredWindow?.frame
        case .window: return hoveredWindow?.frame
        case .region: return nil
        }
    }

    var highlightLabel: String? {
        if let drag { return "\(Int(drag.width.rounded())) × \(Int(drag.height.rounded()))" }
        guard showsHover else { return nil }
        switch mode {
        case .element: return hovered?.title ?? hoveredWindow.map { $0.title ?? $0.owner ?? "Window" }
        case .window: return hoveredWindow.map { [$0.owner, $0.title].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ") }
        case .region: return nil
        }
    }

    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func topLeft(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    func number(of mark: NoteAimMark) -> Int {
        if let number = numbers[mark.id] { return number }
        return baseNumber + (marks.firstIndex { $0.id == mark.id } ?? 0) + 1
    }

    func begin(adding: Bool, existing: Int = 0, keyless: Bool = false) {
        self.adding = adding
        guard !isActive else {
            if keyless { yieldKeys() }
            return
        }
        isActive = true
        session = UUID()
        capturing = false
        mode = .element
        chain = []
        level = 0
        hoveredWindow = nil
        drag = nil
        dragStart = nil
        adjusting = nil
        hoverSignature = nil
        marks = []
        numbers = [:]
        focusedMark = nil
        hoveredMark = nil
        baseNumber = existing
        self.keyless = keyless
        returnsToCard = false
        pointer = Self.topLeft(NSEvent.mouseLocation)
        showPanels()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.track()
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    func end() {
        guard isActive else { return }
        isActive = false
        loop?.cancel()
        loop = nil
        drag = nil
        dragStart = nil
        adjusting = nil
        marks = []
        numbers = [:]
        focusedMark = nil
        hoveredMark = nil
        session = UUID()
        dropHold()
        keyless = false
        returnsToCard = false
        panels.forEach { $0.orderOut(nil) }
        NSCursor.arrow.set()
    }

    func cancel() {
        let closes = keyless || returnsToCard
        end()
        if closes { onClose?() } else { onFinish?(nil) }
    }

    func finish(_ result: NoteAimResult) {
        capturing = true
        end()
        onFinish?(result)
    }

    func yieldKeys() {
        keyless = true
        returnsToCard = false
        panels.forEach { $0.acceptsKey = false }
    }

    func takeKeys() {
        guard isActive else { return }
        keyless = false
        returnsToCard = true
        focusedMark = nil
        hoverSignature = nil
        let mouse = NSEvent.mouseLocation
        panels.forEach { $0.acceptsKey = true }
        let keyPanel = panels.first { NSMouseInRect(mouse, $0.frame, false) } ?? panels.first
        keyPanel?.makeKey()
        keyPanel?.makeFirstResponder(keyPanel?.contentView)
    }

    private func backToCard() {
        yieldKeys()
        onReturn?()
    }

    func renumber(_ ids: [String]) {
        var next: [String: Int] = [:]
        for (index, id) in ids.enumerated() { next[id] = index + 1 }
        numbers = next
    }

    func restore(_ restored: [NoteAimMark]) {
        marks = restored
        focusedMark = nil
    }

    func restoreRect(_ id: String, _ rect: CGRect) {
        guard let index = marks.firstIndex(where: { $0.id == id }) else { return }
        marks[index].rect = rect
    }

    func removeMark(_ id: String) {
        marks.removeAll { $0.id == id }
        if focusedMark == id { focusedMark = marks.last?.id }
        if hoveredMark == id { hoveredMark = nil }
    }

    private func track() async {
        let point = Self.topLeft(NSEvent.mouseLocation)
        if pointer != point { pointer = point }
        let card = cardFrame()
        let inCard = card?.insetBy(dx: -2, dy: -2).contains(point) ?? false
        if overCard != inCard { overCard = inCard }
        if dragStart == nil, adjusting == nil {
            let hit = inCard ? nil : markHit(at: point)
            if hoveredMark != hit?.id { hoveredMark = hit?.id }
            if hoveredGrip != hit?.grip { hoveredGrip = hit?.grip }
            if !inCard { cursor(for: hit?.grip).set() }
        }
        guard dragStart == nil, adjusting == nil, !capturing, !inCard else { return }
        let signature = "\(mode.rawValue):\(Int(point.x)),\(Int(point.y))"
        guard signature != hoverSignature else { return }
        hoverSignature = signature
        let wantsElement = mode == .element
        let (window, elements, fresh, top) = await Self.resolve(at: point, elements: wantsElement)
        guard isActive, dragStart == nil, hoverSignature == signature else { return }
        if hoveredWindow != window { hoveredWindow = window }
        hoveredTop = top
        if elements != chain {
            let previous = hovered
            chain = elements
            level = previous.flatMap { old in elements.firstIndex { $0.rect == old.rect } } ?? 0
        }
        if fresh {
            Task { [weak self] in
                let until = ProcessInfo.processInfo.systemUptime + WebAccessibility.warmup + 0.5
                while ProcessInfo.processInfo.systemUptime < until {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard let self, self.isActive else { return }
                    self.hoverSignature = nil
                }
            }
        }
    }

    private func cursor(for grip: Grip?) -> NSCursor {
        switch grip {
        case nil, .inside: .crosshair
        case .move: .openHand
        case .remove: .pointingHand
        case .edge(let minX, let maxX, let minY, let maxY):
            if (minX || maxX) && (minY || maxY) { .crosshair } else if minX || maxX { .resizeLeftRight } else { .resizeUpDown }
        }
    }

    @concurrent
    nonisolated private static func resolve(at point: CGPoint, elements: Bool) async -> (NoteWindow?, [NoteElement], Bool, CGWindowID?) {
        let window = NoteShooter.window(at: point)
        guard elements else { return (window, [], false, NoteShooter.topWindowID(at: point)) }
        let fresh = (NoteShooter.ownerPID(at: point) ?? window?.pid).map { WebAccessibility.enable($0) } ?? false
        let before = NoteShooter.topWindowID(at: point)
        let elements = chain(at: point, inside: window)
        let after = NoteShooter.topWindowID(at: point)
        return (window, elements, fresh, before == after ? after : nil)
    }

    nonisolated static func chain(at point: CGPoint, inside window: NoteWindow?, inWindowApp: Bool = false) -> [NoteElement] {
        let own = ProcessInfo.processInfo.processIdentifier
        guard let pid = inWindowApp ? window?.pid : NoteShooter.ownerPID(at: point) ?? window?.pid, pid != own,
              var element = AXElement.application(pid).element(at: point), element.processID != own
        else { return [] }
        var links: [NoteElement] = []
        var seen: Set<String> = []
        for _ in 0..<16 {
            let role = element.role ?? "AXUnknown"
            if role == "AXApplication" || role == "AXWindow" { break }
            if let frame = element.frame, frame.width >= 4, frame.height >= 4 {
                let key = "\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))"
                if !seen.contains(key) {
                    seen.insert(key)
                    let label = element.label
                    links.append(NoteElement(rect: frame, role: TargetResolver.readableRole(role, description: element.roleDescription), label: label, identifier: element.identifier, ancestry: []))
                }
            }
            guard let parent = element.parent else { break }
            element = parent
        }
        if links.first.map({ !$0.rect.insetBy(dx: -1, dy: -1).contains(point) }) ?? true {
            guard !inWindowApp, window != nil else { return [] }
            return chain(at: point, inside: window, inWindowApp: true)
        }
        for index in links.indices {
            links[index].ancestry = links.dropFirst(index + 1).prefix(4).map { link in
                [link.role, link.label.map { "“\($0.prefix(40))”" }].compactMap { $0 }.joined(separator: " ")
            }
        }
        if let first = links.first, first.label == nil, links.count > 1, let labelled = links.prefix(3).firstIndex(where: { $0.label != nil }), links[labelled].rect.area < first.rect.area * 4 {
            return Array(links[labelled...])
        }
        return links
    }

    func widen(_ delta: Int) {
        guard mode == .element, !chain.isEmpty else { return }
        level = min(max(level + delta, 0), chain.count - 1)
    }

    func markHit(at point: CGPoint) -> (id: String, grip: Grip)? {
        for mark in marks.reversed() {
            if Self.removeButton(for: mark.rect).insetBy(dx: -3, dy: -3).contains(point) { return (mark.id, .remove) }
            if badge(for: mark.rect).insetBy(dx: -3, dy: -3).contains(point) { return (mark.id, .move) }
            let outer = mark.rect.insetBy(dx: -6, dy: -6)
            guard outer.contains(point) else { continue }
            let near: CGFloat = min(8, max(3, min(mark.rect.width, mark.rect.height) / 4))
            let minX = abs(point.x - mark.rect.minX) <= near
            let maxX = abs(point.x - mark.rect.maxX) <= near
            let minY = abs(point.y - mark.rect.minY) <= near
            let maxY = abs(point.y - mark.rect.maxY) <= near
            if minX || maxX || minY || maxY { return (mark.id, .edge(minX: minX, maxX: maxX && !minX, minY: minY, maxY: maxY && !minY)) }
            if mark.rect.contains(point) { return (mark.id, .inside) }
        }
        return nil
    }

    func badge(for rect: CGRect) -> CGRect {
        let top = screenBounds(containing: CGPoint(x: rect.midX, y: rect.minY + 1)).minY
        let above = rect.minY - (top.isFinite ? top : 0) > 22
        return CGRect(x: rect.minX - 2, y: above ? rect.minY - 21 : rect.minY + 2, width: 20, height: 18)
    }

    static func removeButton(for rect: CGRect) -> CGRect {
        CGRect(x: rect.maxX - 9, y: rect.minY - 9, width: 18, height: 18)
    }

    func pickChrome(at point: CGPoint) -> Bool {
        if let cancelFrame, cancelFrame.insetBy(dx: -2, dy: -2).contains(point) {
            cancel()
            return true
        }
        return false
    }

    func press(at point: CGPoint) {
        guard !capturing else { return }
        if let hit = markHit(at: point), hit.grip != .inside {
            focusedMark = hit.id
            if hit.grip == .remove {
                removeMarkByUser(hit.id)
                return
            }
            if let mark = marks.first(where: { $0.id == hit.id }) {
                adjusting = (hit.id, hit.grip, point, mark.rect, false)
            }
            return
        }
        dragStart = point
        drag = nil
        dragBounds = screenBounds(containing: point)
    }

    private func screenBounds(containing point: CGPoint) -> CGRect {
        let primary = Self.primaryHeight
        return NSScreen.screens.map { CGRect(x: $0.frame.minX, y: primary - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }.first { $0.contains(point) } ?? .infinite
    }

    func dragged(to point: CGPoint) {
        if var state = adjusting, let index = marks.firstIndex(where: { $0.id == state.id }) {
            let dx = point.x - state.start.x
            let dy = point.y - state.start.y
            guard state.moved || abs(dx) >= 2 || abs(dy) >= 2 else { return }
            state.moved = true
            adjusting = state
            marks[index].rect = Self.adjusted(state.original, grip: state.grip, dx: dx, dy: dy, bounds: screenBounds(containing: state.original.center))
            return
        }
        guard let start = dragStart else { return }
        let rect = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y)).intersection(dragBounds)
        if drag != nil || rect.width >= Self.minimumDrag || rect.height >= Self.minimumDrag {
            drag = rect
        }
    }

    static func adjusted(_ original: CGRect, grip: Grip, dx: CGFloat, dy: CGFloat, bounds: CGRect) -> CGRect {
        var minX = original.minX, maxX = original.maxX, minY = original.minY, maxY = original.maxY
        switch grip {
        case .move:
            let x = min(max(minX + dx, bounds.minX), bounds.maxX - original.width)
            let y = min(max(minY + dy, bounds.minY), bounds.maxY - original.height)
            return CGRect(x: x, y: y, width: original.width, height: original.height)
        case .remove, .inside:
            return original
        case .edge(let left, let right, let top, let bottom):
            if left { minX = min(minX + dx, maxX - 8) }
            if right { maxX = max(maxX + dx, minX + 8) }
            if top { minY = min(minY + dy, maxY - 8) }
            if bottom { maxY = max(maxY + dy, minY + 8) }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).intersection(bounds)
    }

    func released(at point: CGPoint) {
        if let state = adjusting {
            adjusting = nil
            hoverSignature = nil
            if state.moved, let index = marks.firstIndex(where: { $0.id == state.id }) {
                settle(index)
            }
            return
        }
        guard let start = dragStart else { return }
        dragStart = nil
        if let drag, drag.width >= Self.minimumDrag, drag.height >= Self.minimumDrag {
            self.drag = nil
            let window = NoteShooter.captureWindow(at: CGPoint(x: drag.midX, y: drag.midY))
            commit(NoteAimMark(id: Self.newID(), kind: .region, rect: drag, window: window))
            return
        }
        drag = nil
        hoverSignature = nil
        pick(at: start)
    }

    private func pick(at point: CGPoint) {
        guard mode == .element else {
            if let mark = resolveMark(at: point) { commit(mark) }
            return
        }
        guard let window = NoteShooter.window(at: point) else {
            NSLog("[scout-note] no window under the click; nothing picked")
            return
        }
        guard NoteShooter.topWindowID(at: point) == window.id else {
            NSLog("[scout-note] the click landed on a floating window; not guessing which window to capture")
            onNotice?("Scout couldn't tell which window that is. Drag over it to mark an area.")
            return
        }
        if level > 0, hoveredWindow?.id == window.id, hoveredTop == window.id, hovered?.rect.insetBy(dx: -2, dy: -2).contains(point) == true {
            if let mark = resolveMark(at: point) { commit(mark) }
            return
        }
        let first = Self.chain(at: point, inside: window, inWindowApp: true).first
        guard NoteShooter.topWindowID(at: point) == window.id else {
            NSLog("[scout-note] a window appeared over the click while Scout read it; not guessing")
            onNotice?("Scout couldn't tell which window that is. Drag over it to mark an area.")
            return
        }
        if coarse(first, in: window) {
            if !WebAccessibility.warming(window.pid) { WebAccessibility.enable(window.pid, unknownToo: true) }
            if WebAccessibility.warming(window.pid) || WebAccessibility.pending(window.pid) {
                holdClick(at: point, pid: window.pid, window: window)
                return
            }
        }
        if let first {
            commit(NoteAimMark(id: Self.newID(), kind: .element(first), rect: first.rect, window: window))
        } else {
            commit(NoteAimMark(id: Self.newID(), kind: .window, rect: window.frame, window: window))
        }
    }

    private func coarse(_ element: NoteElement?) -> Bool {
        coarse(element, in: hoveredWindow)
    }

    private func coarse(_ element: NoteElement?, in window: NoteWindow?) -> Bool {
        guard let element else { return true }
        if ["Scroll area", "HTML content", "Web area", "Group"].contains(element.role ?? "") { return true }
        guard let frame = window?.frame else { return false }
        return element.rect.area >= frame.area * 0.5
    }

    private func holdClick(at point: CGPoint, pid: pid_t, window: NoteWindow?) {
        guard heldID == nil else { return }
        let id = Self.newID()
        let token = session
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        heldID = id
        holding = true
        onHold?(id, window)
        holdTask = Task { [weak self] in
            var best: NoteElement?
            while !Task.isCancelled {
                guard let self, self.session == token else { return }
                guard NoteShooter.ownerPID(at: point) == pid, NoteShooter.window(at: point)?.id == window?.id, NoteShooter.topWindowID(at: point) == window?.id else {
                    NSLog("[scout-note] the window under a held click changed; dropped it")
                    self.dropHold()
                    return
                }
                let read = Self.chain(at: point, inside: window, inWindowApp: true).first
                guard NoteShooter.topWindowID(at: point) == window?.id else {
                    NSLog("[scout-note] a window appeared over a held click; dropped it")
                    self.dropHold()
                    return
                }
                best = read ?? best
                if WebAccessibility.pending(pid) { WebAccessibility.enable(pid, unknownToo: true) }
                if !self.coarse(best, in: window) || ProcessInfo.processInfo.systemUptime > deadline || !(WebAccessibility.warming(pid) || WebAccessibility.pending(pid)) { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            guard let self, !Task.isCancelled, self.isActive, self.session == token, self.heldID == id else { return }
            self.heldID = nil
            self.holding = false
            self.holdTask = nil
            NSLog("[scout-note] held a click while the page woke up; picked %@", best?.title ?? "the window")
            if self.coarse(best, in: window), let window {
                self.commit(NoteAimMark(id: id, kind: .window, rect: window.frame, window: window))
                self.onNotice?("The page didn't share its elements in time, so Scout took the window. Drag over an area to be precise.")
            } else if let best {
                self.commit(NoteAimMark(id: id, kind: .element(best), rect: best.rect, window: window))
            } else if let window {
                self.commit(NoteAimMark(id: id, kind: .window, rect: window.frame, window: window))
            } else {
                self.onRelease?(id, false)
                return
            }
            self.onRelease?(id, true)
        }
    }

    private func dropHold() {
        holdTask?.cancel()
        holdTask = nil
        holding = false
        guard let id = heldID else { return }
        heldID = nil
        onRelease?(id, false)
    }

    private func settle(_ index: Int) {
        if case .element = marks[index].kind { marks[index].kind = .region }
        if case .window = marks[index].kind { marks[index].kind = .region }
        marks[index].window = NoteShooter.captureWindow(at: marks[index].rect.center)
        onAdjust?(marks[index])
    }

    static func newID() -> String {
        "c" + String(UUID().uuidString.lowercased().prefix(8))
    }

    private func resolveMark(at point: CGPoint?) -> NoteAimMark? {
        switch mode {
        case .region:
            return nil
        case .window:
            guard let window = point.flatMap(NoteShooter.window(at:)) ?? hoveredWindow else { return nil }
            return NoteAimMark(id: Self.newID(), kind: .window, rect: window.frame, window: window)
        case .element:
            if let hovered, point.map({ hovered.rect.insetBy(dx: -2, dy: -2).contains($0) }) ?? true {
                if level == 0, let point, let fresh = Self.chain(at: point, inside: hoveredWindow).first, fresh.rect.area < hovered.rect.area {
                    return NoteAimMark(id: Self.newID(), kind: .element(fresh), rect: fresh.rect, window: hoveredWindow)
                }
                return NoteAimMark(id: Self.newID(), kind: .element(hovered), rect: hovered.rect, window: hoveredWindow)
            } else if let point, let window = NoteShooter.window(at: point) {
                if let first = Self.chain(at: point, inside: window).first {
                    return NoteAimMark(id: Self.newID(), kind: .element(first), rect: first.rect, window: window)
                }
                return NoteAimMark(id: Self.newID(), kind: .window, rect: window.frame, window: window)
            } else if let hoveredWindow {
                return NoteAimMark(id: Self.newID(), kind: .window, rect: hoveredWindow.frame, window: hoveredWindow)
            }
            return nil
        }
    }

    private func commit(_ mark: NoteAimMark) {
        marks.append(mark)
        focusedMark = mark.id
        mode = .element
        onAdd?(mark)
    }

    private func removeMarkByUser(_ id: String) {
        removeMark(id)
        onRemove?(id)
    }

    func capture(at point: CGPoint? = nil) {
        pick(at: point ?? pointer)
    }

    private func nudge(dx: CGFloat, dy: CGFloat, resize: Bool) -> Bool {
        guard let id = focusedMark, let index = marks.firstIndex(where: { $0.id == id }) else { return false }
        let grip: Grip = resize ? .edge(minX: false, maxX: true, minY: false, maxY: true) : .move
        marks[index].rect = Self.adjusted(marks[index].rect, grip: grip, dx: dx, dy: dy, bounds: screenBounds(containing: marks[index].rect.center))
        settle(index)
        return true
    }

    func key(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        let plain = flags.intersection([.command, .control, .option]).isEmpty
        let step: CGFloat = flags.contains(.shift) ? 10 : 1
        let resize = flags.contains(.option)
        switch Int(event.keyCode) {
        case 53:
            if returnsToCard { backToCard() } else { cancel() }
        case 48:
            guard !marks.isEmpty else { return true }
            let index = marks.firstIndex { $0.id == focusedMark } ?? -1
            let count = marks.count
            focusedMark = marks[((index + (flags.contains(.shift) ? -1 : 1)) % count + count) % count].id
        case 36, 76:
            capture()
        case 126:
            if !nudge(dx: 0, dy: -step, resize: resize) { widen(1) }
        case 125:
            if !nudge(dx: 0, dy: step, resize: resize) { widen(-1) }
        case 123:
            _ = nudge(dx: -step, dy: 0, resize: resize)
        case 124:
            _ = nudge(dx: step, dy: 0, resize: resize)
        case 51, 117:
            guard let id = focusedMark else { return true }
            removeMarkByUser(id)
        case 49 where plain:
            if returnsToCard { backToCard() } else { finish(.write) }
        default:
            guard plain, let character = event.charactersIgnoringModifiers?.lowercased() else { return false }
            switch character {
            case "e": mode = .element
            case "r": mode = mode == .region ? .element : .region
            case "w": mode = mode == .window ? .element : .window
            default: return true
            }
        }
        return true
    }

    private func showPanels() {
        let frames = NSScreen.screens.map(\.frame)
        if frames != screenKey {
            panels.forEach { $0.orderOut(nil) }
            panels = NSScreen.screens.map(makePanel)
            screenKey = frames
        }
        let mouse = NSEvent.mouseLocation
        for panel in panels {
            panel.acceptsKey = !keyless
            panel.orderFrontRegardless()
        }
        guard !keyless else { return }
        let keyPanel = panels.first { NSMouseInRect(mouse, $0.frame, false) } ?? panels.first
        keyPanel?.makeKey()
        keyPanel?.makeFirstResponder(keyPanel?.contentView)
    }

    private func makePanel(for screen: NSScreen) -> NoteAimPanel {
        let panel = NoteAimPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = Self.level
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isFloatingPanel = true
        panel.sharingType = SimulationMode.panelSharing
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let origin = CGPoint(x: screen.frame.minX, y: Self.primaryHeight - screen.frame.maxY)
        let view = NoteAimView(aim: self)
        view.frame = CGRect(origin: .zero, size: screen.frame.size)
        let host = NoteAimHost(rootView: NoteAimOverlay(aim: self, screenOrigin: origin, screenSize: screen.frame.size))
        host.sizingOptions = []
        host.frame = view.bounds
        host.autoresizingMask = [.width, .height]
        view.addSubview(host)
        panel.contentView = view
        panel.setFrame(screen.frame, display: false)
        return panel
    }

    static let level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

final class NoteAimPanel: NSPanel {
    var acceptsKey = true
    override var canBecomeKey: Bool { acceptsKey }
    override var canBecomeMain: Bool { false }
}

final class NoteAimHost<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class NoteAimView: NSView {
    let aim: NoteAim

    init(aim: NoteAim) {
        self.aim = aim
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private func global(_ event: NSEvent) -> CGPoint {
        let screen = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
        return NoteAim.topLeft(screen)
    }

    override func mouseDown(with event: NSEvent) {
        if !aim.keyless {
            window?.makeKey()
            window?.makeFirstResponder(self)
        }
        let point = global(event)
        if aim.pickChrome(at: point) { return }
        aim.press(at: point)
    }

    override func mouseDragged(with event: NSEvent) {
        aim.dragged(to: global(event))
    }

    override func mouseUp(with event: NSEvent) {
        aim.released(at: global(event))
    }

    override func rightMouseDown(with event: NSEvent) {
        aim.cancel()
    }

    override func scrollWheel(with event: NSEvent) {
        guard abs(event.scrollingDeltaY) > 2 else { return }
        aim.widen(event.scrollingDeltaY > 0 ? 1 : -1)
    }

    override func keyDown(with event: NSEvent) {
        if !aim.key(event) { super.keyDown(with: event) }
    }
}

private struct NoteAimOverlay: View {
    @State private var chipWidth: CGFloat = 0
    let aim: NoteAim
    let screenOrigin: CGPoint
    let screenSize: CGSize

    private var onThisScreen: Bool {
        CGRect(origin: screenOrigin, size: screenSize).contains(aim.pointer)
    }

    private func local(_ rect: CGRect) -> CGRect {
        rect.offsetBy(dx: -screenOrigin.x, dy: -screenOrigin.y)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.001)
            if let drag = aim.drag {
                let local = local(drag)
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: screenSize))
                    path.addRect(local)
                }
                .fill(Color.black.opacity(0.32), style: FillStyle(eoFill: true))
                Rectangle()
                    .strokeBorder(Palette.accent, lineWidth: 2)
                    .frame(width: local.width, height: local.height)
                    .offset(x: local.minX, y: local.minY)
            } else if let rect = aim.highlight {
                let local = local(rect)
                AimOutline()
                    .frame(width: local.width + 6, height: local.height + 6)
                    .offset(x: local.minX - 3, y: local.minY - 3)
                    .animation(Motion.snappy, value: local)
            }
            ForEach(aim.marks) { mark in
                NoteMarkView(mark: mark, number: aim.number(of: mark), rect: local(mark.rect), badge: local(aim.badge(for: mark.rect)), focused: aim.hoveredMark == mark.id || (!aim.keyless && aim.focusedMark == mark.id))
            }
            if let rect = aim.drag ?? aim.highlight, let label = aim.highlightLabel, AimLabelPlacement.shows(rect, onScreenAt: screenOrigin, size: screenSize) {
                let local = local(rect)
                let scale = LiveUIScale.value
                AimChip(role: aim.drag == nil && aim.mode == .element && aim.chain.count > 1 ? "\(aim.level + 1)/\(aim.chain.count)" : nil, label: label)
                    .scaledToLiveUISize()
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { chipWidth = $0 }
                    .offset(x: max(4, min(local.minX - 3, screenSize.width - chipWidth - 4)), y: local.minY > 32 * scale ? local.minY - 28 * scale : min(screenSize.height - 26 * scale, local.maxY + 6))
                    .animation(Motion.snappy, value: local)
            }
            if onThisScreen {
                NoteAimHints(aim: aim, screenOrigin: screenOrigin)
                    .frame(width: screenSize.width)
                    .offset(y: 50)
            }
        }
        .frame(width: screenSize.width, height: screenSize.height, alignment: .topLeading)
        .ignoresSafeArea()
    }
}

private struct NoteMarkView: View {
    let mark: NoteAimMark
    let number: Int
    let rect: CGRect
    let badge: CGRect
    let focused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(Palette.accent, lineWidth: 2)
                .frame(width: rect.width + 4, height: rect.height + 4)
                .offset(x: rect.minX - 2, y: rect.minY - 2)
            Text("\(number)")
                .font(.system(size: 10.5, weight: .heavy).monospacedDigit())
                .foregroundStyle(Palette.onAccent)
                .frame(minWidth: 18, minHeight: 18)
                .background(Palette.accent, in: .rect(cornerRadius: 4, style: .continuous))
                .offset(x: badge.minX, y: badge.minY)
            if focused {
                ForEach(Array(handles.enumerated()), id: \.offset) { _, point in
                    Rectangle()
                        .fill(Palette.hud)
                        .overlay(Rectangle().strokeBorder(Palette.accent, lineWidth: 1.5).allowsHitTesting(false))
                        .frame(width: 8, height: 8)
                        .offset(x: point.x - 4, y: point.y - 4)
                }
                let remove = NoteAim.removeButton(for: rect)
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .heavy))
                    .foregroundStyle(Palette.onInk)
                    .frame(width: remove.width, height: remove.height)
                    .background(Palette.ink, in: Circle())
                    .offset(x: remove.minX, y: remove.minY)
                    .accessibilityLabel("Remove selection \(number)")
            }
        }
        .allowsHitTesting(false)
    }

    private var handles: [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.minX, y: rect.midY),
         CGPoint(x: rect.maxX, y: rect.midY), CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
    }
}

private struct NoteAimHints: View {
    let aim: NoteAim
    let screenOrigin: CGPoint

    private var lead: String {
        if aim.holding { return "Reading the page…" }
        return switch aim.mode {
        case .window: "Click a window"
        case .region: "Drag over an area"
        case .element: aim.marks.isEmpty ? "Click an element or drag an area" : "Click or drag to add · drag an edge to resize, a number to move"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(lead)
                .font(Typography.headline)
                .foregroundStyle(Palette.text)
                .lineLimit(1)
            if !aim.keyless {
                HStack(spacing: 10) {
                    if aim.focusedMark != nil {
                        hint("↑↓←→", "nudge")
                        hint("⌫", "remove")
                        hint("⇥", "next")
                    } else {
                        hint("W", aim.mode == .window ? "element" : "window")
                        if aim.mode == .element { hint("↑↓", "wider") }
                        hint("↩", aim.returnsToCard ? "add" : "capture")
                        if aim.returnsToCard, !aim.marks.isEmpty { hint("⇥", "pick one") }
                    }
                    if aim.returnsToCard {
                        hint("esc", "back to note")
                    } else {
                        hint("Space", aim.adding ? "back to note" : "just write")
                    }
                }
            }
            HStack(spacing: 5) {
                Text(aim.keyless || aim.returnsToCard ? "Close note" : "Cancel").font(Typography.headline).foregroundStyle(Palette.text)
                if !aim.returnsToCard { KeyHint("esc") }
                Image(systemName: "xmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(Palette.textSecondary)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(Palette.fillRaised, in: .rect(cornerRadius: Radius.control, style: .continuous))
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { aim.cancelFrame = $0.offsetBy(dx: screenOrigin.x, dy: screenOrigin.y) }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(aim.keyless || aim.returnsToCard ? "Close note" : "Cancel")
            .accessibilityAction { aim.cancel() }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(height: 38)
        .background(Palette.hud, in: .rect(cornerRadius: Radius.panel, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous).strokeBorder(Palette.stroke, lineWidth: 1).allowsHitTesting(false))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        .fixedSize()
        .scaledToLiveUISize()
        .frame(maxWidth: .infinity)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            KeyHint(key)
            Text(label).font(Typography.caption).foregroundStyle(Palette.textTertiary)
        }
        .fixedSize()
    }
}
