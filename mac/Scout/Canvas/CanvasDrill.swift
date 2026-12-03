import AppKit
import AVFoundation
import Carbon.HIToolbox
import ScoutCore
import ScreenCaptureKit

@MainActor
enum CanvasDrill {
    static var directory: URL? {
        argument("canvas-drill").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    static var phase: String { argument("canvas-drill-phase") ?? "full" }
    static var schemes: [String] { (argument("canvas-schemes") ?? "dark").split(separator: ",").map(String.init) }
    static var deliveryRun: URL? { argument("canvas-delivery-run").map { URL(fileURLWithPath: $0, isDirectory: true) } }
    static var pace: Double { argument("canvas-pace").flatMap(Double.init) ?? 1 }

    static func argument(_ name: String) -> String? {
        let prefix = "--\(name)="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    private static var report: [String: Any] = [:]
    private static var checks: [[String: Any]] = []
    private static var measures: [String: [Double]] = [:]
    private static var shots: [String] = []
    private static var fixture: FixtureWindow?
    private static var out: URL!

    static func run(model: AppModel, into directory: URL) async {
        out = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        report = ["phase": phase, "trusted": AXIsProcessTrusted(), "screenCapture": CGPreflightScreenCaptureAccess(), "screens": NSScreen.screens.map { ["frame": "\($0.frame)", "scale": $0.backingScaleFactor] }, "dataRoot": ScoutPaths.support.path]
        let canvas = model.canvas
        canvas.onMeasure = { name, value in
            measures[name, default: []].append((value * 10).rounded() / 10)
        }
        canvas.board.onMeasure = canvas.onMeasure
        try? await Task.sleep(for: .milliseconds(900))
        canvas.prepare()
        let scheme = schemes.first ?? "dark"
        NSApp.appearance = NSAppearance(named: scheme == "light" ? .aqua : .darkAqua)
        let fixture = FixtureWindow()
        self.fixture = fixture
        fixture.show()
        canvas.model.resolveTarget = { point in fixture.target(at: point) }
        CanvasExport.backdrop = { region, scale in fixture.image(region: region, scale: scale) }
        try? await Task.sleep(for: .milliseconds(500))

        switch phase {
        case "crash":
            await crash(model: model)
        case "relaunch":
            await relaunch(model: model)
        case "session":
            await session(model: model)
        case "blank":
            await blank(model: model)
        case "basket":
            await basket(model: model)
        case "note":
            await note(model: model)
        case "clear":
            await clear(model: model)
        case "multidisplay":
            await multidisplay(model: model)
        case "release":
            HID.releaseModifiers()
            report["modifiersAfter"] = String(CGEventSource.flagsState(.hidSystemState).rawValue, radix: 16)
        case "realclick":
            await realclick(model: model)
        case "realclick-relaunch":
            await relaunch(model: model, real: true)
        default:
            await full(model: model)
        }
        finish()
    }

    private static func finish() {
        if phase.hasPrefix("realclick") || phase == "release" {
            HID.releaseModifiers()
            report["modifiersAfter"] = String(CGEventSource.flagsState(.hidSystemState).rawValue, radix: 16)
            check("no modifier keys left down", CGEventSource.flagsState(.hidSystemState).intersection([.maskControl, .maskAlternate, .maskShift, .maskCommand]).isEmpty)
        }
        report["checks"] = checks
        report["measures"] = measures.mapValues { values in
            let sorted = values.sorted()
            return ["n": sorted.count, "median": sorted.isEmpty ? 0 : sorted[sorted.count / 2], "max": sorted.isEmpty ? 0 : sorted[sorted.count - 1], "values": sorted]
        }
        report["shots"] = shots
        report["passed"] = checks.allSatisfy { $0["passed"] as? Bool == true }
        if let data = try? JSONSerialization.data(withJSONObject: clean(report), options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out.appendingPathComponent("canvas-drill.json"))
        }
        NSLog("[scout-canvas] drill %@ finished: %@", phase, report["passed"] as? Bool == true ? "passed" : "FAILED")
        NSApp.terminate(nil)
    }

    private static func clean(_ value: Any) -> Any {
        switch value {
        case let dictionary as [String: Any]: return dictionary.mapValues(clean)
        case let array as [Any]: return array.map(clean)
        case let string as String: return string
        case let bool as Bool: return bool
        case let int as Int: return int
        case let double as Double: return double.isFinite ? double : String(describing: double)
        case let float as CGFloat: return float.isFinite ? Double(float) : String(describing: float)
        default: return String(describing: value)
        }
    }

    static func check(_ name: String, _ passed: Bool, _ extra: [String: Any] = [:]) {
        var row = extra
        row["check"] = name
        row["passed"] = passed
        checks.append(row)
        NSLog("[scout-canvas] check %@: %@", name, passed ? "ok" : "FAILED")
    }

    static func pause(_ ms: Double) async {
        try? await Task.sleep(for: .milliseconds(Int(ms * pace)))
    }

    private static func pressHotkey(_ model: AppModel, _ slot: CanvasHotkeys.Slot) async {
        let status = model.canvasHotkeys?.press(slot) ?? -1
        if status != noErr { NSLog("[scout-canvas] hotkey press failed %d", status) }
        await pause(120)
    }

    private static func full(model: AppModel) async {
        let canvas = model.canvas
        canvas.model.reset()
        for scheme in schemes {
            NSApp.appearance = NSAppearance(named: scheme == "light" ? .aqua : .darkAqua)
            fixture?.apply(scheme: scheme)
            canvas.model.reset()
            await reference(model: model, scheme: scheme)
            if scheme != schemes.last {
                canvas.leave()
                canvas.model.reset()
            }
        }
        let scheme = schemes.last ?? "dark"
        await editing(model: model, scheme: scheme)
        await escapeAndRestore(model: model, scheme: scheme)
        await accuracy(model: model)
        await send(model: model, scheme: scheme)
        await whiteboard(model: model, scheme: scheme)
        model.canvas.model.reset()
        await pressHotkey(model, .screen)
        let input = Input(canvas: model.canvas)
        if let pay = fixture?.frame(of: "Pay now") {
            await input.key(kVK_ANSI_T, "t")
            await input.click(CGPoint(x: pay.maxX + 200, y: pay.maxY + 140))
            await input.type("Sent label")
            await input.key(kVK_Return, "\r")
        }
        await raceRegressions(canvas: model.canvas, input: input)
        model.canvas.leave()
    }

    private static func reference(model: AppModel, scheme: String) async {
        let canvas = model.canvas
        guard let fixture else { return }
        await pressHotkey(model, .screen)
        check("hotkey enters canvas (\(scheme))", canvas.mode == .drawing, ["mode": "\(canvas.mode)", "keyWindow": NSApp.keyWindow is CanvasPanel])
        await shot("\(scheme)-01-entered")
        let pay = fixture.frame(of: "Pay now")
        let summary = fixture.frame(of: "Order summary")
        let input = Input(canvas: canvas)
        do {
            await input.holdTool(kVK_ANSI_A, "a") {
                await input.drag(from: CGPoint(x: pay.minX - 150, y: pay.maxY + 110), to: CGPoint(x: pay.midX + 4, y: pay.midY - 3))
            }
            await shot("\(scheme)-02-arrow")
            await input.key(kVK_ANSI_R, "r")
            await input.drag(from: CGPoint(x: summary.minX - 6, y: summary.minY - 8), to: CGPoint(x: summary.maxX + 9, y: summary.maxY + 5))
            await input.key(kVK_ANSI_T, "t")
            await input.click(CGPoint(x: pay.minX - 230, y: pay.maxY + 116))
            await input.type("Make Pay bigger")
            await input.key(kVK_Return, "\r")
        }
        await shot("\(scheme)-03-reference")
        let items = canvas.model.items
        let arrow = items.first { $0.tool == .arrow }
        let box = items.first { $0.tool == .box }
        let label = items.first { $0.tool == .text }
        check("arrow points at Pay (\(scheme))", arrow.map { pay.insetBy(dx: -4, dy: -4).contains($0.end) } == true, ["end": arrow.map { "\($0.end)" } ?? "", "target": arrow?.target?.displayName ?? ""])
        check("arrow carries the element (\(scheme))", arrow?.target?.label == "Pay now")
        report["referenceRefs"] = canvas.model.items.compactMap { $0.target?.label }
        check("box drawn around the summary (\(scheme))", box.map { $0.rect.insetBy(dx: -12, dy: -12).contains(summary) } == true, ["rect": box.map { "\($0.rect)" } ?? "", "target": box?.target?.displayName ?? ""])
        check("text label (\(scheme))", label?.text == "Make Pay bigger", ["text": label?.text ?? ""])
        check("tool sprang back after hold (\(scheme))", canvas.model.tool == .text, ["tool": canvas.model.tool.rawValue])
    }

    private static func editing(model: AppModel, scheme: String) async {
        let canvas = model.canvas
        let input = Input(canvas: canvas)
        guard let fixture else { return }
        let start = canvas.model.items.count
        await input.key(kVK_ANSI_P, "p")
        await input.key(kVK_ANSI_4, "4")
        let note = fixture.frame(of: "Promo code")
        await input.scribble(around: note)
        check("pen stroke in blue", canvas.model.items.last?.tool == .pen && canvas.model.items.last?.ink == CanvasInk.all[3].hex, ["ink": canvas.model.items.last?.ink ?? ""])
        await input.holdTool(kVK_ANSI_H, "h") {
            await input.drag(from: CGPoint(x: note.minX, y: note.maxY + 26), to: CGPoint(x: note.maxX, y: note.maxY + 26), shift: true)
        }
        await input.key(kVK_ANSI_O, "o")
        let total = fixture.frame(of: "Total")
        await input.drag(from: CGPoint(x: total.minX - 14, y: total.minY - 10), to: CGPoint(x: total.maxX + 14, y: total.maxY + 10))
        await shot("\(scheme)-04-more-tools")
        let afterDraw = canvas.model.items.count
        check("pen, highlight and ellipse added", afterDraw == start + 3, ["count": afterDraw])
        await input.command(kVK_ANSI_Z, "z")
        await input.command(kVK_ANSI_Z, "z")
        let undone = canvas.model.items.count
        await input.command(kVK_ANSI_Z, "z", shift: true)
        await input.command(kVK_ANSI_Z, "z", shift: true)
        check("⌘Z twice, ⇧⌘Z twice", undone == afterDraw - 2 && canvas.model.items.count == afterDraw, ["afterUndo": undone, "afterRedo": canvas.model.items.count])
        await input.key(kVK_ANSI_V, "v")
        if let label = canvas.model.items.first(where: { $0.tool == .text }) {
            let grab = CGPoint(x: label.bounds.midX, y: label.bounds.midY)
            await input.drag(from: grab, to: CGPoint(x: grab.x - 20, y: grab.y + 14))
            let moved = canvas.model.items.first { $0.id == label.id }
            check("select and move a label", moved.map { abs($0.start.x - (label.start.x - 20)) < 1 } == true, ["from": "\(label.start)", "to": moved.map { "\($0.start)" } ?? ""])
        }
        await shot("\(scheme)-05-selected")
        await input.key(kVK_Escape, "\u{1b}")
        check("esc clears the selection first", canvas.model.selection.isEmpty && canvas.mode == .drawing, ["mode": "\(canvas.mode)"])
        await input.key(kVK_ANSI_E, "e")
        if let pen = canvas.model.items.last(where: { $0.tool == .highlighter }) {
            let before = canvas.model.items.count
            await input.click(pen.points[pen.points.count / 2].cg)
            check("eraser removes a stroke", canvas.model.items.count == before - 1, ["before": before, "after": canvas.model.items.count])
            await input.command(kVK_ANSI_Z, "z")
        }
        await input.key(kVK_ANSI_P, "p")
        canvas.model.begin(at: CGPoint(x: note.maxX + 40, y: note.minY), pressure: 0.15, shift: false, clickCount: 1)
        for i in 1...40 {
            let t = Double(i) / 40
            canvas.model.extend(to: CGPoint(x: note.maxX + 40 + t * 160, y: note.minY + sin(t * .pi * 2) * 14), pressure: 0.15 + 0.85 * sin(t * .pi), shift: false)
        }
        canvas.model.end(at: CGPoint(x: note.maxX + 200, y: note.minY), shift: false)
        let pressures = canvas.model.items.last?.points.map(\.p) ?? []
        check("pressure is kept per point", (pressures.max() ?? 0) - (pressures.min() ?? 0) > 0.5, ["min": pressures.min() ?? 0, "max": pressures.max() ?? 0])
        await shot("\(scheme)-06-pressure")
        await input.key(kVK_ANSI_Slash, "?")
        check("? shows the shortcut card", canvas.chrome.showsHelp)
        await shot("\(scheme)-06b-shortcuts")
        await input.key(kVK_ANSI_Slash, "?")
        await regressions(canvas: canvas, input: input)
    }

    private static func regressions(canvas: CanvasController, input: Input) async {
        guard let fixture else { return }
        let pay = fixture.frame(of: "Pay now")
        await input.key(kVK_ANSI_T, "t")
        await input.click(CGPoint(x: pay.maxX + 260, y: pay.minY - 60))
        await input.type("Still typing")
        await pause(300)
        let typing = CanvasStore.load(.screen)?.items.contains { $0.text == "Still typing" } == true
        check("a label being typed is already on disk", typing)
        await input.key(kVK_Return, "\r")
        let saved = canvas.model.items.count
        if let label = canvas.model.items.last(where: { $0.text == "Still typing" }) {
            canvas.model.editText(label.id)
            canvas.model.updateText("")
            canvas.model.finishText()
            let cleared = canvas.model.items.count
            await input.command(kVK_ANSI_Z, "z")
            check("clearing a saved label, then ⌘Z, brings it back", cleared == saved - 1 && canvas.model.items.contains { $0.id == label.id && $0.text == "Still typing" }, ["afterClear": cleared, "afterUndo": canvas.model.items.count])
        }
        await input.key(kVK_ANSI_R, "r")
        canvas.model.pointerMoved(to: CGPoint(x: pay.midX, y: pay.midY))
        await pause(200)
        let before = canvas.model.items.count
        await input.click(CGPoint(x: pay.maxX + 600, y: pay.maxY + 300))
        check("a click away from a stale hover adds nothing", canvas.model.items.count == before && canvas.model.items.allSatisfy { $0.rect.origin != CGPoint(x: pay.minX - 4, y: pay.minY - 4) || $0.rect.contains(pay) }, ["count": canvas.model.items.count])
        await input.key(kVK_ANSI_P, "p")
    }

    private static func raceRegressions(canvas: CanvasController, input: Input) async {
        guard let fixture else { return }
        let model = canvas.model
        let snapshot = model.items
        if let label = snapshot.first(where: { $0.tool == .text }) {
            model.editText(label.id)
            model.updateText("Edited after send")
            model.finishText()
            model.removeDelivered(snapshot)
            check("an edit made while a send is pending survives the delivery", model.items.count == 1 && model.items.first?.text == "Edited after send", ["left": model.items.map { $0.text ?? $0.tool.rawValue }])
            await input.key(kVK_ANSI_T, "t")
            await input.click(CGPoint(x: 900, y: 140))
            await input.type("Second label")
            await input.key(kVK_Return, "\r")
        }
        let start = model.items
        if let label = start.first(where: { $0.tool == .text }) {
            model.editText(label.id)
            model.removeDelivered(start)
            model.updateText("Typed after the ack")
            model.finishText()
            check("delivery ack during an edit keeps the edit", model.items.contains { $0.id == label.id && $0.text == "Typed after the ack" }, ["texts": model.items.compactMap(\.text)])
        }
        let a = model.items
        await input.key(kVK_ANSI_R, "r")
        await input.drag(from: CGPoint(x: 60, y: 60), to: CGPoint(x: 160, y: 120))
        model.removeDelivered(a)
        await input.command(kVK_ANSI_Z, "z")
        check("undo after an ack doesn't bring back sent marks", model.items.isEmpty, ["left": model.items.map(\.tool.rawValue)])
        let total = fixture.frame(of: "Total")
        let summary = fixture.frame(of: "Order summary")
        model.pointerMoved(to: CGPoint(x: summary.midX, y: summary.maxY - 20))
        await pause(150)
        await input.key(kVK_ANSI_R, "r")
        await input.click(CGPoint(x: total.midX, y: total.midY))
        await pause(300)
        let box = model.items.last
        check("a quick click on a nested element binds the nested one", box?.target?.label == "Total" && box.map { $0.rect.contains(total) && $0.rect.width < total.width + 20 } == true, ["target": box?.target?.label ?? "", "rect": box.map { "\($0.rect)" } ?? ""])
        await input.key(kVK_ANSI_V, "v")
        await input.click(CGPoint(x: (box?.rect.minX ?? 0) + 1, y: (box?.rect.midY ?? 0)))
        for _ in 0..<20 { await input.key(kVK_RightArrow, "", flags: [.shift]) }
        await pause(300)
        check("nudging away rebinds the element", model.items.last?.target?.label != "Total", ["target": model.items.last?.target?.label ?? "none"])
        let fast = model.resolveTarget
        model.resolveTarget = { point in
            try? await Task.sleep(for: .milliseconds(40))
            return await fast?(point)
        }
        model.clearHover()
        let pay = fixture.frame(of: "Pay now")
        await input.key(kVK_ANSI_R, "r")
        let count = model.items.count
        await input.click(CGPoint(x: pay.midX, y: pay.midY))
        await pause(200)
        check("a click before any lookup returns still outlines the element", model.items.count == count + 1 && model.items.last?.target?.label == "Pay now", ["target": model.items.last?.target?.label ?? "none"])
        model.pointerMoved(to: CGPoint(x: summary.midX, y: summary.maxY - 20))
        await pause(200)
        await input.key(kVK_ANSI_T, "t")
        await input.click(CGPoint(x: total.midX, y: total.midY))
        await input.type("Nested")
        await input.key(kVK_Return, "\r")
        await pause(200)
        check("a label on a nested element binds the nested one", model.items.last?.text == "Nested" && model.items.last?.target?.label == "Total", ["target": model.items.last?.target?.label ?? "none"])
        model.resolveTarget = { point in
            try? await Task.sleep(for: .milliseconds(100))
            return await fast?(point)
        }
        model.clearHover()
        let frozenBefore = model.items.count
        await input.key(kVK_ANSI_R, "r")
        await input.click(CGPoint(x: pay.midX, y: pay.midY))
        var document = model.document
        document.items = model.frozen()
        await model.settleTargets()
        document.items = model.finalize(document.items)
        check("Return during a click's lookup sends the finished box", document.items.count == frozenBefore + 1 && document.items.last?.target?.label == "Pay now" && document.items.last.map { $0.rect.contains(pay) } == true, ["sent": document.items.map { "\($0.tool.rawValue) \($0.target?.label ?? "-")" }])
        model.clearHover()
        await input.key(kVK_ANSI_T, "t")
        await input.click(CGPoint(x: pay.maxX + 300, y: pay.maxY + 200))
        await input.type("Keep me")
        await input.key(kVK_Return, "\r")
        await input.key(kVK_ANSI_R, "r")
        model.clearHover()
        let countBeforeClick = model.items.count
        await input.click(CGPoint(x: pay.midX, y: pay.midY))
        await input.command(kVK_ANSI_Z, "z")
        await pause(400)
        check("⌘Z right after a click undoes the click, not the label before it", model.items.count == countBeforeClick && model.items.last?.text == "Keep me", ["items": model.items.suffix(3).map { $0.text ?? $0.tool.rawValue }])
        let beforeClear = model.items.count
        model.clearHover()
        await input.click(CGPoint(x: pay.midX, y: pay.midY))
        await input.command(kVK_Delete, "\u{7f}")
        await pause(400)
        check("⌘⌫ during a click's lookup leaves nothing behind", model.items.isEmpty, ["items": model.items.count, "before": beforeClear])
        await input.command(kVK_ANSI_Z, "z")
        model.clearHover()
        model.resolveTarget = { point in
            try? await Task.sleep(for: .milliseconds(400))
            return await fast?(point)
        }
        await input.click(CGPoint(x: pay.midX, y: pay.midY))
        await pause(60)
        let onDisk = CanvasStore.load(.screen)?.items.contains { $0.unresolved == true } == true
        let reopened = CanvasModel(kind: .screen)
        await input.command(kVK_ANSI_A, "a")
        await input.key(kVK_ANSI_4, "4")
        await pause(300)
        check("a draft saved mid-lookup reopens without the unfinished click", onDisk && !reopened.items.contains { $0.unresolved == true }, ["savedUnresolved": onDisk])
        await pause(300)
        let styled = model.items.last { $0.tool == .box }
        check("recolouring during a lookup keeps the colour and still binds the element", styled?.target?.label == "Pay now" && styled?.ink == CanvasInk.all[3].hex && styled?.unresolved == nil && styled.map { $0.rect.contains(pay) } == true, ["box": styled.map { "\($0.ink) \($0.target?.label ?? "-") \($0.rect)" } ?? ""])
        model.resolveTarget = { point in
            try? await Task.sleep(for: .milliseconds(600))
            return await fast?(point)
        }
        model.clearHover()
        await input.click(CGPoint(x: pay.midX, y: pay.midY))
        var slow = model.document
        slow.items = model.frozen()
        await model.settleTargets()
        slow.items = model.finalize(slow.items)
        check("a slow lookup still sends the finished box", slow.items.last?.target?.label == "Pay now" && slow.items.last.map { $0.rect.contains(pay) } == true, ["last": slow.items.last.map { "\($0.tool.rawValue) \($0.target?.label ?? "-") \($0.rect)" } ?? ""])
        model.removeDelivered(slow.items)
        check("acknowledging that send leaves no box behind", !model.items.contains { $0.tool == .box && $0.target?.label == "Pay now" }, ["left": model.items.count])
        model.resolveTarget = fast
        let before = model.items.count
        await pause(300)
        let saved = CanvasStore.load(.screen)?.items.count ?? -1
        model.tool = .pen
        model.begin(at: CGPoint(x: 300, y: 300), pressure: 1, shift: false, clickCount: 1)
        for i in 0..<120 { model.extend(to: CGPoint(x: 300 + Double(i) * 3, y: 300 + sin(Double(i) / 6) * 20), pressure: 1, shift: false) }
        await pause(200)
        model.cancelLive()
        await pause(400)
        check("esc on a long stroke leaves no checkpoint behind", (CanvasStore.load(.screen)?.items.count ?? -1) == saved && model.items.count == before, ["saved": saved, "onDisk": CanvasStore.load(.screen)?.items.count ?? -1])
        model.removeDelivered(model.items)
    }

    private static func escapeAndRestore(model: AppModel, scheme: String) async {
        let canvas = model.canvas
        let input = Input(canvas: canvas)
        let count = canvas.model.items.count
        await pressHotkey(model, .screen)
        check("hotkey again keeps the drawing on screen, click-through", canvas.mode == .pinned && NSApp.windows.compactMap { $0 as? CanvasPanel }.filter { $0.isVisible && $0.acceptsKey == false && $0.ignoresMouseEvents }.count >= 1, ["mode": "\(canvas.mode)"])
        await shot("\(scheme)-07-pinned")
        await pressHotkey(model, .screen)
        check("hotkey from pinned draws again", canvas.mode == .drawing)
        await input.key(kVK_Escape, "\u{1b}")
        try? await Task.sleep(for: .milliseconds(400))
        let saved = CanvasStore.load(.screen)?.items.count ?? -1
        check("esc leaves and the draft is on disk", canvas.mode == .off && saved == count, ["saved": saved, "count": count])
        await pressHotkey(model, .screen)
        check("drawing comes back on the next hotkey", canvas.model.items.count == count && canvas.mode == .drawing, ["count": canvas.model.items.count])
        report["draftCount"] = count
    }

    private static func accuracy(model: AppModel) async {
        let canvas = model.canvas
        let input = Input(canvas: canvas)
        guard let fixture else { return }
        let saved = Set(canvas.model.items.map(\.id))
        var generator = SeededGenerator(seed: 42)
        let names = fixture.targetNames
        var hits = 0
        var identified = 0
        let trials = 24
        await input.key(kVK_ANSI_A, "a")
        for trial in 0..<trials {
            let name = names[trial % names.count]
            let frame = fixture.frame(of: name)
            let aim = CGPoint(x: frame.midX + Double.random(in: -frame.width * 0.45...frame.width * 0.45, using: &generator) + Double.random(in: -9...9, using: &generator), y: frame.midY + Double.random(in: -10...10, using: &generator))
            await input.drag(from: CGPoint(x: frame.midX - 140, y: frame.maxY + 90), to: aim, steps: 8)
            if canvas.model.editingID != nil { canvas.model.finishText() }
            guard let arrow = canvas.model.items.last(where: { $0.tool == .arrow }) else { continue }
            if frame.insetBy(dx: -3, dy: -3).contains(arrow.end) { hits += 1 }
            if arrow.target?.label == name { identified += 1 }
        }
        report["accuracy"] = ["trials": trials, "tipOnElement": hits, "carriesElement": identified]
        canvas.model.removeDelivered(canvas.model.items.filter { !saved.contains($0.id) })
        await input.key(kVK_ANSI_P, "p")
    }

    private static func send(model: AppModel, scheme: String) async {
        let canvas = model.canvas
        let input = Input(canvas: canvas)
        let before = delivered().count
        let drawn = canvas.model.items.count
        await input.key(kVK_Return, "\r")
        var waited = 0
        while !model.picker.isOpen, waited < 60 {
            await pause(100)
            waited += 1
        }
        check("↩ hides the canvas and opens the picker", canvas.mode == .off && model.picker.isOpen, ["waitedMs": waited * 100])
        await pause(1200)
        try? model.picker.snapshot()?.representation(using: .png, properties: [:])?.write(to: out.appendingPathComponent("\(scheme)-08-picker.png"))
        shots.append("\(scheme)-08-picker.png")
        model.picker.post(.enter)
        await pause(300)
        model.picker.post(.enter)
        waited = 0
        while delivered().count == before, waited < 80 {
            await pause(100)
            waited += 1
        }
        let rows = delivered().dropFirst(before)
        let bundle = rows.last.flatMap { ($0["params"] as? [String: Any])?["bundlePath"] as? String }
        check("↩↩ delivers through the mock bridge", rows.count == 1 && bundle != nil, ["deliveries": rows.count, "bundlePath": bundle ?? ""])
        if let bundle { inspect(bundle: URL(fileURLWithPath: bundle), name: "screen", expectRefs: true) }
        await pause(800)
        check("delivered drawing is cleared, nothing left behind", canvas.model.isEmpty && CanvasStore.load(.screen) == nil, ["drawn": drawn, "left": canvas.model.items.count])
        model.picker.close()
    }

    private static func inspect(bundle: URL, name: String, expectRefs: Bool) {
        guard let data = try? Data(contentsOf: bundle.appendingPathComponent(WalkthroughBundle.entryName)),
              let walkthrough = try? JSONDecoder().decode(Walkthrough.self, from: data)
        else {
            check("\(name) bundle readable", false, ["path": bundle.path])
            return
        }
        let target = out.appendingPathComponent("bundle-\(name)", isDirectory: true)
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.copyItem(at: bundle, to: target)
        let pngs = walkthrough.frames.map(\.file)
        let labelled = walkthrough.pointers.compactMap(\.label)
        check("\(name) bundle has the annotated PNG", !pngs.isEmpty && pngs.allSatisfy { FileManager.default.fileExists(atPath: bundle.appendingPathComponent($0).path) }, ["frames": pngs])
        check("\(name) bundle has vector data", FileManager.default.fileExists(atPath: bundle.appendingPathComponent(CanvasExport.documentName).path) && !walkthrough.drawings.isEmpty, ["drawings": walkthrough.drawings.map { "\($0.id) \($0.shape?.rawValue ?? "") \($0.near ?? "")" }])
        if expectRefs { check("\(name) bundle carries element refs", labelled.contains { $0.contains("Pay") }, ["pointers": labelled]) }
        report["\(name)Bundle"] = ["title": walkthrough.title ?? "", "asks": walkthrough.asks.items.map(\.text), "pointers": labelled, "frames": pngs, "markdown": (try? String(contentsOf: bundle.appendingPathComponent(WalkthroughBundle.textName), encoding: .utf8)) ?? ""]
    }

    private static func whiteboard(model: AppModel, scheme: String) async {
        let board = model.canvas.board
        board.model.reset()
        await pressHotkey(model, .board)
        await pause(300)
        check("whiteboard opens on its hotkey", board.isOpen)
        guard let window = NSApp.windows.first(where: { $0.title == "Whiteboard" && $0.isVisible }) else { return }
        let input = Input(window: window)
        await input.key(kVK_ANSI_R, "r")
        let boxes = [CGRect(x: 120, y: 140, width: 180, height: 90), CGRect(x: 420, y: 140, width: 180, height: 90), CGRect(x: 720, y: 140, width: 180, height: 90), CGRect(x: 420, y: 360, width: 180, height: 90)]
        for box in boxes { await input.drag(from: box.origin, to: CGPoint(x: box.maxX, y: box.maxY)) }
        await input.key(kVK_ANSI_A, "a")
        await input.drag(from: CGPoint(x: 305, y: 185), to: CGPoint(x: 412, y: 185), shift: true)
        await input.drag(from: CGPoint(x: 605, y: 185), to: CGPoint(x: 712, y: 185), shift: true)
        await input.drag(from: CGPoint(x: 510, y: 236), to: CGPoint(x: 510, y: 352), shift: true)
        await input.key(kVK_ANSI_T, "t")
        for (box, text) in zip(boxes, ["Cart", "Checkout", "Receipt", "Payment failed"]) {
            await input.click(CGPoint(x: box.minX + 16, y: box.midY - 14))
            await input.type(text)
            await input.key(kVK_Return, "\r")
        }
        await input.key(kVK_ANSI_P, "p")
        await input.scribble(around: CGRect(x: 690, y: 330, width: 220, height: 120))
        let originBefore = (window.contentView?.subviews.first as? CanvasSurface)?.origin ?? .zero
        await input.key(kVK_Space, " ", down: true)
        await input.dragInWindow(from: CGPoint(x: 900, y: 300), to: CGPoint(x: 860, y: 320))
        await input.key(kVK_Space, " ", down: false)
        let originAfter = (window.contentView?.subviews.first as? CanvasSurface)?.origin ?? .zero
        check("space-drag pans the whiteboard", abs(originAfter.x - originBefore.x - 40) < 1 && abs(originAfter.y - originBefore.y + 20) < 1, ["before": "\(originBefore)", "after": "\(originAfter)"])
        await pause(300)
        if let image = window.contentView.flatMap(snapshot) {
            try? image.write(to: out.appendingPathComponent("\(scheme)-09-whiteboard.png"))
            shots.append("\(scheme)-09-whiteboard.png")
        }
        check("whiteboard sketch drawn", board.model.items.count == 12, ["count": board.model.items.count])
        let before = delivered().count
        let bundlesBefore = (try? FileManager.default.contentsOfDirectory(atPath: WalkthroughBundle.defaultRoot().path).count) ?? 0
        await input.key(kVK_Return, "\r")
        board.send()
        await pause(600)
        let bundlesAfter = (try? FileManager.default.contentsOfDirectory(atPath: WalkthroughBundle.defaultRoot().path).count) ?? 0
        check("two quick board sends write one bundle", bundlesAfter - bundlesBefore == 1, ["bundles": bundlesAfter - bundlesBefore])
        var waited = 0
        while !model.picker.isOpen, waited < 40 {
            await pause(100)
            waited += 1
        }
        await pause(1200)
        model.picker.post(.enter)
        await pause(300)
        model.picker.post(.enter)
        waited = 0
        while delivered().count == before, waited < 80 {
            await pause(100)
            waited += 1
        }
        let rows = delivered().dropFirst(before)
        let bundle = rows.last.flatMap { ($0["params"] as? [String: Any])?["bundlePath"] as? String }
        check("whiteboard sketch delivered", rows.count == 1 && bundle != nil, ["bundlePath": bundle ?? ""])
        let typed = ((rows.last?["params"] as? [String: Any])?["envelope"] as? [String: Any]).flatMap { ($0["captures"] as? [[String: Any]])?.first?["typed"] as? String } ?? ""
        check("the envelope carries the board labels", ["Cart", "Checkout", "Receipt", "Payment failed"].allSatisfy(typed.contains), ["typed": typed])
        if let bundle { inspect(bundle: URL(fileURLWithPath: bundle), name: "board", expectRefs: false) }
        model.picker.close()
    }

    private static func crash(model: AppModel) async {
        let canvas = model.canvas
        canvas.model.reset()
        await pressHotkey(model, .screen)
        let input = Input(canvas: canvas)
        guard let fixture else { return }
        let pay = fixture.frame(of: "Pay now")
        await input.key(kVK_ANSI_R, "r")
        await input.drag(from: CGPoint(x: pay.minX - 10, y: pay.minY - 10), to: CGPoint(x: pay.maxX + 10, y: pay.maxY + 10))
        await input.key(kVK_ANSI_P, "p")
        await input.scribble(around: pay.offsetBy(dx: 0, dy: 80))
        await input.key(kVK_ANSI_T, "t")
        await input.click(CGPoint(x: pay.minX, y: pay.maxY + 160))
        await input.type("Survives a crash")
        await input.key(kVK_Return, "\r")
        await pause(250)
        let count = canvas.model.items.count
        try? JSONSerialization.data(withJSONObject: ["count": count, "ids": canvas.model.items.map(\.id)]).write(to: out.appendingPathComponent("crash-state.json"))
        NSLog("[scout-canvas] killing Scout with %d items on the canvas", count)
        kill(getpid(), SIGKILL)
    }

    private static func relaunch(model: AppModel, real: Bool = false) async {
        let canvas = model.canvas
        let expected = (try? Data(contentsOf: out.appendingPathComponent("crash-state.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let ids = expected?["ids"] as? [String] ?? []
        if real {
            fixture?.hide()
            HID.key(kVK_ANSI_D, flags: [.maskControl, .maskAlternate])
            await pause(400)
        } else {
            await pressHotkey(model, .screen)
        }
        await pause(300)
        await shot("relaunch-restored")
        check("after a crash and relaunch every item is back", !ids.isEmpty && canvas.model.items.map(\.id) == ids, ["expected": ids, "restored": canvas.model.items.map(\.id)])
        check("restore toast shown", canvas.chrome.toast?.contains("back") == true, ["toast": canvas.chrome.toast ?? ""])
        canvas.model.reset()
        canvas.leave()
    }

    private static func session(model: AppModel) async {
        let canvas = model.canvas
        guard let audio = argument("canvas-session-audio").map(URL.init(fileURLWithPath:)), let fixture else {
            check("session audio given", false)
            return
        }
        canvas.model.reset()
        if let number = fixture.windowNumber { _ = CanvasController.windowNumbers.withLock { $0.insert(number) } }
        await pressHotkey(model, .screen)
        let early = Input(canvas: canvas)
        let back = fixture.frame(of: "Back to cart")
        await early.key(kVK_ANSI_O, "o")
        await early.drag(from: CGPoint(x: back.minX - 10, y: back.minY - 10), to: CGPoint(x: back.maxX + 10, y: back.maxY + 10))
        await early.key(kVK_Escape, "\u{1b}")
        let draft = canvas.model.items.map(\.id)
        let earlier = canvas.model.items.first?.rect.insetBy(dx: -6, dy: -6)
        model.startScouting(inputFile: audio, result: .walkthrough)
        await pause(2500)
        check("voice session running", model.isScouting && canvas.inSession, ["sendTitle": canvas.chrome.sendTitle])
        await pressHotkey(model, .screen)
        let input = Input(canvas: canvas)
        let pay = fixture.frame(of: "Pay now")
        let summary = fixture.frame(of: "Order summary")
        await input.holdTool(kVK_ANSI_A, "a") {
            await input.drag(from: CGPoint(x: pay.minX - 150, y: pay.maxY + 110), to: CGPoint(x: pay.midX, y: pay.midY))
        }
        await input.key(kVK_ANSI_R, "r")
        await input.drag(from: CGPoint(x: summary.minX - 6, y: summary.minY - 8), to: CGPoint(x: summary.maxX + 9, y: summary.maxY + 5))
        await input.key(kVK_ANSI_T, "t")
        await input.click(CGPoint(x: pay.minX - 230, y: pay.maxY + 116))
        await input.type("This button is too small")
        await input.key(kVK_Return, "\r")
        check("the earlier draft is hidden while recording", !canvas.model.items.contains { draft.contains($0.id) } && CanvasStore.load(.screen)?.stashed?.map(\.id) == draft, ["shown": canvas.model.items.map(\.id)])
        await shot("session-01-drawn")
        await input.key(kVK_Return, "\r")
        check("↩ in a session keeps the drawing on screen", canvas.mode == .pinned, ["mode": "\(canvas.mode)"])
        await shot("session-02-pinned")
        await pause(4000)
        let before = model.lastWalkthrough?.walkthrough.id
        model.stopScouting()
        var waited = 0
        while (model.lastWalkthrough?.walkthrough.id == before || model.lastWalkthrough == nil), waited < 600 {
            await pause(100)
            waited += 1
        }
        guard let finished = model.lastWalkthrough, finished.walkthrough.id != before else {
            check("session walkthrough written", false, ["problem": model.walkthroughProblem ?? ""])
            return
        }
        let walkthrough = finished.walkthrough
        let shapes = walkthrough.drawings.compactMap(\.shape?.rawValue)
        check("session drawings are in the walkthrough", shapes.contains("arrow") && shapes.contains("box") && shapes.contains("label"), ["shapes": shapes, "texts": walkthrough.drawings.compactMap(\.text)])
        check("session drawings are each recorded once, with real bounds", walkthrough.drawings.count == 3 && walkthrough.drawings.allSatisfy { $0.bbox.w > 4 && $0.bbox.h > 4 }, ["drawings": walkthrough.drawings.map { "\($0.id) \($0.shape?.rawValue ?? "") \($0.bbox.w)x\($0.bbox.h) near \($0.near ?? "-")" }])
        check("session box carries the order summary", walkthrough.drawings.contains { drawing in drawing.shape == .box && walkthrough.pointers.first { $0.id == drawing.near }?.label?.contains("Order summary") == true }, ["pointers": walkthrough.pointers.map { "\($0.id) \($0.label ?? "")" }])
        check("session pins carry the element", walkthrough.pointers.contains { $0.label?.contains("Pay") == true }, ["pointers": walkthrough.pointers.compactMap(\.label)])
        check("session ends with only the earlier draft left", canvas.model.items.map(\.id) == draft && canvas.mode == .off, ["left": canvas.model.items.map { $0.tool.rawValue }])
        check("the earlier draft is not in the recording", !walkthrough.drawings.contains { $0.shape == .ellipse }, ["shapes": shapes])
        model.startScouting(inputFile: audio, result: .walkthrough)
        await pause(2000)
        await pressHotkey(model, .screen)
        await early.key(kVK_ANSI_T, "t")
        await early.click(CGPoint(x: back.maxX + 200, y: back.minY))
        await early.type("Discarded take")
        await early.key(kVK_Return, "\r")
        await early.key(kVK_Escape, "\u{1b}")
        await model.discardScouting()
        await pause(800)
        let afterDiscard = canvas.model.items.map(\.id)
        canvas.model.undo()
        check("⌘Z after a discarded recording keeps its marks and the earlier draft's history", canvas.model.items.contains { $0.text == "Discarded take" }, ["before": afterDiscard.count, "after": canvas.model.items.map { $0.text ?? $0.tool.rawValue }])
        canvas.model.redo()
        canvas.model.clearAll()
        model.startScouting(inputFile: audio, result: .walkthrough)
        await pause(1500)
        canvas.model.undo()
        check("undo inside a recording can't pull in the cleared draft", canvas.model.items.isEmpty, ["items": canvas.model.items.count])
        await model.discardScouting()
        await pause(800)
        canvas.model.undo()
        model.startScouting(inputFile: audio, result: .walkthrough)
        await pause(2000)
        await model.discardScouting()
        await pause(1500)
        check("discarding an unrelated recording keeps the draft", Set(draft).isSubset(of: canvas.model.items.map(\.id)) && Set(draft).isSubset(of: CanvasStore.load(.screen)?.items.map(\.id) ?? []), ["left": canvas.model.items.count])

        canvas.model.reset()
        await pressHotkey(model, .screen)
        await early.key(kVK_ANSI_R, "r")
        await early.drag(from: CGPoint(x: back.minX - 10, y: back.minY - 10), to: CGPoint(x: back.maxX + 10, y: back.maxY + 10))
        await pressHotkey(model, .screen)
        canvas.chrome.onClear()
        model.startScouting(inputFile: audio, result: .walkthrough)
        await pause(1500)
        canvas.chrome.runToastAction()
        check("starting a recording retires a pending Undo", canvas.model.isEmpty && canvas.chrome.toast == nil, ["items": canvas.model.items.count])
        await model.discardScouting()
        await pause(800)
        let target = out.appendingPathComponent("bundle-session", isDirectory: true)
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.copyItem(at: finished.directory, to: target)
        if let clip = walkthrough.clip {
            let url = finished.directory.appendingPathComponent(clip.file)
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let at = CMTime(seconds: max(0, Double(clip.duration) / 1000 - 2), preferredTimescale: 600)
            if let image = try? await generator.image(at: at).image, let data = try? CanvasExport.png(image) {
                try? data.write(to: out.appendingPathComponent("session-03-clip-frame.png"))
                shots.append("session-03-clip-frame.png")
                let bbox = clip.bbox ?? Walkthrough.Box(x: 0, y: 0, w: Double(image.width), h: Double(image.height))
                func ink(in rect: CGRect?) -> Int {
                    guard let rect else { return -1 }
                    let sx = Double(image.width) / bbox.w, sy = Double(image.height) / bbox.h
                    let region = CGRect(x: (rect.minX - bbox.x) * sx, y: (rect.minY - bbox.y) * sy, width: rect.width * sx, height: rect.height * sy).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
                    return region.isNull || region.isEmpty ? -1 : image.cropping(to: region).map(inkPixels) ?? -1
                }
                let old = ink(in: earlier)
                let arrow = walkthrough.drawings.first { $0.shape == .arrow }.map { $0.bbox.rect }
                let fresh = ink(in: arrow)
                check("the clip shows the new arrow and not the earlier draft", old == 0 && fresh > 20, ["inkInEarlierRegion": old, "inkInArrowRegion": fresh])
            } else {
                check("the clip shows the new arrow and not the earlier draft", false, ["problem": "no frame decoded"])
            }
            check("session clip recorded", clip.sizeBytes > 0, ["durationMs": clip.duration])
        } else {
            check("session clip recorded", false, ["screenCapture": CGPreflightScreenCaptureAccess()])
        }
    }

    private static func blank(model: AppModel) async {
        let canvas = model.canvas
        guard !CGPreflightScreenCaptureAccess() else {
            check("capture-failure path needs a run without Screen Recording", true, ["skipped": true])
            return
        }
        CanvasExport.backdrop = nil
        canvas.model.reset()
        await pressHotkey(model, .screen)
        let input = Input(canvas: canvas)
        guard let pay = fixture?.frame(of: "Pay now") else { return }
        await input.key(kVK_ANSI_R, "r")
        await input.drag(from: CGPoint(x: pay.minX - 10, y: pay.minY - 10), to: CGPoint(x: pay.maxX + 10, y: pay.maxY + 10))
        await input.key(kVK_Return, "\r")
        await pause(1500)
        check("a failed screenshot keeps the drawing and asks", canvas.mode == .drawing && canvas.model.items.count == 1 && canvas.chrome.toast?.contains("just the drawing") == true, ["toast": canvas.chrome.toast ?? ""])
        await shot("blank-01-asks")
        let before = delivered().count
        await input.key(kVK_Return, "\r")
        var waited = 0
        while !model.picker.isOpen, waited < 60 {
            await pause(100)
            waited += 1
        }
        await pause(1000)
        model.picker.post(.enter)
        await pause(300)
        model.picker.post(.enter)
        waited = 0
        while delivered().count == before, waited < 80 {
            await pause(100)
            waited += 1
        }
        let bundle = delivered().dropFirst(before).last.flatMap { ($0["params"] as? [String: Any])?["bundlePath"] as? String }
        let walkthrough = bundle.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0).appendingPathComponent(WalkthroughBundle.entryName)) }.flatMap { try? JSONDecoder().decode(Walkthrough.self, from: $0) }
        check("↩ again sends the drawing alone", walkthrough != nil && walkthrough?.frames.allSatisfy { $0.display == nil } == true && walkthrough?.capture.permissions.screen == nil, ["frames": walkthrough?.frames.map { "\($0.file) \($0.display ?? "none")" } ?? []])
        model.picker.close()
        await pause(800)
        let fast = canvas.model.resolveTarget
        canvas.model.resolveTarget = { point in
            try? await Task.sleep(for: .seconds(5))
            return await fast?(point)
        }
        await pressHotkey(model, .screen)
        await input.key(kVK_ANSI_T, "t")
        await input.click(CGPoint(x: pay.maxX + 200, y: pay.maxY + 100))
        await input.type("Finished label")
        await input.key(kVK_Return, "\r")
        await input.key(kVK_ANSI_R, "r")
        canvas.model.clearHover()
        await input.click(CGPoint(x: pay.midX, y: pay.midY))
        let sends = delivered().count
        var prompts: [String] = []
        for _ in 0..<4 {
            await input.key(kVK_Return, "\r")
            await pause(3500)
            prompts.append(canvas.chrome.toast ?? (model.picker.isOpen ? "picker" : "none"))
            if model.picker.isOpen { break }
        }
        check("held mark and failed capture each ask once, then send", model.picker.isOpen && prompts.count == 3 && prompts[0].contains("finding") && prompts[1].contains("screenshot"), ["prompts": prompts])
        model.picker.post(.enter)
        await pause(300)
        model.picker.post(.enter)
        await pause(1500)
        check("that send is delivered", delivered().count == sends + 1)
        model.picker.close()
        await pause(800)
        canvas.model.resolveTarget = { _ in
            try? await Task.sleep(for: .seconds(4))
            return nil
        }
        await pressHotkey(model, .screen)
        await input.key(kVK_ANSI_T, "t")
        await input.click(CGPoint(x: pay.maxX + 200, y: pay.maxY + 160))
        await input.type("Another label")
        await input.key(kVK_Return, "\r")
        await input.key(kVK_ANSI_R, "r")
        canvas.model.clearHover()
        await input.click(CGPoint(x: pay.midX, y: pay.midY))
        let sendsBefore = delivered().count
        var seen: [String] = []
        for _ in 0..<4 {
            await input.key(kVK_Return, "\r")
            await pause(3500)
            seen.append(canvas.chrome.toast ?? (model.picker.isOpen ? "picker" : "none"))
            if model.picker.isOpen { break }
        }
        model.picker.post(.enter)
        await pause(300)
        model.picker.post(.enter)
        await pause(1500)
        let row = delivered().dropFirst(sendsBefore).last
        let path = (row?["params"] as? [String: Any])?["bundlePath"] as? String
        let sent = path.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0).appendingPathComponent(WalkthroughBundle.entryName)) }.flatMap { try? JSONDecoder().decode(Walkthrough.self, from: $0) }
        check("a lookup that comes back empty keeps the drawing-only choice", sent != nil && sent?.frames.allSatisfy { $0.display == nil } == true, ["prompts": seen, "frames": sent?.frames.map { $0.display ?? "none" } ?? []])
        model.picker.close()
        canvas.model.resolveTarget = fast
    }

    private static func clear(model: AppModel) async {
        let canvas = model.canvas
        guard let pay = fixture?.frame(of: "Pay now") else { return }
        canvas.model.reset()
        let scheme = schemes.first ?? "dark"
        await pressHotkey(model, .screen)
        let input = Input(canvas: canvas)
        await input.key(kVK_ANSI_R, "r")
        await input.drag(from: CGPoint(x: pay.minX - 10, y: pay.minY - 10), to: CGPoint(x: pay.maxX + 10, y: pay.maxY + 10))
        await input.key(kVK_ANSI_P, "p")
        await input.scribble(around: pay.offsetBy(dx: 0, dy: 90))
        let drawn = canvas.model.items.map(\.id)
        await pressHotkey(model, .screen)
        check("pinned bar offers Edit and Clear", canvas.mode == .pinned && canvas.chrome.pinned)
        await shot("\(scheme)-clear-01-pinned")
        let archivedBefore = (try? FileManager.default.contentsOfDirectory(atPath: CanvasStore.clearedFolder.path).count) ?? 0
        let clicked = await clickOwnButton("Clear the drawing", wide: true)
        if !clicked { canvas.chrome.onClear() }
        await pause(300)
        if AXIsProcessTrusted() { check("a click on the pinned bar's Clear reaches the button", clicked && canvas.model.isEmpty) }
        let archived = (try? FileManager.default.contentsOfDirectory(atPath: CanvasStore.clearedFolder.path).count) ?? 0
        check("one click on Clear removes a pinned drawing", canvas.model.isEmpty && canvas.mode == .off && canvas.chrome.toastAction == "Undo" && archived == archivedBefore + 1, ["mode": "\(canvas.mode)", "toast": canvas.chrome.toast ?? "", "archived": archived - archivedBefore])
        await shot("\(scheme)-clear-02-undo-toast")
        let undid = await clickOwnButton("Undo", wide: false)
        if !undid { canvas.chrome.runToastAction() }
        await pause(300)
        if AXIsProcessTrusted() { check("a click on the toast's Undo reaches the button", undid) }
        check("Undo brings the pinned drawing back", canvas.model.items.map(\.id) == drawn && canvas.mode == .pinned)
        check("Undo from the toast keeps Redo", canvas.model.canRedo)
        await pressHotkey(model, .screen)
        check("⌃⌥D on a pinned drawing opens it for editing", canvas.mode == .drawing)
        canvas.chrome.onClear()
        await pause(200)
        check("toolbar Clear empties the canvas and stays drawable", canvas.model.isEmpty && canvas.mode == .drawing)
        await input.command(kVK_ANSI_Z, "z")
        check("⌘Z after Clear restores it", canvas.model.items.map(\.id) == drawn)
        await input.key(kVK_ANSI_V, "v")
        if let box = canvas.model.items.first(where: { $0.tool == .box }) {
            await input.click(CGPoint(x: box.rect.minX + 1, y: box.rect.midY))
            await input.key(kVK_Delete, "\u{7f}")
            check("⌫ removes the selected mark", !canvas.model.items.contains { $0.id == box.id } && canvas.model.items.count == drawn.count - 1)
            await input.command(kVK_ANSI_Z, "z")
        }
        await input.command(kVK_Delete, "\u{7f}")
        check("⌘⌫ clears everything", canvas.model.isEmpty)
        await input.command(kVK_ANSI_Z, "z")
        check("⌘Z after ⌘⌫ restores everything", canvas.model.items.map(\.id) == drawn)
        await input.key(kVK_Escape, "\u{1b}")
        await input.key(kVK_Escape, "\u{1b}")
        await pause(300)
        check("Esc puts the drawing away and keeps the draft", canvas.mode == .off && (CanvasStore.load(.screen)?.items.count ?? 0) == drawn.count)
        await pressHotkey(model, .screen)
        await pause(200)
        check("reopening a put-away drawing offers Clear", canvas.chrome.toastAction == "Clear", ["toast": canvas.chrome.toast ?? ""])
        await shot("\(scheme)-clear-03-back-toast")
        await input.key(kVK_Escape, "\u{1b}")
        check("Esc dismisses the toast before anything else", canvas.chrome.toast == nil && canvas.mode == .drawing && canvas.model.items.count == drawn.count)
        canvas.model.deleteMark(near: CGPoint(x: -5000, y: -5000))
        check("⌫ over empty space removes nothing", canvas.model.items.count == drawn.count)
        try? FileManager.default.createDirectory(at: CanvasStore.clearedFolder, withIntermediateDirectories: true)
        let sentinel = CanvasStore.clearedFolder.appendingPathComponent("sentinel-earlier.json")
        FileManager.default.createFile(atPath: sentinel.path, contents: Data("{}".utf8))
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("canvas-drill-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: scratch.path, contents: Data())
        CanvasStore.keepOverride = scratch.appendingPathComponent("Cleared")
        canvas.chrome.onClear()
        await pause(200)
        CanvasStore.keepOverride = nil
        try? FileManager.default.removeItem(at: scratch)
        check("if the copy can't be kept, Clear leaves the drawing", canvas.model.items.count == drawn.count && canvas.chrome.toast?.contains("couldn't keep") == true, ["toast": canvas.chrome.toast ?? ""])
        check("the failure drill leaves earlier archives alone", FileManager.default.fileExists(atPath: sentinel.path))
        canvas.chrome.dismissToast()
        let before = (try? FileManager.default.contentsOfDirectory(atPath: CanvasStore.clearedFolder.path).count) ?? 0
        canvas.chrome.onClear()
        await input.command(kVK_ANSI_Z, "z")
        canvas.chrome.onClear()
        let after = (try? FileManager.default.contentsOfDirectory(atPath: CanvasStore.clearedFolder.path).count) ?? 0
        check("two quick clears keep two copies", after == before + 2, ["copies": after - before])
        await input.key(kVK_ANSI_P, "p")
        await input.drag(from: CGPoint(x: pay.minX, y: pay.maxY + 200), to: CGPoint(x: pay.maxX + 100, y: pay.maxY + 210))
        let newer = canvas.model.items.map(\.id)
        canvas.chrome.runToastAction()
        check("a stale Undo can't touch newer work", canvas.model.items.map(\.id) == newer && canvas.chrome.toast == nil, ["items": canvas.model.items.count])
        canvas.model.clearAll()
        await input.key(kVK_ANSI_R, "r")
        await input.drag(from: CGPoint(x: pay.minX - 10, y: pay.minY - 10), to: CGPoint(x: pay.maxX + 10, y: pay.maxY + 10))
        await pressHotkey(model, .screen)
        canvas.chrome.onClear()
        await pause(200)
        canvas.chrome.dismissToast()
        await pause(250)
        let lingering = NSApp.windows.compactMap { $0 as? CanvasPanel }.filter { $0.isVisible && !($0.contentView is CanvasSurface) && $0.frame.width > 60 }
        check("dismissing the cleared toast closes its panel and gives back the keyboard", lingering.isEmpty && lingering.allSatisfy { !$0.acceptsKey }, ["visible": lingering.count])
        await pressHotkey(model, .screen)
        await input.key(kVK_ANSI_R, "r")
        await input.drag(from: CGPoint(x: pay.minX - 10, y: pay.minY - 10), to: CGPoint(x: pay.maxX + 10, y: pay.maxY + 10))
        await pressHotkey(model, .screen)
        let pinnedItems = canvas.model.items.map(\.id)
        canvas.chrome.onClear()
        await pause(200)
        if let toolbar = NSApp.windows.first(where: { $0 is CanvasPanel && $0.isVisible && !($0.contentView is CanvasSurface) && $0.frame.width > 60 }),
           let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: toolbar.windowNumber, context: nil, characters: "z", charactersIgnoringModifiers: "z", isARepeat: false, keyCode: UInt16(kVK_ANSI_Z)) {
            check("after a pinned Clear the Undo toast holds the keyboard", (toolbar as? CanvasPanel)?.acceptsKey == true)
            _ = toolbar.performKeyEquivalent(with: event)
        }
        await pause(300)
        check("immediate ⌘Z after a pinned Clear restores it pinned", canvas.model.items.map(\.id) == pinnedItems && canvas.mode == .pinned, ["mode": "\(canvas.mode)"])
        await pressHotkey(model, .screen)
        let snapshot = canvas.model.document
        if let output = try? CanvasExport.write(snapshot, shots: CanvasExport.drawingOnly(for: snapshot.items)) {
            let sentBefore = (try? FileManager.default.contentsOfDirectory(atPath: CanvasStore.sentFolder.path).count) ?? 0
            canvas.delivered(output.walkthrough.id)
            await pause(300)
            let sentAfter = (try? FileManager.default.contentsOfDirectory(atPath: CanvasStore.sentFolder.path).count) ?? 0
            check("a delivery confirmed after relaunch still clears and archives the drawing", canvas.model.isEmpty && sentAfter == sentBefore + 1, ["left": canvas.model.items.count])
        }
        await input.key(kVK_ANSI_R, "r")
        await input.drag(from: CGPoint(x: pay.minX - 10, y: pay.minY - 10), to: CGPoint(x: pay.maxX + 10, y: pay.maxY + 10))
        let toSend = canvas.model.document
        if let output = try? CanvasExport.write(toSend, shots: CanvasExport.drawingOnly(for: toSend.items)) {
            await input.key(kVK_ANSI_P, "p")
            await input.drag(from: CGPoint(x: pay.minX, y: pay.maxY + 300), to: CGPoint(x: pay.maxX + 80, y: pay.maxY + 310))
            let unsent = canvas.model.items.last?.id
            canvas.chrome.onClear()
            canvas.delivered(output.walkthrough.id)
            check("Undo stays offered for the unsent part of a cleared drawing", canvas.chrome.toastAction == "Undo", ["toast": canvas.chrome.toast ?? ""])
            canvas.chrome.runToastAction()
            check("that Undo brings back only the unsent mark", canvas.model.items.map(\.id) == [unsent].compactMap { $0 }, ["items": canvas.model.items.map(\.id)])
        }
        canvas.model.reset()
        await input.key(kVK_ANSI_R, "r")
        await input.drag(from: CGPoint(x: pay.minX - 10, y: pay.minY - 10), to: CGPoint(x: pay.maxX + 10, y: pay.maxY + 10))
        let held = canvas.model.document
        if let output = try? CanvasExport.write(held, shots: CanvasExport.drawingOnly(for: held.items)) {
            canvas.model.clearAll()
            canvas.chrome.dismissToast()
            canvas.model.stashForRecording()
            canvas.delivered(output.walkthrough.id)
            canvas.model.restoreStash()
            canvas.model.undo()
            check("a mark delivered while a recording held its history stays gone", !canvas.model.items.contains { held.items.map(\.id).contains($0.id) }, ["items": canvas.model.items.map(\.id)])
        }
        canvas.model.reset()
        await input.key(kVK_ANSI_R, "r")
        await input.drag(from: CGPoint(x: pay.minX - 10, y: pay.minY - 10), to: CGPoint(x: pay.maxX + 10, y: pay.maxY + 10))
        let last = canvas.model.document
        if let output = try? CanvasExport.write(last, shots: CanvasExport.drawingOnly(for: last.items)) {
            await pressHotkey(model, .screen)
            canvas.delivered(output.walkthrough.id)
            await pause(200)
            let visible = NSApp.windows.compactMap { $0 as? CanvasPanel }.filter { $0.isVisible }
            check("delivering the last pinned mark closes the pinned bar and overlay", canvas.mode == .off && visible.isEmpty, ["mode": "\(canvas.mode)", "visible": visible.count])
        }
        canvas.leave()
        canvas.model.clearAll()
        await pressHotkey(model, .screen)
        await input.key(kVK_ANSI_R, "r")
        await input.drag(from: CGPoint(x: pay.minX - 10, y: pay.minY - 10), to: CGPoint(x: pay.maxX + 10, y: pay.maxY + 10))
        await pressHotkey(model, .screen)
        await pause(300)
        let originalSize = model.preferences.uiSize
        for size in [originalSize == .extraLarge ? UISize.small : .extraLarge, originalSize] {
            model.preferences.uiSize = size
            await pause(500)
            let bar = NSApp.windows.first { $0 is CanvasPanel && $0.isVisible && $0.contentView is CanvasToolbarHost }
            let need = CGSize(width: canvas.chrome.contentSize.width * size.scale, height: canvas.chrome.contentSize.height * size.scale)
            let fits = bar.map { abs($0.frame.width - ceil(need.width)) <= 1 && abs($0.frame.height - ceil(need.height)) <= 1 } ?? false
            check("the pinned bar refits when the size changes to \(size.rawValue)", fits && canvas.mode == .pinned, ["frame": bar.map { NSStringFromRect($0.frame) } ?? "nil", "need": NSStringFromSize(need)])
            let side = CanvasClearChip.size * size.scale
            let chips = NSApp.windows.filter { $0 is CanvasPanel && !($0.contentView is CanvasSurface) && !($0.contentView is CanvasToolbarHost) && $0.frame.width < 60 }
            check("the hover × refits when the size changes to \(size.rawValue)", chips.count == 1 && chips.allSatisfy { abs($0.frame.width - side) <= 0.5 }, ["chips": chips.map { NSStringFromRect($0.frame) }, "side": side])
        }
        canvas.chrome.onClear()
        await pause(200)
        canvas.chrome.dismissToast()
        await pause(200)
        let board = canvas.board
        board.model.reset()
        await pressHotkey(model, .board)
        await pause(300)
        board.chrome.showsHelp = true
        await pause(600)
        let host = NSApp.windows.lazy.compactMap { $0.contentView?.subviews.first { $0 is CanvasToolbarHost } }.first
        if let host, let container = host.superview, let card = board.chrome.hitFrames["card"], let bar = board.chrome.hitFrames["bar"] {
            let scale = model.preferences.uiSize.scale
            let besideX = card.minX > bar.minX + 30 ? card.minX - 16 : card.maxX + 16
            let beside = host.convert(CGPoint(x: besideX * scale, y: card.midY * scale), to: container)
            let onBar = host.convert(CGPoint(x: bar.midX * scale, y: bar.midY * scale), to: container)
            let besideHit = container.hitTest(beside)
            let barHit = container.hitTest(onBar)
            check("blank space beside the shortcut card draws on the whiteboard", besideHit is CanvasSurface, ["hit": besideHit.map { String(describing: type(of: $0)) } ?? "nil"])
            check("the whiteboard toolbar still takes clicks", barHit != nil && !(barHit is CanvasSurface), ["hit": barHit.map { String(describing: type(of: $0)) } ?? "nil"])
        } else {
            check("blank space beside the shortcut card draws on the whiteboard", false, ["host": host == nil ? "nil" : "found"])
        }
        board.chrome.showsHelp = false
        board.chrome.show(toast: "Drawing cleared.", seconds: 6, action: "Undo") {}
        await pause(600)
        if let host, let container = host.superview, let toast = board.chrome.hitFrames["toast"] {
            let scale = model.preferences.uiSize.scale
            let beside = host.convert(CGPoint(x: (toast.minX - 12) * scale, y: toast.midY * scale), to: container)
            let onToast = host.convert(CGPoint(x: toast.midX * scale, y: toast.midY * scale), to: container)
            check("blank space beside a whiteboard toast draws on the whiteboard", container.hitTest(beside) is CanvasSurface && container.hitTest(onToast).map { $0 === host || $0.isDescendant(of: host) } == true, ["toast": NSStringFromRect(toast)])
        } else {
            check("blank space beside a whiteboard toast draws on the whiteboard", false)
        }
        board.chrome.dismissToast()
        board.close()
    }

    private static func note(model: AppModel) async {
        let canvas = model.canvas
        guard let pay = fixture?.frame(of: "Pay now") else { return }
        canvas.model.reset()
        model.notes.compose([], text: "Checkout feedback")
        await pause(800)
        check("a note card is open", model.notes.card.isOpen)
        await pressHotkey(model, .screen)
        check("Canvas offers to add to the note", canvas.chrome.sendTitle == "Add to note", ["title": canvas.chrome.sendTitle])
        await shot("note-01-drawing")
        let input = Input(canvas: canvas)
        await input.holdTool(kVK_ANSI_A, "a") {
            await input.drag(from: CGPoint(x: pay.minX - 150, y: pay.maxY + 110), to: CGPoint(x: pay.midX, y: pay.midY))
        }
        await input.key(kVK_ANSI_T, "t")
        await input.click(CGPoint(x: pay.minX - 230, y: pay.maxY + 116))
        await input.type("Too small")
        await input.key(kVK_Return, "\r")
        let before = model.notes.draft?.captures.count ?? 0
        await input.key(kVK_Return, "\r")
        await pause(1500)
        let capture = model.notes.draft?.captures.last
        check("↩ adds the drawing to the note as a canvas capture", (model.notes.draft?.captures.count ?? 0) == before + 1 && capture?.kind == .canvas && capture?.attachments.contains { $0.hasSuffix("canvas.json") } == true && capture?.targets?.contains { $0.label == "Pay now" } == true, ["captures": model.notes.draft?.captures.count ?? 0, "attachments": capture?.attachments ?? [], "targets": capture?.targets?.compactMap(\.label) ?? []])
        check("the drawing is handed to the note and cleared", canvas.model.isEmpty && canvas.mode == .off)
        check("the drawn label joins the note's text", model.notes.draft?.text == "Checkout feedback\nToo small", ["text": model.notes.draft?.text ?? ""])
        await shot("note-02-card")
        let sends = delivered().count
        model.notes.send(immediate: false)
        var waited = 0
        while !model.picker.isOpen, waited < 60 {
            await pause(100)
            waited += 1
        }
        await pause(1200)
        model.picker.post(.enter)
        await pause(300)
        model.picker.post(.enter)
        waited = 0
        while delivered().count == sends, waited < 80 {
            await pause(100)
            waited += 1
        }
        let params = delivered().dropFirst(sends).last?["params"] as? [String: Any]
        let media = ((params?["envelope"] as? [String: Any])?["captures"] as? [[String: Any]])?.first?["media"] as? [[String: Any]] ?? []
        let names = media.compactMap { ($0["name"] as? String) ?? ($0["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } }
        let bundlePath = params?["bundlePath"] as? String
        let written = bundlePath.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0).appendingPathComponent(WalkthroughBundle.entryName)) }.flatMap { try? JSONDecoder().decode(Walkthrough.self, from: $0) }
        let frame = written?.frames.first
        check("the sent note carries the drawing's vector file", names.contains { $0.hasSuffix("canvas.json") }, ["media": names])
        check("the note frame keeps the image's region and scale", frame?.scale != nil && (frame?.bbox.w ?? 0) > 300 && capture.map { frame?.bbox == $0.crop } == true, ["bbox": frame.map { "\($0.bbox.x),\($0.bbox.y) \($0.bbox.w)x\($0.bbox.h)" } ?? "", "scale": frame?.scale ?? 0, "pointers": written?.pointers.compactMap(\.label) ?? []])
        model.picker.close()
        model.notes.close()
    }

    private static func basket(model: AppModel) async {
        let canvas = model.canvas
        guard let pay = fixture?.frame(of: "Pay now") else { return }
        check("dogfood basket is on", model.basket.isOn)
        canvas.model.reset()
        let before = model.basket.count
        await pressHotkey(model, .screen)
        let input = Input(canvas: canvas)
        await input.holdTool(kVK_ANSI_A, "a") {
            await input.drag(from: CGPoint(x: pay.minX - 150, y: pay.maxY + 110), to: CGPoint(x: pay.midX, y: pay.midY))
        }
        await input.key(kVK_ANSI_T, "t")
        await input.click(CGPoint(x: pay.minX - 230, y: pay.maxY + 116))
        await input.type("Basket me")
        await input.key(kVK_Return, "\r")
        await input.key(kVK_Return, "\r")
        await pause(1500)
        let item = model.basket.items.last
        let media = item?.capture.media.map { $0.name ?? URL(fileURLWithPath: $0.path).lastPathComponent } ?? []
        check("↩ drops the drawing into the basket instead of the picker", model.basket.count == before + 1 && !model.picker.isOpen && item?.context.source == .canvas, ["count": model.basket.count, "pickerOpen": model.picker.isOpen])
        check("the basket capture carries the PNG, canvas.json and the label", media.contains("canvas.json") && media.contains { $0.hasSuffix(".png") } && item?.capture.typed == "Basket me", ["media": media, "typed": item?.capture.typed ?? ""])
        check("the drawing is handed over and cleared", canvas.model.isEmpty && canvas.mode == .off, ["left": canvas.model.items.count])
    }

    private static func multidisplay(model: AppModel) async {
        let canvas = model.canvas
        canvas.model.reset()
        let virtual = NSScreen.screens.count > 1 ? nil : CanvasVirtualDisplay()
        var waited = 0
        while NSScreen.screens.count < 2, waited < 100 {
            await pause(100)
            waited += 1
        }
        check("second display attached", NSScreen.screens.count > 1, ["screens": NSScreen.screens.map { "\($0.frame)" }, "virtual": virtual?.displayID ?? 0])
        guard NSScreen.screens.count > 1, let second = NSScreen.screens.last, let fixture else { return }
        await pause(800)
        await pressHotkey(model, .screen)
        let visible = NSApp.windows.compactMap { $0 as? CanvasPanel }.filter { $0.isVisible && $0.contentView is CanvasSurface }
        check("one canvas per display", visible.count == NSScreen.screens.count, ["panels": visible.map { "\($0.frame)" }])
        let input = Input(canvas: canvas)
        let pay = fixture.frame(of: "Pay now")
        await input.key(kVK_ANSI_R, "r")
        await input.drag(from: CGPoint(x: pay.minX - 8, y: pay.minY - 8), to: CGPoint(x: pay.maxX + 8, y: pay.maxY + 8))
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let other = CGRect(x: second.frame.minX, y: primaryHeight - second.frame.maxY, width: second.frame.width, height: second.frame.height)
        await input.key(kVK_ANSI_A, "a")
        await input.drag(from: CGPoint(x: other.minX + 200, y: other.minY + 300), to: CGPoint(x: other.minX + 520, y: other.minY + 180))
        await input.key(kVK_ANSI_T, "t")
        await input.click(CGPoint(x: other.minX + 120, y: other.minY + 320))
        await input.type("Second display")
        await input.key(kVK_Return, "\r")
        check("drew on both displays", canvas.model.items.contains { $0.bounds.intersects(other) } && canvas.model.items.contains { !$0.bounds.intersects(other) }, ["items": canvas.model.items.map { "\($0.tool.rawValue) \($0.bounds)" }])
        check("label typed on the second display", canvas.model.items.contains { $0.text == "Second display" && $0.bounds.intersects(other) }, ["texts": canvas.model.items.compactMap(\.text)])
        await shot("multi-01-main")
        await shot("multi-02-second", region: other, scale: second.backingScaleFactor)
        let shots = await CanvasExport.screenShots(for: canvas.model.items)
        let inked = shots.map { shot -> Int in
            guard let image = CanvasRenderer.image(of: canvas.model.items, over: shot.image, region: shot.region, scale: shot.scale, background: shot.background) else { return 0 }
            return inkPixels(image)
        }
        check("send captures each display with its ink", shots.count == 2 && inked.allSatisfy { $0 > 200 }, ["shots": shots.map { "\($0.display ?? "") \($0.region)" }, "inkPixels": inked])
        canvas.model.reset()
        canvas.leave()
        virtual?.remove()
        await pause(600)
    }

    private static func realclick(model: AppModel) async {
        defer { HID.releaseModifiers() }
        let canvas = model.canvas
        canvas.model.reset()
        canvas.model.resolveTarget = { point in
            guard AXIsProcessTrusted() else { return nil }
            return TargetResolver.target(at: point)
        }
        CanvasExport.backdrop = nil
        fixture?.hide()
        check("accessibility granted", AXIsProcessTrusted())
        guard let page = argument("canvas-page").map(URL.init(fileURLWithPath:)),
              let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")
        else {
            check("safari and page", false)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try? await NSWorkspace.shared.open([page], withApplicationAt: safari, configuration: configuration)
        await pause(3500)
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first,
              let pay = HID.find(in: app.processIdentifier, role: "AXButton", title: "Pay now"),
              let summary = HID.find(in: app.processIdentifier, role: nil, title: "Order summary", minArea: 40_000)
        else {
            check("found Pay now and the order summary in Safari", false)
            return
        }
        check("found Pay now and the order summary in Safari", true, ["pay": "\(pay)", "summary": "\(summary)"])
        HID.move(to: CGPoint(x: pay.midX - 200, y: pay.maxY + 150))
        await pause(300)
        let pressed = ProcessInfo.processInfo.systemUptime
        HID.key(kVK_ANSI_D, flags: [.maskControl, .maskAlternate])
        var waited = 0
        while canvas.mode != .drawing, waited < 100 {
            try? await Task.sleep(for: .milliseconds(2))
            waited += 1
        }
        measures["realHotkeyToDrawable", default: []].append(((ProcessInfo.processInfo.systemUptime - pressed) * 10000).rounded() / 10)
        check("real ⌃⌥D enters canvas", canvas.mode == .drawing)
        await shot("real-01-entered")
        HID.key(kVK_ANSI_A, down: true)
        await HID.drag(from: CGPoint(x: pay.midX - 200, y: pay.maxY + 150), to: CGPoint(x: pay.midX + 2, y: pay.midY + 1))
        HID.key(kVK_ANSI_A, down: false)
        await pause(200)
        HID.key(kVK_ANSI_R)
        await HID.drag(from: CGPoint(x: summary.minX - 8, y: summary.minY - 8), to: CGPoint(x: summary.maxX + 8, y: summary.maxY + 8))
        HID.key(kVK_ANSI_T)
        await HID.click(CGPoint(x: pay.midX - 300, y: pay.maxY + 160))
        await HID.type("Make Pay bigger")
        HID.key(kVK_Return)
        await pause(300)
        await shot("real-02-annotated")
        let items = canvas.model.items
        let arrow = items.first { $0.tool == .arrow }
        let probe = CGPoint(x: pay.midX + 2, y: pay.midY + 1)
        let direct = await Task.detached { TargetResolver.target(at: probe) }.value
        var diagnosis: [String: String] = [:]
        diagnosis["point"] = "\(probe)"
        diagnosis["target"] = direct?.displayName ?? "nil"
        diagnosis["frame"] = direct?.frame.map { "\($0)" } ?? "nil"
        diagnosis["arrowEnd"] = arrow.map { "\($0.end)" } ?? "nil"
        diagnosis["hovered"] = canvas.model.hovered?.displayName ?? "nil"
        let raw = AXElement.application(app.processIdentifier).element(at: probe)
        diagnosis["appHit"] = "\(raw?.role ?? "nil") \(raw?.label ?? "-") \(raw?.frame.map { "\($0)" } ?? "nil")"
        let wide = AXElement.systemWide.element(at: probe)
        diagnosis["systemHit"] = "\(wide?.role ?? "nil") pid \(wide?.processID ?? 0) \(wide?.frame.map { "\($0)" } ?? "nil")"
        let windows = (AXElement.application(app.processIdentifier).attribute(kAXWindowsAttribute, as: [AXUIElement].self) ?? []).map(AXElement.init)
        diagnosis["axWindows"] = windows.map { "\($0.title ?? "-") \($0.frame.map { "\($0)" } ?? "nil")" }.joined(separator: " | ")
        report["resolverProbe"] = diagnosis
        check("real arrow carries Pay now", arrow?.target?.label?.contains("Pay") == true, ["target": arrow?.target?.displayName ?? "", "role": arrow?.target?.role ?? ""])
        check("real box and label", items.contains { $0.tool == .box } && items.contains { $0.tool == .text && $0.text == "Make Pay bigger" }, ["items": items.map { $0.tool.rawValue }])
        let before = delivered().count
        HID.key(kVK_Return)
        waited = 0
        while !model.picker.isOpen, waited < 80 {
            await pause(100)
            waited += 1
        }
        await pause(1500)
        await shot("real-03-picker")
        HID.key(kVK_Return)
        await pause(300)
        HID.key(kVK_Return)
        waited = 0
        while delivered().count == before, waited < 100 {
            await pause(100)
            waited += 1
        }
        let rows = delivered().dropFirst(before)
        let bundle = rows.last.flatMap { ($0["params"] as? [String: Any])?["bundlePath"] as? String }
        check("real send delivered via the mock bridge", bundle != nil, ["bundlePath": bundle ?? ""])
        if let bundle { inspect(bundle: URL(fileURLWithPath: bundle), name: "real", expectRefs: true) }
        await pause(1500)
        let field = await caret(app: app, canvas: canvas, near: pay)
        await realClear(canvas: canvas, near: pay, field: field)
        HID.key(kVK_ANSI_D, flags: [.maskControl, .maskAlternate])
        await pause(300)
        HID.key(kVK_ANSI_P)
        await HID.drag(from: CGPoint(x: pay.minX - 20, y: pay.maxY + 30), to: CGPoint(x: pay.maxX + 120, y: pay.maxY + 34))
        HID.key(kVK_ANSI_T)
        await HID.click(CGPoint(x: pay.maxX + 130, y: pay.maxY + 24))
        await HID.type("Kept after relaunch")
        HID.key(kVK_Return)
        HID.key(kVK_Escape)
        await pause(500)
        check("real esc leaves with the draft saved", canvas.mode == .off && (CanvasStore.load(.screen)?.items.count ?? 0) == 2, ["mode": "\(canvas.mode)", "saved": CanvasStore.load(.screen)?.items.count ?? -1, "frontmost": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""])
        check("focus returns to Safari", NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.Safari")
        try? JSONSerialization.data(withJSONObject: ["count": canvas.model.items.count, "ids": canvas.model.items.map(\.id)]).write(to: out.appendingPathComponent("crash-state.json"))
    }

    static func inkPixels(_ image: CGImage) -> Int {
        let width = image.width, height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = context.data else { return -1 }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var count = 0
        for i in stride(from: 0, to: width * height * 4, by: 16) where pixels[i] > 200 && pixels[i + 1] < 110 && pixels[i + 2] < 140 { count += 1 }
        return count
    }

    private static func ownButtons(_ label: String) async -> [CGRect] {
        await Task.detached {
            let app = AXElement.application(ProcessInfo.processInfo.processIdentifier)
            let windows = (app.attribute(kAXWindowsAttribute, as: [AXUIElement].self) ?? []).map(AXElement.init)
            var frames: [CGRect] = []
            for window in windows {
                var queue = [window]
                var visited = 0
                while !queue.isEmpty, visited < 600 {
                    let element = queue.removeFirst()
                    visited += 1
                    if element.role == "AXButton", element.label == label, let frame = element.frame { frames.append(frame) }
                    queue.append(contentsOf: element.children)
                }
            }
            return frames
        }.value
    }

    private static func clickOwnButton(_ label: String, wide: Bool) async -> Bool {
        guard let frame = await ownButtons(label).first(where: { wide ? $0.width >= 40 : true }) else { return false }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let screenPoint = NSPoint(x: frame.midX, y: primaryHeight - frame.midY)
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.contains(screenPoint) && $0.level.rawValue >= CanvasController.toolbarLevel.rawValue }) else { return false }
        let location = window.convertPoint(fromScreen: screenPoint)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0) else { return false }
            window.sendEvent(event)
            try? await Task.sleep(for: .milliseconds(60))
        }
        return true
    }

    private static func ownButtonLabels() async -> [String] {
        await Task.detached {
            let app = AXElement.application(ProcessInfo.processInfo.processIdentifier)
            let windows = (app.attribute(kAXWindowsAttribute, as: [AXUIElement].self) ?? []).map(AXElement.init)
            var labels: [String] = []
            for window in windows {
                var queue = [window]
                var visited = 0
                while !queue.isEmpty, visited < 600 {
                    let element = queue.removeFirst()
                    visited += 1
                    if element.role == "AXButton" { labels.append("\(element.label ?? "-") \(element.frame.map { "\(Int($0.minX)),\(Int($0.minY))" } ?? "")") }
                    queue.append(contentsOf: element.children)
                }
            }
            return labels
        }.value
    }

    private static func realClear(canvas: CanvasController, near pay: CGRect, field: AXElement?) async {
        let stroke = CGPoint(x: pay.maxX + 160, y: pay.maxY + 120)
        HID.key(kVK_ANSI_D, flags: [.maskControl, .maskAlternate])
        await pause(300)
        HID.key(kVK_ANSI_P)
        await HID.drag(from: stroke, to: CGPoint(x: stroke.x + 220, y: stroke.y + 30))
        HID.key(kVK_ANSI_R)
        await HID.drag(from: CGPoint(x: stroke.x, y: stroke.y + 70), to: CGPoint(x: stroke.x + 200, y: stroke.y + 150))
        let drawn = canvas.model.items.map(\.id)
        HID.key(kVK_ANSI_D, flags: [.maskControl, .maskAlternate])
        await pause(400)
        HID.move(to: CGPoint(x: stroke.x + 100, y: stroke.y + 40))
        await pause(500)
        await shot("real-05-pinned-hover")
        let chip = await ownButtons("Clear the drawing").filter { $0.width < 40 }.first
        if let chip { await HID.click(CGPoint(x: chip.midX, y: chip.midY)) }
        await pause(300)
        check("real click on the hover × clears a pinned drawing", chip != nil && canvas.model.isEmpty && canvas.mode == .off, ["chip": chip.map { "\($0)" } ?? "nil", "left": canvas.model.items.count])
        await shot("real-06-cleared-undo")
        var undo = await ownButtons("Undo").first
        if undo == nil {
            await pause(500)
            undo = await ownButtons("Undo").first
        }
        let labels = await ownButtonLabels()
        if let undo {
            HID.move(to: CGPoint(x: undo.midX, y: undo.midY))
            await pause(150)
            await HID.click(CGPoint(x: undo.midX, y: undo.midY))
        }
        await pause(400)
        check("real click on Undo brings it back pinned", canvas.model.items.map(\.id) == drawn && canvas.mode == .pinned, ["undo": undo.map { "\($0)" } ?? "nil", "buttons": labels, "mode": "\(canvas.mode)", "items": canvas.model.items.count])
        let bar = await ownButtons("Clear the drawing").filter { $0.width >= 40 }.first
        if let bar { await HID.click(CGPoint(x: bar.midX, y: bar.midY)) }
        await pause(300)
        check("real click on the pinned bar's Clear clears it", bar != nil && canvas.model.isEmpty, ["bar": bar.map { "\($0)" } ?? "nil"])
        HID.key(kVK_ANSI_Z, flags: [.maskCommand])
        await pause(300)
        check("real ⌘Z right after a pinned Clear restores it", canvas.model.items.map(\.id) == drawn && canvas.mode == .pinned, ["mode": "\(canvas.mode)", "frontmost": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""])
        HID.key(kVK_ANSI_D, flags: [.maskControl, .maskAlternate])
        await pause(300)
        check("real ⌃⌥D on the pinned drawing opens it", canvas.mode == .drawing)
        HID.move(to: CGPoint(x: stroke.x + 110, y: stroke.y + 15))
        await pause(150)
        HID.key(kVK_Delete)
        await pause(200)
        check("real ⌫ removes the mark under the pointer", canvas.model.items.count == drawn.count - 1 && canvas.model.items.contains { $0.tool == .box }, ["left": canvas.model.items.map(\.tool.rawValue)])
        HID.key(kVK_ANSI_Z, flags: [.maskCommand])
        HID.key(kVK_Delete, flags: [.maskCommand])
        await pause(200)
        check("real ⌘⌫ clears everything", canvas.model.isEmpty)
        HID.key(kVK_ANSI_Z, flags: [.maskCommand])
        await pause(200)
        check("real ⌘Z restores it", canvas.model.items.map(\.id) == drawn)
        HID.key(kVK_Delete, flags: [.maskCommand])
        HID.key(kVK_Escape)
        HID.key(kVK_Escape)
        await pause(300)
        HID.key(kVK_ANSI_D, flags: [.maskControl, .maskAlternate])
        await pause(300)
        HID.key(kVK_ANSI_P)
        await HID.drag(from: stroke, to: CGPoint(x: stroke.x + 200, y: stroke.y + 20))
        HID.key(kVK_ANSI_D, flags: [.maskControl, .maskAlternate])
        await pause(400)
        let again = await ownButtons("Clear the drawing").filter { $0.width >= 40 }.first
        let wasPinned = canvas.mode == .pinned && !canvas.model.isEmpty
        if let again { await HID.click(CGPoint(x: again.midX, y: again.midY)) }
        await pause(300)
        let cleared = canvas.model.isEmpty && canvas.mode == .off
        HID.key(kVK_Escape)
        await pause(300)
        let before: String? = field?.attribute(kAXValueAttribute)
        await HID.type("Z")
        await pause(300)
        let after: String? = field?.attribute(kAXValueAttribute)
        let panels = NSApp.windows.compactMap { $0 as? CanvasPanel }.filter { $0.isVisible }
        check("after Clear then Esc the next key reaches Safari", again != nil && wasPinned && cleared && before == "aXYb" && after == "aXYZb" && panels.isEmpty, ["button": again.map { "\($0)" } ?? "nil", "wasPinned": wasPinned, "cleared": cleared, "before": before ?? "nil", "after": after ?? "nil", "visiblePanels": panels.count])
        canvas.model.reset()
    }

    @discardableResult
    private static func caret(app: NSRunningApplication, canvas: CanvasController, near pay: CGRect) async -> AXElement? {
        guard let field = HID.element(in: app.processIdentifier, role: "AXTextField", within: "AXWebArea"), let frame = field.frame else {
            check("found a Safari text field for the caret check", false)
            return nil
        }
        await HID.click(CGPoint(x: frame.midX, y: frame.midY))
        HID.key(kVK_ANSI_A, flags: [.maskCommand])
        await HID.type("ab")
        HID.key(kVK_LeftArrow)
        await pause(200)
        let baseline: String? = field.attribute(kAXValueAttribute)
        check("the checkout Email field holds the caret before Canvas", baseline == "ab", ["value": baseline ?? "nil", "field": field.label ?? field.title ?? ""])
        HID.key(kVK_ANSI_D, flags: [.maskControl, .maskAlternate])
        await pause(300)
        HID.key(kVK_ANSI_P)
        await HID.drag(from: CGPoint(x: pay.minX - 40, y: pay.maxY + 60), to: CGPoint(x: pay.maxX + 60, y: pay.maxY + 64))
        HID.key(kVK_Escape)
        await pause(400)
        await HID.type("X")
        await pause(300)
        let afterEsc: String? = field.attribute(kAXValueAttribute)
        check("after Esc the next key lands at the original caret", afterEsc == "aXb", ["value": afterEsc ?? "nil", "frontmost": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""])
        HID.key(kVK_ANSI_D, flags: [.maskControl, .maskAlternate])
        await pause(300)
        await HID.drag(from: CGPoint(x: pay.minX - 40, y: pay.maxY + 90), to: CGPoint(x: pay.maxX + 60, y: pay.maxY + 94))
        HID.key(kVK_ANSI_D, flags: [.maskControl, .maskAlternate])
        await pause(400)
        check("⌃⌥D again pins the drawing", canvas.mode == .pinned, ["mode": "\(canvas.mode)"])
        await HID.type("Y")
        await pause(300)
        let afterPin: String? = field.attribute(kAXValueAttribute)
        check("after pinning the next key lands at the caret", afterPin == "aXYb", ["value": afterPin ?? "nil"])
        await shot("real-04-pinned-typing")
        HID.key(kVK_ANSI_D, flags: [.maskControl, .maskAlternate])
        await pause(300)
        HID.key(kVK_Delete, flags: [.maskCommand])
        HID.key(kVK_Escape)
        HID.key(kVK_Escape)
        await pause(400)
        return field
    }

    static func delivered() -> [[String: Any]] {
        guard let deliveryRun, let text = try? String(contentsOf: deliveryRun.appendingPathComponent("payloads.jsonl"), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }.filter { $0["verb"] as? String == "deliver" }
    }

    private static func snapshot(_ view: NSView) -> Data? {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    static func shot(_ name: String, region given: CGRect? = nil, scale givenScale: CGFloat? = nil) async {
        await pause(160)
        let file = "\(name).png"
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let region = given ?? CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height)
        let scale = givenScale ?? screen.backingScaleFactor
        var image: CGImage?
        if CGPreflightScreenCaptureAccess(), let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
           let display = content.displays.first(where: { CGDisplayBounds($0.displayID).origin == region.origin }) {
            let configuration = SCStreamConfiguration()
            configuration.width = Int(region.width * scale)
            configuration.height = Int(region.height * scale)
            configuration.showsCursor = false
            image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration)
        }
        if image == nil { image = composed(region: region, scale: scale) }
        guard let image, let data = try? CanvasExport.png(image) else { return }
        try? data.write(to: out.appendingPathComponent(file))
        shots.append(file)
    }

    private static func composed(region: CGRect, scale: CGFloat) -> CGImage? {
        let base = fixture?.image(region: region, scale: scale)
        let canvasModel = NSApp.windows.compactMap { ($0.contentView as? CanvasSurface)?.model }.first
        let width = Int(region.width * scale)
        let height = Int(region.height * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(NSColor(white: 0.32, alpha: 1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let base { context.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height)) }
        let visible = NSApp.windows.compactMap { $0 as? CanvasPanel }.contains { $0.isVisible && $0.contentView is CanvasSurface }
        if visible, let surfaceWindow = NSApp.windows.first(where: { ($0.contentView as? CanvasSurface) != nil && $0.isVisible }), let surface = surfaceWindow.contentView as? CanvasSurface {
            context.saveGState()
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: scale, y: -scale)
            context.translateBy(x: -region.minX, y: -region.minY)
            if let target = canvasModel?.hovered, let frame = target.frame?.cgRect { CanvasRenderer.drawElementHint(frame, in: context) }
            CanvasRenderer.draw(surface.model.items, in: context, selection: surface.model.selection, editing: surface.model.editingID)
            if let editing = surface.model.editingItem { CanvasRenderer.draw(editing, in: context) }
            context.restoreGState()
        }
        for window in NSApp.windows where window.isVisible && window.level.rawValue >= CanvasController.toolbarLevel.rawValue && !(window.contentView is CanvasSurface) {
            guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let cg = rep.cgImage else { continue }
            let frame = window.frame
            context.draw(cg, in: CGRect(x: (frame.minX - region.minX) * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale))
        }
        return context.makeImage()
    }

    @MainActor
    final class Input {
        let window: NSWindow?
        let canvas: CanvasController?

        init(canvas: CanvasController) {
            self.canvas = canvas
            self.window = nil
        }

        init(window: NSWindow) {
            self.window = window
            self.canvas = nil
        }

        private func target(for global: CGPoint) -> NSWindow? {
            if let window { return window }
            return NSApp.windows.compactMap { $0 as? CanvasPanel }.first { panel in
                guard let surface = panel.contentView as? CanvasSurface else { return false }
                return panel.isVisible && surface.globalBounds.contains(global)
            }
        }

        private func location(_ point: CGPoint, in window: NSWindow) -> NSPoint {
            if let surface = window.contentView as? CanvasSurface {
                let local = surface.toLocal(point)
                return surface.convert(local, to: nil)
            }
            if let surface = window.contentView?.subviews.first as? CanvasSurface {
                let local = surface.toLocal(point)
                return surface.convert(local, to: nil)
            }
            return point
        }

        private func mouse(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1, flags: NSEvent.ModifierFlags = []) {
            guard let window = target(for: point) else { return }
            guard let event = NSEvent.mouseEvent(with: type, location: location(point, in: window), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1) else { return }
            window.sendEvent(event)
        }

        func click(_ point: CGPoint) async {
            mouse(.mouseMoved, point)
            await CanvasDrill.pause(60)
            mouse(.leftMouseDown, point)
            await CanvasDrill.pause(40)
            mouse(.leftMouseUp, point)
            await CanvasDrill.pause(120)
        }

        func drag(from: CGPoint, to: CGPoint, shift: Bool = false, steps: Int = 18) async {
            let flags: NSEvent.ModifierFlags = shift ? [.shift] : []
            mouse(.mouseMoved, from)
            await CanvasDrill.pause(30)
            mouse(.leftMouseDown, from, flags: flags)
            for step in 1...steps {
                let f = Double(step) / Double(steps)
                let e = f * f * (3 - 2 * f)
                mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * e, y: from.y + (to.y - from.y) * e), flags: flags)
                try? await Task.sleep(for: .milliseconds(10))
            }
            await CanvasDrill.pause(60)
            mouse(.leftMouseUp, to, flags: flags)
            await CanvasDrill.pause(120)
        }

        func dragInWindow(from: CGPoint, to: CGPoint) async {
            guard let window else { return }
            let height = window.contentView?.bounds.height ?? 0
            func send(_ type: NSEvent.EventType, _ p: CGPoint) {
                guard let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: height - p.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
                window.sendEvent(event)
            }
            send(.leftMouseDown, from)
            for step in 1...10 {
                let f = Double(step) / 10
                send(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * f, y: from.y + (to.y - from.y) * f))
                try? await Task.sleep(for: .milliseconds(10))
            }
            send(.leftMouseUp, to)
            await CanvasDrill.pause(120)
        }

        func scribble(around rect: CGRect) async {
            var points: [CGPoint] = []
            for i in 0...48 {
                let t: CGFloat = CGFloat(i) / 48 * 2 * .pi * 1.08
                let rx: CGFloat = rect.width / 2 + 14 + sin(t * 3) * 3
                let ry: CGFloat = rect.height / 2 + 12
                points.append(CGPoint(x: rect.midX + cos(t) * rx, y: rect.midY + sin(t) * ry))
            }
            mouse(.leftMouseDown, points[0])
            for point in points.dropFirst() {
                mouse(.leftMouseDragged, point)
                try? await Task.sleep(for: .milliseconds(8))
            }
            mouse(.leftMouseUp, points.last!)
            await CanvasDrill.pause(120)
        }

        private var keyWindow: NSWindow? {
            let panels = NSApp.windows.compactMap { $0 as? CanvasPanel }.filter { $0.isVisible && $0.contentView is CanvasSurface }
            return window ?? panels.first { $0.firstResponder is NSText } ?? panels.first { $0.isKeyWindow } ?? panels.first
        }

        func key(_ code: Int, _ characters: String, flags: NSEvent.ModifierFlags = [], down: Bool? = nil) async {
            guard let window = keyWindow else { return }
            for type in down.map { [$0 ? NSEvent.EventType.keyDown : .keyUp] } ?? [.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code)) else { continue }
                if type == .keyDown, flags.contains(.command), window.performKeyEquivalent(with: event) { continue }
                window.sendEvent(event)
                await CanvasDrill.pause(40)
            }
            await CanvasDrill.pause(80)
        }

        func command(_ code: Int, _ characters: String, shift: Bool = false) async {
            await key(code, characters, flags: shift ? [.command, .shift] : [.command])
        }

        func holdTool(_ code: Int, _ characters: String, _ body: () async -> Void) async {
            await key(code, characters, down: true)
            await body()
            await key(code, characters, down: false)
        }

        func type(_ text: String) async {
            guard let window = keyWindow else { return }
            for character in text {
                let string = String(character)
                guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, characters: string, charactersIgnoringModifiers: string, isARepeat: false, keyCode: 0) else { continue }
                window.sendEvent(event)
                try? await Task.sleep(for: .milliseconds(Int(18 * CanvasDrill.pace)))
            }
            await CanvasDrill.pause(100)
        }
    }
}

