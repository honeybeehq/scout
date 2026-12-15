import AppKit
import Foundation

enum EngineFlowSimulation: String {
    case accept
    case decline
    case settings
    case offer
    case install

    static var requested: EngineFlowSimulation? {
        argument("--simulate-engine-flow=").flatMap(EngineFlowSimulation.init(rawValue:))
    }

    static var engine: TranscriptionEngineChoice {
        argument("--simulate-engine=").flatMap(TranscriptionEngineChoice.init(rawValue:)).flatMap { $0.usesDownloadedModel ? $0 : nil } ?? .parakeet
    }

    private static func argument(_ prefix: String) -> String? {
        ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    private static let hold = Duration.seconds(4)
    private static let longest = Duration.seconds(45 * 60)

    static func run(_ flow: EngineFlowSimulation, model: AppModel) async {
        let choice = engine
        log("start \(flow.rawValue) with \(choice.rawValue): model \(summary(model, choice)), engine \(model.preferences.transcriptionEngine.rawValue), offer \(model.parakeetOffer.stage.rawValue), data root \(ScoutPaths.support.path)")
        guard await waitForWindows(model) else {
            log("stopped: the menu bar item never set up its window openers")
            NSApp.terminate(nil)
            return
        }
        switch flow {
        case .accept: await accept(model, choice)
        case .decline: await decline(model)
        case .settings: await settings(model, choice)
        case .offer: await offer(model)
        case .install: await install(model, choice)
        }
        log("done: model \(summary(model, choice)), engine \(model.preferences.transcriptionEngine.rawValue), offer \(model.parakeetOffer.stage.rawValue)")
        try? await Task.sleep(for: hold)
        NSApp.terminate(nil)
    }

    private static func accept(_ model: AppModel, _ choice: TranscriptionEngineChoice) async {
        await showOnboarding(model)
        if let snapshot = model.modelSnapshot(for: choice) { step(TranscriberStepContent.installTitle(snapshot)) }
        model.install(choice)
        try? await Task.sleep(for: .seconds(10))
        step("Continue")
        model.onboarding.next()
        try? await Task.sleep(for: hold)
        step("Back")
        model.onboarding.back()
        guard await wait(model, choice, until: "ready", { $0.state == .ready }) else { return }
        try? await Task.sleep(for: hold)
        step("Continue")
        model.onboarding.next()
        try? await Task.sleep(for: hold)
    }

    private static func decline(_ model: AppModel) async {
        await showOnboarding(model)
        step("Use Apple")
        model.useAppleTranscriber()
        model.onboarding.next()
        try? await Task.sleep(for: hold)
        let models = ScoutPaths.support.appendingPathComponent("Models", isDirectory: true)
        log("Models folder \(FileManager.default.fileExists(atPath: models.path) ? "exists" : "does not exist") at \(models.path)")
    }

    private static func settings(_ model: AppModel, _ choice: TranscriptionEngineChoice) async {
        model.openVoiceSettings()
        try? await Task.sleep(for: hold)
        step("Download")
        model.install(choice)
        guard await wait(model, choice, until: "20% downloaded", { ($0.progress ?? 0) >= 0.2 }) else { return }
        guard await pause(model, choice) else { return }
        step("Resume")
        model.install(choice)
        guard await wait(model, choice, until: "45% downloaded", { ($0.progress ?? 0) >= 0.45 }) else { return }
        guard await pause(model, choice) else { return }
        if let store = model.modelStore(for: choice) { tamper(store) }
        try? await Task.sleep(for: .seconds(2))
        step("Resume")
        model.install(choice)
        guard await wait(model, choice, until: "the check rejects the tampered file", { $0.state.isFailed }, failureEnds: false) else { return }
        try? await Task.sleep(for: hold)
        step("Try again")
        model.install(choice)
        guard await wait(model, choice, until: "the retry to start", { !$0.state.isFailed }, failureEnds: false, within: .seconds(30)) else { return }
        guard await wait(model, choice, until: "installed", { $0.state == .ready || $0.state == .installed }) else { return }
        try? await Task.sleep(for: hold)
        step("Remove")
        model.confirmingModelRemoval = choice
        try? await Task.sleep(for: .seconds(2.5))
        step("Remove (confirm)")
        model.removeModel(choice)
        _ = await wait(model, choice, until: "not installed", { $0.state == .notInstalled && $0.partialBytes == 0 })
        try? await Task.sleep(for: hold)
    }

    private static func install(_ model: AppModel, _ choice: TranscriptionEngineChoice) async {
        model.openVoiceSettings()
        try? await Task.sleep(for: hold)
        shoot("1-before")
        step("Download")
        model.install(choice)
        guard await wait(model, choice, until: "20% downloaded", { ($0.progress ?? 0) >= 0.2 }) else { return }
        shoot("2-downloading")
        guard await wait(model, choice, until: "the check", { $0.state.isVerifying || $0.isInstalled }) else { return }
        if model.modelSnapshot(for: choice)?.state.isVerifying == true { shoot("3-verifying") }
        guard await wait(model, choice, until: "preparing or ready", { $0.state == .preparing || $0.state == .ready }) else { return }
        if model.modelSnapshot(for: choice)?.state == .preparing { shoot("4-preparing") }
        guard await wait(model, choice, until: "ready", { $0.state == .ready }) else { return }
        try? await Task.sleep(for: .seconds(1))
        shoot("5-ready")
    }

    private static var shotsDirectory: URL? {
        argument("--engine-flow-shots=").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private static func shoot(_ name: String) {
        guard let directory = shotsDirectory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }),
              let image = SnapshotMode.offscreenImage(of: window)
        else {
            log("shot \(name) skipped: no Settings window")
            return
        }
        let url = directory.appendingPathComponent("settings-\(name).png")
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        log("shot \(url.path)")
    }

