import AppKit
import Carbon.HIToolbox
import ScoutCore
import ScreenCaptureKit
import SwiftUI

@MainActor
enum AimDrill {
    static var directory: URL? {
        CanvasDrill.argument("aim-drill").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private static var scheme: String { CanvasDrill.argument("aim-scheme") ?? "dark" }
    private static var page: URL? { CanvasDrill.argument("aim-page").map(URL.init(fileURLWithPath:)) }
    private static var audio: URL? { CanvasDrill.argument("aim-audio").map(URL.init(fileURLWithPath:)) }

    enum Pattern: String {
        case deliberate, quick, quickest, moveWhileHeld, burst, flaglessMouse, alreadyHeld, chord, stalled, secure, ownWindow, idle
    }

    private struct Attempt {
        var scenario: String
        var app: String
        var pattern: Pattern
        var point: CGPoint
        var expectPin: Bool
        var pinned = false
        var leaked = false
        var outlineAtPress = false
        var aimingAtPress = false
        var optionToOutlineMs: Double?
        var pressToBadgeMs: Double?
        var pressToMarkMs: Double?
        var target: String?
        var frontBefore: String?
        var frontAfter: String?
        var note: String?

        var json: [String: Any] {
            var row: [String: Any] = [
                "scenario": scenario, "app": app, "pattern": pattern.rawValue, "point": "\(Int(point.x)),\(Int(point.y))",
                "expectPin": expectPin, "pinned": pinned, "leaked": leaked, "outlineAtPress": outlineAtPress, "aimingAtPress": aimingAtPress,
                "ok": expectPin ? pinned && !leaked : !pinned,
            ]
            row["optionToOutlineMs"] = optionToOutlineMs
            row["pressToBadgeMs"] = pressToBadgeMs
            row["pressToMarkMs"] = pressToMarkMs
            row["target"] = target
            row["frontBefore"] = frontBefore
            row["frontAfter"] = frontAfter
            row["note"] = note
            return row
        }
    }

    private static var out: URL!
    private static var model: AppModel!
    private static var attempts: [Attempt] = []
    private static var checks: [[String: Any]] = []
    private static var report: [String: Any] = [:]
    private static var shots: [String] = []
    private static var marks: [(id: String, at: TimeInterval, target: String?)] = []
    private static var downs = DownCounter()
    private static var previousPoint = CGPoint(x: 200, y: 200)
    private static var wrapped: ObjectIdentifier?

    static func run(model: AppModel, into directory: URL) async {
        out = directory
        self.model = model
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSApp.appearance = NSAppearance(named: scheme == "light" ? .aqua : .darkAqua)
        report = [
            "scheme": scheme, "trusted": AXIsProcessTrusted(), "screenCapture": CGPreflightScreenCaptureAccess(),
            "screens": NSScreen.screens.map { ["frame": "\($0.frame)", "scale": $0.backingScaleFactor] },
            "build": Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?",
        ]
        model.simulatedInput = audio
        await pause(1200)
        check("accessibility granted", AXIsProcessTrusted())
        check("leak probe tap installed", downs.start())
        defer { HID.releaseModifiers() }
        await drill()
        HID.releaseModifiers()
        if model.isScouting { await model.discardScouting() }
        finish()
    }

    private static func drill() async {
        guard let page, let safari = await open(page, with: "com.apple.Safari") else {
            check("safari opened the fixture page", false)
            return
        }
        check("safari opened the fixture page", true)
        guard await startSession() else {
            check("recording started with aim available", false)
            return
        }
        check("recording started with aim available", true)

        await apps(safari: safari)
        await burst(safari: safari)
        await flaglessMouse(safari: safari)
        await scoutPanelKey(safari: safari)
        await chords(safari: safari)
        await stalledTap(safari: safari)
        await ownWindow()
        await secureInput(safari: safari)
        await heldBeforeStart(safari: safari)
        await pressedDuringStart(safari: safari)
        await model.discardScouting()
        await pause(800)
        await idleClicks(safari: safari)
    }

    private static func startSession() async -> Bool {
        if !model.isScouting { model.startScouting(inputFile: audio) }
        return await waitForAim()
    }

    private static func waitForAim() async -> Bool {
        for _ in 0..<300 {
            if model.isScouting, let session = model.session, ObjectIdentifier(session) != wrapped, session.aim.isAvailable, session.aim.onPin != nil {
                wrapped = ObjectIdentifier(session)
                wrapPins(session)
                return true
            }
            await pause(10)
        }
        return false
    }

    private static func wrapPins(_ session: ScoutingSession) {
        let original = session.aim.onPin
        session.aim.onPin = { mark in
            marks.append((mark.id, InteractionTimings.now, mark.target?.displayName))
            original?(mark)
        }
    }

    private static func apps(safari: NSRunningApplication) async {
        let patterns: [Pattern] = [.deliberate, .quick, .moveWhileHeld, .quickest]
        let buttons = targets(in: safari)
        check("found the fixture targets in Safari", buttons.count >= 8, ["count": buttons.count])
        await activate(safari)
        for (index, point) in buttons.prefix(12).enumerated() {
            await attempt("apps", app: "Safari", pattern: patterns[index % patterns.count], at: point)
        }
        if index(of: "outline-safari") == nil {
            await hold(at: buttons.first ?? .zero, shot: "outline-safari")
        }

        if let page, let chrome = await open(page, with: "com.google.Chrome") {
            await pause(1500)
            var points = targets(in: chrome)
            if points.count < 6 { points = grid(in: chrome, count: 10) }
            await activate(chrome)
            for (index, point) in points.prefix(10).enumerated() {
                await attempt("apps", app: "Chrome", pattern: patterns[index % patterns.count], at: point)
            }
        } else {
            report["chrome"] = "not installed"
        }

        if let finder = await openFinder() {
            for (index, point) in grid(in: finder, count: 10, top: 90).enumerated() {
                await attempt("apps", app: "Finder", pattern: patterns[index % patterns.count], at: point)
            }
        } else {
            check("finder window opened", false)
        }

        if let textEdit = await openTextEdit() {
            for (index, point) in grid(in: textEdit, count: 10, top: 70).enumerated() {
                await attempt("apps", app: "TextEdit", pattern: patterns[index % patterns.count], at: point)
            }
            textEdit.terminate()
        } else {
            check("textedit document opened", false)
        }

        await activate(safari)
        let window = AXElement.application(safari.processIdentifier).child(kAXFocusedWindowAttribute)
        window?.setBool("AXFullScreen", true)
        await pause(2500)
        let fullScreen: Bool = window?.attribute("AXFullScreen") ?? false
        check("safari went full screen", fullScreen)
        let points = targets(in: safari)
        for (index, point) in points.prefix(8).enumerated() {
            await attempt("fullscreen", app: "Safari full screen", pattern: patterns[index % patterns.count], at: point)
        }
        window?.setBool("AXFullScreen", false)
        await pause(2500)
    }

    private static func burst(safari: NSRunningApplication) async {
        await activate(safari)
        let points = Array(targets(in: safari).prefix(4))
        guard let first = points.first else { return }
        HID.move(to: first)
        await pause(150)
        HID.modifier(kVK_Option, flags: .maskAlternate, down: true)
        await pause(400)
        for point in points {
            var row = Attempt(scenario: "burst", app: "Safari", pattern: .burst, point: point, expectPin: true)
            HID.move(to: point)
            await pause(60)
            await press(&row, flags: .maskAlternate)
            attempts.append(row)
            await pause(200)
        }
        HID.modifier(kVK_Option, flags: [], down: false)
        await pause(400)
    }

    private static func flaglessMouse(safari: NSRunningApplication) async {
        await activate(safari)
        for (index, point) in targets(in: safari).dropFirst(5).prefix(4).enumerated() {
            var row = Attempt(scenario: "flaglessMouse", app: "Safari", pattern: .flaglessMouse, point: point, expectPin: true)
            row.note = "⌥ held, mouse events posted without modifier flags, as remote-control tools do"
            HID.move(to: point)
            await pause(150)
            row.frontBefore = front()
            HID.modifier(kVK_Option, flags: .maskAlternate, down: true)
            await pause(index.isMultiple(of: 2) ? 450 : 90)
            await press(&row, flags: [])
            HID.modifier(kVK_Option, flags: [], down: false)
            await settle(&row)
            attempts.append(row)
        }
    }

    private static func scoutPanelKey(safari: NSRunningApplication) async {
        let panel = NSPanel(contentRect: CGRect(x: 40, y: 40, width: 320, height: 140), styleMask: [.titled, .utilityWindow], backing: .buffered, defer: false)
        panel.title = "Scout drill panel"
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: TextFieldPanel())
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        await pause(500)
        let points = Array(targets(in: safari).dropFirst(4).prefix(4))
        report["panelKeyBefore"] = panel.isKeyWindow
        for (index, point) in points.enumerated() {
            await attempt("scoutPanelKey", app: "Safari behind a key Scout panel", pattern: index.isMultiple(of: 2) ? .quick : .deliberate, at: point, activating: nil)
        }
        report["panelKeyAfter"] = panel.isKeyWindow
        panel.orderOut(nil)
    }

