import AppKit
import ApplicationServices
import Observation
import ScoutCore
import ScoutRanking
import ServiceManagement

@Observable
final class AppModel {
    let permissions = PermissionCenter()
    let onboarding = OnboardingModel()
    let transcriber = LiveTranscriber()
    let integrations: Integrations
    let dispatcher: Dispatcher
    let hud = HUDController()
    let bridge = BridgeServer()
    let apiary = ApiaryBridge()
    let picker = TargetPickerController()
    let drops = DropLedger(file: AppModel.rendersOnly ? nil : ScoutPaths.support.appendingPathComponent("drops.json"))
    let canvas = CanvasController()
    @ObservationIgnored private(set) var slotHotkeys: SlotHotkeys?
    let suggestions = TargetSuggestions()
    let basket = Basket(file: AppModel.rendersOnly ? nil : Basket.file)
    let basketPanel = BasketPanelController()
    let noticePanel = BasketPanelController(keyable: false, offset: 60)
    let notes = WrittenFeedback()
    @ObservationIgnored let suggestTelemetry = SuggestionTelemetry()
    let updates = Updates(starts: !AppModel.rendersOnly && !SimulationMode.isRunning)
    private(set) var lastDelivery: DeliveryOutcome?
    private(set) var lastDeliveryLine: String?
    private(set) var boundTarget: ApiaryTarget?
    private(set) var pickerTimings: [String: Double] = [:]
    @ObservationIgnored private var finishPressedAt: ContinuousClock.Instant?
    @ObservationIgnored private var dropsCheckedAt: ContinuousClock.Instant?
    let preferences = Preferences()
    let immediateRecorder = ShortcutRecorder()
    let whisperModels = ModelStore(model: WhisperPins.model, folder: SimulationMode.whisperModelFolder ?? WhisperPins.model.installFolder(under: ScoutPaths.support), tokenizerFolder: SimulationMode.whisperTokenizerFolder, managesFolder: SimulationMode.whisperModelFolder == nil) { WhisperEngine(modelFolder: $0, tokenizerFolder: $1) }
    let parakeetModels = ModelStore(model: ParakeetPins.model, folder: SimulationMode.parakeetModelFolder ?? ParakeetPins.model.installFolder(under: ScoutPaths.support), managesFolder: SimulationMode.parakeetModelFolder == nil) { folder, _ in ParakeetEngine(modelFolder: folder) }
    let linear: LinearAccount
    private(set) var session: ScoutingSession?
    private(set) var lastWalkthrough: FinishedWalkthrough?
    private(set) var walkthroughProblem: String?
    private(set) var unsent: [UnsentWalkthrough] = []
    private(set) var lastDebugDirectory: URL?
    @ObservationIgnored private(set) var debugFinish: Task<Void, Never>?
    private(set) var review: SessionReview?
    private var reviews: [String: SessionReview] = [:]
    private var latestSessionID: String?
    @ObservationIgnored private var opensOnceSettled: Set<String> = []
    var openOnboarding: (() -> Void)?
    var openSettingsWindow: (() -> Void)?
    var requestedSettingsPane: SettingsView.Pane?
    var openReviewWindow: (() -> Void)?
    let breakShortcut = KeyShortcut.nextTask
    private var breakHotkey: GlobalHotkey?
    let widenShortcut = KeyShortcut.widenCapture
    let followShortcut = KeyShortcut.followPointer
    private(set) var scopeHotkeys: (widen: GlobalHotkey, follow: GlobalHotkey)?
    let discardShortcut = KeyShortcut.discardRecording
    private(set) var discardHotkeys: (discard: GlobalHotkey, cancel: GlobalHotkey)?
    private var openWindows = 0

    private(set) var shortcut: KeyShortcut
    private(set) var shortcutRegistered = false
    private(set) var isScouting = false {
        didSet { updates.isRecording = isScouting }
    }
    var confirmingModelRemoval: TranscriptionEngineChoice?
    let parakeetOffer = ParakeetOffer()
    var confirmingDiscard = false {
        didSet {
            guard confirmingDiscard != oldValue else { return }
            if confirmingDiscard { discardHotkeys?.cancel.register(.escape) } else { discardHotkeys?.cancel.unregister() }
        }
    }

    var canDiscardScouting: Bool {
        session?.cards.contains { $0.isLocked } != true
    }

    private var hotkey: GlobalHotkey?

    static var rendersOnly: Bool {
        OptimiseReplay.output != nil || PanelGallery.directory != nil || ReviewGallery.directory != nil || EngineGallery.directory != nil || PickerGallery.directory != nil || SafeSendGallery.directory != nil || LinearDemo.directory != nil
    }

    private static let shortcutKey = "shortcut.startScouting"

