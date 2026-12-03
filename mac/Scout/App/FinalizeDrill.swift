import AppKit
import ScoutCore
import SwiftUI

enum FinalizeDrill {
    static var fixture: URL? {
        guard !ScoutDataRoot.current.isRelease else { return nil }
        return argument("finalize-drill").map { URL(fileURLWithPath: $0) }
    }

    private static func argument(_ name: String) -> String? {
        let prefix = "--\(name)="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    private static var phase: String { argument("finalize-phase") ?? "kill" }
    private static var choice: String { argument("finalize-choice") ?? "scout" }
    private static var label: String { argument("finalize-label") ?? choice }
    private static var payloads: URL? { argument("finalize-payloads").map { URL(fileURLWithPath: $0) } }

    private static var events: [[String: Any]] = []
    private static let began = Date()

    private static func note(_ text: String, _ extra: [String: Any] = [:]) {
        var row = extra
        row["t"] = Int(Date().timeIntervalSince(began) * 1000)
        row["event"] = text
        events.append(row)
        NSLog("[scout-drill] %@", text)
    }

    private static func waitFor(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
        return condition()
    }

    private static func deliveries(of id: String) -> [String] {
        guard let payloads, let text = try? String(contentsOf: payloads, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let params = row["params"] as? [String: Any],
                  let delivery = params["deliveryId"] as? String, delivery.contains(id)
            else { return nil }
            return "\(row["verb"] ?? "") \(delivery)"
        }
    }

    static func run(model: AppModel, fixtureURL: URL) async {
        let output = SimulationMode.outputDirectory
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let marker = output.appendingPathComponent("finalize-\(label).id")
        var report: [String: Any] = ["phase": phase, "choice": choice, "label": label]
        var checks: [[String: Any]] = []
        func check(_ name: String, _ passed: Bool, _ detail: Any = "") {
            checks.append(["check": name, "passed": passed, "detail": detail])
            note("\(passed ? "PASS" : "FAIL") \(name)", ["detail": detail])
        }
        func write() {
            report["checks"] = checks
            report["events"] = events
            report["passed"] = !checks.isEmpty && checks.allSatisfy { $0["passed"] as? Bool == true }
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: output.appendingPathComponent("finalize-\(phase)-\(label).json"))
            }
        }
        func state(_ id: String) -> [String: Any] {
            let bundle = WalkthroughBundle(id: id)
            return [
                "finalBundle": FileManager.default.fileExists(atPath: bundle.directory.appendingPathComponent(WalkthroughBundle.entryName).path),
                "partialFolder": FileManager.default.fileExists(atPath: bundle.partialDirectory.path),
                "finalizeState": FinalizeJournal.load(id) != nil,
                "pending": PendingWalkthroughs.load().first { $0.id == id }.map { $0.choice.rawValue } ?? "",
                "unsent": model.unsent.filter { $0.id == id }.map { ["target": $0.target, "reason": $0.reason, "needsFinalize": $0.needsFinalize == true] },
                "deliveries": deliveries(of: id),
            ]
        }
        func menu(_ name: String) {
            PanelGallery.render(MenuBarPanel().environment(model), scheme: .dark, to: output.appendingPathComponent("menu-\(name).png"))
        }
        let audio = (try? WalkthroughFixture.load(fixtureURL))?.audio
        try? await Task.sleep(for: .seconds(1))
        switch phase {
        case "kill", "error":
            guard let audio, let id = await recordAndChoose(model: model, audio: audio) else {
                check("recorded and chose while finishing", false)
                break
            }
            report["walkthrough"] = id
            try? id.write(to: marker, atomically: true, encoding: .utf8)
            if phase == "kill" {
                let saved = await waitFor(20) { FinalizeJournal.load(id) != nil && PendingWalkthroughs.load().contains { $0.id == id && $0.choice.rawValue == expectedChoice } }
                check("finalize state and the choice are on disk before the kill", saved, state(id))
                if label != "early", let first = FinalizeJournal.load(id)?.startedAt {
                    let inside = await waitFor(60) { (FinalizeJournal.load(id)?.startedAt ?? first) > first }
                    check("killed inside finish, after its own state save", inside, ["checkpoint": first.timeIntervalSince1970, "finish": FinalizeJournal.load(id)?.startedAt.timeIntervalSince1970 ?? 0])
                } else {
                    check("killed before finish started, with only the checkpoint saved", !FileManager.default.fileExists(atPath: WalkthroughBundle(id: id).directory.path), state(id))
                }
                report["before"] = state(id)
                write()
                try? Data().write(to: output.appendingPathComponent("finalize-\(label).ready"))
                note("ready to be killed")
                try? await Task.sleep(for: .seconds(600))
                return
            }
            let failed = await waitFor(90) { model.unsent.contains { $0.id == id && $0.needsFinalize == true } }
            let now = state(id)
            check("a finalize error keeps the partial folder and the saved state", failed && now["partialFolder"] as? Bool == true && now["finalizeState"] as? Bool == true && now["finalBundle"] as? Bool == false, now)
            check("the recording is listed with Retry finalize", model.unsent.contains { $0.id == id && $0.needsFinalize == true && $0.target.lowercased().contains("scout") }, model.unsent.map(\.reason))
            if let session = FinalizeJournal.load(id)?.sessionDirectory {
                check("the session's media is kept for the retry", FileManager.default.fileExists(atPath: session.appendingPathComponent("media").path) || FinalizeJournal.load(id)?.media.map { if case .fixture = $0 { true } else { false } } == true, session.path)
            }
            check("nothing was delivered", deliveries(of: id).isEmpty, deliveries(of: id))
            try? await Task.sleep(for: .milliseconds(500))
            menu("finalize-error")
        case "relaunch":
            guard let id = try? String(contentsOf: marker, encoding: .utf8) else {
                check("found the killed recording", false)
                break
            }
            report["walkthrough"] = id
            report["atLaunch"] = state(id)
            switch choice {
            case "none":
                let listed = await waitFor(90) { model.unsent.contains { $0.id == id } }
                check("a recording with no choice yet comes back as Not sent", listed && model.unsent.contains { $0.id == id && $0.target.isEmpty && $0.needsFinalize != true }, state(id))
                check("its walkthrough was finished from the saved state", state(id)["finalBundle"] as? Bool == true, state(id))
                check("nothing was delivered", deliveries(of: id).isEmpty, deliveries(of: id))
            default:
                let sent = await waitFor(90) { !deliveries(of: id).isEmpty }
                try? await Task.sleep(for: .seconds(2))
                check("the queued send was delivered after relaunch", sent, deliveries(of: id))
                check("delivered exactly once", deliveries(of: id).count == 1, deliveries(of: id))
                check("its walkthrough was finished from the saved state", state(id)["finalBundle"] as? Bool == true, state(id))
                check("not listed as unsent", !model.unsent.contains { $0.id == id }, model.unsent.map(\.reason))
            }
            check("the saved state and the pending choice are cleaned up", state(id)["finalizeState"] as? Bool == false && (state(id)["pending"] as? String ?? "").isEmpty, state(id))
            menu("finalize-relaunch-\(label)")
        case "error-retry":
            guard let id = try? String(contentsOf: marker, encoding: .utf8) else {
                check("found the failed recording", false)
                break
            }
            report["walkthrough"] = id
            report["atLaunch"] = state(id)
            try? await Task.sleep(for: .seconds(4))
            check("after relaunch it is still listed with Retry finalize and not retried by itself", model.unsent.contains { $0.id == id && $0.needsFinalize == true } && deliveries(of: id).isEmpty, state(id))
            menu("finalize-error-after-relaunch")
            guard let item = model.unsent.first(where: { $0.id == id }) else { break }
            note("Retry finalize")
            model.retryFinalize(item)
            let sent = await waitFor(90) { !deliveries(of: id).isEmpty }
            try? await Task.sleep(for: .seconds(2))
            check("Retry finalize finishes it and sends it to its queued destination", sent && state(id)["finalBundle"] as? Bool == true, state(id))
            check("delivered exactly once", deliveries(of: id).count == 1, deliveries(of: id))
            check("the row, the saved state and the pending choice are gone", !model.unsent.contains { $0.id == id } && state(id)["finalizeState"] as? Bool == false && (state(id)["pending"] as? String ?? "").isEmpty, state(id))
            menu("finalize-after-retry")
        default:
            check("known phase", false, phase)
        }
        write()
        NSApp.terminate(nil)
    }

    private static var expectedChoice: String {
        switch choice {
        case "none": "none"
        case "esc": "dismissed"
        case "clipboard": "clipboard"
        default: "send"
        }
    }

    private static func recordAndChoose(model: AppModel, audio: URL) async -> String? {
        var finished = false
        model.startScouting(inputFile: audio, result: .walkthrough) { finished = true }
        guard model.session != nil else { return nil }
        _ = await waitFor(120) { finished }
        try? await Task.sleep(for: .milliseconds(800))
        model.stopScouting()
        guard let id = model.pickerWalkthroughID else { return nil }
        let picker = model.picker
        _ = await waitFor(5) { picker.model.source != .loading }
        note("stopped", ["walkthrough": id, "finishing": picker.model.phase == .finishing])
        switch choice {
        case "none":
            break
        case "esc":
            picker.post(.escape)
        default:
            let wanted = choice == "clipboard" ? TargetPickerModel.clipboardKind : choice
            guard let index = picker.model.filtered.firstIndex(where: { wanted == TargetPickerModel.clipboardKind ? $0.kind == wanted : ($0.title.lowercased().contains(wanted) && $0.kind != TargetPickerModel.clipboardKind) }) else {
                note("\(choice) is not in the picker")
                return nil
            }
            picker.model.select(index)
            try? await Task.sleep(for: .milliseconds(150))
            picker.post(.enter)
            if wanted != TargetPickerModel.clipboardKind {
                _ = await waitFor(1) { picker.model.pending != nil }
                try? await Task.sleep(for: .milliseconds(200))
                picker.post(.enter)
            }
        }
        _ = await waitFor(3) { picker.model.confirmation != nil || choice == "none" }
        note("chose while finishing", ["choice": choice, "finishing": picker.model.phase == .finishing, "confirmation": picker.model.confirmation ?? ""])
        try? picker.snapshot()?.representation(using: .png, properties: [:])?.write(to: SimulationMode.outputDirectory.appendingPathComponent("picker-finalize-\(phase)-\(choice).png"))
        return id
    }
}
