import AppKit
import ScoutCore
import SwiftUI

enum BasketDrill {
    static var fixture: URL? {
        guard !ScoutDataRoot.current.isRelease else { return nil }
        return argument("basket-drill").map { URL(fileURLWithPath: $0) }
    }

    private static func argument(_ name: String) -> String? {
        let prefix = "--\(name)="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    private static var scenario: String { argument("basket-scenario") ?? "dogfood" }
    private static var voiceExpect: String? { argument("basket-voice-expect") }
    private static var overrides: [String: String] {
        Dictionary((argument("basket-expect") ?? "").split(separator: ",").compactMap { pair -> (String, String)? in
            let parts = pair.split(separator: ":", maxSplits: 1).map(String.init)
            return parts.count == 2 ? (parts[0], parts[1].lowercased()) : nil
        }, uniquingKeysWith: { _, last in last })
    }
    private static var deliveryLog: URL? { argument("basket-log").map { URL(fileURLWithPath: $0) } }
    private static var paceMs: Int { Int(argument("basket-pace-ms") ?? "") ?? 120 }
    private static var bridgeRun: URL? { deliveryLog?.deletingLastPathComponent() }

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

    private static func delivered() -> [String] {
        guard let deliveryLog, let text = try? String(contentsOf: deliveryLog, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    struct Note {
        var id: String
        var text: String
        var app: String
        var url: String?
        var expect: String
    }

    static let notes: [Note] = [
        Note(id: "note-apiary-unread", text: "Apiary inbox: the unread dot is hard to see in dark mode, make it brighter.", app: "Apiary", url: nil, expect: "apiary"),
        Note(id: "note-polytext-toggle", text: "Polytext pricing page: the annual toggle jumps a few pixels when you click it.", app: "Safari", url: "https://polytext.app/pricing", expect: "polytext"),
        Note(id: "note-apiary-accept", text: "On the Apiary proof card the Accept button should be the primary action, not Comment.", app: "Apiary", url: nil, expect: "apiary"),
        Note(id: "note-polytext-total", text: "Polytext billing: the invoice table needs a total row at the bottom.", app: "Safari", url: "https://polytext.app/billing", expect: "polytext"),
        Note(id: "note-inbox-spacing", text: "Inbox rows feel cramped compared to the Polytext list. Loosen the row spacing.", app: "Apiary", url: nil, expect: "apiary"),
    ]

    static func run(model: AppModel, fixtureURL: URL) async {
        let output = SimulationMode.outputDirectory
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        var report: [String: Any] = ["scenario": scenario, "undoSeconds": TargetPickerModel.undoSeconds, "deliveriesAtStart": delivered(), "basketAtLaunch": model.basket.items.map(\.id), "collecting": model.basket.isOn, "quietMinutes": model.preferences.basketQuietMinutes]
        func write() {
            report["events"] = events
            report["deliveries"] = delivered()
            report["basketNow"] = model.basket.items.map { ["id": $0.id, "destination": $0.assignment?.destination.title ?? "", "reason": $0.assignment?.reason.rawValue ?? "", "batch": $0.batchId ?? "", "problem": $0.problem ?? ""] }
            report["timings"] = model.basketTimings
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: output.appendingPathComponent("basket-\(scenario).json"))
            }
        }
        let drill = Drill(model: model, output: output)
        try? await Task.sleep(for: .seconds(1))
        let collecting = UserDefaults.standard.object(forKey: Basket.collectingKey)
        model.basket.isOn = true
        UserDefaults.standard.set(collecting, forKey: Basket.collectingKey)
        drill.menu("0-launch")
        switch scenario {
        case "shortcuts":
            report["shortcuts"] = await drill.shortcuts()
            UserDefaults.standard.set(collecting, forKey: Basket.collectingKey)
        case "drops":
            report["ledgerAtLaunch"] = drill.ledger()
            report["tallyAtLaunch"] = drill.tally()
            await model.refreshDrops()
            report["tally"] = drill.tally()
            report["ledger"] = drill.ledger()
            drill.menu("drops", both: true)
            drill.menu("drops-expanded", both: true, expanded: true)
        case "fill":
            await drill.fill(fixtureURL: fixtureURL)
            drill.menu("1-filled", both: true)
            report["filled"] = model.basket.items.map(\.id)
            note("basket filled, waiting to be killed", ["count": model.basket.count])
            write()
            try? await Task.sleep(for: .seconds(600))
        case "finishing":
            report["finishing"] = await drill.finishing(fixtureURL: fixtureURL)
        case "live":
            report["live"] = await drill.live(fixtureURL: fixtureURL, target: argument("basket-target") ?? "")
        case "quiet", "quiet-off":
            for item in notes.prefix(3) { drill.addNote(item) }
            note("added 3 notes", ["quietMinutes": model.preferences.basketQuietMinutes])
            let before = delivered().count
            let deadline = Date().addingTimeInterval(Double(argument("basket-quiet-wait") ?? "") ?? 40)
            var noticed = false
            while Date() < deadline {
                if !noticed, model.basketPanel.model.pending?.automatic == true {
                    noticed = true
                    note("quiet notice shown")
                    try? await Task.sleep(for: .milliseconds(500))
                    drill.shot("quiet-notice", both: true)
                }
                if model.basket.count == 0 { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .seconds(2))
            report["noticeShown"] = noticed
            report["newDeliveries"] = Array(delivered().dropFirst(before))
            report["basketEmptied"] = model.basket.count == 0
            drill.menu("quiet-after", both: true)
        default:
            if scenario != "after-kill" {
                await drill.fill(fixtureURL: fixtureURL)
            } else {
                note("relaunched after SIGKILL", ["count": model.basket.count, "ids": model.basket.items.map(\.id)])
            }
            drill.menu("1-filled", both: true)
            let before = delivered().count
            report["send"] = await drill.sendBatch(immediate: scenario == "immediate")
            report["newDeliveries"] = Array(delivered().dropFirst(before))
            report["basketAfterSend"] = model.basket.count
            drill.menu("5-sent", both: true)
            write()
            await model.refreshDrops()
            report["tallyAfterSend"] = drill.tally()
            note("waiting for handled", ["dropIds": model.drops.records.map(\.dropId)])
            try? Array(Set(model.drops.records.map(\.dropId))).sorted().joined(separator: "\n").write(to: output.appendingPathComponent("drop-ids.txt"), atomically: true, encoding: .utf8)
            let deadline = Date().addingTimeInterval(Double(argument("basket-handled-wait") ?? "") ?? 60)
            while Date() < deadline {
                await model.refreshDrops()
                let tally = model.drops.tally
                if tally.isDone { break }
                try? await Task.sleep(for: .seconds(1))
            }
            report["tallyAfterHandled"] = drill.tally()
            report["ledger"] = drill.ledger()
            drill.menu("6-handled", both: true)
            drill.menu("6-handled-expanded", both: true, expanded: true)
        }
        write()
        NSApp.terminate(nil)
    }

    private struct Drill {
        var model: AppModel
        var output: URL

        var panel: BasketPanelController { model.basketPanel }
        var send: BasketSendModel { model.basketPanel.model }

        func tally() -> [String: Any] {
            let value = model.drops.tally
            return ["dropped": value.dropped, "handled": value.handled, "dismissed": value.dismissed, "summary": value.summary, "viaHive": value.viaHive, "copied": value.copied, "unreported": value.unreported, "isDone": value.isDone, "trackable": value.trackable, "untrackedLine": value.untrackedLine ?? "", "tracksHandled": value.tracksHandled]
        }

        func ledger() -> [String: Any] {
            ["records": model.drops.records.map { ["capture": $0.capture, "dropId": $0.dropId, "tracked": $0.tracked, "route": $0.route?.rawValue ?? "", "state": $0.state.rawValue, "unknown": $0.unknown ?? false] }, "openIDs": model.drops.openIDs]
        }

        func fill(fixtureURL: URL) async {
            if let fixture = try? WalkthroughFixture.load(fixtureURL) {
                let before = model.basket.count
                var finished = false
                model.startScouting(inputFile: fixture.audio, result: .walkthrough) { finished = true }
                await BasketDrill.waitFor(120) { finished }
                try? await Task.sleep(for: .milliseconds(800))
                model.stopScouting()
                let pickerOpened = model.picker.isOpen
                await BasketDrill.waitFor(90) { model.basket.count > before }
                try? await Task.sleep(for: .milliseconds(200))
                shot("0-added-toast")
                note("voice capture went to the basket", ["count": model.basket.count, "pickerOpened": pickerOpened || model.picker.isOpen, "transcript": model.basket.items.last?.excerpt ?? ""])
            } else {
                note("fixture missing, no voice capture")
            }
            for item in notes {
                addNote(item)
                try? await Task.sleep(for: .milliseconds(150))
            }
            note("filled", ["count": model.basket.count])
        }

        func accepted(_ id: String) -> [Int] {
            guard let run = BasketDrill.bridgeRun, let text = try? String(contentsOf: run.appendingPathComponent("payloads.jsonl"), encoding: .utf8) else { return [] }
            return text.split(separator: "\n").compactMap { line -> Int? in
                guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], row["verb"] as? String == "deliver", let params = row["params"] as? [String: Any], (params["bundlePath"] as? String)?.hasSuffix(id) == true else { return nil }
                return row["at"] as? Int
            }
        }

        func refusals(_ id: String) -> Int {
            delivered().filter { $0.contains(" REFUSED ") && $0.contains(id) }.count
        }

        func refuse(_ keys: [String], code: String?, message: String = "") {
            guard let run = BasketDrill.bridgeRun else { return }
            let rows: [String: Any] = code.map { code in Dictionary(keys.map { ($0, ["code": code, "message": message]) }, uniquingKeysWith: { first, _ in first }) } ?? [:]
            if let data = try? JSONSerialization.data(withJSONObject: rows) { try? data.write(to: run.appendingPathComponent("refuse.json"), options: .atomic) }
        }

        func writtenNote(_ text: String) async -> String? {
            var draft = NoteDraft()
            draft.text = text
            guard let (directory, walkthrough) = try? await NoteBundle.write(draft) else { return nil }
            model.basket.add(captures: [ScoutEnvelope.Capture(walkthrough: walkthrough, bundle: directory)], context: BasketContext(source: .written))
            return walkthrough.id
        }

        func pressReturn() async {
            NoteDrill.post(KeyShortcut(keyCode: 36, carbonModifiers: 0, key: "↩"))
            try? await Task.sleep(for: .milliseconds(BasketDrill.paceMs))
        }

        func waitDone(_ seconds: Double) async -> (String, Bool)? {
            await BasketDrill.waitFor(seconds) {
                if case .done = send.phase { return true }
                return false
            }
            if case .done(let text, let caution) = send.phase { return (text, caution) }
            return nil
        }

        func openWithShortcut() async -> Bool {
            if let hotkeys = model.slotHotkeys, hotkeys.isLive(.basket) {
                return await press(hotkeys.shortcut(.basket))
            }
            model.reviewBasketFromShortcut()
            return false
        }

        func finishing(fixtureURL: URL) async -> [String: Any] {
            var result: [String: Any] = [:]
            guard let fixture = try? WalkthroughFixture.load(fixtureURL) else { return ["error": "fixture missing"] }
            var recorded = false
            model.startScouting(inputFile: fixture.audio, result: .walkthrough) { recorded = true }
            await BasketDrill.waitFor(120) { recorded }
            try? await Task.sleep(for: .milliseconds(800))
            model.stopScouting()
            guard let item = model.basketFinishing.last, let bundle = item.capture.bundlePath.map({ URL(fileURLWithPath: $0, isDirectory: true) }) else { return ["error": "the capture didn't show as finishing"] }
            let id = item.id
            let entry = bundle.appendingPathComponent(WalkthroughBundle.entryName)
            note("stopped, finishing", ["id": id])
            let realKey = await openWithShortcut()
            await BasketDrill.waitFor(10) { send.phase == .ready }
            try? await Task.sleep(for: .milliseconds(250))
            var review: [String: Any] = ["realShortcut": realKey, "phase": String(describing: send.phase), "finishingRows": send.finishing.map(\.id), "summary": send.summary, "walkthroughJsonAtReview": FileManager.default.fileExists(atPath: entry.path), "stillFinishing": model.basketFinishing.contains { $0.id == id }]
            shot("finishing-review", both: true)
            await pressReturn()
            await BasketDrill.waitFor(2) { send.pending != nil }
            review["undoStarted"] = send.pending != nil
            await BasketDrill.waitFor(TargetPickerModel.undoSeconds + 3) { send.phase == .sending }
            try? await Task.sleep(for: .milliseconds(300))
            review["waitingWhileSending"] = send.waiting
            review["walkthroughJsonAtRelease"] = FileManager.default.fileExists(atPath: entry.path)
            shot("finishing-waiting", both: true)
            let done = await waitDone(150)
            let saved = (try? FileManager.default.attributesOfItem(atPath: entry.path)[.modificationDate] as? Date).map { Int(($0.timeIntervalSince1970 * 1000).rounded()) }
            let landed = accepted(id)
            review["done"] = done?.0 ?? ""
            review["caution"] = done?.1 ?? true
            review["acceptedDeliveries"] = landed.count
            review["refusals"] = refusals(id)
            review["walkthroughSavedAtMs"] = saved ?? 0
            review["firstAcceptedAtMs"] = landed.first ?? 0
            review["inBasketAfter"] = model.basket.items.contains { $0.id == id }
            review["passed"] = review["finishingRows"].map { ($0 as? [String])?.contains(id) == true } == true && review["walkthroughJsonAtReview"] as? Bool == false && landed.count == 1 && refusals(id) == 0 && (saved ?? .max) <= (landed.first ?? 0) && done?.1 == false && !model.basket.items.contains { $0.id == id }
            shot("finishing-done", both: true)
            result["finishing"] = review
            try? await Task.sleep(for: .seconds(2))

            guard let refusedID = await writtenNote("The Send button label in the basket should say how many captures go out.") else { return result.merging(["error": "note not written"]) { first, _ in first } }
            try? await Task.sleep(for: .seconds(2))
            _ = await openWithShortcut()
            await BasketDrill.waitFor(10) { send.phase == .ready }
            let keys = send.groups.map(\.target.key)
            refuse(keys, code: "targetGone", message: "That chat is gone.")
            await pressReturn()
            let refusedDone = await waitDone(TargetPickerModel.undoSeconds + 15)
            try? await Task.sleep(for: .milliseconds(300))
            var permanent: [String: Any] = ["done": refusedDone?.0 ?? "", "caution": refusedDone?.1 ?? false, "sendAgain": send.retryable, "problem": model.basket.items.first { $0.id == refusedID }?.problem ?? "", "acceptedWhileRefused": accepted(refusedID).count]
            shot("refused-done", both: true)
            refuse(keys, code: nil)
            send.onRetry?()
            await BasketDrill.waitFor(10) { send.phase == .ready }
            try? await Task.sleep(for: .milliseconds(300))
            permanent["retryRowProblem"] = send.items.first { $0.id == refusedID }?.problem ?? ""
            shot("refused-retry-review", both: true)
            await pressReturn()
            let retried = await waitDone(TargetPickerModel.undoSeconds + 15)
            permanent["retryDone"] = retried?.0 ?? ""
            permanent["acceptedAfterRetry"] = accepted(refusedID).count
            permanent["passed"] = (refusedDone?.0.contains("That chat is gone") ?? false) && refusedDone?.1 == true && permanent["sendAgain"] as? Bool == true && (permanent["acceptedWhileRefused"] as? Int) == 0 && accepted(refusedID).count == 1 && retried?.1 == false
            result["permanent"] = permanent
            try? await Task.sleep(for: .seconds(2))

            guard let transientID = await writtenNote("The finishing spinner in Review & send should line up with the waveform icons.") else { return result }
            try? await Task.sleep(for: .seconds(2))
            _ = await openWithShortcut()
            await BasketDrill.waitFor(10) { send.phase == .ready }
            let transientKeys = send.groups.map(\.target.key)
            refuse(transientKeys, code: "bundleInvalid", message: "the walkthrough is still being written")
            await pressReturn()
            await BasketDrill.waitFor(TargetPickerModel.undoSeconds + 5) { refusals(transientID) > 0 }
            try? await Task.sleep(for: .milliseconds(1500))
            let refusedBeforeLift = refusals(transientID)
            refuse(transientKeys, code: nil)
            let transientDone = await waitDone(40)
            result["transient"] = ["refusedBeforeLift": refusedBeforeLift, "done": transientDone?.0 ?? "", "caution": transientDone?.1 ?? true, "accepted": accepted(transientID).count, "problem": model.basket.items.first { $0.id == transientID }?.problem ?? "", "passed": refusedBeforeLift > 0 && accepted(transientID).count == 1 && transientDone?.1 == false]
            shot("transient-done", both: true)
            return result
        }

        func drop(_ id: String) -> [String: Any] {
            guard let record = model.drops.records.last(where: { $0.capture == id }) else { return ["capture": id, "delivered": false] }
            return ["capture": id, "delivered": true, "dropId": record.dropId, "route": record.route?.rawValue ?? ""]
        }

        func viaApiary(_ ids: [String]) -> Bool {
            ids.allSatisfy { id in model.drops.records.contains { $0.capture == id && $0.route == .apiary } }
        }

        func record(_ fixture: WalkthroughFixture) async -> Bool {
            var recorded = false
            model.startScouting(inputFile: fixture.audio, result: .walkthrough) { recorded = true }
            await BasketDrill.waitFor(120) { recorded }
            try? await Task.sleep(for: .milliseconds(800))
            return recorded
        }

        func live(fixtureURL: URL, target key: String) async -> [String: Any] {
            guard let fixture = try? WalkthroughFixture.load(fixtureURL), !key.isEmpty else { return ["error": "needs a fixture and --basket-target=<kind:id>"] }
            var result: [String: Any] = [:]

            model.basket.isOn = true
            _ = await record(fixture)
            model.stopScouting()
            guard let voice = model.basketFinishing.last?.id else { return ["error": "the capture didn't show as finishing"] }
            let realKey = await openWithShortcut()
            await BasketDrill.waitFor(10) { send.phase == .ready }
            var basket: [String: Any] = ["voice": voice, "realShortcut": realKey, "finishingAtReview": send.finishing.contains { $0.id == voice }]
            let note = await writtenNote("Live check: the basket's Send button should show how many captures go out.")
            await BasketDrill.waitFor(120) { send.items.contains { $0.id == voice } && note.map { id in send.items.contains { $0.id == id } } != false }
            guard let target = send.destinations.first(where: { $0.key == key }) else {
                send.onClose?()
                return ["error": "\(key) isn't a destination here", "destinations": send.destinations.map(\.key)]
            }
            let mine = Set([voice] + [note].compactMap { $0 })
            for item in send.items where !mine.contains(item.id) { send.selection = item.id; send.leaveOut() }
            for item in send.items where mine.contains(item.id) && send.groups.first(where: { $0.items.contains { $0.id == item.id } })?.target.key != key { send.move(item, to: target) }
            shot("live-review", both: true)
            await pressReturn()
            let done = await waitDone(TargetPickerModel.undoSeconds + 40)
            basket["done"] = done?.0 ?? ""
            basket["drops"] = mine.sorted().map(drop)
            basket["passed"] = done?.1 == false && viaApiary(Array(mine)) && !model.basket.items.contains { mine.contains($0.id) }
            shot("live-basket-done", both: true)
            result["basket"] = basket
            try? await Task.sleep(for: .seconds(3))

            model.basket.isOn = false
            var draft = NoteDraft()
            draft.text = "Live check: a written note sent from the destination sheet."
            if let (directory, walkthrough) = try? await NoteBundle.write(draft) {
                let finished = FinishedWalkthrough(directory: directory, walkthrough: walkthrough, timings: [:])
                model.openPicker(for: finished, expecting: walkthrough.id, pressedAt: .now)
                await BasketDrill.waitFor(10) { model.picker.model.targets.contains { $0.key == key } }
                if let row = model.picker.model.targets.first(where: { $0.key == key }) { model.picker.model.onChoose?(row, .send, .polish, .user) }
                await BasketDrill.waitFor(30) { model.drops.records.contains { $0.capture == walkthrough.id } || model.unsent.contains { $0.id == walkthrough.id } }
                result["pickerNote"] = drop(walkthrough.id).merging(["unsent": model.unsent.first { $0.id == walkthrough.id }?.reason ?? "", "passed": viaApiary([walkthrough.id])]) { first, _ in first }
            } else {
                result["pickerNote"] = ["error": "note not written", "passed": false]
            }
            try? await Task.sleep(for: .seconds(3))

            _ = await record(fixture)
            model.stopScouting()
            let queued = model.pickerWalkthroughID ?? ""
            await BasketDrill.waitFor(10) { model.picker.model.targets.contains { $0.key == key } }
            let walkthroughJsonAtChoice = FileManager.default.fileExists(atPath: WalkthroughBundle(id: queued, root: WalkthroughBundle.defaultRoot()).directory.appendingPathComponent(WalkthroughBundle.entryName).path)
            if let row = model.picker.model.targets.first(where: { $0.key == key }) { model.picker.model.onChoose?(row, .send, .polish, .user) }
            await BasketDrill.waitFor(150) { model.drops.records.contains { $0.capture == queued } || model.unsent.contains { $0.id == queued } }
            result["pickerVoice"] = drop(queued).merging(["walkthroughJsonAtChoice": walkthroughJsonAtChoice, "unsent": model.unsent.first { $0.id == queued }?.reason ?? "", "passed": viaApiary([queued])]) { first, _ in first }
            result["passed"] = (result["basket"] as? [String: Any])?["passed"] as? Bool == true && (result["pickerNote"] as? [String: Any])?["passed"] as? Bool == true && (result["pickerVoice"] as? [String: Any])?["passed"] as? Bool == true
            return result
        }

        func addNote(_ item: Note) {
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = .current
            let capture = ScoutEnvelope.Capture.written(id: item.id, capturedAt: formatter.string(from: Date()), typed: item.text, images: [], context: ScoutEnvelope.Context(app: item.app, bundleId: item.app == "Safari" ? "com.apple.Safari" : "com.honeybee.apiary", url: item.url, windowTitle: item.app == "Safari" ? "Polytext" : "Apiary"))
            model.basket.add(captures: [capture], context: BasketContext(source: .written))
        }

        func expected(_ item: BasketItem) -> String? {
            if let override = BasketDrill.overrides[item.id] { return override }
            if let note = BasketDrill.notes.first(where: { $0.id == item.id }) { return note.expect }
            return BasketDrill.voiceExpect
        }

        func groupKey(of id: String) -> String? {
            send.groups.first { $0.items.contains { $0.id == id } }?.target.title.lowercased()
        }

        func post(_ key: PickerKey) async {
            panel.post(key)
            try? await Task.sleep(for: .milliseconds(BasketDrill.paceMs))
        }

        func sendBatch(immediate: Bool) async -> [String: Any] {
            var result: [String: Any] = [:]
            let opened = Date()
            model.openBasket()
            await BasketDrill.waitFor(10) { send.phase == .ready }
            let readyMs = Int(Date().timeIntervalSince(opened) * 1000)
            try? await Task.sleep(for: .milliseconds(300))
            shot("2-resolved", both: true)
            let initial = send.groups.map { group in ["destination": group.target.title, "reason": group.reason.rawValue, "items": group.items.map(\.id)] as [String: Any] }
            result["initialGroups"] = initial
            result["openToReadyMs"] = readyMs
            var wrong: [String] = []
            for item in send.items {
                if let want = expected(item), groupKey(of: item.id)?.contains(want) != true { wrong.append(item.id) }
            }
            result["misgrouped"] = wrong
            note("resolved", ["groups": initial.count, "misgrouped": wrong])
            send.keystrokes = 0
            let fixStarted = Date()
            for id in wrong {
                guard let want = send.items.first(where: { $0.id == id }).flatMap(expected) else { continue }
                var guardRail = 0
                while send.selection != id, guardRail < 20 {
                    await post(.down)
                    guardRail += 1
                }
                let codes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
                if let number = send.destinations.firstIndex(where: { $0.title.lowercased().contains(want) }).map({ $0 + 1 }), number <= 9 {
                    await post(PickerKey(code: codes[number - 1], characters: "\(number)"))
                } else {
                    for character in want.prefix(8) {
                        await post(PickerKey(code: character == " " ? 49 : 0, characters: String(character)))
                    }
                    result["chooserMatches"] = send.found.prefix(8).map(\.title)
                    result["chooserDestinations"] = send.destinations.count
                    try? await Task.sleep(for: .milliseconds(250))
                    shot("2b-chooser", both: true)
                    await post(.enter)
                }
                note("fixed \(id)", ["now": groupKey(of: id) ?? ""])
            }
            result["fixKeystrokes"] = send.keystrokes
            result["fixMs"] = Int(Date().timeIntervalSince(fixStarted) * 1000)
            try? await Task.sleep(for: .milliseconds(300))
            shot("3-fixed", both: true)
            result["finalGroups"] = send.groups.map { group in ["destination": group.target.title, "reason": group.reason.rawValue, "items": group.items.map(\.id)] as [String: Any] }
            await post(immediate ? .shortcut(model.preferences.immediateShortcut) : .enter)
            await BasketDrill.waitFor(2) { send.pending != nil }
            try? await Task.sleep(for: .milliseconds(400))
            shot("4-undo-window", both: true)
            result["pendingIntent"] = send.pending?.intent.rawValue ?? ""
            result["totalKeystrokes"] = send.keystrokes
            result["clicks"] = 2
            await BasketDrill.waitFor(TargetPickerModel.undoSeconds + 15) {
                if case .done = send.phase { return true }
                return false
            }
            if case .done(let text, let caution) = send.phase {
                result["done"] = text
                result["caution"] = caution
            }
            shot("5-done")
            result["openToDeliveredMs"] = Int(Date().timeIntervalSince(opened) * 1000)
            return result
        }

        var notice: String? {
            if case .notice(let text, _, _, _) = model.noticePanel.model.phase, model.noticePanel.isOpen { return text }
            return nil
        }

        func press(_ shortcut: KeyShortcut) async -> Bool {
            let before = GlobalHotkey.lastPressTime
            NoteDrill.post(shortcut)
            await BasketDrill.waitFor(2) { GlobalHotkey.lastPressTime != before }
            return GlobalHotkey.lastPressTime != before
        }

        func shortcuts() async -> [String: Any] {
            guard let hotkeys = model.slotHotkeys else { return ["error": "no hotkeys"] }
            let dogfood = hotkeys.shortcut(.dogfood)
            let review = hotkeys.shortcut(.basket)
            var result: [String: Any] = ["dogfood": dogfood.label, "review": review.label, "registered": hotkeys.registered.reduce(into: [String: Bool]()) { $0[$1.key.rawValue] = $1.value }, "blockedBy": hotkeys.blockedBy.reduce(into: [String: String]()) { $0[$1.key.rawValue] = $1.value }]
            model.basket.isOn = false
            if !hotkeys.isLive(.dogfood) {
                guard hotkeys.blockedBy[.dogfood] == "Write a note", model.notes.shortcut == dogfood, model.notes.hotkeyState == .on else {
                    result["error"] = "Dogfood isn't registered and notes don't own \(dogfood.label); not pressing it"
                    return result
                }
                let fired = await press(dogfood)
                await BasketDrill.waitFor(2) { model.notes.aim.isActive || model.notes.card.isOpen }
                result["blocked"] = ["pressed": dogfood.label, "fired": fired, "collecting": model.basket.isOn, "noteOpened": model.notes.aim.isActive || model.notes.card.isOpen, "notice": notice ?? ""]
                menu("blocked", both: true)
                model.notes.close()
                NoteDrill.releaseModifiers()
                try? await Task.sleep(for: .milliseconds(200))
                result["heldModifiersAfter"] = NoteDrill.heldModifiers
                return result
            }
            guard hotkeys.isLive(.dogfood), hotkeys.isLive(.basket) else {
                result["error"] = "the Dogfood or basket shortcut isn't registered; not pressing them"
                return result
            }
            func step(_ name: String, _ shortcut: KeyShortcut, scheme: String, until: () -> Bool) async -> [String: Any] {
                NSApp.appearance = NSAppearance(named: scheme == "light" ? .aqua : .darkAqua)
                let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
                let fired = await press(shortcut)
                await BasketDrill.waitFor(3) { until() }
                try? await Task.sleep(for: .milliseconds(150))
                var row: [String: Any] = ["step": name, "scheme": scheme, "pressed": shortcut.label, "fired": fired, "collecting": model.basket.isOn, "notice": notice ?? "", "noticeKey": model.noticePanel.isKey, "panelOpen": panel.isOpen, "panelKey": panel.isKey, "phase": String(describing: send.phase), "frontmostBefore": front, "frontmostAfter": NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "", "scoutActive": NSApp.isActive]
                shot("\(name)-\(scheme)", from: notice == nil ? panel : model.noticePanel)
                menu("\(name)-\(scheme)", both: false)
                row["heldModifiers"] = NoteDrill.heldModifiers
                return row
            }
            func settle() async {
                panel.close()
                send.hide()
                await BasketDrill.waitFor(3) { !panel.isOpen && !model.noticePanel.isOpen }
                try? await Task.sleep(for: .milliseconds(400))
            }
            var steps: [[String: Any]] = []
            for scheme in ["dark", "light"] {
                steps.append(await step("dogfood-on", dogfood, scheme: scheme) { model.basket.isOn && notice != nil })
                await settle()
                steps.append(await step("dogfood-off", dogfood, scheme: scheme) { !model.basket.isOn && notice != nil })
                await settle()
            }
            for scheme in ["dark", "light"] {
                steps.append(await step("review-empty", review, scheme: scheme) { notice != nil })
                await settle()
            }
            for item in BasketDrill.notes { addNote(item) }
            await settle()
            for scheme in ["dark", "light"] {
                steps.append(await step("review-full", review, scheme: scheme) { send.phase == .ready })
                await settle()
            }
            NoteDrill.releaseModifiers()
            try? await Task.sleep(for: .milliseconds(200))
            result["steps"] = steps
            result["heldModifiersAfter"] = NoteDrill.heldModifiers
            return result
        }

        func shot(_ name: String, both: Bool = false, from source: BasketPanelController? = nil) {
            let panel = source ?? panel
            let schemes: [NSAppearance.Name] = both ? [.darkAqua, .aqua] : [NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) ?? .darkAqua]
            let previous = NSApp.appearance
            for scheme in schemes {
                if both { NSApp.appearance = NSAppearance(named: scheme) }
                RunLoop.main.run(until: Date().addingTimeInterval(0.15))
                let suffix = scheme == .darkAqua ? "dark" : "light"
                try? panel.snapshot()?.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("basket-\(name)-\(suffix).png"))
            }
            if both { NSApp.appearance = previous }
        }

        func menu(_ name: String, both: Bool = false, expanded: Bool = false) {
            for scheme in both ? [ColorScheme.dark, .light] : [.dark] {
                PanelGallery.render(MenuBarPanel(dropsExpanded: expanded).environment(model), scheme: scheme, to: output.appendingPathComponent("menu-\(name)-\(scheme == .dark ? "dark" : "light").png"))
            }
            let image = MenuBarIcon.image(scouting: false, basket: model.basket.count, collecting: model.basket.isOn)
            if let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: output.appendingPathComponent("menubar-\(name).png"))
            }
        }
    }
}