    init() {
        Self.refuseLaunchFlagsOnTheReleaseBundle()
        let integrations = Integrations()
        self.integrations = integrations
        linear = SnapshotMode.makeLinearAccount()
        dispatcher = Dispatcher(integrations: integrations, bridge: bridge, preferences: preferences, linear: linear)
        OptimiseReview.sweepWorkspaces()
        if let data = UserDefaults.standard.data(forKey: Self.shortcutKey),
           let saved = try? JSONDecoder().decode(KeyShortcut.self, from: data) {
            shortcut = saved
        } else {
            shortcut = .startScouting
        }
        LiveUIScale.preferences = preferences
        if let output = OptimiseReplay.output {
            Task { await OptimiseReplay.run(dispatcher: dispatcher, output: output) }
            return
        }
        if let directory = PanelGallery.directory {
            Task { await PanelGallery.run(model: self, into: directory) }
            return
        }
        if let directory = EngineGallery.directory {
            Task { await EngineGallery.run(model: self, into: directory) }
            return
        }
        let hotkey = GlobalHotkey { [weak self] in self?.toggleScouting(input: GlobalHotkey.lastPressTime) }
        self.hotkey = hotkey
        shortcutRegistered = Self.rendersOnly ? false : hotkey.register(shortcut)
        dispatcher.dryRun = SimulationMode.isDryRun
        NSLog("[scout-data] delivery %@ (%@)", dispatcher.dryRun ? "dry-run" : "live", SimulationMode.deliveryReason)
        StrayCopies.scan()
        dispatcher.onCardChanged = { [weak self] card in self?.cardChanged(card) }
        dispatcher.linearParent = { [weak self] card in try await self?.reviews[card.sessionID]?.ensureLinearParent(for: card) }
        if !Self.rendersOnly { bridge.start() }
        EngineMigration.run(preferences: preferences, offer: parakeetOffer)
        watchTranscriptionEngine()
        if SimulationMode.whisperDownloads { whisperModels.download() }
        if SimulationMode.parakeetDownloads { parakeetModels.download() }
        if let steps = SimulationMode.whisperDrill {
            Task { await SimulationMode.runWhisperDrill(store: whisperModels, steps: steps) }
        }
        if let steps = SimulationMode.parakeetDrill {
            Task { await SimulationMode.runWhisperDrill(store: parakeetModels, steps: steps) }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            hud.prepare(model: self)
            picker.prepare()
            canvas.prepare()
        }
        connectCanvas()
        if let directory = CanvasDrill.directory {
            Task { await CanvasDrill.run(model: self, into: directory) }
        }
        if let directory = AimDrill.directory {
            Task { await AimDrill.run(model: self, into: directory) }
        }
        picker.model.onChoose = { [weak self] target, mode, intent, reason in self?.choose(target, mode: mode, intent: intent, reason: reason) }
        picker.model.immediateShortcut = { [preferences] in preferences.immediateShortcut }
        picker.model.onCopy = { [weak self] intent in self?.copyFromPicker(intent) }
        picker.model.onDismiss = { [weak self] in self?.dismissPicker() }
        picker.model.onRevealDebug = { [weak self] url in self?.revealDebugData(at: url) }
        connectSuggestions()
        connectBasket()
        ScoutAppDelegate.onRecord = { [weak self] request in self?.record(request) }
        ScoutAppDelegate.onShouldTerminate = { [weak self] in self?.shouldTerminate() ?? .terminateNow }
        ScoutAppDelegate.onWillFinishLaunching = { [preferences] in preferences.applyAppearance() }
        if !Self.rendersOnly {
            unsent = UnsentWalkthroughs.load()
            if !unsent.isEmpty { DeliveryLog.note("[scout-safe-send] %d recordings were not delivered, listed in the menu", unsent.count) }
            pending = Dictionary(PendingWalkthroughs.load().map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            connectNotes()
            let keptPartials = Set(pending.keys).union(FinalizeJournal.ids()).union(unsent.map(\.id))
            let keptSessions = FinalizeJournal.protectedSessions()
            Task.detached(priority: .background) {
                let resolution = ScoutDataRoot.current
                NSLog("[scout-data] root %@ (%@), pruning %@", resolution.root.path, resolution.reason, resolution.allowsPruning ? "on" : "off")
                ScoutPaths.prune(keeping: keptSessions)
                if resolution.allowsPruning {
                    WalkthroughBundle.sweepPartials(keeping: keptPartials) { NSLog("[scout-prune] %@", $0) }
                }
            }
            recoverPending()
        }
        if let pane = SettingsView.requestedPane, let directory = SnapshotMode.directory {
            Task { await SnapshotMode.captureSettings(model: self, into: directory, pane: pane) }
        }
        if let directory = ReviewGallery.directory {
            Task { await ReviewGallery.run(model: self, into: directory) }
        }
        if let directory = PickerGallery.directory {
            Task { await PickerGallery.run(model: self, into: directory) }
        }
        if let directory = SafeSendGallery.directory {
            Task { await SafeSendGallery.run(model: self, into: directory) }
        }
        if let directory = LinearDemo.directory {
            Task { await LinearDemo.run(model: self, directory: directory) }
        }
        if let directory = SimulationMode.deliveryCheck {
            Task { await SimulationMode.runDeliveryCheck(model: self, directory: directory) }
        }
        if let output = SimulationMode.openSettingsOutput {
            SimulationMode.listenForOpenSettings(output: output)
        }
        if SimulationMode.reopensLatest {
            Task { await SimulationMode.reopenLatest(model: self) }
        }
        if let output = CaptureUXDemo.outputDirectory {
            Task { await CaptureUXDemo.run(model: self, output: output) }
        }
        if let output = HeroDemo.outputDirectory {
            Task { await HeroDemo.run(model: self, output: output) }
        }
        if let output = ExpandKeyCheck.outputDirectory {
            Task { await ExpandKeyCheck.run(model: self, output: output) }
        }
        if let flow = EngineFlowSimulation.requested {
            Task { await EngineFlowSimulation.run(flow, model: self) }
        }
        if let output = NoteDrill.output {
            Task { await NoteDrill.run(model: self, output: output) }
        }
        if let output = CloseDrill.output {
            Task { await CloseDrill.run(model: self, output: output) }
        }
        if let output = SizeDrill.output {
            Task { await SizeDrill.run(model: self, output: output) }
        }
        if let fixture = QueuedSendDrill.fixture {
            Task { await QueuedSendDrill.run(model: self, fixtureURL: fixture) }
        } else if let fixture = ClipboardDrill.fixture {
            Task { await ClipboardDrill.run(model: self, fixtureURL: fixture) }
        } else if let fixture = FinalizeDrill.fixture {
            Task { await FinalizeDrill.run(model: self, fixtureURL: fixture) }
        } else if let fixture = BasketDrill.fixture {
            Task { await BasketDrill.run(model: self, fixtureURL: fixture) }
        } else if let fixture = SimulationMode.walkthroughFixture {
            Task { await SimulationMode.runWalkthrough(model: self, fixtureURL: fixture) }
        } else if let audio = SimulationMode.audioFile {
            if SimulationMode.isQuickStop {
                Task { await SimulationMode.runQuickStop(model: self, audio: audio) }
            } else {
                Task { await SimulationMode.run(model: self, audio: audio) }
            }
        }
    }

    func updateShortcut(_ newShortcut: KeyShortcut) {
        shortcut = newShortcut
        slotHotkeys?.refreshBlocked()
        shortcutRegistered = hotkey?.register(newShortcut) ?? false
        if let data = try? JSONEncoder().encode(newShortcut) {
            UserDefaults.standard.set(data, forKey: Self.shortcutKey)
        }
    }

    func suspendShortcut() {
        hotkey?.unregister()
    }

    func resumeShortcut() {
        shortcutRegistered = hotkey?.register(shortcut) ?? false
    }

    var simulatedInput: URL?
    var onSessionCreated: ((ScoutingSession) -> Void)?

    func triggerHotkey(at time: TimeInterval) {
        hotkey?.press(at: time)
    }

    func toggleScouting(input: TimeInterval = InteractionTimings.now) {
        isScouting ? finishScouting(input: input) : startScouting(inputFile: simulatedInput, input: input)
    }

    func finishScouting(input: TimeInterval) {
        guard isScouting else { return }
        let timings = InteractionTimings.shared
        timings.measure("finish→pill-hidden", from: input)
        stopScouting { timings.mark("finish→handoff", from: input) }
    }

    func record(_ request: RecordRequest) {
        if isScouting {
            if session?.walkthrough != nil { boundTarget = request.target } else { NSSound.beep() }
            return
        }
        startScouting(inputFile: simulatedInput, input: InteractionTimings.now, target: request.target)
    }

    func startSplitTasks() {
        startScouting(result: .tasks)
    }

    func configure(_ transcriber: LiveTranscriber) {
        transcriber.modulePreference = preferences.transcriptionModule
        transcriber.localePreference = preferences.transcriptionLocale
        transcriber.pin(terms: preferences.transcriptionTermList)
    }

    func startScouting(inputFile: URL? = nil, segmentation: Segmentation? = nil, result: SessionResult = .walkthrough, input: TimeInterval = InteractionTimings.now, target: ApiaryTarget? = nil, onInputFinished: (() -> Void)? = nil) {
        guard !isScouting else { return }
        if basketPanel.model.pending?.automatic == true {
            DeliveryLog.note("[scout-basket] a recording started, so the quiet send waits")
            basketPanel.model.undo()
        }
        if !basketPanel.isOpen, isResolving(basketPanel.model.phase) {
            resolveGeneration += 1
            basketPanel.model.hide()
        }
        guard inputFile != nil || permissions.state(of: .microphone).isGranted else {
            onboarding.go(to: .access)
            openOnboarding?()
            return
        }
        let timings = InteractionTimings.shared
        hud.showPill(model: self)
        timings.measure("hotkey→pill", from: input, committed: InteractionTimings.now)
        let session = ScoutingSession(
            bridge: bridge,
            recordsScreen: preferences.includeClips && SimulationMode.fixtureVideo == nil,
            segmentation: segmentation ?? preferences.segmentation,
            producesWalkthrough: result == .walkthrough,
            keepsDebugData: preferences.keepsDebugData,
            apiary: apiary
        )
        session.transcriber.inputFile = inputFile
        configure(session.transcriber)
        if let scenario = SimulationMode.microphoneScenario, let inputFile {
            let transcriber = session.transcriber
            if let route = try? SimulatedRoute(scenario: scenario, audio: inputFile, onFinish: { Task { @MainActor in transcriber.onInputFinished?() } }) {
                transcriber.microphone = MicrophoneCapture(simulated: true, device: route.makeDevice)
                transcriber.inputFile = nil
            }
        }
        session.transcriber.faultAfter = SimulationMode.analyzerFaultAfter
        configureTranscriptionEngine(of: session)
        session.transcriber.onInputFinished = onInputFinished
        if result == .tasks { connectTasks(of: session) }
        onSessionCreated?(session)
        self.session = session
        canvas.session = session
        isScouting = true
        boundTarget = result == .walkthrough ? target : nil
        timings.begin(logging: session.directory.appendingPathComponent("timings.jsonl"))
        session.presentScope = { [weak session] change, changeInput in
            guard let session else { return }
            if session.capture.scopes.count == 1 {
                timings.measure("hotkey→recording", from: input, detail: "pill and capture frame on screen")
            } else {
                let name = change.byUser ? "expand" : change.refined ? "refine" : "follow"
                timings.measure(name, from: changeInput, detail: "\(change.scope.rawValue) \(change.region ?? "")")
            }
        }
        session.aim.measure = { name, input in timings.measure(name, from: input) }
        session.onFirstFrame = { time in timings.mark("hotkey→first-frame", from: input, at: time) }
        hud.attach(session, model: self)
        let breakHotkey = breakHotkey ?? GlobalHotkey { [weak self] in self?.session?.splitNow() }
        self.breakHotkey = breakHotkey
        breakHotkey.register(breakShortcut)
        let scopeHotkeys = scopeHotkeys ?? (
            widen: GlobalHotkey { [weak self] in self?.session?.follower.expand(input: GlobalHotkey.lastPressTime) },
            follow: GlobalHotkey { [weak self] in self?.session?.follower.follow(input: GlobalHotkey.lastPressTime) }
        )
        self.scopeHotkeys = scopeHotkeys
        scopeHotkeys.widen.register(widenShortcut)
        scopeHotkeys.follow.register(followShortcut)
        let discardHotkeys = discardHotkeys ?? (
            discard: GlobalHotkey { [weak self] in self?.pressDiscard() },
            cancel: GlobalHotkey { [weak self] in self?.confirmingDiscard = false }
        )
        self.discardHotkeys = discardHotkeys
        discardHotkeys.discard.register(discardShortcut)
        session.begin()
        if result == .walkthrough, boundTarget == nil {
            suggestions.warmUp()
            Task { await prefetchTargets() }
        }
    }

    private static func refuseLaunchFlagsOnTheReleaseBundle() {
        let bundle = Bundle.main.bundleIdentifier ?? "none"
        let resolution = ScoutDataRoot.current
        let flags = ScoutDataRoot.launchFlags(in: ProcessInfo.processInfo.arguments)
        NSLog("[scout-data] defaults domain %@ (%@)", bundle, resolution.isRelease ? "release" : "test build")
        guard resolution.isRelease, !flags.isEmpty else { return }
        if flags.contains(ScoutDataRoot.allowReleaseSimulationFlag) {
            NSLog("[scout-data] WARNING: launch flags on the release bundle, opted in with %@; the release defaults domain %@ and data root %@ are in use", ScoutDataRoot.allowReleaseSimulationFlag, bundle, resolution.root.path)
            return
        }
        let message = "Scout refuses launch flags under the release bundle id \(bundle): \(flags.joined(separator: " ")). Build a test copy with PRODUCT_BUNDLE_IDENTIFIER=com.trmdy.scout.dev.<task> (every xcodebuild line, tests included), or pass \(ScoutDataRoot.allowReleaseSimulationFlag) to use the release defaults and data on purpose."
        NSLog("[scout-data] %@", message)
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(2)
    }

    private func configureTranscriptionEngine(of session: ScoutingSession) {
        if SimulationMode.secondPassFails {
            session.transcriptionEngine = FailingTranscriptionEngine()
            return
        }
        if SimulationMode.whisperFails {
            session.transcriptionEngine = FailingTranscriptionEngine(name: "simulated-whisper-failure")
            session.fallbackEngine = AppleTranscriptionEngine()
            return
        }
        if SimulationMode.whisperIsEmpty {
            session.transcriptionEngine = EmptyTranscriptionEngine()
            session.fallbackEngine = AppleTranscriptionEngine()
            return
        }
        guard let store = modelStore(for: preferences.transcriptionEngine) else { return }
        if let engine = store.readyEngine {
            session.transcriptionEngine = engine
            session.fallbackEngine = AppleTranscriptionEngine()
            if store.state != .ready {
                store.warmUp()
                NSLog("[scout-transcript] %@ is %@; this session falls back to the Apple pass unless it is ready %d s after the session ends", store.displayName, store.state.summary, Int(ScoutingSession.prepareLimit))
            }
        } else {
            NSLog("[scout-transcript] %@ is selected but the model is %@; using the Apple pass", store.displayName, store.state.summary)
            session.skippedEngines.append(SkippedEngine(engine: store.displayName, reason: "model is \(store.state.summary)"))
            session.plannedFallbacks.append(FallbackEvent(from: store.model.engineName, to: AppleTranscriptionEngine().name, reason: .notInstalled, detail: "model is \(store.state.summary)"))
        }
    }

    private func watchFinishing(of session: ScoutingSession, walkthroughID: String) {
        let progress = withObservationTracking {
            session.finishing
        } onChange: {
            Task { @MainActor [weak self, weak session] in
                guard let self, let session else { return }
                self.watchFinishing(of: session, walkthroughID: walkthroughID)
            }
        }
        guard pickerWalkthroughID == walkthroughID else { return }
        picker.model.finishing = progress
    }

    func modelStore(for choice: TranscriptionEngineChoice) -> ModelStore? {
        switch choice {
        case .whisper: whisperModels
        case .parakeet: parakeetModels
        case .apple: nil
        }
    }

    private func watchTranscriptionEngine() {
        let choice = withObservationTracking {
            preferences.transcriptionEngine
        } onChange: {
            Task { @MainActor [weak self] in self?.watchTranscriptionEngine() }
        }
        modelStore(for: choice)?.warmUp()
    }

    @ObservationIgnored private var prefetched = TargetDirectory(targets: [], source: .loading)

    private func prefetchTargets() async {
        prefetched = TargetDirectory(targets: [], source: .loading)
        prefetched = await TargetDirectory.load(apiary: apiary, hive: integrations.hiveClient)
    }

    private func connectTasks(of session: ScoutingSession) {
        session.onSnippetClosed = { [weak self, weak session] snippet, immediate in
            guard let self, let session else { return }
            session.adopt(dispatcher.accept(snippet, from: session, sendImmediately: immediate))
        }
        session.refineCard = { [weak self] card, snippet in
            self?.dispatcher.refine(card, to: snippet)
        }
        session.onSnippetDiscarded = { [weak self, weak session] snippetID in
            guard let self, let card = session?.cards.first(where: { $0.snippet.id == snippetID }), !card.isLocked else { return nil }
            dispatcher.withdraw(card)
            return card
        }
    }

    private func endScoutingControls() {
        isScouting = false
        canvas.session = nil
        confirmingDiscard = false
        breakHotkey?.unregister()
        scopeHotkeys?.widen.unregister()
        scopeHotkeys?.follow.unregister()
        discardHotkeys?.discard.unregister()
        hud.hidePill()
    }

    func pressDiscard() {
        guard isScouting else { return }
        guard canDiscardScouting else {
            NSSound.beep()
            return
        }
        if confirmingDiscard {
            Task { await discardScouting() }
        } else {
            confirmingDiscard = true
        }
    }

    func discardScouting() async {
        guard isScouting, canDiscardScouting, let session else { return }
        canvas.keepsDrawingAfterSession = true
        endScoutingControls()
        boundTarget = nil
        session.onSnippetClosed = nil
        for card in dispatcher.cards where card.sessionID == session.id {
            dispatcher.withdraw(card)
        }
        stackChanged()
        await session.end(refiningTranscript: false)
        session.walkthrough?.discard()
        Self.removeSessionFiles(at: session.directory)
    }

    func discard(_ review: SessionReview) {
        guard review.canDiscard else { return }
        for card in review.tasks {
            dispatcher.withdraw(card)
        }
        reviews[review.sessionID] = nil
        if latestSessionID == review.sessionID { latestSessionID = nil }
        if self.review === review { self.review = nil }
        Self.removeSessionFiles(at: review.directory)
        stackChanged()
    }

    private static func removeSessionFiles(at directory: URL) {
        let manager = FileManager.default
        try? manager.removeItem(at: directory)
        let day = directory.deletingLastPathComponent()
        if (try? manager.contentsOfDirectory(atPath: day.path))?.isEmpty == true {
            try? manager.removeItem(at: day)
        }
    }

    func stopScouting(handedOff: (() -> Void)? = nil) {
        guard isScouting, let session else { return }
        endScoutingControls()
        parakeetOffer.sessionFinished()
        if let walkthrough = session.walkthrough {
            let pressed = ContinuousClock.now
            watchFinishing(of: session, walkthroughID: walkthrough.bundle.id)
            if let target = boundTarget {
                boundTarget = nil
                openBound(target, expecting: walkthrough.bundle.id, pressedAt: pressed)
            } else if basket.isOn {
                basketing.insert(walkthrough.bundle.id)
                startFinishing(walkthrough.bundle, of: session)
            } else {
                let spoken = session.ledger.utterances.map(\.text).joined(separator: " ")
                openPicker(for: nil, expecting: walkthrough.bundle.id, pressedAt: pressed, feedback: TargetSuggestions.feedback(transcript: spoken, context: session.ledger.contexts.last?.context ?? session.context), debug: session.debug?.directory)
            }
            walkthrough.sessionDirectory = session.directory
            track(walkthrough.bundle.id, directory: walkthrough.bundle.partialDirectory)
            Task { await finishWalkthrough(walkthrough, of: session, pressedAt: pressed, handedOff: handedOff) }
            return
        }
        let collecting = basket.isOn ? "tasks:" + session.id : nil
        if let collecting { basketing.insert(collecting) }
        Task {
            defer { if let collecting { basketing.remove(collecting) } }
            await session.end()
            let review = SessionReview(session: session, dispatcher: dispatcher)
            guard !review.tasks.isEmpty || !review.leftoverSpeech.isEmpty else {
                handedOff?()
                stackChanged()
                finishDebug(of: session)
                return
            }
            reviews[session.id] = review
            latestSessionID = session.id
            handedOff?()
            if let first = review.tasks.first { review.select(first) }
            var collected = false
            if collecting != nil { collected = await collect(review.tasks) }
            review.save()
            if !isScouting {
                if shouldOpenReview(review), !collected {
                    show(review)
                } else {
                    if review.isPreparing { opensOnceSettled.insert(review.sessionID) }
                    if self.review == nil { self.review = review }
                    stackChanged()
                }
            }
            await session.exportVideo()
            session.debug?.mark("videoExported")
            review.videoFinished()
            removeSegments(of: session)
            finishDebug(of: session)
        }
    }

    private func finishWalkthrough(_ walkthrough: WalkthroughRecorder, of session: ScoutingSession, pressedAt: ContinuousClock.Instant, handedOff: (() -> Void)? = nil) async {
        if !walkthrough.checkpoint(at: session.ledger.end, sources: walkthroughSources(of: session, recorder: walkthrough)) { warnUnsaved() }
        await session.end()
        if !walkthrough.checkpoint(at: session.ledger.end, sources: walkthroughSources(of: session, recorder: walkthrough)) { warnUnsaved() }
        let ended = ContinuousClock.now
        if let delay = SimulationMode.walkthroughFinishDelay { try? await Task.sleep(for: delay) }
        do {
            let outcome = try await walkthrough.finish(at: session.ledger.end, sources: walkthroughSources(of: session, recorder: walkthrough))
            var timings = outcome.timings.mapValues { $0 + (ended - pressedAt).seconds }
            timings["sessionEnded"] = (ended - pressedAt).seconds
            let finished = FinishedWalkthrough(directory: outcome.directory, walkthrough: outcome.walkthrough, timings: timings, debugDirectory: session.debug?.directory)
            lastWalkthrough = finished
            walkthroughProblem = nil
            handedOff?()
            walkthroughReady(finished)
        } catch {
            let id = walkthrough.bundle.id
            if let finished = existingFinal(id) {
                DeliveryLog.note("[scout-finalize] %@ reported %@ but its walkthrough was saved; carrying on", id, String(describing: error))
                FinalizeJournal.remove(id)
                lastWalkthrough = finished
                walkthroughProblem = nil
                handedOff?()
                walkthroughReady(finished)
                stackChanged()
                finishDebug(of: session, walkthrough: finished)
                let media = session.directory.appendingPathComponent("media", isDirectory: true)
                Task.detached(priority: .background) { try? FileManager.default.removeItem(at: media) }
                return
            }
            track(id, directory: walkthrough.bundle.partialDirectory)
            basketing.remove(id)
            stopFinishing(id)
            queuedSends.removeValue(forKey: id)
            dismissedWhileFinishing.remove(id)
            lastWalkthrough = nil
            walkthroughProblem = "The walkthrough couldn't be saved: \(error)"
            finishDebug(of: session)
            finalizeFailed(id, error: error)
            if pickerWalkthroughID == id {
                picker.model.failed("The walkthrough couldn't be saved. It's in the menu to try again.")
                if picker.model.isBound {
                    lastDeliveryLine = "The walkthrough couldn't be saved, so nothing was added to the review. It's in the menu to try again."
                    picker.model.confirm(lastDeliveryLine ?? "", caution: true)
                    picker.close(after: .seconds(4))
                }
            }
            stackChanged()
            return
        }
        stackChanged()
        finishDebug(of: session, walkthrough: lastWalkthrough?.walkthrough.id == walkthrough.bundle.id ? lastWalkthrough : nil)
        let media = session.directory.appendingPathComponent("media", isDirectory: true)
        Task.detached(priority: .background) {
            try? FileManager.default.removeItem(at: media)
        }
    }

    private func walkthroughSources(of session: ScoutingSession, recorder: WalkthroughRecorder) -> WalkthroughRecorder.Sources {
        let transcriber = session.transcriber
        let microphone = transcriber.microphoneSummary
        let failure: Walkthrough.TranscriptFailure?
        if case .refined = session.transcriptPass, !session.ledger.utterances.isEmpty {
            failure = nil
        } else if let failed = transcriber.failure, let reason = failed.microphone, let microphone {
            failure = microphone.buffers == 0
                ? Walkthrough.TranscriptFailure(reason: .noAudio, message: reason)
                : Walkthrough.TranscriptFailure(reason: .micStopped, message: reason, t: failed.at.map(Walkthrough.milliseconds))
        } else if let failed = transcriber.failure {
            failure = Walkthrough.TranscriptFailure(reason: .analyzerFailed, message: failed.message, t: failed.at.map(Walkthrough.milliseconds))
        } else if let microphone, microphone.buffers == 0 {
            failure = Walkthrough.TranscriptFailure(reason: .noAudio, message: "\(microphone.device ?? "the microphone") sent no audio")
        } else if session.ledger.utterances.isEmpty, transcriber.heardSound {
            failure = Walkthrough.TranscriptFailure(reason: .noWords)
        } else {
            failure = nil
        }
        let granted = session.transcriber.inputFile != nil || session.transcriber.microphone.isSimulated || permissions.state(of: .microphone).isGranted
        let screen: Walkthrough.Grant? = recorder.hasMedia || CGPreflightScreenCaptureAccess() ? .granted : (preferences.includeClips ? .denied : nil)
        return WalkthroughRecorder.Sources(
            screen: screen,
            microphone: granted ? .granted : .denied,
            accessibility: AXIsProcessTrusted() ? .granted : .denied,
            transcript: failure == nil ? .ready : .unavailable,
            transcriptFailure: failure,
            transcriptEvents: transcriber.events,
            language: transcriber.localeIdentifier,
            engine: transcriber.run?.engine,
            failed: session.captureProblem != nil && preferences.includeClips,
            microphoneSummary: microphone.map(MicrophoneCapture.walkthroughMicrophone)
        )
    }

    func sendLastWalkthrough() {
        guard let lastWalkthrough, !isScouting else { return }
        if basket.items.contains(where: { $0.id == lastWalkthrough.walkthrough.id }) {
            openBasket()
            return
        }
        openPicker(for: lastWalkthrough, expecting: lastWalkthrough.walkthrough.id, pressedAt: .now)
    }

    @ObservationIgnored private(set) var pickerWalkthroughID: String?
    @ObservationIgnored private var pickerOpenings = 0
    @ObservationIgnored private var deliveries: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var inFlight: [Int: UnsentWalkthrough] = [:]
    @ObservationIgnored private var queuedSends: [String: QueuedSend] = [:]
    @ObservationIgnored private var dismissedWhileFinishing: Set<String> = []
    @ObservationIgnored private var pending: [String: PendingWalkthrough] = [:]
    @ObservationIgnored private(set) var refinalizing: Set<String> = []
    @ObservationIgnored private var deliveryCount = 0
    @ObservationIgnored private var quitWaiting = false
    @ObservationIgnored private var quitForced = false

    func openPicker(for finished: FinishedWalkthrough?, expecting walkthroughID: String, pressedAt: ContinuousClock.Instant, feedback: RankFeedback? = nil, debug: URL? = nil, near: CGPoint? = nil) {
        picker.model.release()
        flushSuggestTelemetry()
        pickerOpenings += 1
        pickerWalkthroughID = walkthroughID
        chosen = nil
        finishPressedAt = pressedAt
        pickerTimings = ["finishEpochMs": (Date().timeIntervalSince1970 * 1000).rounded() - ApiaryBridge.milliseconds(.now - pressedAt)]
        suggestions.begin()
        suggestTelemetry.begin(opening: pickerOpenings, debugDirectory: debug ?? finished?.debugDirectory, on: suggestions.isOn, keeps: preferences.keepsDebugData)
        picker.model.reset(with: finished)
        if suggestions.showsOffer {
            picker.model.offer = .asking
            suggestions.markOffered()
        }
        suggestions.offer(feedback: feedback ?? finished.map { TargetSuggestions.feedback(from: $0.walkthrough) })
        if !prefetched.targets.isEmpty {
            picker.model.setTargets(prefetched.targets, source: prefetched.source)
            suggestions.offer(candidates: prefetched.targets)
        }
        pickerTimings["suggestRequested"] = suggestions.requests > 0 ? ApiaryBridge.milliseconds(.now - pressedAt) : nil
        picker.open(near: near ?? NSEvent.mouseLocation)
        suggestTelemetry.opened()
        pickerTimings["pickerShown"] = ApiaryBridge.milliseconds(.now - pressedAt)
        if !prefetched.targets.isEmpty { pickerTimings["targetsListed"] = pickerTimings["pickerShown"] }
        DispatchQueue.main.async { [weak self] in
            self?.pickerTimings["pickerPainted"] = ApiaryBridge.milliseconds(.now - pressedAt)
        }
        Task { await loadTargets(pressedAt: pressedAt) }
    }

    private func openBound(_ target: ApiaryTarget, expecting walkthroughID: String, pressedAt: ContinuousClock.Instant) {
        picker.model.release()
        flushSuggestTelemetry()
        pickerOpenings += 1
        pickerWalkthroughID = walkthroughID
        chosen = (target, .paste, pressedAt)
        queuedSends[walkthroughID] = QueuedSend(target: target, mode: .paste, viaApiary: target.viaApiary, bound: true, intent: .polish, reason: .proof)
        finishPressedAt = pressedAt
        lastDeliveryLine = nil
        pickerTimings = ["finishEpochMs": (Date().timeIntervalSince1970 * 1000).rounded() - ApiaryBridge.milliseconds(.now - pressedAt)]
        suggestions.begin()
        picker.model.reset()
        picker.model.bind(target, saying: "Adding to the proof review…")
        picker.open(near: NSEvent.mouseLocation, takingKeys: false)
        picker.compact()
        pickerTimings["pickerShown"] = ApiaryBridge.milliseconds(.now - pressedAt)
    }

    func loadTargets(pressedAt: ContinuousClock.Instant) async {
        let result = await TargetDirectory.load(apiary: apiary, hive: integrations.hiveClient)
        picker.model.setTargets(result.targets, source: result.source)
        if picker.isOpen, !picker.model.isBound {
            let before = suggestions.requests
            suggestions.offer(candidates: result.targets)
            if suggestions.requests > before { pickerTimings["suggestRequested"] = ApiaryBridge.milliseconds(.now - pressedAt) }
        }
        pickerTimings["targetsRefreshed"] = ApiaryBridge.milliseconds(.now - pressedAt)
        if pickerTimings["targetsListed"] == nil { pickerTimings["targetsListed"] = pickerTimings["targetsRefreshed"] }
    }

    @ObservationIgnored private var chosen: (target: ApiaryTarget, mode: DeliveryMode, at: ContinuousClock.Instant)?
    @ObservationIgnored private(set) var basketing: Set<String> = []
    @ObservationIgnored private var basketViaApiary = false
    @ObservationIgnored private var quietTimer: Task<Void, Never>?
    @ObservationIgnored private(set) var basketTimings: [String: Double] = [:]
    @ObservationIgnored private var basketOpenedAt: ContinuousClock.Instant?
    @ObservationIgnored private var resolveGeneration = 0
    @ObservationIgnored private var basketInFlight: Set<String> = []
    private(set) var basketFinishing: [BasketItem] = []
    private(set) var basketSent: [String: String] = [:]
    static let basketFinishingWait: Duration = .seconds(90)

    private struct BasketResult {
        var sent: [(title: String, count: Int)] = []
        var failed: [(title: String, reason: String)] = []
        var tracked = false

        mutating func merge(_ other: BasketResult) {
            for row in other.sent {
                if let index = sent.firstIndex(where: { $0.title == row.title }) { sent[index].count += row.count } else { sent.append(row) }
            }
            failed += other.failed
            tracked = tracked || other.tracked
        }
    }

    private func startFinishing(_ bundle: WalkthroughBundle, of session: ScoutingSession) {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        let context = session.ledger.contexts.last?.context ?? session.context
        let spoken = session.ledger.utterances.map(\.text).joined(separator: " ")
        let capture = ScoutEnvelope.Capture(id: bundle.id, title: nil, capturedAt: formatter.string(from: Date()), transcript: spoken, context: ScoutEnvelope.Context(app: context?.app.name, bundleId: context?.app.bundleID, url: context?.location, windowTitle: context?.windowTitle), media: [], bundlePath: bundle.directory.path)
        basketFinishing.removeAll { $0.id == bundle.id }
        basketFinishing.append(BasketItem(id: bundle.id, capture: capture, context: BasketContext(source: .voice), addedAt: Date()))
        basketPanel.model.setFinishing(basketFinishing)
        DeliveryLog.note("[scout-basket] %@ is finishing; Review & send shows it as Finishing…", bundle.id)
    }

    private func stopFinishing(_ id: String) {
        guard basketFinishing.contains(where: { $0.id == id }) else { return }
        basketFinishing.removeAll { $0.id == id }
        basketPanel.model.dropFinishing(id)
    }

    private func isFinishing(_ id: String) -> Bool {
        basketFinishing.contains { $0.id == id }
    }

    private func connectBasket() {
        dispatcher.collects = { [weak self] in self?.basket.isOn == true }
        let model = basketPanel.model
        model.immediateShortcut = { [preferences] in preferences.immediateShortcut }
        model.onAssign = { [weak self] item, target in
            self?.basket.assign(item.id, to: BasketRouter.destination(target), reason: .user)
            DeliveryLog.note("[scout-basket] moved %@ to %@:%@", item.id, target.kind, target.id)
        }
        model.onRelease = { [weak self] groups, intent, automatic in
            guard let self else { return }
            if automatic, preferences.basketQuietMinutes == 0 || quietBusy || Date().timeIntervalSince(basket.lastAddedAt ?? .distantPast) < quietSeconds - 1 {
                DeliveryLog.note("[scout-basket] quiet send dropped at release: turned off or Scout is busy")
                model.hide()
                basketPanel.close()
                return
            }
            sendBatch(groups, intent: intent, automatic: automatic)
        }
        model.onClose = { [weak self] in self?.basketPanel.close() }
        model.onEmpty = { [weak self] in self?.emptyBasket() }
        model.onDelete = { [weak self] item in self?.deleteBasketItem(item) }
        model.onRestoreDeleted = { [weak self] emptied in self?.restoreDeleted(emptied) ?? false }
        model.onRefuse = { [weak self] text in self?.refuseDelete(text) }
        noticePanel.anchor = { [weak self] in
            guard let self, !basketPanel.model.isCompact else { return nil }
            basketPanel.reserve(below: 52 * LiveUIScale.value + 8)
            return basketPanel.frame
        }
        noticePanel.onClosed = { [weak self] in self?.undoableEmpties = [] }
        model.onReview = { [weak self] in
            guard let self else { return }
            model.undo()
            openBasket()
        }
        model.onRetry = { [weak self] in self?.openBasket() }
        model.onUndo = { [weak self] _ in
            guard let self else { return }
            for item in basket.items where !model.contains(item.id) && !basketInFlight.contains(item.id) {
                Task { await adoptIntoPanel(item) }
            }
        }
        basket.onAdd = { [weak self] item in self?.basketAdded(item) }
        if !Self.rendersOnly { scheduleQuietSend(atLaunch: true) }
    }

    private static func argument(_ name: String) -> String? {
        let prefix = "--\(name)="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
    }

    private func basketAdded(_ item: BasketItem) {
        let model = basketPanel.model
        if basketPanel.isOpen {
            Task { await adoptIntoPanel(item) }
        }
        if model.pending?.automatic == true {
            DeliveryLog.note("[scout-basket] something new was added, so the quiet send waits")
            model.undo()
        }
        if !basketPanel.isOpen, isResolving(model.phase) {
            resolveGeneration += 1
            model.hide()
        }
        scheduleQuietSend()
        guard !basketPanel.isOpen || model.isCompact, model.pending == nil, basketInFlight.isEmpty else { return }
        model.showAdded(basket.count)
        basketPanel.open(takingKeys: false)
        basketPanel.resize()
        basketPanel.close(after: .milliseconds(1400))
    }

    private func adoptIntoPanel(_ item: BasketItem) async {
        let model = basketPanel.model
        guard model.editable, model.pending == nil else {
            model.markSaved(item.id)
            return
        }
        let assignment = await BasketRouter.resolve([item], among: model.targets, basket: basket, suggestions: suggestions)[item.id]
        guard model.editable, model.pending == nil, !model.contains(item.id) || model.finishing.contains(where: { $0.id == item.id }), let current = basket.items.first(where: { $0.id == item.id }) else {
            model.markSaved(item.id)
            return
        }
        var adopted = current
        if let assignment {
            basket.assign(item.id, to: assignment.destination, reason: assignment.reason)
            adopted.assignment = assignment
        }
        let target = assignment.map { assignment in model.destinations.first { $0.key == assignment.key } ?? ApiaryTarget(kind: assignment.destination.kind, id: assignment.destination.id, sessionID: nil, title: assignment.destination.title) }
        model.adopt(adopted, to: target)
        basketPanel.resize()
        DeliveryLog.note("[scout-basket] %@ landed while Review & send was open; now %@", item.id, target.map { "to \($0.kind):\($0.id)" } ?? "without a destination")
    }

    private func collect(_ cards: [SnippetCard]) async -> Bool {
        var collected = false
        for card in cards where !card.isLocked && !card.state.isClosed {
            do {
                let capture = try await dispatcher.capture(for: card)
                guard basket.add(captures: [capture], context: BasketContext(source: .task)) else { continue }
                dispatcher.collected(card)
                collected = true
            } catch {
                DeliveryLog.note("[scout-basket] couldn't add task %@: %@", card.snippet.id, error.localizedDescription)
            }
        }
        return collected
    }

    func toggleDogfood() {
        basket.isOn.toggle()
        basketNotice(basket.isOn ? "Dogfood on · Basket collects" : "Dogfood off", symbol: basket.isOn ? "tray.and.arrow.down.fill" : "tray")
    }

    func reviewBasketFromShortcut() {
        guard !isScouting else {
            basketNotice("Review the basket after scouting", symbol: "tray")
            return
        }
        guard !basket.items.isEmpty || !basketFinishing.isEmpty else {
            basketNotice("Basket is empty", symbol: "tray")
            return
        }
        openBasket()
    }

    private func basketNotice(_ text: String, symbol: String, action: String? = nil, seconds: Double = 1.4, run: (() -> Void)? = nil) {
        if action == nil, noticePanel.isOpen, noticePanel.model.showsAction {
            NSLog("[scout-basket] kept the Undo notice up instead of: %@", text)
            return
        }
        noticePanel.model.onClose = { [weak self] in self?.noticePanel.close() }
        noticePanel.model.showNotice(text, symbol: symbol, action: action, closable: action != nil || seconds > 2, run: run)
        noticePanel.open(takingKeys: false)
        noticePanel.resize()
        noticePanel.close(after: .milliseconds(Int(seconds * 1000)))
    }

    func emptyBasket() {
        let review = basketPanel.model
        guard review.pending == nil else {
            basketNotice("The basket is about to send. Undo or wait, then empty it.", symbol: "tray.and.arrow.up", seconds: 3)
            return
        }
        let locked = basketInFlight.union(basket.items.filter(\.isAttempted).map(\.id))
        let stayingLocked = basket.items.filter { locked.contains($0.id) }.count
        let saving = basketFinishing.count
        var stay: [String] = []
        if stayingLocked > 0 { stay.append("\(stayingLocked) sending or waiting to retry") }
        if saving > 0 { stay.append(saving == 1 ? "1 still saving" : "\(saving) still saving") }
        let lockedLine = stay.isEmpty ? "" : " · " + stay.joined(separator: ", ") + (stayingLocked + saving == 1 ? " stays" : " stay")
        guard basket.items.contains(where: { !locked.contains($0.id) }) else {
            basketNotice(basket.items.isEmpty && saving == 0 ? "Basket is empty" : "Nothing to empty\(lockedLine)", symbol: "tray", seconds: 3)
            return
        }
        guard let emptied = basket.empty(keeping: locked) else {
            basketNotice("Scout couldn't keep a copy, so the basket stays.", symbol: "exclamationmark.triangle", seconds: 5)
            return
        }
        if basketPanel.isOpen, review.phase == .ready || isResolving(review.phase) || (review.isCompact && review.retryable && !basket.items.contains(where: { basketRetryIDs.contains($0.id) })) {
            basketPanel.close()
            review.hide()
        }
        scheduleQuietSend()
        undoableEmpties = noticePanel.isOpen && noticePanel.model.showsAction ? undoableEmpties + [emptied] : [emptied]
        let total = undoableEmpties.reduce(0) { $0 + $1.items.count }
        let count = total == 1 ? "1 capture" : "\(total) captures"
        basketNotice("Emptied \(count)\(lockedLine)", symbol: "tray", action: "Undo", seconds: 6) { [weak self] in
            self?.undoEmpty()
        }
    }

    private func refuseDelete(_ text: String) {
        if noticePanel.isOpen, noticePanel.model.showsAction, !undoableEmpties.isEmpty {
            basketNotice(text + " · Undo still brings back what you deleted", symbol: "exclamationmark.circle", action: "Undo", seconds: 6) { [weak self] in self?.undoEmpty() }
        } else {
            basketNotice(text, symbol: "exclamationmark.circle", seconds: 3)
        }
    }

    func deleteBasketItem(_ item: BasketItem) -> Basket.Emptied? {
        let title = WalkthroughText.truncated(item.lead, to: 40)
        if basketInFlight.contains(item.id) {
            refuseDelete("Can't delete “\(title)”: it's sending")
            return nil
        }
        if basketFinishing.contains(where: { $0.id == item.id }) {
            refuseDelete("Can't delete “\(title)”: it's still saving")
            return nil
        }
        guard let current = basket.items.first(where: { $0.id == item.id }) else { return nil }
        if current.isAttempted {
            refuseDelete("Can't delete “\(title)”: it's waiting to resend under its batch")
            return nil
        }
        guard let emptied = basket.empty(keeping: Set(basket.items.map(\.id)).subtracting([item.id])) else {
            refuseDelete("Scout couldn't keep a copy, so “\(title)” stays")
            return nil
        }
        scheduleQuietSend()
        undoableEmpties = noticePanel.isOpen && noticePanel.model.showsAction ? undoableEmpties + [emptied] : [emptied]
        showDeleteNotice()
        return emptied
    }

    private func showDeleteNotice() {
        let items = undoableEmpties.flatMap(\.items)
        guard !items.isEmpty else {
            if noticePanel.model.showsAction { noticePanel.close() }
            return
        }
        let text = items.count == 1 ? "Deleted “\(WalkthroughText.truncated(items[0].lead, to: 40))”" : "Deleted \(items.count) captures"
        basketNotice(text, symbol: "trash", action: "Undo", seconds: 6) { [weak self] in
            self?.undoEmpty()
        }
    }

    private func restoreDeleted(_ emptied: Basket.Emptied) -> Bool {
        guard basket.restore(emptied) else {
            refuseDelete("Scout couldn't put it back. It's saved in \(emptied.copy.lastPathComponent)")
            return false
        }
        let live = noticePanel.isOpen && noticePanel.model.showsAction
        undoableEmpties.removeAll { $0.copy == emptied.copy }
        scheduleQuietSend()
        if live, !undoableEmpties.isEmpty {
            showDeleteNotice()
        } else {
            if live { noticePanel.model.hide() }
            basketNotice("Back in the basket · \(basket.count)", symbol: "tray.and.arrow.down.fill")
        }
        return true
    }

    @ObservationIgnored private var undoableEmpties: [Basket.Emptied] = []
    @ObservationIgnored private var basketRetryIDs: Set<String> = []

    private func undoEmpty() {
        let empties = undoableEmpties
        undoableEmpties = []
        noticePanel.model.hide()
        guard !empties.isEmpty else { return }
        let failed = empties.reversed().filter { !basket.restore($0) }
        scheduleQuietSend()
        let review = basketPanel.model
        let live = basketPanel.isOpen && review.pending == nil && (review.phase == .ready || isResolving(review.phase))
        let restored = empties.filter { emptied in !failed.contains { $0.copy == emptied.copy } }.flatMap(\.items)
        let fromReview = restored.allSatisfy { review.wasDeleted($0.id) }
        review.restored(Set(restored.map(\.id)))
        if live, review.phase == .ready, fromReview {
            if let first = failed.first {
                basketNotice("Scout couldn't put them all back. They're saved in \(first.copy.lastPathComponent).", symbol: "exclamationmark.triangle", seconds: 5)
            } else {
                basketNotice("Back in the basket · \(basket.count)", symbol: "tray.and.arrow.down.fill")
            }
            return
        }
        let reopen = live
        if reopen {
            basketPanel.close()
            review.hide()
        }
        if let first = failed.first {
            basketNotice("Scout couldn't put them all back. They're saved in \(first.copy.lastPathComponent).", symbol: "exclamationmark.triangle", seconds: 5)
        } else {
            basketNotice(reopen ? "Back in the basket · \(basket.count) · open Review again to see them" : "Back in the basket · \(basket.count)", symbol: "tray.and.arrow.down.fill", seconds: reopen ? 4 : 1.4)
        }
    }

    func openBasket() {
        let model = basketPanel.model
        if model.pending?.automatic == true { model.undo() }
        guard !basket.items.isEmpty || !basketFinishing.isEmpty, model.pending == nil, model.phase != .sending, basketInFlight.isEmpty else {
            if !basketInFlight.isEmpty { NSSound.beep() }
            return
        }
        if basketPanel.isOpen, model.phase == .ready || isResolving(model.phase) {
            basketPanel.open(takingKeys: true)
            return
        }
        basketOpenedAt = .now
        basketTimings = [:]
        model.begin(basket.count)
        model.setFinishing(basketFinishing)
        basketPanel.open(takingKeys: true)
        basketPanel.resize()
        Task {
            _ = await resolveBasket()
            basketPanel.resize()
        }
    }

    private func isResolving(_ phase: BasketSendModel.Phase) -> Bool {
        if case .resolving = phase { return true }
        return false
    }

    private func resolveBasket() async -> Bool {
        let model = basketPanel.model
        let started = ContinuousClock.now
        resolveGeneration += 1
        let generation = resolveGeneration
        let directory = await TargetDirectory.load(apiary: apiary, hive: integrations.hiveClient)
        let assignments = await BasketRouter.resolve(basket.items.filter { !basketInFlight.contains($0.id) }, among: directory.targets, basket: basket, suggestions: suggestions)
        guard generation == resolveGeneration, isResolving(model.phase), model.pending == nil else {
            DeliveryLog.note("[scout-basket] dropped a stale sort")
            return false
        }
        basketViaApiary = directory.source == .apiary
        for item in basket.items {
            if let assignment = assignments[item.id], assignment != item.assignment {
                basket.assign(item.id, to: assignment.destination, reason: assignment.reason)
            }
        }
        let groups = BasketRouter.groups(basket.items.filter { assignments[$0.id] != nil }, targets: directory.targets)
        let unsorted = basket.items.filter { !basketInFlight.contains($0.id) && assignments[$0.id] == nil }
        basketTimings["resolveMs"] = ApiaryBridge.milliseconds(.now - started)
        DeliveryLog.note("[scout-basket] sorted %d captures into %d destinations in %.0f ms (%@), %d without a destination, %d finishing", basket.count, groups.count, basketTimings["resolveMs"] ?? 0, groups.map { "\($0.target.title) \($0.items.count)" }.joined(separator: ", "), unsorted.count, model.finishing.count)
        model.load(groups, targets: directory.targets, unsorted: unsorted)
        if model.targets.isEmpty {
            model.refuse("No destinations: Apiary and hive aren't answering")
            return false
        }
        if groups.isEmpty, model.finishing.isEmpty, unsorted.isEmpty { return false }
        if !unsorted.isEmpty { model.refuse(unsorted.count == 1 ? "1 capture has no destination. Move it with 1–9" : "\(unsorted.count) captures have no destination. Move them with 1–9") }
        return true
    }

    private func sendBatch(_ approved: [BasketGroup], intent requested: ScoutEnvelope.Intent, automatic: Bool) {
        let model = basketPanel.model
        let fresh = "basket-" + UUID().uuidString.lowercased()
        let groups = approved.map { group in
            var group = group
            group.items = group.items.compactMap { item in basket.items.first { $0.id == item.id } }
            return group
        }.filter { !$0.items.isEmpty }
        let submissions = groups.flatMap { basket.submissions(for: $0, fresh: fresh, intent: requested) }
        guard basket.mark(submissions) else {
            model.refuse(basket.saveProblem ?? "The basket couldn't be saved, so nothing was sent")
            return
        }
        let held = model.released
        if requested == .immediate {
            for id in held {
                if pending[id] != nil { pending[id]?.intent = .immediate } else { basket.request(id, intent: .immediate) }
            }
            if held.contains(where: { pending[$0] != nil }), !PendingWalkthroughs.save(Array(pending.values)) {
                DeliveryLog.note("[scout-basket] couldn't save the Immediate request for %d still-saving recordings; it holds until Scout quits", held.count)
            }
        }
        let stayingIDs = Set((model.leftOut + model.unsorted).map(\.id))
        let ids = Set(submissions.flatMap(\.items).map(\.id)).union(held)
        basketInFlight.formUnion(ids)
        let viaApiary = basketViaApiary
        let targets = model.targets
        let delivery = WalkthroughDelivery(apiary: apiary, hive: integrations.hiveClient)
        let released = ContinuousClock.now
        deliveryCount += 1
        let number = deliveryCount
        DeliveryLog.note("[scout-basket] sending batch %@: %d captures in %d envelopes to %d destinations as %@%@, %d still finishing", fresh, ids.count - held.count, submissions.count, groups.count, requested.rawValue, automatic ? " (after quiet)" : "", held.count)
        deliveries[number] = Task {
            defer {
                deliveries[number] = nil
                basketInFlight.subtract(ids)
            }
            var result = BasketResult()
            for submission in submissions {
                result.merge(await deliverSubmission(submission, delivery: delivery, viaApiary: viaApiary))
            }
            var unfinished = 0
            var unsaved = 0
            var unsorted = 0
            if !held.isEmpty {
                model.waitFor(held.filter(isFinishing).count)
                let deadline = ContinuousClock.now + Self.basketFinishingWait
                while ContinuousClock.now < deadline, held.contains(where: isFinishing) {
                    model.waitFor(held.filter(isFinishing).count)
                    try? await Task.sleep(for: .milliseconds(200))
                }
                let ready = basket.items.filter { held.contains($0.id) && $0.batchId == nil }
                unfinished = held.filter(isFinishing).count
                unsaved = held.count - ready.count - unfinished
                if !ready.isEmpty {
                    let assignments = await BasketRouter.resolve(ready, among: targets, basket: basket, suggestions: suggestions)
                    for item in ready {
                        if let assignment = assignments[item.id] { basket.assign(item.id, to: assignment.destination, reason: assignment.reason) }
                    }
                    unsorted = ready.count - assignments.count
                    let late = BasketRouter.groups(basket.items.filter { held.contains($0.id) && assignments[$0.id] != nil }, targets: targets)
                    let lateSubmissions = late.flatMap { basket.submissions(for: $0, fresh: fresh, intent: requested) }
                    DeliveryLog.note("[scout-basket] batch %@: %d finished while it waited, sending them in %d envelopes", fresh, ready.count, lateSubmissions.count)
                    if basket.mark(lateSubmissions) {
                        for submission in lateSubmissions {
                            result.merge(await deliverSubmission(submission, delivery: delivery, viaApiary: viaApiary))
                        }
                    } else {
                        result.failed.append((title: late.map(\.target.title).joined(separator: ", "), reason: basket.saveProblem ?? "The basket couldn't be saved"))
                    }
                }
                model.waitFor(0)
            }
            if result.tracked {
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    await refreshDrops()
                }
            }
            basketTimings["releaseToDeliveredMs"] = ApiaryBridge.milliseconds(.now - released)
            if let opened = basketOpenedAt { basketTimings["openToDeliveredMs"] = ApiaryBridge.milliseconds(.now - opened) }
            guard model.phase == .sending, basketInFlight.subtracting(ids).isEmpty else { return }
            var lines: [String] = []
            if !result.sent.isEmpty {
                lines.append((requested == .immediate ? "Immediate · " : "") + "Sent " + result.sent.map { "\($0.count) to \($0.title)" }.joined(separator: " · "))
            }
            lines += result.failed.map { "Not sent to \($0.title): \($0.reason)" }
            if unfinished > 0 { lines.append(unfinished == 1 ? "1 is still finishing and stays in the basket" : "\(unfinished) are still finishing and stay in the basket") }
            if unsaved > 0 { lines.append(unsaved == 1 ? "1 couldn't be saved. It's in the menu to try again" : "\(unsaved) couldn't be saved. They're in the menu to try again") }
            let stays = basket.items.filter { stayingIDs.contains($0.id) }.count + unsorted
            if stays > 0 { lines.append(stays == 1 ? "1 stays in the basket" : "\(stays) stay in the basket") }
            if lines.isEmpty { lines.append("Nothing was sent") }
            let caution = !result.failed.isEmpty || unfinished > 0 || unsaved > 0 || result.sent.isEmpty
            basketRetryIDs = result.failed.isEmpty ? [] : Set(basket.items.map(\.id)).intersection(ids)
            model.finish(lines.joined(separator: ". "), caution: caution, retry: !result.failed.isEmpty)
            basketPanel.open(takingKeys: false)
            basketPanel.resize()
            basketPanel.close(after: !result.failed.isEmpty ? .seconds(10) : caution ? .seconds(5) : .milliseconds(1600))
        }
    }

