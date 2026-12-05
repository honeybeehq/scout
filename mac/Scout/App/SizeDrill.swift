import AppKit
import ScoutCore

enum SizeDrill {
    static var output: URL? {
        guard !ScoutDataRoot.current.isRelease else { return nil }
        let prefix = "--size-drill="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { URL(fileURLWithPath: String($0.dropFirst(prefix.count)), isDirectory: true) }
    }

    private static func waitFor(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    private static func check(_ surface: String, _ scheme: String, _ size: UISize, frame: CGRect?, content: CGSize, expected: CGSize, image: NSBitmapImageRep?, landmarks: [String] = [], to output: URL) -> [String: Any] {
        var row: [String: Any] = ["surface": surface, "scheme": scheme, "size": size.rawValue]
        guard let frame else {
            row["ok"] = false
            row["why"] = "not open"
            return row
        }
        let want = CGSize(width: expected.width * size.scale, height: expected.height * size.scale)
        let visible = NSScreen.screens.first { $0.frame.intersects(frame) }?.visibleFrame ?? .zero
        row["frame"] = [Int(frame.minX), Int(frame.minY), Int(frame.width), Int(frame.height)]
        row["expected"] = [Int(want.width), Int(want.height)]
        row["content"] = [Int(content.width.rounded()), Int(content.height.rounded())]
        let capped = expected.height > 0 && frame.height < want.height - 1.5 && frame.height >= visible.height - 17
        let sized = abs(frame.width - want.width) < 1.5 && (expected.height == 0 || abs(frame.height - want.height) < 1.5 || capped)
        let measured = content.width > 0 && content.height > 0
        let inside = landmarks.map { id -> Bool in
            guard let mark = ScreenProbes.screenFrame(id), mark.width > 0, mark.height > 0 else { return false }
            let interactive = !id.hasSuffix("-text")
            return frame.insetBy(dx: -1, dy: -1).contains(mark) && (!interactive || min(mark.width, mark.height) >= 23.5)
        }
        row["landmarks"] = Dictionary(uniqueKeysWithValues: zip(landmarks, inside))
        let fits = (measured ? content.width <= frame.width + 1 && content.height <= frame.height + 1 : true) && inside.allSatisfy { $0 } && (measured || !landmarks.isEmpty)
        let onScreen = visible.insetBy(dx: -1, dy: -1).contains(frame)
        var saved = false
        if let image, let png = image.representation(using: .png, properties: [:]) {
            saved = (try? png.write(to: output.appendingPathComponent("size-\(surface)-\(scheme)-\(size.rawValue).png"))) != nil
        }
        row["contentMeasured"] = measured
        row["cappedToScreen"] = capped
        row["screenshot"] = saved
        row["ok"] = sized && fits && onScreen && saved
        if !sized { row["why"] = "size" } else if !fits { row["why"] = "clipped" } else if !onScreen { row["why"] = "off screen" } else if !saved { row["why"] = "no screenshot" }
        return row
    }

    static func run(model: AppModel, output: URL) async {
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try? await Task.sleep(for: .seconds(1.5))
        guard ScoutDataRoot.current.reason == "override", !FileManager.default.fileExists(atPath: Basket.file.path), NoteStore.loadAll().isEmpty else {
            if let data = try? JSONSerialization.data(withJSONObject: ["error": "refusing: needs a fresh --data-root"]) { try? data.write(to: output.appendingPathComponent("size-drill.json")) }
            NSApp.terminate(nil)
            return
        }
        let defaults = UserDefaults.standard
        let keys = ["appearance.uiSize", Basket.collectingKey, "basket.quietMinutes"]
        let domain = Bundle.main.bundleIdentifier.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
        let stored = Dictionary(uniqueKeysWithValues: keys.map { ($0, domain[$0]) })
        model.preferences.basketQuietMinutes = 0
        model.basket.isOn = false
        let notes = model.notes
        let picker = model.picker
        let basket = model.basketPanel
        var rows: [[String: Any]] = []
        let formatter = ISO8601DateFormatter()
        for index in 1...3 {
            let capture = ScoutEnvelope.Capture.written(id: "size-drill-\(index)", capturedAt: formatter.string(from: Date()), typed: "Size drill note \(index).", images: [], context: ScoutEnvelope.Context(app: "Apiary", bundleId: "com.honeybee.apiary", url: nil, windowTitle: "Apiary"))
            model.basket.add(captures: [capture], context: BasketContext(source: .written))
        }
        try? await Task.sleep(for: .milliseconds(1800))
        for scheme in ["dark", "light"] {
            NSApp.appearance = NSAppearance(named: scheme == "light" ? .aqua : .darkAqua)
            for size in UISize.allCases {
                model.preferences.uiSize = size
                try? await Task.sleep(for: .milliseconds(250))
                notes.openCard()
                _ = await waitFor(2) { notes.card.isOpen }
                notes.text = "The checkout total should line up with the item prices above it."
                try? await Task.sleep(for: .milliseconds(400))
                rows.append(check("note", scheme, size, frame: notes.card.isOpen ? notes.card.frame : nil, content: notes.card.contentSize, expected: CGSize(width: NoteCardController.width, height: 0), image: notes.card.render(), landmarks: ["note", "note-send"], to: output))
                notes.send(immediate: false)
                _ = await waitFor(5) { picker.isOpen && picker.model.source != .loading }
                try? await Task.sleep(for: .milliseconds(400))
                rows.append(check("picker", scheme, size, frame: picker.isOpen && picker.model.source != .loading ? picker.frame : nil, content: picker.contentFit, expected: TargetPickerController.size, image: picker.render(), landmarks: ["picker", "picker-send"], to: output))
                picker.model.onDismiss?()
                _ = await waitFor(3) { !picker.isOpen }
                notes.close()
                _ = await waitFor(2) { !notes.card.isOpen }
                model.openBasket()
                _ = await waitFor(10) { basket.isOpen && basket.model.phase == .ready }
                try? await Task.sleep(for: .milliseconds(300))
                rows.append(check("basket", scheme, size, frame: basket.model.phase == .ready ? basket.frame : nil, content: basket.contentFit, expected: CGSize(width: 460, height: 580), image: basket.render(), landmarks: ["basket", "basket-send"], to: output))
                basket.close()
                basket.model.hide()
                _ = await waitFor(3) { !basket.isOpen }
                model.toggleDogfood()
                _ = await waitFor(2) { model.noticePanel.isOpen }
                try? await Task.sleep(for: .milliseconds(200))
                rows.append(check("notice", scheme, size, frame: model.noticePanel.frame, content: model.noticePanel.contentFit, expected: CGSize(width: 480, height: 52), image: model.noticePanel.render(), landmarks: ["basket-notice-text"], to: output))
                model.noticePanel.close()
                model.toggleDogfood()
                _ = await waitFor(4) { !model.noticePanel.isOpen }
                model.noticePanel.close()
                _ = await waitFor(4) { !model.noticePanel.isOpen }
            }
        }
        var live: [[String: Any]] = []
        NSApp.appearance = NSAppearance(named: .darkAqua)
        model.preferences.uiSize = .small
        try? await Task.sleep(for: .milliseconds(250))
        notes.openCard()
        _ = await waitFor(2) { notes.card.isOpen }
        notes.send(immediate: false)
        _ = await waitFor(5) { picker.isOpen && picker.model.source != .loading }
        model.preferences.uiSize = .extraLarge
        try? await Task.sleep(for: .milliseconds(600))
        live.append(check("picker-live", "dark", .extraLarge, frame: picker.isOpen && picker.model.source != .loading ? picker.frame : nil, content: picker.contentFit, expected: TargetPickerController.size, image: picker.render(), landmarks: ["picker", "picker-send"], to: output))
        picker.model.onDismiss?()
        _ = await waitFor(3) { !picker.isOpen }
        notes.close()
        model.preferences.uiSize = .small
        model.openBasket()
        _ = await waitFor(10) { basket.isOpen && basket.model.phase == .ready }
        model.preferences.uiSize = .extraLarge
        try? await Task.sleep(for: .milliseconds(600))
        live.append(check("basket-live", "dark", .extraLarge, frame: basket.model.phase == .ready ? basket.frame : nil, content: basket.contentFit, expected: CGSize(width: 460, height: 580), image: basket.render(), landmarks: ["basket", "basket-send"], to: output))
        basket.close()
        basket.model.hide()
        model.basket.remove(Set(model.basket.items.map(\.id)))
        notes.discardDraft()
        for (key, value) in stored {
            if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        let report: [String: Any] = ["rows": rows, "live": live, "heldModifiersAfter": NoteDrill.heldModifiers]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: output.appendingPathComponent("size-drill.json"))
        }
        NSApp.terminate(nil)
    }
}