    private static func chords(safari: NSRunningApplication) async {
        await activate(safari)
        let points = Array(targets(in: safari).prefix(4))
        for (index, point) in points.enumerated() {
            var row = Attempt(scenario: "chord", app: "Safari", pattern: .chord, point: point, expectPin: true)
            HID.move(to: point)
            await pause(150)
            row.frontBefore = front()
            HID.modifier(kVK_Control, flags: .maskControl, down: true)
            HID.modifier(kVK_Option, flags: [.maskControl, .maskAlternate], down: true)
            HID.tap(kVK_ANSI_B, flags: [.maskControl, .maskAlternate])
            await pause(60)
            if index.isMultiple(of: 2) {
                HID.modifier(kVK_Control, flags: .maskAlternate, down: false)
                row.note = "⌃⌥B, then ⌃ up with ⌥ still held, then click"
                await pause(300)
            } else {
                HID.modifier(kVK_Control, flags: .maskAlternate, down: false)
                HID.modifier(kVK_Option, flags: [], down: false)
                await pause(300)
                HID.modifier(kVK_Option, flags: .maskAlternate, down: true)
                row.note = "⌃⌥B released, then a fresh quick ⌥-click"
                await pause(90)
            }
            await press(&row, flags: .maskAlternate)
            HID.modifier(kVK_Option, flags: [], down: false)
            await settle(&row)
            attempts.append(row)
        }
    }

