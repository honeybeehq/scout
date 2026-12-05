import AppKit
import Carbon.HIToolbox
@preconcurrency import ScreenCaptureKit
import ScoutCore
import SwiftUI

enum NoteDrill {
    static var output: URL? {
        guard !ScoutDataRoot.current.isRelease else { return nil }
        return argument("note-drill").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private static func argument(_ name: String) -> String? {
        let prefix = "--\(name)="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    private static var scenario: String { argument("note-scenario") ?? "flow" }
    private static var apps: [String] { (argument("note-apps") ?? "Safari,Finder").split(separator: ",").map(String.init) }
    private static var schemes: [String] { (argument("note-schemes") ?? "dark,light").split(separator: ",").map(String.init) }
    private static var target: String { argument("note-target") ?? "scout" }
    private static var deliveryLog: URL? { argument("note-log").map { URL(fileURLWithPath: $0) } }
    private static var payloads: URL? { argument("note-payloads").map { URL(fileURLWithPath: $0, isDirectory: true) } }
    private static var occluded: Bool { ProcessInfo.processInfo.arguments.contains("--note-occluded") }
    private static var keyDelay: Duration { .milliseconds(Int(argument("note-key-ms") ?? "") ?? 45) }

    private static var events: [[String: Any]] = []
    private static let began = Date()

    private static func note(_ text: String, _ extra: [String: Any] = [:]) {
        var row = extra
        row["t"] = Int(Date().timeIntervalSince(began) * 1000)
        row["event"] = text
        events.append(row)
        NSLog("[scout-note-drill] %@ %@", text, extra.isEmpty ? "" : String(describing: extra))
    }

    private static func waitFor(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(15)) }
        return condition()
    }