    private func deliverSubmission(_ submission: BasketSubmission, delivery: WalkthroughDelivery, viaApiary: Bool) async -> BasketResult {
        let group = submission.target
        let destination = BasketRouter.destination(group)
        var loose: [BasketItem] = []
        var pieces: [(items: [BasketItem], bundle: URL?)] = []
        for item in submission.items {
            if item.hasBundle, let path = item.capture.bundlePath {
                pieces.append((items: [item], bundle: URL(fileURLWithPath: path, isDirectory: true)))
            } else {
                loose.append(item)
            }
        }
        if !loose.isEmpty { pieces.append((items: loose, bundle: nil)) }
        if submission.items.contains(where: \.isLegacyAttempt) {
            DeliveryLog.note("[scout-basket] batch %@ to %@:%@ was tried by an older Scout; resending it whole under its old delivery ID", submission.batch, group.kind, group.id)
            pieces = [(items: submission.items, bundle: nil)]
        }
        var result = BasketResult()
        for piece in pieces {
            let captures = piece.items.map(\.capture)
            let envelope = ScoutEnvelope(intent: submission.intent, batchId: submission.batch, routeReason: submission.reason, destination: destination, captures: captures)
            do {
                let outcome: DeliveryOutcome
                if let bundle = piece.bundle {
                    outcome = try await delivery.deliver(bundle: bundle, walkthrough: captures[0].id, envelope: envelope, to: group, mode: .send, viaApiary: viaApiary && group.viaApiary, dryRun: SimulationMode.isDryRun)
                } else {
                    let folder = try BasketRouter.folder(batch: submission.batch, target: group, envelope: envelope)
                    outcome = try await delivery.deliver(bundle: folder, walkthrough: submission.batch, envelope: envelope, to: group, mode: .send, viaApiary: false, dryRun: SimulationMode.isDryRun)
                }
                lastDelivery = outcome
                if let route = DropLedger.Route(rawValue: outcome.route.rawValue) {
                    let tracks = route == .apiary && outcome.tracksDrops
                    for capture in captures {
                        drops.dropped(capture: capture.id, dropId: outcome.messageID, route: route, tracked: tracks)
                    }
                    result.tracked = result.tracked || tracks
                }
                basket.delivered(piece.items, to: destination)
                for capture in captures {
                    basketSent[capture.id] = outcome.title
                    delivered(capture.id)
                }
                result.merge(BasketResult(sent: [(title: outcome.title, count: captures.count)]))
                DeliveryLog.note("[scout-envelope] batch %@: %d captures (%@) to %@:%@ as %@ (%@) via %@, delivery %@", submission.batch, captures.count, piece.bundle == nil ? "text" : captures[0].id, group.kind, group.id, submission.intent.rawValue, submission.reason.rawValue, outcome.route.rawValue, outcome.deliveryID)
            } catch {
                let reason = Self.failureReason(error)
                let failure = error as? WalkthroughDelivery.Failure
                basket.failed(Set(piece.items.map(\.id)), problem: reason, rejected: failure?.rejected == true)
                result.failed.append((title: group.title, reason: reason))
                DeliveryLog.note("[scout-basket] batch %@ to %@:%@ failed for %@, kept in the basket: %@", submission.batch, group.kind, group.id, piece.items.map(\.id).joined(separator: ","), reason)
            }
        }
        return result
    }