    private static func stalledTap(safari: NSRunningApplication) async {
        await activate(safari)
        let points = Array(targets(in: safari).dropFirst(2).prefix(3))
        let before = model.session?.aim.tapDiagnostics
        for (index, point) in points.enumerated() {
            var row = Attempt(scenario: "tapDisabled", app: "Safari", pattern: .stalled, point: point, expectPin: true)
            HID.move(to: point)
            await pause(150)
            row.frontBefore = front()
            if index == 1 {
                HID.modifier(kVK_Option, flags: .maskAlternate, down: true)
                await pause(400)
            }
            model.session?.aim.stallTap(for: 2.4)
            await pause(200)
            if index == 1 {
                HID.modifier(kVK_Option, flags: [], down: false)
                await pause(300)
            }
            HID.modifier(kVK_Option, flags: .maskAlternate, down: true)
            HID.move(to: CGPoint(x: point.x + 1, y: point.y))
            await pause(2600)
            row.note = index == 1 ? "⌥ released and pressed again while the tap was stalled" : "⌥ pressed while the tap was stalled"
            await press(&row, flags: .maskAlternate)
            HID.modifier(kVK_Option, flags: [], down: false)
            await settle(&row)
            attempts.append(row)
        }
        let after = model.session?.aim.tapDiagnostics
        report["tapBefore"] = before?.json
        report["tapAfter"] = after?.json
        let recoveries = { (state: TapDiagnostics?) in (state?.disabledByTimeout ?? 0) + (state?.rearmed ?? 0) }
        check("tap was disabled by timeout and re-enabled", recoveries(after) > recoveries(before) && after?.enabled == true, ["after": after?.json ?? [:]])
    }