    private static func delivered() -> [String] {
        guard let deliveryLog, let text = try? String(contentsOf: deliveryLog, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map(String.init)
    }

    static func run(model: AppModel, output: URL) async {
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try? await Task.sleep(for: .seconds(1.5))
        var report: [String: Any] = ["scenario": scenario, "hotkey": model.notes.shortcut.label, "stored": UserDefaults.standard.data(forKey: "shortcut.writtenNote").flatMap { String(data: $0, encoding: .utf8) } ?? "", "hotkeyState": String(describing: model.notes.hotkeyState), "screenRecording": NoteShooter.canCapture, "focusAtStart": focus()]
        let drill = Drill(model: model, output: output)
        switch scenario {
        case "flow":
            var runs: [[String: Any]] = []
            for scheme in schemes {
                NSApp.appearance = NSAppearance(named: scheme == "light" ? .aqua : .darkAqua)
                for app in apps {
                    runs.append(await drill.flow(app: app, scheme: scheme))
                }
            }
            report["runs"] = runs
            report["oneLine"] = await drill.oneLine()
            report["fixNow"] = await drill.fixNow()
            report["proof"] = await drill.proof()
        case "draft":
            report["draft"] = await drill.draft()
        case "burst":
            report["burst"] = await drill.burst()
        case "basket":
            report["basket"] = await drill.basket()
        case "probe":
            report["probe"] = await drill.probe()
        case "crash":
            report["crash"] = await drill.crashAfterTyping(output: output, report: report)
        case "relaunch":
            report["relaunch"] = await drill.relaunch()
        case "conflict":
            report["conflict"] = await drill.conflict()
        case "keys":
            report["keys"] = await drill.keys()
        case "sizes":
            report["sizes"] = await drill.sizes()
        case "card":
            report["card"] = await drill.cardLayouts()
        default:
            report["error"] = "unknown scenario"
        }
        report["events"] = events
        report["focusAtEnd"] = focus()
        write(report, to: output.appendingPathComponent("note-\(scenario).json"))
        NSApp.terminate(nil)
    }

    static func write(_ report: [String: Any], to url: URL) {
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url)
        }
    }

    static func focus() -> [String: Any] {
        let front = NSWorkspace.shared.frontmostApplication
        var row: [String: Any] = ["frontmost": front?.bundleIdentifier ?? "", "scoutActive": NSApp.isActive]
        if let pid = front?.processIdentifier, let window = AXElement.application(pid).child(kAXFocusedWindowAttribute) {
            row["focusedWindow"] = window.title ?? ""
        }
        return row
    }

    static func post(_ shortcut: KeyShortcut) {
        let all: [(NSEvent.ModifierFlags, CGEventFlags, CGKeyCode)] = [(.control, .maskControl, 59), (.option, .maskAlternate, 58), (.shift, .maskShift, 56), (.command, .maskCommand, 55)]
        let held = all.filter { shortcut.modifierFlags.contains($0.0) }
        let source = CGEventSource(stateID: .hidSystemState)
        var flags: CGEventFlags = []
        for modifier in held {
            flags.insert(modifier.1)
            let event = CGEvent(keyboardEventSource: source, virtualKey: modifier.2, keyDown: true)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(shortcut.keyCode), keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
        for modifier in held.reversed() {
            flags.remove(modifier.1)
            let event = CGEvent(keyboardEventSource: source, virtualKey: modifier.2, keyDown: false)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    static func releaseModifiers() {
        let source = CGEventSource(stateID: .hidSystemState)
        for code: CGKeyCode in [55, 56, 58, 59, 54, 60, 61, 62] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
            event?.flags = []
            event?.post(tap: .cghidEventTap)
        }
    }

    static var heldModifiers: [String] {
        let flags = CGEventSource.flagsState(.combinedSessionState)
        return [(CGEventFlags.maskCommand, "⌘"), (.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧")].filter { flags.contains($0.0) }.map(\.1)
    }

    static func window(of app: String) -> NoteWindow? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in windows {
            guard (info[kCGWindowOwnerName as String] as? String)?.lowercased() == app.lowercased(),
                  (info[kCGWindowLayer as String] as? Int ?? 0) == 0,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width > 200, rect.height > 150
            else { continue }
            return NoteWindow(id: number, frame: rect, pid: pid, owner: app, title: info[kCGWindowName as String] as? String)
        }
        return nil
    }

    private struct Drill {
        var model: AppModel
        var output: URL

        var notes: WrittenFeedback { model.notes }
        var picker: TargetPickerController { model.picker }

        func type(_ text: String) async {
            let pid = ProcessInfo.processInfo.processIdentifier
            for character in text {
                let units = Array(String(character).utf16)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down)
                    event?.flags = []
                    units.withUnsafeBufferPointer { event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress) }
                    event?.postToPid(pid)
                }
                try? await Task.sleep(for: NoteDrill.keyDelay)
            }
        }

        func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) async {
            let pid = ProcessInfo.processInfo.processIdentifier
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
                event?.flags = flags
                event?.postToPid(pid)
            }
            try? await Task.sleep(for: .milliseconds(60))
        }

        func shotCard(_ name: String) {
            try? notes.card.snapshot()?.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("card-\(name).png"))
        }

        func shotPicker(_ name: String) {
            try? picker.snapshot()?.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("picker-\(name).png"))
        }

        func shotDisplay(_ name: String) async {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return }
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
            let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            guard let display = content.displays.first(where: { $0.displayID == number }) ?? content.displays.first else { return }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            let scale = Double(filter.pointPixelScale)
            config.width = Int(Double(display.width) * scale)
            config.height = Int(Double(display.height) * scale)
            config.showsCursor = true
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return }
            _ = await NoteShooter.writePNG(NoteImage(image: image), to: output.appendingPathComponent("screen-\(name).png"))
        }

        func renderMenu(_ name: String, scheme: ColorScheme = .dark) {
            PanelGallery.render(MenuBarPanel().environment(model), scheme: scheme, to: output.appendingPathComponent("menu-\(name).png"))
        }

        func renderSettings(_ name: String, scheme: ColorScheme = .dark) {
            PanelGallery.render(SettingsSection(title: "Notes") { NoteShortcutRow() }.padding(20).frame(width: 620).background(Palette.canvas).environment(model), scheme: scheme, to: output.appendingPathComponent("settings-\(name).png"))
        }

        func pasteImage() -> Bool {
            let board = NSPasteboard(name: NSPasteboard.Name("com.trmdy.scout.note-drill"))
            board.clearContents()
            let image = NSImage(size: CGSize(width: 320, height: 180), flipped: false) { rect in
                NSColor.systemTeal.setFill()
                rect.fill()
                let text = NSAttributedString(string: "Pasted mock", attributes: [.font: NSFont.boldSystemFont(ofSize: 28), .foregroundColor: NSColor.white])
                text.draw(at: CGPoint(x: 24, y: 72))
                return true
            }
            board.writeObjects([image])
            return notes.pasteImages(from: board)
        }

        func open() async -> Bool {
            notes.simulateHotkey()
            return await NoteDrill.waitFor(2) { notes.aim.isActive || notes.card.isOpen }
        }

        func pick() async {
            guard let index = picker.model.filtered.firstIndex(where: { $0.title.lowercased().contains(NoteDrill.target) }) else { return }
            var presses = 0
            while picker.model.selection != index, presses < 20 {
                picker.post(.down)
                presses += 1
                try? await Task.sleep(for: .milliseconds(40))
            }
        }

        func sendThroughPicker(_ name: String) async -> [String: Any] {
            let before = NoteDrill.delivered().count
            _ = await NoteDrill.waitFor(3) { picker.isOpen && picker.model.source != .loading }
            try? await Task.sleep(for: .milliseconds(150))
            await pick()
            shotPicker("\(name)-open")
            await key(36)
            _ = await NoteDrill.waitFor(1) { picker.model.pending != nil }
            let intent = picker.model.pending?.intent.rawValue ?? ""
            shotPicker("\(name)-undo")
            await key(36)
            let confirmed = await NoteDrill.waitFor(10) { picker.model.confirmation != nil || picker.model.problem != nil }
            shotPicker("\(name)-sent")
            _ = await NoteDrill.waitFor(3) { notes.lastTimings["hotkeyToSent"] != nil }
            let lines = Array(NoteDrill.delivered().dropFirst(before))
            var row: [String: Any] = ["intent": intent, "confirmed": confirmed, "confirmation": picker.model.confirmation ?? picker.model.problem ?? "", "problem": picker.model.problem ?? "", "timings": notes.lastTimings, "deliveries": lines]
            if let payloads = NoteDrill.payloads, let newest = ((try? FileManager.default.contentsOfDirectory(atPath: payloads.path)) ?? []).filter({ $0.hasSuffix(".json") }).sorted().last {
                row["payload"] = payloads.appendingPathComponent(newest).path
            }
            try? await Task.sleep(for: .milliseconds(1600))
            return row
        }

        func flow(app: String, scheme: String) async -> [String: Any] {
            var row: [String: Any] = ["app": app, "scheme": scheme, "focusBefore": NoteDrill.focus()]
            guard let window = NoteDrill.window(of: app) else {
                note("no visible \(app) window")
                row["skipped"] = "no visible window"
                return row
            }
            row["window"] = [window.frame.minX, window.frame.minY, window.frame.width, window.frame.height]
            let name = "\(scheme)-\(app.lowercased())"
            guard await open(), notes.aim.isActive else {
                row["error"] = "aim did not open"
                return row
            }
            notes.aim.mode = .element
            try? await Task.sleep(for: .milliseconds(350))
            await shotDisplay("\(name)-1-aim")
            let point = CGPoint(x: window.frame.midX, y: window.frame.minY + min(window.frame.height * 0.4, 260))
            if NoteDrill.occluded {
                if let element = NoteAim.chain(at: point, inside: window, inWindowApp: true).first {
                    notes.aim.finish(.element(element, window: window))
                } else {
                    notes.aim.finish(.window(window))
                }
            } else {
                notes.aim.press(at: point)
                notes.aim.released(at: point)
            }
            _ = await NoteDrill.waitFor(6) { notes.card.isOpen && !notes.capturing && !notes.captures.isEmpty }
            if NoteDrill.occluded {
                notes.simulateHotkey()
                _ = await NoteDrill.waitFor(2) { notes.aim.isActive }
                notes.aim.mode = .window
                notes.aim.finish(.window(window))
                _ = await NoteDrill.waitFor(6) { notes.card.isOpen && !notes.capturing && notes.captures.count >= 2 }
            }
            row["element"] = notes.captures.last.map { ["title": $0.title, "kind": $0.kind.rawValue, "place": $0.place?.summary ?? ""] } ?? [:]
            row["problemAfterElement"] = notes.problem?.message ?? ""
            shotCard("\(name)-2-element")
            notes.simulateHotkey()
            _ = await NoteDrill.waitFor(2) { notes.aim.isActive }
            notes.aim.mode = .region
            try? await Task.sleep(for: .milliseconds(250))
            await shotDisplay("\(name)-3-region-mode")
            let start = CGPoint(x: window.frame.minX + 40, y: window.frame.minY + 60)
            let end = CGPoint(x: window.frame.minX + min(window.frame.width - 40, 420), y: window.frame.minY + min(window.frame.height - 40, 240))
            notes.aim.press(at: start)
            notes.aim.dragged(to: CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2))
            await shotDisplay("\(name)-3b-dragging")
            notes.aim.dragged(to: end)
            notes.aim.released(at: end)
            _ = await NoteDrill.waitFor(6) { notes.card.isOpen && !notes.capturing && notes.captures.count >= 2 }
            row["pasted"] = pasteImage()
            _ = await NoteDrill.waitFor(3) { !notes.capturing && notes.captures.count >= 3 }
            await type("The \(app) toolbar label is cut off")
            try? await Task.sleep(for: .milliseconds(200))
            row["text"] = notes.text
            row["captures"] = notes.captures.map { ["kind": $0.kind.rawValue, "title": $0.title, "window": $0.windowFile != nil] }
            row["card"] = notes.card.windowState
            row["focusWithCard"] = NoteDrill.focus()
            shotCard("\(name)-4-typed")
            await shotDisplay("\(name)-4-typed")
            await key(36)
            row["send"] = await sendThroughPicker(name)
            row["focusAfter"] = NoteDrill.focus()
            return row
        }

        func cardLayouts() async -> [String: Any] {
            var rows: [String: Any] = [:]
            let image = output.appendingPathComponent("sample.png")
            let size = CGSize(width: 320, height: 200)
            let picture = NSImage(size: size, flipped: false) { rect in
                NSColor.systemGray.setFill()
                rect.fill()
                NSColor.white.setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 60, dy: 60), xRadius: 8, yRadius: 8).fill()
                return true
            }
            if let tiff = picture.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) { try? png.write(to: image) }
            for scheme in NoteDrill.schemes {
                NSApp.appearance = NSAppearance(named: scheme == "light" ? .aqua : .darkAqua)
                for count in [1, 3, 7] {
                    notes.discardDraft()
                    let inputs = (0..<count).map { index in
                        NoteCaptureInput(image: image, label: "Area \(index + 1)", mark: CGRect(x: 200 + index * 90, y: 300, width: 80, height: 50), kind: .region)
                    }
                    notes.compose(inputs, text: count == 7 ? "The spacing between these cards drifts on narrow windows and the last one wraps under the toolbar" : nil)
                    try? await Task.sleep(for: .milliseconds(700))
                    shotCard("\(scheme)-\(count)")
                    rows["\(scheme)-\(count)"] = ["captures": notes.captures.count, "card": notes.card.windowState]
                }
                notes.discardDraft()
            }
            return rows
        }

        func oneLine() async -> [String: Any] {
            var runs: [[String: Any]] = []
            for attempt in 1...3 {
                guard await open() else { break }
                if notes.aim.isActive { await key(49) }
                _ = await NoteDrill.waitFor(2) { notes.card.isOpen && notes.card.isKey }
                await type("Rename Save to Done")
                await key(36)
                var row = await sendThroughPicker("one-line-\(attempt)")
                row["attempt"] = attempt
                runs.append(row)
            }
            let totals = runs.compactMap { ($0["timings"] as? [String: Double])?["hotkeyToSent"] }
            return ["runs": runs, "hotkeyToSentMs": totals, "maxMs": totals.max() ?? -1, "underFiveSeconds": !totals.isEmpty && totals.allSatisfy { $0 < 5000 }]
        }

        func fixNow() async -> [String: Any] {
            guard await open() else { return ["error": "did not open"] }
            if notes.aim.isActive { await key(49) }
            _ = await NoteDrill.waitFor(2) { notes.card.isOpen }
            await type("Crash on launch, fix now please")
            await key(36, .maskCommand)
            var row = await sendThroughPicker("fix-now")
            row["askedIntent"] = picker.model.askedIntent.rawValue
            return row
        }

        func proof() async -> [String: Any] {
            var place = NotePlace(app: "Apiary", bundleID: "com.honeybee.apiary", windowTitle: "Apiary · Honeybee · Scout · Written feedback mode")
            NoteShooter.readApiaryTitle(into: &place)
            let answer = await model.apiary.pointAt(Point(x: 400, y: 300), reason: "note", retry: true)
            if let stack = answer?.stack { NoteShooter.apply(stack: stack, to: &place) }
            let image = NSImage(size: CGSize(width: 360, height: 120), flipped: false) { rect in
                NSColor.windowBackgroundColor.setFill()
                rect.fill()
                NSAttributedString(string: "Accept", attributes: [.font: NSFont.boldSystemFont(ofSize: 30), .foregroundColor: NSColor.labelColor]).draw(at: CGPoint(x: 120, y: 42))
                return true
            }
            let url = output.appendingPathComponent("proof-mock.png")
            if let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) { try? rep.representation(using: .png, properties: [:])?.write(to: url) }
            notes.compose([NoteCaptureInput(image: url, label: "Button “Accept”", mark: CGRect(x: 400, y: 280, width: 120, height: 40), kind: .element)], place: place)
            _ = await NoteDrill.waitFor(2) { notes.card.isOpen }
            await type("Accept should say what lands")
            shotCard("proof")
            var row: [String: Any] = ["bridgeHit": answer?.hit ?? false, "place": ["proof": place.proofID ?? "", "proofTitle": place.proofTitle ?? "", "project": place.projectID ?? "", "projectTitle": place.projectTitle ?? "", "workspace": place.workspace ?? "", "product": place.product ?? ""], "proofLine": notes.proofLine ?? ""]
            await key(36)
            row["send"] = await sendThroughPicker("proof")
            return row
        }

        func probe() async -> [String: Any] {
            final class Seen: @unchecked Sendable { var rows: [[String: Any]] = [] }
            let seen = Seen()
            let card = notes.card
            let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { event in
                var row: [String: Any] = ["type": event.type == .keyDown ? "down" : event.type == .keyUp ? "up" : "flags", "code": Int(event.keyCode), "flags": Int(event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue), "window": event.windowNumber, "cardKey": card.isKey]
                if event.type != .flagsChanged {
                    row["chars"] = event.characters ?? ""
                    row["plain"] = event.charactersIgnoringModifiers ?? ""
                }
                seen.rows.append(row)
                return event
            }
            defer { if let monitor { NSEvent.removeMonitor(monitor) } }
            guard await open() else { return ["error": "did not open"] }
            if notes.aim.isActive { await key(49) }
            _ = await NoteDrill.waitFor(2) { notes.card.isOpen }
            try? await Task.sleep(for: .milliseconds(300))
            var steps: [[String: Any]] = []
            for character in "Draft fbFB xyz" {
                let before = seen.rows.count
                await type(String(character))
                try? await Task.sleep(for: .milliseconds(80))
                steps.append(["char": String(character), "text": notes.text, "events": Array(seen.rows[before...]), "responder": notes.card.windowState["firstResponder"] ?? ""])
            }
            let row: [String: Any] = ["final": notes.text, "steps": steps, "cardWindow": notes.card.windowState]
            notes.discardDraft()
            return row
        }

        func basket() async -> [String: Any] {
            var row: [String: Any] = ["isOn": model.basket.isOn, "countBefore": model.basket.count, "focusBefore": NoteDrill.focus()]
            guard await open() else { return ["error": "did not open"] }
            if let window = NoteDrill.window(of: NoteDrill.apps.first ?? "Safari") {
                notes.aim.mode = .window
                notes.aim.finish(.window(window))
            } else if notes.aim.isActive {
                await key(49)
            }
            _ = await NoteDrill.waitFor(6) { notes.card.isOpen && !notes.capturing }
            await type("Basket note: tighten the checkout spacing")
            shotCard("basket-typed")
            let deliveries = NoteDrill.delivered().count
            await key(36)
            _ = await NoteDrill.waitFor(3) { model.basket.count > (row["countBefore"] as? Int ?? 0) }
            try? await Task.sleep(for: .milliseconds(400))
            await shotDisplay("basket-dropped")
            row["countAfter"] = model.basket.count
            row["pickerOpened"] = picker.isOpen
            row["cardOpen"] = notes.card.isOpen
            row["deliveriesDuring"] = NoteDrill.delivered().count - deliveries
            row["draftsLeft"] = NoteStore.loadAll().count
            if let item = model.basket.items.last {
                row["item"] = ["id": item.id, "source": item.context.source.rawValue, "kind": item.capture.kind.rawValue, "typed": item.capture.typed ?? "", "media": item.capture.media.map { [$0.kind.rawValue, URL(fileURLWithPath: $0.path).lastPathComponent] }]
            }
            row["focusAfter"] = NoteDrill.focus()
            renderMenu("basket")
            return row
        }

        func burst() async -> [String: Any] {
            let expected = "Draft text typed the moment the card opens, every key counts"
            var rounds: [[String: Any]] = []
            for round in 1...6 {
                guard await open() else { break }
                if notes.aim.isActive { await key(49) }
                _ = await NoteDrill.waitFor(2) { notes.card.isOpen }
                await type(expected)
                try? await Task.sleep(for: .milliseconds(150))
                rounds.append(["round": round, "match": notes.text == expected, "text": notes.text, "selection": notes.card.selection])
                notes.discardDraft()
                _ = await NoteDrill.waitFor(2) { !notes.card.isOpen }
                try? await Task.sleep(for: .milliseconds(200))
            }
            return ["rounds": rounds, "allMatch": rounds.allSatisfy { $0["match"] as? Bool == true }, "keyMs": Int(NoteDrill.argument("note-key-ms") ?? "") ?? 45]
        }

        func draft() async -> [String: Any] {
            var row: [String: Any] = ["focusBefore": NoteDrill.focus()]
            guard await open() else { return ["error": "did not open"] }
            if notes.aim.isActive { await key(49) }
            _ = await NoteDrill.waitFor(2) { notes.card.isOpen }
            await type("Draft survives esc and relaunch")
            shotCard("draft-1-typed")
            await key(53)
            _ = await NoteDrill.waitFor(2) { !notes.card.isOpen }
            row["afterEsc"] = ["cardOpen": notes.card.isOpen, "focus": NoteDrill.focus(), "stored": NoteStore.loadAll().map { ["id": $0.id, "text": $0.text] }]
            renderMenu("draft-waiting")
            _ = await open()
            _ = await NoteDrill.waitFor(2) { notes.card.isOpen }
            try? await Task.sleep(for: .milliseconds(250))
            row["reopened"] = ["text": notes.text, "cardOpen": notes.card.isOpen, "aim": notes.aim.isActive, "selection": notes.card.selection]
            shotCard("draft-2-reopened")
            await key(53)
            _ = await NoteDrill.waitFor(2) { !notes.card.isOpen }
            row["focusAfter"] = NoteDrill.focus()
            return row
        }

        func crashAfterTyping(output: URL, report: [String: Any]) async -> [String: Any] {
            guard await open() else { return ["error": "did not open"] }
            if notes.aim.isActive { await key(49) }
            _ = await NoteDrill.waitFor(2) { notes.card.isOpen }
            await type("Typed right before a crash")
            shotCard("crash-1-typed")
            var final = report
            final["typed"] = notes.text
            final["stored"] = NoteStore.loadAll().map { ["id": $0.id, "text": $0.text] }
            final["events"] = NoteDrill.events
            NoteDrill.write(final, to: output.appendingPathComponent("note-crash.json"))
            kill(getpid(), SIGKILL)
            return [:]
        }

        func relaunch() async -> [String: Any] {
            var row: [String: Any] = ["waitingDraft": notes.waitingDraft?.text ?? "", "stored": NoteStore.loadAll().map { ["id": $0.id, "text": $0.text, "sending": $0.sending ?? ""] }]
            renderMenu("relaunch-draft")
            guard await open() else { return row }
            _ = await NoteDrill.waitFor(2) { notes.card.isOpen }
            try? await Task.sleep(for: .milliseconds(250))
            row["reopened"] = notes.text
            row["selection"] = notes.card.selection
            shotCard("relaunch-reopened")
            await key(53)
            return row
        }

        func sizes() async -> [String: Any] {
            guard ScoutDataRoot.current.reason == "override", NoteStore.loadAll().isEmpty, notes.waitingDraft == nil else {
                return ["error": "refusing: the sizes drill needs a fresh --data-root with no drafts"]
            }
            let original = model.preferences.uiSize
            var rows: [[String: Any]] = []
            func check(_ row: inout [String: Any], scale: CGFloat) {
                guard notes.card.isOpen, let frame = notes.card.frame else {
                    row["fits"] = false
                    row["why"] = "the card didn't open"
                    return
                }
                let visible = NSScreen.screens.first { $0.frame.intersects(frame) }?.visibleFrame ?? .zero
                let needed = notes.card.contentSize
                row["panel"] = [Int(frame.minX), Int(frame.minY), Int(frame.width), Int(frame.height)]
                row["content"] = [Int(needed.width.rounded()), Int(needed.height.rounded())]
                row["expectedWidth"] = Int(NoteCardController.width * scale)
                row["onScreen"] = visible.contains(frame)
                row["fits"] = abs(frame.width - NoteCardController.width * scale) < 1.5 && needed.width <= frame.width + 1 && needed.height <= frame.height + 1 && visible.contains(frame)
            }
            for scheme in NoteDrill.schemes {
                NSApp.appearance = NSAppearance(named: scheme == "light" ? .aqua : .darkAqua)
                for size in UISize.allCases {
                    model.preferences.uiSize = size
                    try? await Task.sleep(for: .milliseconds(150))
                    notes.openCard()
                    _ = await NoteDrill.waitFor(2) { notes.card.isOpen }
                    notes.text = "The checkout total should line up with the item prices above it, and the pay button needs more room on narrow windows."
                    try? await Task.sleep(for: .milliseconds(400))
                    var row: [String: Any] = ["scheme": scheme, "size": size.rawValue, "scale": size.scale]
                    check(&row, scale: size.scale)
                    if let image = notes.card.render() {
                        try? image.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("card-size-\(scheme)-\(size.rawValue).png"))
                    }
                    rows.append(row)
                    notes.close()
                    _ = await NoteDrill.waitFor(2) { !notes.card.isOpen }
                }
            }
            var live: [[String: Any]] = []
            model.preferences.uiSize = .small
            notes.openCard()
            _ = await NoteDrill.waitFor(2) { notes.card.isOpen }
            notes.text = "Grow me while I'm open."
            try? await Task.sleep(for: .milliseconds(300))
            if let corner = NSScreen.main?.visibleFrame, let frame = notes.card.frame {
                notes.card.moveTopLeft(to: CGPoint(x: corner.maxX - frame.width - 10, y: corner.minY + frame.height + 10))
            }
            for size in [UISize.small, .extraLarge] {
                model.preferences.uiSize = size
                try? await Task.sleep(for: .milliseconds(500))
                var row: [String: Any] = ["size": size.rawValue, "whileOpen": true]
                check(&row, scale: size.scale)
                live.append(row)
            }
            if let image = notes.card.render() {
                try? image.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("card-size-live-extraLarge.png"))
            }
            notes.close()
            model.preferences.uiSize = original
            notes.discardDraft()
            return ["rows": rows, "live": live]
        }

        func keys() async -> [String: Any] {
            var runs: [[String: Any]] = []
            for scheme in NoteDrill.schemes {
                NSApp.appearance = NSAppearance(named: scheme == "light" ? .aqua : .darkAqua)
                let colors: ColorScheme = scheme == "light" ? .light : .dark
                var row: [String: Any] = ["scheme": scheme, "focusBefore": NoteDrill.focus()]
                let before = GlobalHotkey.lastPressTime
                var retired: [[String: Any]] = []
                for old in [KeyShortcut.previousWrittenMode, .retiredWrittenMode] where old != notes.shortcut {
                    NoteDrill.post(old)
                    try? await Task.sleep(for: .milliseconds(1500))
                    retired.append(["pressed": old.label, "firedHotkey": GlobalHotkey.lastPressTime != before, "openedNote": notes.aim.isActive || notes.card.isOpen])
                }
                row["retired"] = retired
                NoteDrill.post(notes.shortcut)
                let opened = await NoteDrill.waitFor(3) { notes.aim.isActive || notes.card.isOpen }
                row["pressed"] = notes.shortcut.label
                row["firedHotkey"] = GlobalHotkey.lastPressTime != before
                row["opened"] = opened
                guard opened else {
                    runs.append(row)
                    continue
                }
                if notes.aim.isActive {
                    await shotDisplay("keys-\(scheme)-aim")
                    await key(49)
                }
                _ = await NoteDrill.waitFor(2) { notes.card.isOpen }
                await type("Sent with \(notes.shortcut.label) in \(scheme)")
                try? await Task.sleep(for: .milliseconds(200))
                row["text"] = notes.text
                shotCard("keys-\(scheme)")
                renderMenu("keys-\(scheme)", scheme: colors)
                renderSettings("keys-\(scheme)", scheme: colors)
                await key(36)
                row["send"] = await sendThroughPicker("keys-\(scheme)")
                row["focusAfter"] = NoteDrill.focus()
                runs.append(row)
            }
            NoteDrill.releaseModifiers()
            try? await Task.sleep(for: .milliseconds(200))
            return ["runs": runs, "heldModifiersAfter": NoteDrill.heldModifiers]
        }

        func conflict() async -> [String: Any] {
            var row: [String: Any] = ["stateAtLaunch": String(describing: notes.hotkeyState), "taken": notes.isShortcutTaken]
            renderMenu("conflict-dark", scheme: .dark)
            renderMenu("conflict-light", scheme: .light)
            renderSettings("conflict-dark", scheme: .dark)
            renderSettings("conflict-light", scheme: .light)
            notes.simulateHotkey()
            _ = await NoteDrill.waitFor(2) { notes.aim.isActive || notes.card.isOpen }
            row["cardProblem"] = notes.problem?.message ?? ""
            if notes.aim.isActive { await key(49) }
            _ = await NoteDrill.waitFor(2) { notes.card.isOpen }
            shotCard("conflict")
            await key(53)
            let freed = await NoteDrill.waitFor(Double(NoteDrill.argument("note-conflict-wait") ?? "") ?? 50) { !notes.isShortcutTaken }
            row["freedLater"] = freed
            row["stateAtEnd"] = String(describing: notes.hotkeyState)
            renderMenu("conflict-freed", scheme: .dark)
            let remapped = notes.updateShortcut(KeyShortcut(keyCode: UInt32(kVK_ANSI_X), carbonModifiers: UInt32(cmdKey | optionKey | shiftKey), key: "X"))
            row["remapMessage"] = remapped ?? ""
            row["remappedTo"] = notes.shortcut.label
            row["remappedState"] = String(describing: notes.hotkeyState)
            renderSettings("remapped", scheme: .dark)
            _ = notes.updateShortcut(WrittenFeedback.defaultShortcut)
            return row
        }
    }
}