    private static func offer(_ model: AppModel) async {
        logOffer(model, "at launch")
        step("A session finishes")
        model.parakeetOffer.sessionFinished()
        logOffer(model, "after the session")
        try? await Task.sleep(for: hold)
        step("Set up")
        model.parakeetOffer.close()
        model.openVoiceSettings()
        logOffer(model, "after Set up")
        try? await Task.sleep(for: hold)
        step("Another session finishes")
        model.parakeetOffer.sessionFinished()
        logOffer(model, "after the next session")
    }

    private static func logOffer(_ model: AppModel, _ moment: String) {
        let shown = model.parakeetOffer.isShown(engine: model.preferences.transcriptionEngine, parakeetInstalled: model.parakeetModels.isInstalled, isScouting: model.isScouting)
        log("offer \(moment): stage \(model.parakeetOffer.stage.rawValue), engine \(model.preferences.transcriptionEngine.rawValue), card \(shown ? "shown" : "hidden")")
    }

    private static func showOnboarding(_ model: AppModel) async {
        model.onboarding.go(to: .transcriber)
        model.openOnboarding?()
        try? await Task.sleep(for: hold)
    }

    private static func pause(_ model: AppModel, _ choice: TranscriptionEngineChoice) async -> Bool {
        step("Cancel")
        model.modelStore(for: choice)?.cancel()
        guard await wait(model, choice, until: "paused", { $0.isPaused }, within: .seconds(30)) else { return false }
        try? await Task.sleep(for: hold)
        return true
    }

    private static func tamper(_ store: ModelStore) {
        guard let largest = store.model.files.max(by: { $0.bytes < $1.bytes }) else { return }
        let file = store.partialFolder.appendingPathComponent(largest.path)
        guard let handle = try? FileHandle(forWritingTo: file) else {
            log("tamper skipped: no partial \(largest.path)")
            return
        }
        defer { try? handle.close() }
        do {
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: Data("XXXX".utf8))
            log("tampered: overwrote the first 4 bytes of \(file.path), size unchanged")
        } catch {
            log("tamper failed: \(error.localizedDescription)")
        }
    }

    private static func waitForWindows(_ model: AppModel) async -> Bool {
        for _ in 0..<40 {
            if model.openOnboarding != nil && model.openSettingsWindow != nil { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    private static func summary(_ model: AppModel, _ choice: TranscriptionEngineChoice) -> String {
        model.modelStore(for: choice)?.state.summary ?? "none"
    }

    private static func wait(_ model: AppModel, _ choice: TranscriptionEngineChoice, until goal: String, _ reached: (ModelSnapshot) -> Bool, failureEnds: Bool = true, within limit: Duration = longest) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            guard let snapshot = model.modelSnapshot(for: choice) else { return false }
            if reached(snapshot) {
                log("reached \(goal): \(snapshot.state.summary)")
                return true
            }
            if failureEnds, snapshot.state.isFailed {
                log("stopped waiting for \(goal): \(snapshot.state.summary)")
                return false
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        log("timed out waiting for \(goal): \(summary(model, choice))")
        return false
    }

    private static func step(_ name: String) {
        log("step: \(name)")
    }

    private static func log(_ message: String) {
        NSLog("[scout-engine-flow] %@", message)
    }
}