    private static func ownWindow() async {
        let board = model.canvas.board
        board.open()
        var found: NSWindow?
        for _ in 0..<30 where found == nil {
            await pause(100)
            found = NSApp.windows.first { $0.isVisible && $0.title == "Whiteboard" }
        }
        guard let window = found else {
            report["ownWindow"] = "whiteboard did not open"
            return
        }
        window.orderFrontRegardless()
        await pause(400)
        let primary = NSScreen.screens.first?.frame.height ?? 0
        let frame = window.frame
        let point = CGPoint(x: frame.midX + 120, y: primary - frame.midY + 60)
        let onTop = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).first { info in
            guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat], (info[kCGWindowLayer as String] as? Int ?? 0) == 0 else { return false }
            return CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0).contains(point)
        }
        let topOwner = onTop?[kCGWindowOwnerPID as String] as? pid_t
        report["ownWindowOnTop"] = topOwner == ProcessInfo.processInfo.processIdentifier
        check("the whiteboard is the window under the pointer", topOwner == ProcessInfo.processInfo.processIdentifier)
        var row = Attempt(scenario: "ownWindow", app: "Scout whiteboard", pattern: .ownWindow, point: point, expectPin: false)
        HID.move(to: point)
        await pause(150)
        HID.modifier(kVK_Option, flags: .maskAlternate, down: true)
        await pause(300)
        await press(&row, flags: .maskAlternate)
        HID.modifier(kVK_Option, flags: [], down: false)
        await settle(&row)
        attempts.append(row)
        board.close()
        await pause(600)
    }

    private static func secureInput(safari: NSRunningApplication) async {
        await activate(safari)
        guard let field = HID.find(in: safari.processIdentifier, role: "AXTextField", title: "Password") ?? HID.find(in: safari.processIdentifier, role: nil, title: "Password") else {
            check("found the password field", false)
            return
        }
        await HID.click(CGPoint(x: field.midX, y: field.midY))
        await pause(500)
        let secure = IsSecureEventInputEnabled()
        report["secureInputOn"] = secure
        check("secure event input is on with the password field focused", secure)
        let points = [CGPoint(x: field.midX, y: field.midY)] + Array(targets(in: safari).prefix(3))
        for (index, point) in points.enumerated() {
            var row = Attempt(scenario: "secureInput", app: "Safari password field focused", pattern: .secure, point: point, expectPin: true)
            HID.move(to: point)
            await pause(150)
            row.frontBefore = front()
            HID.modifier(kVK_Option, flags: .maskAlternate, down: true)
            await pause(index.isMultiple(of: 2) ? 450 : 90)
            if index == 0 {
                report["secureNotice"] = model.session?.aim.notice
                await shot("secure-\(scheme)")
            }
            await press(&row, flags: .maskAlternate)
            await pause(150)
            if index == 0 { await shot("secure-after-\(scheme)") }
            HID.modifier(kVK_Option, flags: [], down: false)
            await settle(&row)
            row.note = "secure input \(IsSecureEventInputEnabled() ? "on" : "off")"
            attempts.append(row)
        }
        if let point = targets(in: safari).last { await HID.click(point) }
        await pause(400)
        report["secureInputAfterBlur"] = IsSecureEventInputEnabled()
    }

    private static func heldBeforeStart(safari: NSRunningApplication) async {
        for variant in ["hotkey", "menu"] {
            await model.discardScouting()
            await pause(1500)
            await activate(safari)
            let points = Array(targets(in: safari).dropFirst(6).prefix(2))
            guard let first = points.first else { return }
            HID.move(to: first)
            await pause(150)
            HID.modifier(kVK_Option, flags: .maskAlternate, down: true)
            await pause(200)
            if variant == "hotkey" {
                let shortcut = model.shortcut
                HID.modifier(kVK_Control, flags: [.maskAlternate, .maskControl], down: true)
                HID.tap(Int(shortcut.keyCode), flags: [.maskAlternate, .maskControl])
                HID.modifier(kVK_Control, flags: .maskAlternate, down: false)
            } else {
                model.startScouting(inputFile: audio)
            }
            let started = await waitForAim()
            report["heldBeforeStart-\(variant)-started"] = started
            await pause(500)
            for point in points {
                var row = Attempt(scenario: "heldBeforeStart", app: "Safari", pattern: .alreadyHeld, point: point, expectPin: true)
                row.note = "⌥ held since before the recording started (\(variant))"
                row.frontBefore = front()
                HID.move(to: point)
                await pause(250)
                await press(&row, flags: .maskAlternate)
                await settle(&row)
                attempts.append(row)
            }
            HID.modifier(kVK_Option, flags: [], down: false)
            await pause(300)
        }
    }

    private static func pressedDuringStart(safari: NSRunningApplication) async {
        for delay in [0.0, 60.0] {
            await model.discardScouting()
            await pause(1500)
            await activate(safari)
            guard let point = targets(in: safari).dropFirst(8).first else { return }
            HID.move(to: point)
            await pause(150)
            var row = Attempt(scenario: "pressedDuringStart", app: "Safari", pattern: .alreadyHeld, point: point, expectPin: true)
            row.frontBefore = front()
            model.startScouting(inputFile: audio)
            await pause(delay)
            HID.modifier(kVK_Option, flags: .maskAlternate, down: true)
            row.note = "⌥ pressed \(Int(delay)) ms after the recording was asked to start"
            let started = await waitForAim()
            report["pressedDuringStart-\(Int(delay))-started"] = started
            await pause(350)
            await press(&row, flags: .maskAlternate)
            HID.modifier(kVK_Option, flags: [], down: false)
            await settle(&row)
            attempts.append(row)
        }
    }

    private static func idleClicks(safari: NSRunningApplication) async {
        await activate(safari)
        for point in targets(in: safari).prefix(3) {
            await attempt("noRecording", app: "Safari", pattern: .idle, at: point, expectPin: false)
        }
    }

    private static func attempt(_ scenario: String, app: String, pattern: Pattern, at point: CGPoint, expectPin: Bool = true, activating: Bool? = true) async {
        var row = Attempt(scenario: scenario, app: app, pattern: pattern, point: point, expectPin: expectPin)
        if pattern == .moveWhileHeld {
            HID.move(to: previousPoint)
        } else {
            HID.move(to: point)
        }
        await pause(150)
        row.frontBefore = front()
        let optionDown = InteractionTimings.now
        HID.modifier(kVK_Option, flags: .maskAlternate, down: true)
        switch pattern {
        case .quick: await watchOutline(&row, from: optionDown, for: 90)
        case .quickest: await watchOutline(&row, from: optionDown, for: 30)
        case .moveWhileHeld:
            await watchOutline(&row, from: optionDown, for: 400)
            HID.move(to: point)
            await pause(45)
        default: await watchOutline(&row, from: optionDown, for: 450)
        }
        await press(&row, flags: .maskAlternate)
        await pause(70)
        HID.modifier(kVK_Option, flags: [], down: false)
        await settle(&row)
        attempts.append(row)
        previousPoint = point
    }

    private static func watchOutline(_ row: inout Attempt, from start: TimeInterval, for ms: Double) async {
        let end = start + ms / 1000
        while InteractionTimings.now < end {
            if row.optionToOutlineMs == nil, let aim = model.session?.aim, aim.isAiming, aim.hovered != nil {
                row.optionToOutlineMs = ((InteractionTimings.now - start) * 10000).rounded() / 10
            }
            try? await Task.sleep(for: .milliseconds(4))
        }
    }

    private static func press(_ row: inout Attempt, flags: CGEventFlags) async {
        let aim = model.session?.aim
        row.aimingAtPress = aim?.isAiming == true
        row.outlineAtPress = aim?.isAiming == true && aim?.hovered != nil
        let badges = aim?.ink.pins.count ?? 0
        let markCount = marks.count
        let downCount = downs.count
        let pressed = InteractionTimings.now
        HID.mouse(.leftMouseDown, at: row.point, flags: flags)
        for _ in 0..<60 {
            if (aim?.ink.pins.count ?? 0) > badges {
                row.pressToBadgeMs = ((InteractionTimings.now - pressed) * 10000).rounded() / 10
                break
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
        await pause(55)
        HID.mouse(.leftMouseUp, at: row.point, flags: flags)
        for _ in 0..<150 where marks.count == markCount {
            try? await Task.sleep(for: .milliseconds(10))
        }
        if marks.count > markCount, let mark = marks.last {
            row.pinned = true
            row.pressToMarkMs = ((mark.at - pressed) * 10000).rounded() / 10
            row.target = mark.target ?? "no target"
        }
        row.leaked = downs.count > downCount
    }

    private static func settle(_ row: inout Attempt) async {
        await pause(250)
        row.frontAfter = front()
    }

    private static func hold(at point: CGPoint, shot name: String) async {
        HID.move(to: point)
        await pause(150)
        HID.modifier(kVK_Option, flags: .maskAlternate, down: true)
        await pause(700)
        await shot("\(name)-\(scheme)")
        HID.mouse(.leftMouseDown, at: point, flags: .maskAlternate)
        await pause(50)
        HID.mouse(.leftMouseUp, at: point, flags: .maskAlternate)
        await pause(260)
        await shot("pulse-safari-\(scheme)")
        HID.modifier(kVK_Option, flags: [], down: false)
        await pause(900)
    }

    private static func index(of shot: String) -> Int? {
        shots.firstIndex { $0.hasPrefix(shot) }
    }

    private static func targets(in app: NSRunningApplication) -> [CGPoint] {
        (1...12).compactMap { number in
            HID.find(in: app.processIdentifier, role: "AXButton", title: "Target \(number)").map { CGPoint(x: $0.midX, y: $0.midY) }
        }
    }

    private static func grid(in app: NSRunningApplication, count: Int, top: CGFloat = 80) -> [CGPoint] {
        guard let frame = AXElement.application(app.processIdentifier).child(kAXFocusedWindowAttribute)?.frame else { return [] }
        let columns = 5
        let rows = max(1, (count + columns - 1) / columns)
        let area = CGRect(x: frame.minX + 60, y: frame.minY + top, width: frame.width - 120, height: frame.height - top - 50)
        return (0..<count).map { index in
            let column = index % columns
            let row = index / columns
            return CGPoint(x: area.minX + area.width * (CGFloat(column) + 0.5) / CGFloat(columns), y: area.minY + area.height * (CGFloat(row) + 0.5) / CGFloat(rows))
        }
    }

    private static func open(_ url: URL, with bundleID: String) async -> NSRunningApplication? {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        _ = try? await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration)
        await pause(3000)
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    private static func openFinder() async -> NSRunningApplication? {
        let folder = out.appendingPathComponent("finder-items", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 1...12 {
            try? "item \(index)\n".write(to: folder.appendingPathComponent("Item \(index).txt"), atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(folder)
        await pause(2000)
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else { return nil }
        await activate(finder)
        return finder
    }

    private static func openTextEdit() async -> NSRunningApplication? {
        let file = out.appendingPathComponent("aim-notes.txt")
        let text = (1...40).map { "Line \($0): the quick brown fox jumps over the lazy dog." }.joined(separator: "\n")
        try? text.write(to: file, atomically: true, encoding: .utf8)
        guard let app = await open(file, with: "com.apple.TextEdit") else { return nil }
        await activate(app)
        return app
    }

    private static func activate(_ app: NSRunningApplication) async {
        app.activate()
        await pause(700)
    }

    private static func front() -> String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    private static func pause(_ ms: Double) async {
        try? await Task.sleep(for: .milliseconds(Int(ms)))
    }

    private static func check(_ name: String, _ passed: Bool, _ extra: [String: Any] = [:]) {
        var row = extra
        row["check"] = name
        row["passed"] = passed
        checks.append(row)
        NSLog("[scout-aim-drill] check %@: %@", name, passed ? "ok" : "FAILED")
    }

    private static func shot(_ name: String) async {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main,
              CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.frame.width == screen.frame.width && $0.frame.height == screen.frame.height }) ?? content.displays.first
        else { return }
        let configuration = SCStreamConfiguration()
        configuration.width = Int(screen.frame.width * screen.backingScaleFactor)
        configuration.height = Int(screen.frame.height * screen.backingScaleFactor)
        configuration.showsCursor = true
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration),
              let data = try? CanvasExport.png(image)
        else { return }
        try? data.write(to: out.appendingPathComponent("\(name).png"))
        shots.append("\(name).png")
    }

    private static func finish() {
        let rows = attempts.map(\.json)
        var scenarios: [String: [String: Int]] = [:]
        for row in rows {
            let key = "\(row["scenario"] as? String ?? "?") · \(row["app"] as? String ?? "?")"
            scenarios[key, default: [:]]["n", default: 0] += 1
            if row["pinned"] as? Bool == true { scenarios[key, default: [:]]["pinned", default: 0] += 1 }
            if row["leaked"] as? Bool == true { scenarios[key, default: [:]]["leaked", default: 0] += 1 }
            if row["ok"] as? Bool == true { scenarios[key, default: [:]]["ok", default: 0] += 1 }
        }
        let shouldPin = attempts.filter(\.expectPin)
        let pinned = shouldPin.filter { $0.pinned && !$0.leaked }.count
        let stolen = attempts.filter { $0.frontBefore != nil && $0.frontAfter != nil && $0.frontBefore != $0.frontAfter && $0.frontAfter == Bundle.main.bundleIdentifier }.count
        check("the recording bar never took focus", stolen == 0, ["stolen": stolen])
        check("⌥-clicks outside a recording reached the app", attempts.filter { $0.pattern == .idle }.allSatisfy { $0.leaked && !$0.pinned })
        func values(_ path: KeyPath<Attempt, Double?>) -> [String: Any] {
            let sorted = attempts.compactMap { $0[keyPath: path] }.sorted()
            guard !sorted.isEmpty else { return ["n": 0] }
            return ["n": sorted.count, "median": sorted[sorted.count / 2], "p95": sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))], "max": sorted[sorted.count - 1]]
        }
        report["attempts"] = rows
        report["scenarios"] = scenarios
        report["hitRate"] = ["shouldPin": shouldPin.count, "pinned": pinned, "rate": shouldPin.isEmpty ? 0 : Double(pinned) / Double(shouldPin.count)]
        report["misses"] = attempts.filter { $0.expectPin && !($0.pinned && !$0.leaked) }.map { "\($0.scenario) · \($0.app) · \($0.pattern.rawValue)\($0.leaked ? " · leaked to app" : "")\($0.note.map { " · \($0)" } ?? "")" }
        report["measures"] = ["optionToOutlineMs": values(\.optionToOutlineMs), "pressToBadgeMs": values(\.pressToBadgeMs), "pressToMarkMs": values(\.pressToMarkMs)]
        report["outlineAtPress"] = ["n": attempts.filter(\.expectPin).count, "shown": attempts.filter { $0.expectPin && $0.outlineAtPress }.count]
        report["checks"] = checks
        report["shots"] = shots
        report["modifiersAfter"] = String(CGEventSource.flagsState(.hidSystemState).rawValue, radix: 16)
        report["passed"] = checks.allSatisfy { $0["passed"] as? Bool == true } && pinned == shouldPin.count
        let safe = jsonSafe(report)
        if JSONSerialization.isValidJSONObject(safe), let data = try? JSONSerialization.data(withJSONObject: safe, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: out.appendingPathComponent("aim-drill.json"))
        }
        NSLog("[scout-aim-drill] %@: pinned %d of %d", scheme, pinned, shouldPin.count)
        NSApp.terminate(nil)
    }
}