    private var quietSeconds: Double {
        Self.argument("basket-quiet-seconds").flatMap(Double.init).flatMap { ScoutDataRoot.current.isRelease ? nil : $0 } ?? Double(preferences.basketQuietMinutes) * 60
    }

    private var quietBusy: Bool {
        isScouting || picker.isOpen || !basketing.isEmpty
    }

    func scheduleQuietSend(atLaunch: Bool = false) {
        quietTimer?.cancel()
        quietTimer = nil
        let minutes = preferences.basketQuietMinutes
        if minutes == 0, basketPanel.model.pending?.automatic == true {
            DeliveryLog.note("[scout-basket] quiet send turned off during its notice")
            basketPanel.model.undo()
        }
        guard minutes > 0, !basket.items.isEmpty else { return }
        let quiet = quietSeconds
        let since = Date().timeIntervalSince(basket.lastAddedAt ?? Date())
        let wait = max(atLaunch ? min(quiet, 30) : 1, quiet - since)
        DeliveryLog.note("[scout-basket] sends by itself in %.0f s unless something is added", wait)
        quietTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            await self?.quietSend()
        }
    }

    private func quietSend() async {
        quietTimer = nil
        guard preferences.basketQuietMinutes > 0, !basket.items.isEmpty else { return }
        guard !quietBusy, !basketPanel.isOpen, basketInFlight.isEmpty else {
            DeliveryLog.note("[scout-basket] quiet send waits: Scout is busy")
            quietTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                await self?.quietSend()
            }
            return
        }
        let model = basketPanel.model
        basketOpenedAt = .now
        model.begin(basket.count)
        guard await resolveBasket(), !model.groups.isEmpty, preferences.basketQuietMinutes > 0, !quietBusy, !basketPanel.isOpen else {
            if !basketPanel.isOpen { model.hide() }
            return
        }
        DeliveryLog.note("[scout-basket] quiet for %d min, sending %d captures after a notice", preferences.basketQuietMinutes, model.count)
        model.send(automatic: true, seconds: max(TargetPickerModel.undoSeconds, 8))
        basketPanel.open(takingKeys: false)
        basketPanel.resize()
    }

    private func choose(_ target: ApiaryTarget, mode: DeliveryMode, intent: ScoutEnvelope.Intent, reason: ScoutEnvelope.RouteReason) {
        suggestions.cancel()
        chosen = (target, mode, .now)
        if let finishPressedAt { pickerTimings["finishToChoice"] = ApiaryBridge.milliseconds(.now - finishPressedAt) }
        let viaApiary = picker.model.source == .apiary && target.viaApiary
        guard let finished = picker.model.walkthrough else {
            guard let id = pickerWalkthroughID else { return }
            queuedSends[id] = QueuedSend(target: target, mode: mode, viaApiary: viaApiary, bound: false, intent: intent, reason: reason)
            track(id)
            DeliveryLog.note("[scout-safe-send] queued %@ for %@:%@ as %@ until the recording finishes", id, target.kind, target.id, intent.rawValue)
            return
        }
        deliver(finished, to: target, mode: mode, viaApiary: viaApiary, bound: false, intent: intent, reason: reason)
    }

    func walkthroughReady(_ finished: FinishedWalkthrough) {
        let id = finished.walkthrough.id
        if basketing.remove(id) != nil {
            basketFinishing.removeAll { $0.id == id }
            if basket.add(captures: [ScoutEnvelope.Capture(walkthrough: finished.walkthrough, bundle: finished.directory)], context: BasketContext(source: .voice), intent: pending[id]?.intent) {
                untrack(id)
            } else {
                basketPanel.model.dropFinishing(id)
                notDelivered(UnsentWalkthrough(id: id, directory: finished.directory, title: finished.walkthrough.title ?? "Walkthrough", target: "the basket", reason: basket.saveProblem ?? "The basket couldn't be saved", at: Date()))
            }
            return
        }
        let showing = picker.isOpen && picker.model.confirmation == nil && pickerWalkthroughID == id
        if let send = queuedSends.removeValue(forKey: id) {
            if send.target.kind == TargetPickerModel.clipboardKind {
                if WalkthroughPasteboard.put(finished.directory, walkthrough: finished.walkthrough, intent: send.intent) {
                    delivered(id)
                } else {
                    notDelivered(UnsentWalkthrough(id: id, directory: finished.directory, title: finished.walkthrough.title ?? "Walkthrough", target: "the clipboard", reason: "The clipboard didn't take it", at: Date()))
                }
                return
            }
            if showing { picker.model.ready(finished) }
            DeliveryLog.note("[scout-safe-send] %@ finished, delivering its queued send%@", id, showing ? "" : " in the background")
            deliver(finished, to: send.target, mode: send.mode, viaApiary: send.viaApiary, bound: send.bound, intent: send.intent, reason: send.reason)
            return
        }
        if dismissedWhileFinishing.remove(id) != nil {
            keepUnsent(finished)
            return
        }
        guard showing else { return }
        picker.model.ready(finished)
        if chosen == nil { suggestions.offer(feedback: TargetSuggestions.feedback(from: finished.walkthrough)) }
    }

    private func deliver(_ finished: FinishedWalkthrough, to target: ApiaryTarget, mode picked: DeliveryMode, viaApiary: Bool, bound: Bool, intent requested: ScoutEnvelope.Intent, reason: ScoutEnvelope.RouteReason) {
        let model = picker.model
        let captures = [ScoutEnvelope.Capture(walkthrough: finished.walkthrough, bundle: finished.directory)]
        let intent: ScoutEnvelope.Intent = bound ? .polish : ScoutEnvelope.intent(for: captures, requested: requested)
        let envelope = ScoutEnvelope(intent: intent, routeReason: reason, destination: ScoutEnvelope.Destination(kind: target.kind, id: target.id, title: target.title), captures: captures)
        let mode: DeliveryMode = intent == .immediate ? .send : picked
        DeliveryLog.note("[scout-envelope] %@ to %@:%@ as %@ (%@, asked %@)", finished.walkthrough.id, target.kind, target.id, intent.rawValue, reason.rawValue, requested.rawValue)
        let attached = picker.isOpen && pickerWalkthroughID == finished.walkthrough.id
        if attached { model.began() }
        let delivery = WalkthroughDelivery(apiary: apiary, hive: integrations.hiveClient)
        let started = ContinuousClock.now
        let opening = pickerOpenings
        deliveryCount += 1
        let number = deliveryCount
        let record = UnsentWalkthrough(id: finished.walkthrough.id, directory: finished.directory, title: finished.walkthrough.title ?? "Walkthrough", target: target.title, reason: "Scout quit before it was delivered", at: Date())
        inFlight[number] = record
        if attached { pickerTimings["deliverStartEpochMs"] = (Date().timeIntervalSince1970 * 1000).rounded() }
        deliveries[number] = Task {
            defer {
                deliveries[number] = nil
                inFlight[number] = nil
            }
            do {
                let outcome = try await delivery.deliver(bundle: finished.directory, walkthrough: finished.walkthrough.id, envelope: envelope, to: target, mode: mode, viaApiary: viaApiary, dryRun: SimulationMode.isDryRun)
                lastDelivery = outcome
                let current = attached && opening == pickerOpenings
                delivered(finished.walkthrough.id)
                dropped(outcome, capture: finished.walkthrough.id)
                guard current else {
                    DeliveryLog.note("[scout-safe-send] delivered %@ to %@:%@ (%@) after its picker closed", finished.walkthrough.id, target.kind, target.id, outcome.route.rawValue)
                    return
                }
                pickerTimings["deliverRoundTrip"] = ApiaryBridge.milliseconds(.now - started)
                if let chosenAt = chosen?.at { pickerTimings["chooseToDelivered"] = ApiaryBridge.milliseconds(.now - chosenAt) }
                if let finishPressedAt { pickerTimings["finishToDelivered"] = ApiaryBridge.milliseconds(.now - finishPressedAt) }
                chosen = nil
                if bound {
                    let line = Self.boundLine(outcome)
                    lastDeliveryLine = line
                    model.confirm(line, caution: outcome.route != .apiary)
                    picker.close(after: outcome.route == .apiary ? .milliseconds(1400) : .seconds(4))
                    return
                }
                model.confirm(intent == .immediate ? outcome.confirmation + " · immediate" : outcome.confirmation)
                picker.compact()
                picker.close(after: .milliseconds(1400))
            } catch {
                var failed = record
                failed.reason = bound ? Self.boundReason(error) : Self.failureReason(error)
                failed.at = Date()
                notDelivered(failed)
                guard attached, opening == pickerOpenings else {
                    DeliveryLog.note("[scout-safe-send] delivery of %@ to %@:%@ failed after its picker closed: %@", finished.walkthrough.id, target.kind, target.id, failed.reason)
                    return
                }
                if bound {
                    chosen = nil
                    let line = "Not added: \(Self.boundReason(error)). It's in the menu to send again."
                    lastDeliveryLine = line
                    model.confirm(line, caution: true)
                    picker.close(after: .seconds(4))
                    return
                }
                model.refuse(error.localizedDescription)
                if (error as? WalkthroughDelivery.Failure)?.code == "targetGone", let finishPressedAt {
                    await loadTargets(pressedAt: finishPressedAt)
                }
            }
        }
    }

    private static func boundLine(_ outcome: DeliveryOutcome) -> String {
        outcome.route == .apiary ? "In the review: \(outcome.title)" : outcome.confirmation
    }

    private static func failureReason(_ error: Error) -> String {
        let message = (error as? WalkthroughDelivery.Failure)?.message ?? error.localizedDescription
        return message.trimmingCharacters(in: CharacterSet(charactersIn: ". \n"))
    }

    private static func boundReason(_ error: Error) -> String {
        let message = (error as? WalkthroughDelivery.Failure)?.message ?? error.localizedDescription
        let trimmed = message.trimmingCharacters(in: CharacterSet(charactersIn: ". \n"))
        switch (error as? WalkthroughDelivery.Failure)?.code {
        case "targetGone": return "the proof was decided or is gone"
        case "badRequest": return "Apiary refused it (\(trimmed))"
        default: return trimmed
        }
    }

    private func connectSuggestions() {
        suggestions.onResult = { [weak self] outcome in self?.suggestionArrived(outcome) }
        picker.onClose = { [weak self] in
            self?.flushSuggestTelemetry()
            self?.suggestions.cancel()
        }
        picker.model.onSuggestionShown = { [weak self] shown, waited in
            guard let self else { return }
            suggestTelemetry.shown(shown, after: waited)
            pickerTimings["suggestShownAs"] = shown == .preselected ? 1 : 2
            if let waited { pickerTimings["openToSuggestionShown"] = ApiaryBridge.milliseconds(waited) }
            NSLog("[scout-suggest] %@ %.0f ms after the panel opened", shown.rawValue, waited.map { $0.seconds * 1000 } ?? -1)
        }
        picker.model.onEnableSuggestions = { [weak self] in
            guard let self else { return }
            suggestions.setEnabled(true)
            if suggestions.hasKey {
                picker.model.offer = .hidden
                suggestions.launch()
            } else {
                picker.model.offer = .needsKey
            }
        }
        picker.model.onDeclineSuggestions = { [weak self] in
            self?.suggestions.setEnabled(false)
            self?.picker.model.offer = .hidden
        }
        picker.model.onOpenSuggestionSettings = { [weak self] in
            self?.requestedSettingsPane = .agents
            self?.openSettingsWindow?()
        }
    }

    private func flushSuggestTelemetry() {
        suggestTelemetry.requested(at: suggestions.requestedAt)
        suggestTelemetry.flush()
    }

    private func suggestionArrived(_ outcome: SuggestionOutcome) {
        suggestTelemetry.answered(outcome, requestedAt: suggestions.requestedAt)
        guard picker.isOpen, !picker.model.isBound, picker.model.confirmation == nil else { return }
        pickerTimings["suggestRoundTrip"] = ApiaryBridge.milliseconds(outcome.roundTrip)
        if let key = outcome.key { picker.model.suggest(key) }
    }

    private func shouldTerminate() -> NSApplication.TerminateReply {
        picker.model.release()
        basketPanel.model.release()
        flushSuggestTelemetry()
        guard !quitForced, !deliveries.isEmpty || !queuedSends.isEmpty || !basketing.isEmpty else { return .terminateNow }
        guard !quitWaiting else { return .terminateCancel }
        quitWaiting = true
        DeliveryLog.note("[scout-safe-send] quit waits for %d deliveries in flight and %d waiting for their recording", deliveries.count, queuedSends.count)
        Task {
            let started = ContinuousClock.now
            var deadline = started + .seconds(15)
            while ContinuousClock.now < deadline, !deliveries.isEmpty || !queuedSends.isEmpty || !basketing.isEmpty {
                if !queuedSends.isEmpty || !basketing.isEmpty { deadline = min(max(deadline, .now + .seconds(15)), started + .seconds(120)) }
                try? await Task.sleep(for: .milliseconds(50))
            }
            for record in inFlight.values { notDelivered(record, keepingChoice: true) }
            quitForced = true
            DeliveryLog.note("[scout-safe-send] quitting after %.0f ms, %d deliveries and %d queued sends left, %d recordings listed as not delivered", (ContinuousClock.now - started).seconds * 1000, deliveries.count, queuedSends.count, unsent.count)
            NSApp.terminate(nil)
        }
        return .terminateCancel
    }

    private func delivered(_ id: String) {
        untrack(id)
        notes.settled(id, delivered: true)
        canvas.delivered(id)
        guard unsent.contains(where: { $0.id == id }) else { return }
        unsent.removeAll { $0.id == id }
        UnsentWalkthroughs.save(unsent)
    }

    private func dropped(_ outcome: DeliveryOutcome, capture: String) {
        guard let route = DropLedger.Route(rawValue: outcome.route.rawValue) else { return }
        let tracks = route == .apiary && outcome.tracksDrops
        drops.dropped(capture: capture, dropId: outcome.messageID, route: route, tracked: tracks)
        guard tracks else { return }
        Task {
            try? await Task.sleep(for: .seconds(3))
            await refreshDrops()
        }
    }

    func refreshDrops() async {
        guard !Self.rendersOnly else { return }
        drops.tick()
        let ids = drops.openIDs
        if ids.isEmpty, let checked = dropsCheckedAt, ContinuousClock.now - checked < .seconds(60) { return }
        dropsCheckedAt = .now
        do {
            drops.apply(try await apiary.listDrops(ids))
        } catch {}
    }

    private func notDelivered(_ record: UnsentWalkthrough, keepingChoice: Bool = false) {
        unsent.removeAll { $0.id == record.id }
        unsent.insert(record, at: 0)
        let saved = UnsentWalkthroughs.save(unsent)
        if saved, record.needsFinalize != true, !keepingChoice { untrack(record.id) }
        if saved { notes.settled(record.id, delivered: false) }
        DeliveryLog.note("[scout-safe-send] %@ not delivered, kept in the menu to send again: %@", record.id, record.reason)
    }

    func resend(_ record: UnsentWalkthrough) {
        guard !isScouting else { return }
        guard let finished = UnsentWalkthroughs.finished(record) else {
            NSSound.beep()
            guard !record.directory.lastPathComponent.hasSuffix(WalkthroughBundle.partialSuffix) else { return }
            unsent.removeAll { $0.id == record.id }
            UnsentWalkthroughs.save(unsent)
            return
        }
        openPicker(for: finished, expecting: finished.walkthrough.id, pressedAt: .now)
    }

    func dismissUnsent(_ record: UnsentWalkthrough) {
        unsent.removeAll { $0.id == record.id }
        UnsentWalkthroughs.save(unsent)
        guard record.needsFinalize == true else { return }
        untrack(record.id)
        if let session = FinalizeJournal.load(record.id)?.sessionDirectory {
            try? FileManager.default.removeItem(at: session.appendingPathComponent("media", isDirectory: true))
        }
        FinalizeJournal.remove(record.id)
    }

    func revealUnsent(_ record: UnsentWalkthrough) {
        NSWorkspace.shared.activateFileViewerSelecting([record.directory])
    }

    private func connectCanvas() {
        canvas.app = self
        let hotkeys = SlotHotkeys(actions: [
            .screen: { [weak self] in self?.canvas.toggle(input: GlobalHotkey.lastPressTime) },
            .board: { [weak self] in self?.canvas.board.toggle(input: GlobalHotkey.lastPressTime) },
            .dogfood: { [weak self] in self?.toggleDogfood() },
            .basket: { [weak self] in self?.reviewBasketFromShortcut() },
        ])
        hotkeys.reserved = { [weak self] in
            guard let self else { return [] }
            return [(shortcut, "Start scouting"), (breakShortcut, "Next task"), (widenShortcut, "Widen the capture"), (followShortcut, "Follow the pointer"), (discardShortcut, "Discard the recording"), (notes.shortcut, "Write a note"), (preferences.immediateShortcut, "Send now")]
        }
        slotHotkeys = hotkeys
        hotkeys.onUpdate = { [weak self, weak hotkeys] in
            guard let self, let hotkeys else { return }
            canvas.chrome.drawShortcut = hotkeys.shortcut(.screen).label
            canvas.board.chrome.drawShortcut = hotkeys.shortcut(.board).label
        }
        hotkeys.onUpdate()
        if !Self.rendersOnly { hotkeys.registerAll() }
        canvas.onSend = { [weak self] output in self?.sendCanvas(output) }
        canvas.openNote = { [weak self] in self?.notes.openDraftID }
        canvas.onNoteEnter = { [weak self] in self?.notes.yieldToCanvas() }
        canvas.reserveNote = { [weak self] in self?.notes.reserve() }
        notes.drawShortcut = { [weak self] in self?.slotHotkeys?.shortcut(.screen).label }
        canvas.onLeave = { [weak self] in self?.notes.canvasLeft() }
        canvas.onAddToNote = { [weak self] output, items, draftID in
            guard let self else { return false }
            let groups = Dictionary(grouping: output.walkthrough.frames) { $0.display ?? "drawing" }
            let chosen = groups.values.compactMap { frames in frames.first { $0.file.contains("detail") } ?? frames.first }.sorted { $0.bbox.x < $1.bbox.x }
            let inputs = chosen.map { frame -> NoteCaptureInput in
                let region = frame.bbox.rect
                let inside = items.filter { $0.bounds.intersects(region) }
                let marked = inside.reduce(CGRect.null) { $0.union($1.bounds) }
                return NoteCaptureInput(
                    image: output.directory.appendingPathComponent(frame.file),
                    attachments: [output.directory.appendingPathComponent(CanvasExport.documentName)],
                    label: inside.compactMap(\.text).first ?? "Drawing",
                    mark: marked.isNull ? region : marked,
                    kind: .canvas,
                    targets: inside.compactMap(\.target),
                    crop: frame.bbox,
                    scale: frame.scale
                )
            }
            guard !inputs.isEmpty else { return false }
            let existing = Set((self.notes.draft?.text ?? "").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) })
            let labels = items.compactMap(\.text).filter { !$0.isEmpty && !existing.contains($0) }
            return self.notes.attach(inputs, text: labels.isEmpty ? nil : labels.joined(separator: "\n"), to: draftID)
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in CanvasStore.flush() }
    }

    private func sendCanvas(_ output: CanvasExport.Output) {
        if basket.isOn, basket.add(captures: [ScoutEnvelope.Capture(walkthrough: output.walkthrough, bundle: output.directory)], context: BasketContext(source: .canvas)) {
            canvas.delivered(output.walkthrough.id)
            return
        }
        let finished = FinishedWalkthrough(directory: output.directory, walkthrough: output.walkthrough, timings: [:])
        lastWalkthrough = finished
        openPicker(for: finished, expecting: output.walkthrough.id, pressedAt: .now)
    }

    private func dismissPicker() {
        guard !picker.model.delivering else { return }
        if picker.model.confirmation != nil {
            picker.close()
            return
        }
        if let id = pickerWalkthroughID, notes.owns(id), queuedSends[id] == nil {
            chosen = nil
            picker.close()
            notes.returnFromPicker(id, directory: picker.model.walkthrough?.directory)
            return
        }
        if let id = pickerWalkthroughID, let send = queuedSends[id] {
            picker.model.confirm("Sends to \(send.target.title) when the recording is ready")
            picker.compact()
            picker.close(after: .milliseconds(1200))
            return
        }
        chosen = nil
        if let finished = picker.model.walkthrough {
            keepUnsent(finished)
        } else if let id = pickerWalkthroughID {
            dismissedWhileFinishing.insert(id)
            track(id)
        }
        picker.model.confirm("Not sent. It's in the menu to send or copy", caution: true)
        picker.compact()
        picker.close(after: .milliseconds(1400))
    }

    private func track(_ id: String, directory: URL? = nil) {
        var entry = pending[id] ?? PendingWalkthrough(id: id, directory: directory ?? WalkthroughBundle(id: id, root: WalkthroughBundle.defaultRoot()).partialDirectory, at: Date())
        if let directory { entry.directory = directory }
        if let send = queuedSends[id] {
            entry.record(send)
        } else if basketing.contains(id) {
            entry.choice = .basket
        } else if dismissedWhileFinishing.contains(id) {
            entry.choice = .dismissed
        }
        pending[id] = entry
        guard !(0..<3).contains(where: { _ in PendingWalkthroughs.save(Array(pending.values)) }) else { return }
        DeliveryLog.note("[scout-finalize] couldn't save the choice for %@", id)
        warnUnsaved()
    }

    private func warnUnsaved() {
        DispatchQueue.main.async { [weak self] in
            guard let self, picker.isOpen else { return }
            picker.model.confirm("Scout couldn't save this to disk. Keep Scout open until it's sent.", caution: true)
        }
    }

    private func untrack(_ id: String) {
        guard pending.removeValue(forKey: id) != nil else { return }
        PendingWalkthroughs.save(Array(pending.values))
    }

    private func existingFinal(_ id: String) -> FinishedWalkthrough? {
        let root = FinalizeJournal.load(id)?.root ?? WalkthroughBundle.defaultRoot()
        return UnsentWalkthroughs.finished(UnsentWalkthrough(id: id, directory: WalkthroughBundle(id: id, root: root).directory, title: "", target: "", reason: "", at: Date()))
    }

    private func finalizeFailed(_ id: String, error: Error, interactive: Bool = false) {
        if let finished = existingFinal(id) {
            DeliveryLog.note("[scout-finalize] %@ reported %@ but its walkthrough was saved; carrying on", id, String(describing: error))
            FinalizeJournal.remove(id)
            unsent.removeAll { $0.id == id && $0.needsFinalize == true }
            UnsentWalkthroughs.save(unsent)
            resume(id, finished: finished, interactive: interactive)
            return
        }
        let entry = pending[id]
        let directory = entry?.directory ?? WalkthroughBundle(id: id, root: WalkthroughBundle.defaultRoot()).partialDirectory
        let target = switch entry?.choice ?? PendingWalkthrough.Choice.none {
        case .send: entry?.target?.title ?? ""
        case .clipboard: "the clipboard"
        case .basket: "the basket"
        default: ""
        }
        let canRetry = FinalizeJournal.load(id) != nil
        let reason = canRetry ? "Couldn't finish saving it: \(error)" : "Couldn't finish saving it, and there's nothing left to rebuild it from: \(error)"
        DeliveryLog.note("[scout-finalize] %@ failed to finalize (%@): %@", id, canRetry ? "kept for Retry" : "no state", String(describing: error))
        notDelivered(UnsentWalkthrough(id: id, directory: directory, title: entry?.title ?? "Walkthrough", target: target, reason: reason, at: Date(), needsFinalize: canRetry ? true : nil))
    }

    private func recoverPending() {
        let failed = Set(unsent.filter { $0.needsFinalize == true }.map(\.id))
        let ids = Set(pending.keys).union(FinalizeJournal.ids()).subtracting(failed)
        guard !ids.isEmpty else { return }
        DeliveryLog.note("[scout-finalize] %d recordings were interrupted while finishing or before they were sent; recovering", ids.count)
        for id in ids.sorted() {
            let finalDirectory = WalkthroughBundle(id: id, root: FinalizeJournal.load(id)?.root ?? WalkthroughBundle.defaultRoot()).directory
            if let finished = existingFinal(id) {
                FinalizeJournal.remove(id)
                resume(id, finished: finished, interactive: false)
            } else if FinalizeJournal.load(id) != nil {
                Task { await refinalize(id, interactive: false) }
            } else {
                let entry = pending[id]
                notDelivered(UnsentWalkthrough(id: id, directory: entry?.directory ?? finalDirectory, title: entry?.title ?? "Walkthrough", target: "", reason: "Scout quit before it started saving it; only the partial folder is left", at: Date()))
            }
        }
    }

    private func refinalize(_ id: String, interactive: Bool) async {
        guard !refinalizing.contains(id), var state = FinalizeJournal.load(id) else { return }
        state.media = Self.reconciled(state.media, in: state.sessionDirectory)
        if let finished = existingFinal(id) {
            FinalizeJournal.remove(id)
            unsent.removeAll { $0.id == id }
            UnsentWalkthroughs.save(unsent)
            resume(id, finished: finished, interactive: interactive)
            return
        }
        refinalizing.insert(id)
        defer { refinalizing.remove(id) }
        if pending[id] == nil {
            pending[id] = PendingWalkthrough(id: id, directory: WalkthroughBundle(id: id, root: state.root).partialDirectory, at: Date())
            PendingWalkthroughs.save(Array(pending.values))
        }
        DeliveryLog.note("[scout-finalize] %@ finishing again from its saved state (%@)", id, interactive ? "Retry" : "relaunch")
        if case .segments? = state.media, let session = state.sessionDirectory, !FinalizeJournal.keepMedia(of: session) {
            finalizeFailed(id, error: WalkthroughBundle.WriteError.sync("the kept-media list (\(session.path)) couldn't be saved, so Scout didn't rebuild it yet", 28), interactive: interactive)
            return
        }
        let recorder = WalkthroughRecorder(restoring: state)
        do {
            let outcome = try await recorder.finish(at: state.end, sources: state.sources)
            let finished = FinishedWalkthrough(directory: outcome.directory, walkthrough: outcome.walkthrough, timings: outcome.timings)
            if let session = state.sessionDirectory {
                let media = session.appendingPathComponent("media", isDirectory: true)
                let listed = Set(state.media.map { snapshot -> [String] in
                    if case .segments(_, let segments, _) = snapshot { return segments.map(\.url.lastPathComponent) }
                    return []
                } ?? [])
                let onDisk = ((try? FileManager.default.contentsOfDirectory(atPath: media.path)) ?? []).filter { $0.hasPrefix("seg-") }
                if onDisk.allSatisfy(listed.contains), outcome.walkthrough.clip != nil || listed.isEmpty {
                    Task.detached(priority: .background) {
                        try? FileManager.default.removeItem(at: media)
                        await MainActor.run { FinalizeJournal.releaseMedia(of: session) }
                    }
                } else {
                    DeliveryLog.note("[scout-finalize] kept %@%@: the clip wasn't rebuilt from all %d segments", media.path, FinalizeJournal.keptMedia().contains(session.path) ? " and protected it from pruning" : "", onDisk.count)
                }
            }
            if lastWalkthrough == nil || interactive { lastWalkthrough = finished }
            unsent.removeAll { $0.id == id }
            UnsentWalkthroughs.save(unsent)
            DeliveryLog.note("[scout-finalize] %@ finished after %@", id, interactive ? "Retry" : "relaunch")
            resume(id, finished: finished, interactive: interactive)
        } catch {
            finalizeFailed(id, error: error, interactive: interactive)
        }
    }

    private func resume(_ id: String, finished: FinishedWalkthrough, interactive: Bool) {
        let entry = pending[id] ?? PendingWalkthrough(id: id, directory: finished.directory, at: Date())
        let title = finished.walkthrough.title ?? "Walkthrough"
        func keep(_ target: String, _ reason: String) {
            notDelivered(UnsentWalkthrough(id: id, directory: finished.directory, title: title, target: target, reason: reason, at: Date()))
        }
        DeliveryLog.note("[scout-finalize] %@ resuming its choice: %@", id, entry.choice.rawValue)
        switch entry.choice {
        case .send:
            guard let send = entry.queued else {
                keep("", "Scout quit before it was sent")
                return
            }
            deliver(finished, to: send.target, mode: send.mode, viaApiary: send.viaApiary, bound: send.bound, intent: send.intent, reason: send.reason)
        case .clipboard:
            if interactive, WalkthroughPasteboard.put(finished.directory, walkthrough: finished.walkthrough, intent: entry.intent ?? .polish) {
                delivered(id)
            } else {
                keep("the clipboard", "Scout quit before it went on the clipboard")
            }
        case .basket:
            if basket.add(captures: [ScoutEnvelope.Capture(walkthrough: finished.walkthrough, bundle: finished.directory)], context: BasketContext(source: .voice), intent: entry.intent) {
                untrack(id)
            } else {
                keep("the basket", basket.saveProblem ?? "The basket couldn't be saved")
            }
        case .dismissed:
            keep("", "Closed without choosing a destination")
        case .none:
            if interactive {
                untrack(id)
                openPicker(for: finished, expecting: id, pressedAt: .now)
            } else {
                keep("", "Scout quit before you chose a destination")
            }
        }
    }

    private static func reconciled(_ snapshot: MediaSnapshot?, in session: URL?) -> MediaSnapshot? {
        guard case .segments(let initSegment, var segments, let displays)? = snapshot, let session else { return snapshot }
        let folder = session.appendingPathComponent("media", isDirectory: true)
        let listed = Set(segments.map(\.url.lastPathComponent))
        let extra = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("seg-") && $0.hasSuffix(".m4s") && !listed.contains($0) }.sorted()
        guard !extra.isEmpty else { return snapshot }
        for name in extra {
            let url = folder.appendingPathComponent(name)
            let start = segments.last?.range.end ?? 0
            let sequence = Int(name.dropFirst(4).dropLast(4)) ?? segments.count + 1
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            segments.append(MediaSegment(sequence: sequence, url: url, range: TimeRange(start: start, end: start + SegmentedScreenRecorder.segmentInterval), byteCount: size))
        }
        DeliveryLog.note("[scout-finalize] added %d segments written after the checkpoint", extra.count)
        return .segments(initSegment: initSegment, segments: segments, displays: displays)
    }

    func retryFinalize(_ record: UnsentWalkthrough) {
        guard !isScouting else { return }
        guard FinalizeJournal.load(record.id) != nil else {
            NSSound.beep()
            return
        }
        Task { await refinalize(record.id, interactive: true) }
    }

    private func keepUnsent(_ finished: FinishedWalkthrough) {
        let id = finished.walkthrough.id
        guard !unsent.contains(where: { $0.id == id }) else { return }
        notDelivered(UnsentWalkthrough(id: id, directory: finished.directory, title: finished.walkthrough.title ?? "Walkthrough", target: "", reason: "Closed without choosing a destination", at: Date()))
    }

    private func copyFromPicker(_ intent: ScoutEnvelope.Intent) {
        chosen = nil
        if let finished = picker.model.walkthrough {
            guard WalkthroughPasteboard.put(finished.directory, walkthrough: finished.walkthrough, intent: intent) else {
                picker.model.refuse("The walkthrough couldn't be put on the clipboard.")
                return
            }
            delivered(finished.walkthrough.id)
            picker.model.confirm("On the clipboard")
        } else if let id = pickerWalkthroughID {
            queuedSends[id] = QueuedSend(target: TargetPickerModel.clipboard, mode: .send, viaApiary: false, bound: false, intent: intent, reason: .user)
            track(id)
            picker.model.confirm("Goes on the clipboard when the recording is ready")
        }
        picker.compact()
        picker.close(after: .milliseconds(700))
    }

    func recordImmediateShortcut() {
        immediateRecorder.start(rejecting: \.isReservedInPicker) { [weak self] shortcut in
            self?.setImmediateShortcut(shortcut)
        }
    }

    func setImmediateShortcut(_ shortcut: KeyShortcut) {
        preferences.immediateShortcut = shortcut
        slotHotkeys?.refreshBlocked()
        DeliveryLog.note("[scout-envelope] immediate shortcut is now %@", shortcut.label)
    }

    private func connectNotes() {
        notes.present = { [weak self] request in self?.presentNote(request) }
        notes.immediateShortcut = { [preferences] in preferences.immediateShortcut }
        notes.basketIsOn = { [basket] in basket.isOn }
        notes.dropIntoBasket = { [basket] finished in basket.add(captures: [ScoutEnvelope.Capture(walkthrough: finished.walkthrough, bundle: finished.directory)], context: BasketContext(source: .written)) }
        notes.pointAtApiary = { [apiary] point, pid in
            guard await apiary.apiaryPID() == pid, let answer = await apiary.pointAt(Point(x: point.x, y: point.y), reason: "note", retry: true), answer.hit else { return nil }
            return answer.stack
        }
        notes.openScreenRecordingAccess = { [weak self] in
            self?.onboarding.go(to: .access)
            self?.openOnboarding?()
        }
        notes.openShortcutSettings = { [weak self] in
            self?.requestedSettingsPane = .general
            self?.openSettingsWindow?()
        }
        notes.onShortcutChange = { [weak self] in self?.slotHotkeys?.refreshBlocked() }
        notes.uiScale = { [preferences] in preferences.uiSize.scale }
        notes.clashes = { [weak self] candidate in
            guard let self else { return nil }
            if candidate == shortcut { return "\(candidate.label) starts scouting." }
            if [breakShortcut, widenShortcut, followShortcut, discardShortcut].contains(candidate) { return "\(candidate.label) is used while scouting." }
            if let slot = SlotHotkeys.Slot.allCases.first(where: { slotHotkeys?.shortcut($0) == candidate }) { return "\(candidate.label) is already used for \(slot.title)." }
            return nil
        }
        notes.start(unsent: Set(unsent.map(\.id)))
    }

    private func presentNote(_ request: NoteSendRequest) {
        let finished = request.finished
        openPicker(for: finished, expecting: finished.walkthrough.id, pressedAt: request.pressedAt, near: request.near)
        if request.immediate { picker.model.askedIntent = .immediate }
        picker.model.onClipboard = { [weak self] intent in
            guard let self else { return }
            guard WalkthroughPasteboard.put(finished.directory, walkthrough: finished.walkthrough, intent: intent) else {
                picker.model.refuse("The note couldn't be put on the clipboard.")
                return
            }
            delivered(finished.walkthrough.id)
            chosen = nil
            picker.model.confirm("On the clipboard")
            picker.compact()
            picker.close(after: .milliseconds(700))
        }
    }

    func copyLastWalkthrough() {
        guard let lastWalkthrough else { return }
        WalkthroughPasteboard.put(lastWalkthrough.directory, walkthrough: lastWalkthrough.walkthrough)
    }

    private func finishDebug(of session: ScoutingSession, walkthrough: FinishedWalkthrough? = nil) {
        guard let debug = session.debug else { return }
        lastDebugDirectory = debug.directory
        let interactions = InteractionTimings.shared.samples
        debugFinish = Task {
            await debug.finish(walkthroughID: walkthrough?.walkthrough.id, walkthroughBundle: walkthrough?.directory, interactions: interactions, afterStopPressed: walkthrough?.timings ?? [:])
        }
    }

    var canRevealDebugData: Bool {
        lastDebugDirectory.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    @discardableResult
    func revealDebugData(at directory: URL? = nil) -> URL? {
        guard let url = directory ?? lastDebugDirectory, FileManager.default.fileExists(atPath: url.path) else {
            NSSound.beep()
            return nil
        }
        let opened = NSWorkspace.shared.open(url)
        NSLog("[scout-debug] reveal debug data: %@ %@ in Finder", opened ? "opened" : "failed to open", url.path)
        return opened ? url : nil
    }

    func optimiseLastWalkthrough() {
        guard let lastWalkthrough, !isScouting else { return }
        do {
            let review = try SessionReview.openWalkthrough(directory: lastWalkthrough.directory, dispatcher: dispatcher)
            reviews[review.sessionID] = review
            if let first = review.tasks.first { review.select(first) }
            show(review)
            review.optimise.start()
        } catch {
            walkthroughProblem = "The walkthrough couldn't be opened for Optimise: \(error.localizedDescription)"
        }
    }

    func revealLastWalkthrough() {
        guard let lastWalkthrough else { return }
        NSWorkspace.shared.activateFileViewerSelecting([lastWalkthrough.directory])
    }

    private func cardChanged(_ card: SnippetCard) {
        guard let review = reviews[card.sessionID] else { return }
        review.cardChanged(card)
        guard !review.isPreparing, opensOnceSettled.remove(review.sessionID) != nil else { return }
        if !isScouting, shouldOpenReview(review) { show(review) }
    }

    private func shouldOpenReview(_ review: SessionReview) -> Bool {
        switch preferences.reviewOpening {
        case .always: return !review.tasks.isEmpty || !review.leftoverSpeech.isEmpty
        case .never: return false
        case .whenNeeded: return review.needsAttention
        }
    }

    private func show(_ review: SessionReview) {
        if let current = self.review, current !== review { current.save() }
        self.review = review
        hud.hideAll()
        openReviewWindow?()
    }

    private func removeSegments(of session: ScoutingSession) {
        guard session.video != nil else { return }
        let directory = session.directory
        Task.detached(priority: .background) {
            await ScoutPaths.removeFinishedMedia(of: directory)
        }
    }

    func openLatestReview() {
        if let latestSessionID, let cached = reviews[latestSessionID] {
            show(cached)
        } else if let latest = SessionLibrary.recent(limit: 1).first {
            openReview(latest)
        } else {
            openReviewWindow?()
        }
    }

    func openReview(_ summary: SessionSummary) {
        if let cached = reviews[summary.id] {
            show(cached)
            return
        }
        let directory = summary.directory
        Task {
            let loaded = await Task.detached(priority: .userInitiated) { () -> (ReviewRecord, SessionLedger)? in
                guard let record = ReviewRecord.read(from: directory) else { return nil }
                return (record, SessionLibrary.ledger(in: directory))
            }.value
            guard let (record, ledger) = loaded else { return }
            let video = record.video.map { ExportedClip(url: directory.appendingPathComponent($0.file), range: TimeRange(start: $0.start, end: $0.end)) }
            let cards = record.tasks.map { task -> SnippetCard in
                let card = SnippetCard(snippet: ledger.snippet(id: task.id, range: TimeRange(start: task.start, end: task.end)), sessionID: record.sessionID, sessionDirectory: directory)
                card.restoreTitle(task.title, custom: task.titleIsCustom)
                card.transcriptOverride = task.transcriptOverride
                card.excludedTargetIDs = Set(task.excludedTargetIDs)
                card.optimiseAttachments = task.optimiseAttachments
                card.runtimeNotes = task.runtimeNotes ?? []
                card.project = task.project
                card.brief = task.brief
                card.linearOptions = task.linear ?? LinearTaskOptions()
                card.linearReceipt = task.linearReceipt
                card.linearGeneration = task.linearGeneration ?? 0
                card.sessionVideo = video
                card.sessionDisplays = record.displays
                card.holdRequested = true
                if let destination = task.destination {
                    card.destination = destination
                    card.destinationChosenByUser = task.destinationChosenByUser ?? true
                }
                if let sentTo = task.sentTo {
                    card.state = .sent(sentTo)
                } else {
                    card.state = card.destination == nil ? .needsDestination : .held
                    dispatcher.prepare(card)
                }
                return card
            }
            let review = SessionReview(directory: directory, record: record, ledger: ledger, cards: cards, dispatcher: dispatcher)
            if let first = review.tasks.first { review.select(first) }
            reviews[record.sessionID] = review
            show(review)
        }
    }

    func sendAll(in review: SessionReview) async {
        let waiting = review.tasks.filter { !$0.isLocked && $0.destination != nil }
        if let first = review.linearPlan?.children.first(where: { card in waiting.contains { $0 === card } }) {
            _ = try? await review.ensureLinearParent(for: first)
            first.linearStep = nil
        }
        await dispatcher.sendAll(waiting)
        await review.finishSending()
    }

    func windowOpened() {
        openWindows += 1
        guard !SimulationMode.isRunning else { return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func windowClosed() {
        openWindows = max(0, openWindows - 1)
        if openWindows == 0 { NSApp.setActivationPolicy(.accessory) }
    }

    func stackChanged() {
        if !isScouting && dispatcher.cards.isEmpty {
            hud.hideAll()
        }
    }

    var opensAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                NSSound.beep()
            }
        }
    }
}

enum SessionResult {
    case walkthrough
    case tasks
}

struct QueuedSend {
    var target: ApiaryTarget
    var mode: DeliveryMode
    var viaApiary: Bool
    var bound: Bool
    var intent: ScoutEnvelope.Intent
    var reason: ScoutEnvelope.RouteReason
}

struct FinishedWalkthrough {
    let directory: URL
    let walkthrough: Walkthrough
    let timings: [String: Double]
    var debugDirectory: URL? = nil
}