@MainActor
final class FixtureWindow {
    private let window: NSWindow
    private var controls: [(name: String, role: String, view: NSView)] = []

    init() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
        let size = CGSize(width: min(1240, screen.visibleFrame.width - 120), height: min(780, screen.visibleFrame.height - 120))
        let frame = CGRect(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.midY - size.height / 2 + 30, width: size.width, height: size.height)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "Acme Checkout"
        window.isReleasedWhenClosed = false
        window.level = .floating
        build()
    }

    var targetNames: [String] { controls.map(\.name).filter { $0 != "Order summary" } }

    var windowNumber: Int? { window.windowNumber > 0 ? window.windowNumber : nil }

    func show() {
        window.orderFrontRegardless()
    }

    func hide() {
        window.orderOut(nil)
    }

    func apply(scheme: String) {
        window.appearance = NSAppearance(named: scheme == "light" ? .aqua : .darkAqua)
        window.contentView?.needsDisplay = true
    }

    private func build() {
        guard let content = window.contentView else { return }
        let width = content.bounds.width
        let height = content.bounds.height
        let column = NSView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        content.addSubview(column)
        func label(_ text: String, size: CGFloat, weight: NSFont.Weight, at point: CGPoint, role: String? = nil) {
            let field = NSTextField(labelWithString: text)
            field.font = .systemFont(ofSize: size, weight: weight)
            field.sizeToFit()
            field.frame.origin = point
            content.addSubview(field)
            if let role { controls.append((text, role, field)) }
        }
        label("Checkout", size: 28, weight: .bold, at: CGPoint(x: 48, y: height - 96))
        label("Contact", size: 13, weight: .semibold, at: CGPoint(x: 48, y: height - 150))
        let email = NSTextField(frame: CGRect(x: 48, y: height - 190, width: 420, height: 28))
        email.placeholderString = "Email address"
        content.addSubview(email)
        controls.append(("Email address", "text field", email))
        label("Card", size: 13, weight: .semibold, at: CGPoint(x: 48, y: height - 236))
        let card = NSTextField(frame: CGRect(x: 48, y: height - 276, width: 420, height: 28))
        card.placeholderString = "1234 1234 1234 1234"
        content.addSubview(card)
        controls.append(("Card number", "text field", card))
        let promo = NSTextField(frame: CGRect(x: 48, y: height - 330, width: 260, height: 28))
        promo.placeholderString = "Promo code"
        content.addSubview(promo)
        controls.append(("Promo code", "text field", promo))
        let apply = NSButton(title: "Apply", target: nil, action: nil)
        apply.bezelStyle = .push
        apply.frame = CGRect(x: 316, y: height - 332, width: 80, height: 32)
        content.addSubview(apply)
        controls.append(("Apply", "button", apply))
        let pay = NSButton(title: "Pay now", target: nil, action: nil)
        pay.bezelStyle = .push
        pay.keyEquivalent = "\r"
        pay.controlSize = .small
        pay.frame = CGRect(x: 48, y: height - 400, width: 76, height: 24)
        content.addSubview(pay)
        controls.append(("Pay now", "button", pay))
        let back = NSButton(title: "Back to cart", target: nil, action: nil)
        back.bezelStyle = .push
        back.frame = CGRect(x: 132, y: height - 402, width: 120, height: 28)
        content.addSubview(back)
        controls.append(("Back to cart", "button", back))
        let summary = NSBox(frame: CGRect(x: width - 420, y: height - 420, width: 360, height: 300))
        summary.boxType = .custom
        summary.cornerRadius = 10
        summary.borderColor = .separatorColor
        summary.fillColor = .controlBackgroundColor
        summary.title = ""
        content.addSubview(summary)
        controls.append(("Order summary", "group", summary))
        label("Order summary", size: 15, weight: .semibold, at: CGPoint(x: width - 396, y: height - 160))
        label("Trail runner × 1        $129.00", size: 13, weight: .regular, at: CGPoint(x: width - 396, y: height - 200))
        label("Wool socks × 2           $24.00", size: 13, weight: .regular, at: CGPoint(x: width - 396, y: height - 226))
        label("Shipping                       $0.00", size: 13, weight: .regular, at: CGPoint(x: width - 396, y: height - 252))
        label("Total  $153.00", size: 17, weight: .bold, at: CGPoint(x: width - 396, y: height - 300), role: "text")
        if let index = controls.firstIndex(where: { $0.name == "Total  $153.00" }) { controls[index].name = "Total" }
    }

    func frame(of name: String) -> CGRect {
        guard let view = controls.first(where: { $0.name == name })?.view else { return .zero }
        let inWindow = view.convert(view.bounds, to: nil)
        let onScreen = window.convertToScreen(inWindow)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: onScreen.minX, y: primaryHeight - onScreen.maxY, width: onScreen.width, height: onScreen.height)
    }

    func target(at point: CGPoint) -> Target? {
        let hit = controls.filter { frame(of: $0.name).contains(point) }.min { frame(of: $0.name).width * frame(of: $0.name).height < frame(of: $1.name).width * frame(of: $1.name).height }
        guard let hit else { return nil }
        let rect = frame(of: hit.name)
        return Target(id: "fixture:\(hit.name)", provider: .accessibility, role: hit.role, label: hit.name, frame: Rect(rect), ancestry: ["Acme Checkout", "Checkout"])
    }

    func image(region: CGRect, scale: CGFloat) -> CGImage? {
        guard let view = window.contentView?.superview ?? window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let windowImage = rep.cgImage else { return nil }
        let width = Int(region.width * scale)
        let height = Int(region.height * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        context.setFillColor((dark ? NSColor(srgbRed: 0.16, green: 0.18, blue: 0.24, alpha: 1) : NSColor(srgbRed: 0.72, green: 0.78, blue: 0.86, alpha: 1)).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let frame = window.frame
        let top = primaryHeight - frame.maxY
        let rect = CGRect(x: (frame.minX - region.minX) * scale, y: CGFloat(height) - (top - region.minY + frame.height) * scale, width: frame.width * scale, height: frame.height * scale)
        context.draw(windowImage, in: rect)
        return context.makeImage()
    }
}

@MainActor
enum HID {
    static func key(_ code: Int, flags: CGEventFlags = [], down: Bool? = nil) {
        let source = CGEventSource(stateID: .hidSystemState)
        let modifiers: [(CGEventFlags, Int)] = [(.maskControl, kVK_Control), (.maskAlternate, kVK_Option), (.maskShift, kVK_Shift), (.maskCommand, kVK_Command)].filter { flags.contains($0.0) }
        var held: CGEventFlags = []
        for (flag, modifier) in modifiers {
            held.insert(flag)
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(modifier), keyDown: true)
            event?.flags = held
            event?.post(tap: .cghidEventTap)
            usleep(8_000)
        }
        for isDown in down.map { [$0] } ?? [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: isDown)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
            usleep(12_000)
        }
        for (flag, modifier) in modifiers.reversed() {
            held.remove(flag)
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(modifier), keyDown: false)
            event?.flags = held
            event?.post(tap: .cghidEventTap)
            usleep(8_000)
        }
    }

    static func releaseModifiers() {
        let source = CGEventSource(stateID: .hidSystemState)
        for modifier in [kVK_Control, kVK_Option, kVK_Shift, kVK_Command, kVK_RightControl, kVK_RightOption, kVK_RightShift, kVK_RightCommand] where CGEventSource.keyState(.hidSystemState, key: CGKeyCode(modifier)) {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(modifier), keyDown: false)
            event?.flags = []
            event?.post(tap: .cghidEventTap)
            usleep(8_000)
        }
    }

    static func type(_ text: String) async {
        let source = CGEventSource(stateID: .hidSystemState)
        for unit in text.utf16 {
            for isDown in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: isDown)
                var character = unit
                event?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &character)
                event?.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(Int(22 * CanvasDrill.pace)))
        }
    }

    static func move(to point: CGPoint) {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    static func click(_ point: CGPoint) async {
        move(to: point)
        try? await Task.sleep(for: .milliseconds(60))
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(50))
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(Int(200 * CanvasDrill.pace)))
    }

    static func drag(from: CGPoint, to: CGPoint, steps: Int = 28) async {
        move(to: from)
        try? await Task.sleep(for: .milliseconds(80))
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: from, mouseButton: .left)?.post(tap: .cghidEventTap)
        for step in 1...steps {
            let f = Double(step) / Double(steps)
            let e = f * f * (3 - 2 * f)
            let point = CGPoint(x: from.x + (to.x - from.x) * e, y: from.y + (to.y - from.y) * e)
            CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
            try? await Task.sleep(for: .milliseconds(Int(12 * CanvasDrill.pace)))
        }
        try? await Task.sleep(for: .milliseconds(120))
        CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: to, mouseButton: .left)?.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(Int(220 * CanvasDrill.pace)))
    }

    static func element(in pid: pid_t, role: String, within container: String) -> AXElement? {
        let window = AXElement.application(pid).child(kAXFocusedWindowAttribute)
        let area = window?.firstDescendant(maxDepth: 20, maxVisited: 4000) { $0.role == container }
        return area?.firstDescendant(maxDepth: 30, maxVisited: 4000) { $0.role == role && $0.frame != nil }
    }

    static func find(in pid: pid_t, role: String?, title: String, minArea: CGFloat = 0) -> CGRect? {
        guard let window = AXElement.application(pid).child(kAXFocusedWindowAttribute) else { return nil }
        let hit = window.firstDescendant(maxDepth: 30, maxVisited: 4000) { element in
            guard role == nil || element.role == role, let frame = element.frame, frame.width * frame.height >= minArea else { return false }
            return element.label == title || element.title == title
        }
        return hit?.frame
    }
}