private func jsonSafe(_ value: Any) -> Any {
    switch value {
    case let dictionary as [String: Any]:
        return dictionary.mapValues(jsonSafe)
    case let array as [Any]:
        return array.map(jsonSafe)
    case let number as Double:
        return number.isFinite ? number : String(number)
    case let number as CGFloat:
        return number.isFinite ? Double(number) : String(describing: number)
    case is String, is Bool, is Int:
        return value
    default:
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            return mirror.children.first.map { jsonSafe($0.value) } ?? NSNull()
        }
        return String(describing: value)
    }
}

private struct TextFieldPanel: View {
    @State private var text = ""

    var body: some View {
        TextField("Type here", text: $text)
            .textFieldStyle(.roundedBorder)
            .padding(20)
    }
}

private final class DownCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var downs = 0
    private var thread: Thread?

    var count: Int { lock.withLock { downs } }

    func start() -> Bool {
        let ready = DispatchSemaphore(value: 0)
        var installed = false
        let thread = Thread { [self] in
            let reference = Unmanaged.passUnretained(self).toOpaque()
            let mask = CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
            if let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, reference in
                if type == .leftMouseDown, let reference {
                    let counter = Unmanaged<DownCounter>.fromOpaque(reference).takeUnretainedValue()
                    counter.lock.withLock { counter.downs += 1 }
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: reference) {
                CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0), .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
                installed = true
            }
            ready.signal()
            if installed { CFRunLoopRun() }
        }
        thread.start()
        self.thread = thread
        ready.wait()
        return installed
    }
}

extension HID {
    static func modifier(_ code: Int, flags: CGEventFlags, down: Bool) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down) else { return }
        event.type = .flagsChanged
        event.flags = flags
        event.post(tap: .cghidEventTap)
        usleep(6_000)
    }

    static func tap(_ code: Int, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .hidSystemState)
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: isDown)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
            usleep(12_000)
        }
    }

    static func mouse(_ type: CGEventType, at point: CGPoint, flags: CGEventFlags) {
        let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        event?.flags = flags
        event?.post(tap: .cghidEventTap)
    }
}
