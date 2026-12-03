import AppKit
import ScoutCore
import SwiftUI

enum ClipboardDrill {
    static var fixture: URL? {
        guard !ScoutDataRoot.current.isRelease else { return nil }
        return argument("clipboard-drill").map { URL(fileURLWithPath: $0) }
    }

    private static func argument(_ name: String) -> String? {
        let prefix = "--\(name)="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    private static var phase: String { argument("clipboard-phase") ?? "bridge" }
    private static var target: String { argument("clipboard-target") ?? "scout" }
    private static var failing: String { argument("clipboard-failing") ?? "pollinate" }
    private static var failingProof: String { argument("clipboard-failing-proof") ?? "proof-fail" }
    private static var payloads: URL? { argument("clipboard-payloads").map { URL(fileURLWithPath: $0) } }

    private static var events: [[String: Any]] = []
    private static let began = Date()

    private static func note(_ text: String, _ extra: [String: Any] = [:]) {
        var row = extra
        row["t"] = Int(Date().timeIntervalSince(began) * 1000)
        row["event"] = text
        events.append(row)
        NSLog("[scout-drill] %@", text)
    }

    private static func waitFor(_ seconds: Double, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private static func payloadLines() -> [String] {
        guard let payloads, let text = try? String(contentsOf: payloads, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map { line in
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return "" }
            let params = row["params"] as? [String: Any] ?? [:]
            let destination = (params["target"] as? [String: Any]).map { "\($0["kind"] ?? ""):\($0["id"] ?? "")" } ?? (params["bee"] as? String ?? params["to"] as? String ?? "")
            return "\(row["verb"] ?? "") \(destination)"
        }
    }

    private struct Saved: Equatable {
        var items: [[String: Data]]

        static var file: URL? { argument("clipboard-saved").map { URL(fileURLWithPath: $0) } }

        static func take() -> Saved {
            Saved(items: (NSPasteboard.general.pasteboardItems ?? []).map { item in
                Dictionary(item.types.compactMap { type in item.data(forType: type).map { (type.rawValue, $0) } }, uniquingKeysWith: { first, _ in first })
            })
        }

        static func keep() -> Saved? {
            guard let file else { return nil }
            if let data = try? Data(contentsOf: file) {
                return (try? PropertyListDecoder().decode([[String: Data]].self, from: data)).map(Saved.init)
            }
            let saved = take()
            guard let data = try? PropertyListEncoder().encode(saved.items), (try? data.write(to: file, options: .atomic)) != nil else { return nil }
            return saved
        }

        func restore() {
            let board = NSPasteboard.general
            board.clearContents()
            let restored = items.map { stored -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (type, data) in stored { item.setData(data, forType: NSPasteboard.PasteboardType(type)) }
                return item
            }
            if !restored.isEmpty { board.writeObjects(restored) }
        }
    }

    static func run(model: AppModel, fixtureURL: URL) async {
        let output = SimulationMode.outputDirectory
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        guard let saved = Saved.keep() else {
            let failure: [String: Any] = ["phase": phase, "error": "couldn't save or read the clipboard snapshot, so the clipboard was not touched", "passed": false, "restored": false]
            if let data = try? JSONSerialization.data(withJSONObject: failure, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: output.appendingPathComponent("clipboard-\(phase).json"))
            }
            NSApp.terminate(nil)
            return
        }
        var cases: [[String: Any]] = []
        var report: [String: Any] = ["phase": phase, "basketOn": model.basket.isOn, "savedItems": saved.items.count]
        func write() {
            report["cases"] = cases
            report["events"] = events
            report["passed"] = !cases.isEmpty && cases.allSatisfy { $0["passed"] as? Bool == true } && report["restored"] as? Bool == true
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: output.appendingPathComponent("clipboard-\(phase).json"))
            }
        }
        func finish() {
            saved.restore()
            report["restored"] = Saved.take() == saved
            note("restored the clipboard", ["items": saved.items.count, "same": report["restored"] ?? false])
            write()
            NSApp.terminate(nil)
        }
        if phase == "restore" {
            finish()
            return
        }
        guard let fixture = try? WalkthroughFixture.load(fixtureURL) else {
            report["error"] = "fixture"
            finish()
            return
        }
        try? await Task.sleep(for: .seconds(1))
        let drill = Drill(model: model, audio: fixture.audio, output: output)
        switch phase {
        case "hive":
            cases.append(await drill.check("hive send", expect: .unchanged) {
                guard await drill.record() else { return ["error": "no recording"] }
                var row = await drill.send(target, from: .hive)
                row["ok"] = row["route"] as? String == "hive" && (row["problem"] as? String ?? "").isEmpty
                row["wantsSend"] = true
                return row
            })
        case "clipboard-only":
            cases.append(await drill.check("clipboard-only delivery", expect: .drop) {
                guard await drill.record() else { return ["error": "no recording"] }
                var row: [String: Any] = ["rows": model.picker.model.filtered.map(\.title), "beforeChoosing": NSPasteboard.general.string(forType: .string) ?? ""]
                drill.shot("clipboard-only-open")
                model.picker.post(.enter)
                await waitFor(3) { model.picker.model.confirmation != nil }
                row["confirmation"] = model.picker.model.confirmation ?? ""
                row["ok"] = row["confirmation"] as? String == "On the clipboard" && (row["rows"] as? [String])?.count == 1
                drill.shot("clipboard-only-done")
                try? await Task.sleep(for: .milliseconds(900))
                return row
            })
            cases.append(await drill.check("clipboard-only chosen while finishing", expect: .drop) {
                let before = model.lastWalkthrough?.walkthrough.id
                guard await drill.stop() else { return ["error": "no recording"] }
                await waitFor(5) { model.picker.model.source != .loading }
                var row: [String: Any] = ["finishing": model.picker.model.phase == .finishing, "rows": model.picker.model.filtered.map(\.title)]
                model.picker.post(.enter)
                await waitFor(3) { model.picker.model.confirmation != nil }
                row["confirmation"] = model.picker.model.confirmation ?? ""
                row["whileFinishing"] = NSPasteboard.general.string(forType: .string) ?? ""
                await waitFor(90) { model.lastWalkthrough != nil && model.lastWalkthrough?.walkthrough.id != before }
                try? await Task.sleep(for: .milliseconds(600))
                row["ok"] = row["finishing"] as? Bool == true && (row["confirmation"] as? String ?? "").contains("clipboard")
                return row
            })
            cases.append(await drill.check("⌘↩ on Clipboard only", expect: .drop) {
                guard await drill.record() else { return ["error": "no recording"] }
                model.picker.post(.shortcut(model.preferences.immediateShortcut))
                await waitFor(3) { model.picker.model.confirmation != nil }
                var row: [String: Any] = ["confirmation": model.picker.model.confirmation ?? ""]
                try? await Task.sleep(for: .milliseconds(900))
                row["ok"] = row["confirmation"] as? String == "On the clipboard" && (NSPasteboard.general.string(forType: .string) ?? "").hasPrefix("Scout · immediate")
                return row
            })
        case "basket":
            cases.append(await drill.check("basket batch", expect: .unchanged) {
                var row = await drill.basketBatch()
                row["ok"] = row["done"] != nil && row["caution"] as? Bool == false && row["basketAfter"] as? Int == 0
                row["confirmation"] = row["done"]
                row["wantsSend"] = true
                return row
            })
        default:
            cases.append(await drill.check("bridge send", expect: .unchanged) {
                guard await drill.record() else { return ["error": "no recording"] }
                var row = await drill.send(target, from: .apiary)
                row["ok"] = row["route"] as? String == "apiary" && (row["problem"] as? String ?? "").isEmpty
                row["wantsSend"] = true
                return row
            })
            cases.append(await drill.check("esc in the picker", expect: .unchanged) {
                model.sendLastWalkthrough()
                await waitFor(3) { model.picker.model.source != .loading }
                model.picker.post(.escape)
                await waitFor(2) { model.picker.model.confirmation != nil }
                var row: [String: Any] = ["confirmation": model.picker.model.confirmation ?? ""]
                drill.shot("esc")
                try? await Task.sleep(for: .milliseconds(1600))
                let id = model.lastWalkthrough?.walkthrough.id
                row["unsent"] = model.unsent.map { ["title": $0.title, "target": $0.target, "reason": $0.reason] }
                row["ok"] = model.unsent.contains { $0.id == id && $0.target.isEmpty }
                drill.menu("esc-unsent")
                return row
            })
            cases.append(await drill.check("failed send", expect: .unchanged) {
                model.sendLastWalkthrough()
                var row = await drill.send(failing, from: .apiary)
                let id = model.lastWalkthrough?.walkthrough.id
                await waitFor(10) { model.unsent.contains { $0.id == id && !$0.target.isEmpty } }
                row["unsent"] = model.unsent.map { ["title": $0.title, "target": $0.target, "reason": $0.reason] }
                row["ok"] = model.unsent.contains { $0.id == id && $0.target.lowercased().contains(failing) }
                drill.menu("failed-send-unsent")
                return row
            })
            cases.append(await drill.check("esc on the sent confirmation", expect: .unchanged) {
                model.sendLastWalkthrough()
                var row = await drill.send(target, from: .apiary, escapeOnConfirmation: true)
                let id = model.lastWalkthrough?.walkthrough.id
                row["unsent"] = model.unsent.map { ["title": $0.title, "target": $0.target, "reason": $0.reason] }
                row["ok"] = row["escapedOnConfirmation"] as? Bool == true && !model.unsent.contains { $0.id == id }
                row["wantsSend"] = true
                return row
            })
            cases.append(await drill.check("explicit Copy", expect: .drop) {
                model.copyLastWalkthrough()
                return ["action": "menu Copy", "ok": true]
            })
            cases.append(await drill.check("⌘⌥X note", expect: .unchanged) {
                var row = await drill.writtenNote()
                row["ok"] = row["route"] as? String == "apiary" && (row["problem"] as? String ?? "").isEmpty
                row["wantsSend"] = true
                return row
            })
            cases.append(await drill.check("⌘⌥X note to Clipboard only", expect: .drop) {
                var row = await drill.writtenNote(toClipboard: true)
                row["ok"] = row["confirmation"] as? String == "On the clipboard"
                return row
            })
            cases.append(await drill.check("esc while the recording is finishing", expect: .unchanged) {
                let before = model.lastWalkthrough?.walkthrough.id
                guard await drill.stop() else { return ["error": "no recording"] }
                let id = model.pickerWalkthroughID
                await waitFor(5) { model.picker.model.source != .loading }
                var row: [String: Any] = ["finishing": model.picker.model.phase == .finishing]
                model.picker.post(.escape)
                await waitFor(2) { model.picker.model.confirmation != nil }
                row["confirmation"] = model.picker.model.confirmation ?? ""
                await waitFor(90) { model.lastWalkthrough != nil && model.lastWalkthrough?.walkthrough.id != before }
                await waitFor(3) { model.unsent.contains { $0.id == id } }
                row["unsent"] = model.unsent.map { ["title": $0.title, "target": $0.target, "reason": $0.reason] }
                row["ok"] = row["finishing"] as? Bool == true && model.unsent.contains { $0.id == id && $0.target.isEmpty }
                drill.menu("esc-while-finishing")
                return row
            })
            cases.append(await drill.check("proof review that fails", expect: .unchanged) {
                var finished = false
                let proof = ApiaryTarget(kind: "proof", id: ClipboardDrill.failingProof, sessionID: nil, title: "the proof")
                model.startScouting(inputFile: drill.audio, result: .walkthrough, target: proof) { finished = true }
                guard model.session != nil else { return ["error": "no recording"] }
                await waitFor(120) { finished }
                try? await Task.sleep(for: .milliseconds(800))
                model.stopScouting()
                let id = model.pickerWalkthroughID
                await waitFor(90) { model.lastDeliveryLine != nil }
                var row: [String: Any] = ["line": model.lastDeliveryLine ?? "", "confirmation": model.picker.model.confirmation ?? ""]
                drill.shot("proof-failed")
                await waitFor(3) { model.unsent.contains { $0.id == id } }
                row["unsent"] = model.unsent.map { ["title": $0.title, "target": $0.target, "reason": $0.reason] }
                row["ok"] = (row["line"] as? String ?? "").hasPrefix("Not added") && model.unsent.contains { $0.id == id && $0.target == "the proof" }
                try? await Task.sleep(for: .seconds(4))
                return row
            })
        }
        finish()
    }

    enum Expect: String {
        case unchanged
        case drop
    }

    private struct Drill {
        var model: AppModel
        var audio: URL
        var output: URL

        var picker: TargetPickerController { model.picker }

        func check(_ name: String, expect: Expect, _ body: () async -> [String: Any]) async -> [String: Any] {
            let sentinel = "scout-sentinel-\(UUID().uuidString.prefix(8))"
            let board = NSPasteboard.general
            board.clearContents()
            board.setString(sentinel, forType: .string)
            let count = board.changeCount
            let payloadsBefore = ClipboardDrill.payloadLines().count
            note("seeded \(name)", ["sentinel": sentinel])
            var row = await body()
            try? await Task.sleep(for: .milliseconds(500))
            let after = board.string(forType: .string) ?? ""
            let walkthrough = board.string(forType: WalkthroughPasteboard.type) ?? ""
            row["case"] = name
            row["expect"] = expect.rawValue
            row["sentinel"] = sentinel
            row["clipboardAfter"] = after.count > 240 ? String(after.prefix(240)) + "…" : after
            row["clipboardWalkthroughPath"] = walkthrough
            row["changeCountDelta"] = board.changeCount - count
            row["payloads"] = Array(ClipboardDrill.payloadLines().dropFirst(payloadsBefore))
            let sent = row["wantsSend"] as? Bool != true || ((row["confirmation"] as? String ?? "").hasPrefix("Sent") && !(row["payloads"] as? [String] ?? []).isEmpty)
            row["sentThisCase"] = sent
            let ok = row["error"] == nil && row["ok"] as? Bool == true && sent
            switch expect {
            case .unchanged:
                row["passed"] = ok && after == sentinel && board.changeCount == count
            case .drop:
                row["passed"] = ok && after.hasPrefix("Scout ·") && !walkthrough.isEmpty
            }
            note("\(name): \((row["passed"] as? Bool) == true ? "passed" : "FAILED")", ["clipboardAfter": row["clipboardAfter"] ?? ""])
            return row
        }

        func stop() async -> Bool {
            var finished = false
            model.startScouting(inputFile: audio, result: .walkthrough) { finished = true }
            guard model.session != nil else { return false }
            await ClipboardDrill.waitFor(120) { finished }
            try? await Task.sleep(for: .milliseconds(800))
            model.stopScouting()
            return true
        }

        func record() async -> Bool {
            let before = model.lastWalkthrough?.walkthrough.id
            guard await stop() else { return false }
            await ClipboardDrill.waitFor(90) { model.lastWalkthrough != nil && model.lastWalkthrough?.walkthrough.id != before }
            await ClipboardDrill.waitFor(5) { picker.model.source != .loading }
            note("recorded", ["walkthrough": model.lastWalkthrough?.walkthrough.id ?? "", "source": "\(picker.model.source)"])
            return model.lastWalkthrough?.walkthrough.id != before
        }

        func send(_ name: String, from source: TargetPickerModel.Source, escapeOnConfirmation: Bool = false) async -> [String: Any] {
            await ClipboardDrill.waitFor(5) { picker.model.source != .loading }
            var row: [String: Any] = ["source": "\(picker.model.source)", "rows": picker.model.filtered.map(\.title)]
            guard let index = picker.model.filtered.firstIndex(where: { $0.title.lowercased().contains(name) && $0.kind != TargetPickerModel.clipboardKind }) else {
                row["error"] = "\(name) is not in the list"
                return row
            }
            picker.model.select(index)
            try? await Task.sleep(for: .milliseconds(150))
            row["target"] = picker.model.selected?.title ?? ""
            picker.post(.enter)
            await ClipboardDrill.waitFor(1) { picker.model.pending != nil }
            try? await Task.sleep(for: .milliseconds(200))
            picker.post(.enter)
            await ClipboardDrill.waitFor(10) { picker.model.confirmation != nil || picker.model.problem != nil }
            row["confirmation"] = picker.model.confirmation ?? ""
            row["problem"] = picker.model.problem ?? ""
            row["route"] = model.lastDelivery?.route.rawValue ?? ""
            if escapeOnConfirmation, picker.model.confirmation != nil {
                picker.post(.escape)
                row["escapedOnConfirmation"] = true
            }
            shot("\(name)-\(source)")
            try? await Task.sleep(for: .milliseconds(1600))
            return row
        }

        func basketBatch() async -> [String: Any] {
            guard model.basket.isOn else { return ["error": "basket is off; launch with --basket=on"] }
            let before = model.basket.count
            var finished = false
            model.startScouting(inputFile: audio, result: .walkthrough) { finished = true }
            await ClipboardDrill.waitFor(120) { finished }
            try? await Task.sleep(for: .milliseconds(800))
            model.stopScouting()
            await ClipboardDrill.waitFor(90) { model.basket.count > before }
            let formatter = ISO8601DateFormatter()
            let capture = ScoutEnvelope.Capture.written(id: "clipboard-drill-note", capturedAt: formatter.string(from: Date()), typed: "Scout: the menu bar count should be easier to read.", images: [], context: ScoutEnvelope.Context(app: "Scout", bundleId: "com.trmdy.scout.test", url: nil, windowTitle: "Scout"))
            model.basket.add(captures: [capture], context: BasketContext(source: .written))
            let send = model.basketPanel.model
            model.openBasket()
            await ClipboardDrill.waitFor(15) { send.phase == .ready }
            var row: [String: Any] = ["captures": model.basket.count, "groups": send.groups.map { "\($0.target.title) \($0.items.count)" }]
            model.basketPanel.post(.enter)
            await ClipboardDrill.waitFor(2) { send.pending != nil }
            try? await Task.sleep(for: .milliseconds(200))
            model.basketPanel.post(.enter)
            await ClipboardDrill.waitFor(TargetPickerModel.undoSeconds + 15) {
                if case .done = send.phase { return true }
                return false
            }
            if case .done(let text, let caution) = send.phase {
                row["done"] = text
                row["caution"] = caution
            }
            row["basketAfter"] = model.basket.count
            try? model.basketPanel.snapshot()?.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("basket-done.png"))
            try? await Task.sleep(for: .milliseconds(1800))
            return row
        }

        func writtenNote(toClipboard: Bool = false) async -> [String: Any] {
            let notes = model.notes
            notes.simulateHotkey()
            await ClipboardDrill.waitFor(2) { notes.aim.isActive || notes.card.isOpen }
            if notes.aim.isActive { notes.aim.finish(.write) }
            await ClipboardDrill.waitFor(3) { notes.card.isOpen }
            guard notes.card.isOpen else { return ["error": "the note card did not open"] }
            notes.text = "The Scout picker footer wraps at Extra large."
            try? notes.card.snapshot()?.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("note-card.png"))
            notes.send(immediate: false)
            await ClipboardDrill.waitFor(5) { picker.isOpen }
            guard toClipboard else {
                var row = await send(ClipboardDrill.target, from: .apiary)
                row["note"] = "typed note sent through the picker"
                return row
            }
            await ClipboardDrill.waitFor(5) { picker.model.source != .loading }
            guard let index = picker.model.filtered.firstIndex(where: { $0.kind == TargetPickerModel.clipboardKind }) else { return ["error": "no Clipboard only row"] }
            picker.model.select(index)
            try? await Task.sleep(for: .milliseconds(150))
            picker.post(.enter)
            await ClipboardDrill.waitFor(3) { picker.model.confirmation != nil || picker.model.problem != nil }
            let row: [String: Any] = ["note": "typed note to Clipboard only", "confirmation": picker.model.confirmation ?? "", "problem": picker.model.problem ?? "", "draftAfter": notes.text]
            try? await Task.sleep(for: .milliseconds(900))
            return row
        }

        func shot(_ name: String) {
            try? picker.snapshot()?.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("picker-\(name).png"))
        }

        func menu(_ name: String) {
            PanelGallery.render(MenuBarPanel().environment(model), scheme: .dark, to: output.appendingPathComponent("menu-\(name).png"))
        }
    }
}
