import AppKit
import Carbon.HIToolbox
import ScoutCore

enum CloseDrill {
    static var output: URL? {
        guard !ScoutDataRoot.current.isRelease else { return nil }
        let prefix = "--close-drill="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { URL(fileURLWithPath: String($0.dropFirst(prefix.count)), isDirectory: true) }
    }

    private static func waitFor(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
    }

    private static var frontmost: String { NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "" }

    private static func target(_ probe: String) -> (point: CGPoint, diagnosis: [String: Any], clear: Bool)? {
        guard let frame = ScreenProbes.screenFrame(probe), let window = ScreenProbes.view(probe)?.window else { return nil }
        let height = NSScreen.screens.first?.frame.height ?? 0
        let screen = NSPoint(x: frame.midX, y: frame.midY)
        let under = NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0)
        let inWindow = window.convertPoint(fromScreen: screen)
        let hit = window.contentView.flatMap { content in content.hitTest(content.superview?.convert(inWindow, from: nil) ?? inWindow) }.map { String(describing: type(of: $0)) } ?? "none"
        var diagnosis: [String: Any] = ["probeWindow": window.windowNumber, "windowAtPoint": under, "hitView": hit, "key": window.isKeyWindow, "frame": [Int(frame.minX), Int(frame.minY), Int(frame.width), Int(frame.height)]]
        if under != window.windowNumber {
            diagnosis["coveredBy"] = NSApp.windows.first { $0.windowNumber == under }.map { "\(type(of: $0)) alpha \($0.alphaValue) level \($0.level.rawValue)" } ?? "another app's window"
        }
        return (CGPoint(x: frame.midX, y: height - frame.midY), diagnosis, under == window.windowNumber)
    }

    private static func moveClear(_ probe: String) {
        guard let window = ScreenProbes.view(probe)?.window, let visible = window.screen?.visibleFrame else { return }
        window.setFrameOrigin(NSPoint(x: visible.minX + 40, y: visible.maxY - 10 - window.frame.height))
    }

    private static func click(_ probe: String) async -> [String: Any] {
        guard let first = target(probe) else { return ["found": false, "probe": ScreenProbes.state(probe)] }
        let source = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: first.point, mouseButton: .left)?.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(250))
        guard let now = target(probe) else {
            return ["found": true, "clicked": false, "why": "the button went away", "probe": ScreenProbes.state(probe)]
        }
        guard now.clear, now.point == first.point else {
            return ["found": true, "clicked": false, "why": "the button moved or something covers it", "diagnosis": now.diagnosis]
        }
        CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: now.point, mouseButton: .left)?.post(tap: .cghidEventTap)
        try? await Task.sleep(for: .milliseconds(70))
        CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: now.point, mouseButton: .left)?.post(tap: .cghidEventTap)
        return ["found": true, "clicked": true, "at": [Int(now.point.x), Int(now.point.y)], "diagnosis": now.diagnosis]
    }

    private static func shot(_ probe: String, _ name: String, to output: URL) {
        guard let view = ScreenProbes.view(probe)?.window?.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: output.appendingPathComponent("close-\(name).png"))
    }

    static func run(model: AppModel, output: URL) async {
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try? await Task.sleep(for: .seconds(1.5))
        let freshRoot = ScoutDataRoot.current.reason == "override" && !FileManager.default.fileExists(atPath: Basket.file.path) && NoteStore.loadAll().isEmpty
        guard freshRoot, model.basket.items.isEmpty, model.notes.waitingDraft == nil else {
            let report: [String: Any] = ["error": "refusing: the close drill needs a fresh --data-root with an empty basket and no draft"]
            if let data = try? JSONSerialization.data(withJSONObject: report) { try? data.write(to: output.appendingPathComponent("close-drill.json")) }
            NSApp.terminate(nil)
            return
        }
        let notes = model.notes
        let picker = model.picker
        let basket = model.basketPanel
        var steps: [[String: Any]] = []

        func step(_ surface: String, _ scheme: String, via: String, probe: String, open: () async -> Bool, isOpen: @escaping () -> Bool, after: (() -> Bool)? = nil) async {
            let front = frontmost
            let opened = await open()
            try? await Task.sleep(for: .milliseconds(400))
            var row: [String: Any] = ["surface": surface, "scheme": scheme, "via": via, "opened": opened, "frontmostBefore": front]
            guard opened, isOpen() else {
                row["closed"] = false
                row["frontmostAfter"] = frontmost
                row["heldModifiers"] = NoteDrill.heldModifiers
                steps.append(row)
                return
            }
            if via == "click" {
                shot(probe, "\(surface)-\(scheme)", to: output)
                row["click"] = await click(probe)
            } else {
                guard ScreenProbes.view(probe)?.window?.isKeyWindow == true else {
                    row["closed"] = false
                    row["error"] = "the panel wasn't key, so esc wasn't pressed"
                    row["frontmostAfter"] = frontmost
                    row["heldModifiers"] = NoteDrill.heldModifiers
                    steps.append(row)
                    return
                }
                NoteDrill.post(.escape)
            }
            row["closed"] = await waitFor(3) { !isOpen() }
            if let after { row["after"] = await waitFor(3) { after() } }
            row["frontmostAfter"] = frontmost
            row["heldModifiers"] = NoteDrill.heldModifiers
            steps.append(row)
            try? await Task.sleep(for: .milliseconds(400))
        }

        func openNote() async -> Bool {
            notes.openCard()
            return await waitFor(3) { notes.card.isOpen }
        }

        func openPicker() async -> Bool {
            if !notes.card.isOpen { _ = await openNote() }
            notes.text = "Close drill: the picker needs a visible way out."
            notes.send(immediate: false)
            return await waitFor(5) { picker.isOpen && picker.model.source != .loading }
        }

        func fillBasket() {
            guard model.basket.items.isEmpty else { return }
            let formatter = ISO8601DateFormatter()
            for index in 1...3 {
                let capture = ScoutEnvelope.Capture.written(id: "close-drill-\(index)", capturedAt: formatter.string(from: Date()), typed: "Close drill note \(index).", images: [], context: ScoutEnvelope.Context(app: "Apiary", bundleId: "com.honeybee.apiary", url: nil, windowTitle: "Apiary"))
                model.basket.add(captures: [capture], context: BasketContext(source: .written))
            }
        }

        func openBasket() async -> Bool {
            fillBasket()
            try? await Task.sleep(for: .milliseconds(1700))
            model.openBasket()
            return await waitFor(10) { basket.isOpen && basket.model.phase == .ready }
        }

        for scheme in ["dark", "light"] {
            NSApp.appearance = NSAppearance(named: scheme == "light" ? .aqua : .darkAqua)
            for via in ["click", "esc"] {
                await step("note", scheme, via: via, probe: "note", open: openNote, isOpen: { notes.card.isOpen })
                await step("picker", scheme, via: via, probe: "picker", open: openPicker, isOpen: { picker.isOpen }, after: { notes.card.isOpen })
                await step("note-after-picker", scheme, via: via, probe: "note", open: { notes.card.isOpen }, isOpen: { notes.card.isOpen })
                await step("basket", scheme, via: via, probe: "basket", open: openBasket, isOpen: { basket.isOpen })
            }
        }
        var empties: [[String: Any]] = []
        let emptied = Basket.emptiedFolder()
        func copies() -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: emptied.path)) ?? []).filter { $0.hasSuffix(".json") }.count }
        var noticeText: String {
            if case .notice(let text, _, _, _) = model.noticePanel.model.phase, model.noticePanel.isOpen { return text }
            return ""
        }
        for scheme in ["dark", "light"] {
            NSApp.appearance = NSAppearance(named: scheme == "light" ? .aqua : .darkAqua)
            model.basket.remove(Set(model.basket.items.map(\.id)))
            let formatter = ISO8601DateFormatter()
            for index in 1...4 {
                let capture = ScoutEnvelope.Capture.written(id: "empty-\(scheme)-\(index)", capturedAt: formatter.string(from: Date()), typed: "Empty drill note \(index).", images: [], context: ScoutEnvelope.Context(app: "Apiary", bundleId: "com.honeybee.apiary", url: nil, windowTitle: "Apiary"))
                model.basket.add(captures: [capture], context: BasketContext(source: .written))
            }
            if let first = model.basket.items.first {
                model.basket.mark([BasketSubmission(target: ApiaryTarget(kind: "champion", id: "scout", sessionID: nil, title: "Scout"), batch: "close-drill-\(scheme)", items: [first], reason: .user, intent: .polish)])
            }
            try? await Task.sleep(for: .milliseconds(1700))
            let front = frontmost
            var row: [String: Any] = ["scheme": scheme, "before": model.basket.count, "copiesBefore": copies(), "frontmostBefore": front]
            _ = await openBasket()
            row["reviewOpened"] = basket.isOpen && basket.model.phase == .ready
            shot("basket", "basket-empty-button-\(scheme)", to: output)
            row["reviewKey"] = basket.isKey
            guard basket.isOpen, basket.isKey, basket.model.phase == .ready else {
                row["error"] = "Review & send wasn't open and key, so ⌘⌫ wasn't pressed"
                empties.append(row)
                continue
            }
            if model.preferences.immediateShortcut.isEmptyBasketKey {
                row["chord"] = "skipped: Send now is ⌘⌫, so the Empty button was clicked"
                moveClear("basket-empty")
            row["firstEmptyClick"] = await click("basket-empty")
            } else {
                row["chord"] = "⌘⌫"
                NoteDrill.post(KeyShortcut(keyCode: 51, carbonModifiers: UInt32(cmdKey), key: "⌫"))
            }
            row["afterCommandDelete"] = await waitFor(3) { model.basket.count == 1 } ? 1 : model.basket.count
            _ = await waitFor(2) { !noticeText.isEmpty }
            row["notice"] = noticeText
            row["reviewClosed"] = !basket.isOpen
            row["copiesAfterEmpty"] = copies()
            shot("basket-notice-action", "basket-emptied-\(scheme)", to: output)
            row["undoClick"] = await click("basket-notice-action")
            row["afterUndo"] = await waitFor(3) { model.basket.count == 4 } ? 4 : model.basket.count
            row["copiesAfterUndo"] = copies()
            _ = await waitFor(3) { !model.noticePanel.isOpen }
            _ = await openBasket()
            moveClear("basket-empty")
            row["emptyClick"] = await click("basket-empty")
            row["afterEmptyClick"] = await waitFor(3) { model.basket.count == 1 } ? 1 : model.basket.count
            _ = await waitFor(8) { !model.noticePanel.isOpen }
            row["copiesAfterExpiry"] = copies()
            let menu = NSPanel(contentRect: CGRect(x: 80, y: 80, width: 340, height: 520), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            menu.level = .floating
            menu.contentView = FirstMouseHostingView(rootView: MenuBarPanel().environment(model).frame(width: 340))
            menu.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(500))
            row["menuClick"] = await click("menu-empty")
            menu.orderOut(nil)
            _ = await waitFor(2) { !noticeText.isEmpty }
            row["menuWithOnlyLocked"] = noticeText
            row["afterMenu"] = model.basket.count
            _ = await waitFor(4) { !model.noticePanel.isOpen }
            row["frontmostAfter"] = frontmost
            row["heldModifiers"] = NoteDrill.heldModifiers
            empties.append(row)
        }
        var deletes: [[String: Any]] = []
        func inReview(_ id: String) -> Bool { basket.model.selectable.contains { $0.id == id } }
        func key(_ code: UInt32, _ modifiers: Int = 0, _ label: String) async -> Bool {
            guard basket.isOpen, basket.isKey else { return false }
            NoteDrill.post(KeyShortcut(keyCode: code, carbonModifiers: UInt32(modifiers), key: label))
            return true
        }
        for scheme in ["dark", "light"] {
            NSApp.appearance = NSAppearance(named: scheme == "light" ? .aqua : .darkAqua)
            _ = await waitFor(8) { !model.noticePanel.isOpen }
            model.basket.remove(Set(model.basket.items.map(\.id)))
            let formatter = ISO8601DateFormatter()
            for index in 1...4 {
                let capture = ScoutEnvelope.Capture.written(id: "delete-\(scheme)-\(index)", capturedAt: formatter.string(from: Date()), typed: "Delete drill note \(index).", images: [], context: ScoutEnvelope.Context(app: "Apiary", bundleId: "com.honeybee.apiary", url: nil, windowTitle: "Apiary"))
                model.basket.add(captures: [capture], context: BasketContext(source: .written))
            }
            let lockedID = "delete-\(scheme)-1"
            if let first = model.basket.items.first(where: { $0.id == lockedID }) {
                model.basket.mark([BasketSubmission(target: ApiaryTarget(kind: "champion", id: "scout", sessionID: nil, title: "Scout"), batch: "delete-drill-\(scheme)", items: [first], reason: .user, intent: .polish)])
            }
            try? await Task.sleep(for: .milliseconds(1700))
            let front = frontmost
            var row: [String: Any] = ["scheme": scheme, "before": model.basket.count, "copiesBefore": copies(), "frontmostBefore": front]
            row["reviewOpened"] = await openBasket()
            let a = "delete-\(scheme)-2", b = "delete-\(scheme)-3", c = "delete-\(scheme)-4"
            basket.model.selection = a
            try? await Task.sleep(for: .milliseconds(300))
            row["deleteKey"] = await key(51, 0, "⌫")
            row["afterDeleteKey"] = await waitFor(3) { model.basket.count == 3 } ? 3 : model.basket.count
            row["goneFromReview"] = !inReview(a)
            _ = await waitFor(2) { !noticeText.isEmpty }
            row["deleteNotice"] = noticeText
            row["copiesAfterDelete"] = copies()
            row["undoKey"] = await key(6, cmdKey, "Z")
            row["afterUndoKey"] = await waitFor(3) { model.basket.count == 4 } ? 4 : model.basket.count
            row["backInReview"] = await waitFor(2) { inReview(a) }
            row["copiesAfterUndoKey"] = copies()
            basket.model.selection = b
            try? await Task.sleep(for: .milliseconds(400))
            _ = await waitFor(3) { !model.noticePanel.isOpen }
            moveClear("basket-delete-\(b)")
            try? await Task.sleep(for: .milliseconds(200))
            shot("basket-delete-\(b)", "basket-row-delete-\(scheme)", to: output)
            row["rowClick"] = await click("basket-delete-\(b)")
            row["afterRowClick"] = await waitFor(3) { model.basket.count == 3 } ? 3 : model.basket.count
            _ = await waitFor(2) { !noticeText.isEmpty }
            shot("basket-notice-action", "basket-deleted-\(scheme)", to: output)
            row["undoClick"] = await click("basket-notice-action")
            row["afterUndoClick"] = await waitFor(3) { model.basket.count == 4 } ? 4 : model.basket.count
            row["backInReviewAfterClick"] = await waitFor(2) { inReview(b) }
            _ = await waitFor(3) { !model.noticePanel.isOpen }
            basket.model.selection = lockedID
            try? await Task.sleep(for: .milliseconds(300))
            row["lockedKey"] = await key(51, 0, "⌫")
            _ = await waitFor(2) { !noticeText.isEmpty }
            row["lockedNotice"] = noticeText
            row["afterLocked"] = model.basket.count
            row["lockedInReview"] = inReview(lockedID)
            _ = await waitFor(5) { !model.noticePanel.isOpen }
            basket.model.selection = c
            try? await Task.sleep(for: .milliseconds(300))
            row["leaveOutKey"] = model.preferences.immediateShortcut.leaveOutLabel == "⌥⌦" ? await key(117, optionKey, "⌦") : await key(51, optionKey, "⌫")
            row["leftOut"] = await waitFor(2) { basket.model.leftOut.contains { $0.id == c } }
            row["afterLeaveOut"] = model.basket.count
            _ = await key(53, 0, "esc")
            _ = await waitFor(3) { !basket.isOpen }
            row["frontmostAfter"] = frontmost
            row["heldModifiers"] = NoteDrill.heldModifiers
            deletes.append(row)
        }
        model.basket.remove(Set(model.basket.items.map(\.id)))
        notes.discardDraft()
        NoteDrill.releaseModifiers()
        try? await Task.sleep(for: .milliseconds(200))
        let report: [String: Any] = ["steps": steps, "empty": empties, "delete": deletes, "heldModifiersAfter": NoteDrill.heldModifiers]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: output.appendingPathComponent("close-drill.json"))
        }
        NSApp.terminate(nil)
    }
}
