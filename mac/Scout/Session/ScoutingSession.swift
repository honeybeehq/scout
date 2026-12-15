import CoreGraphics
import Foundation
import Observation
import ScoutCore
import ScoutSegmenter

@Observable
final class ScoutingSession {
    enum Phase: Equatable {
        case starting
        case live
        case ended
        case failed(String)
    }

    let id: String
    let clock = SessionClock()
    let directory: URL
    let transcriber: LiveTranscriber
    let aim: AimController
    let follower: CaptureFollower

    private(set) var phase: Phase = .starting
    private(set) var openSnippet: Snippet?
    private(set) var closedCount = 0
    private(set) var confirmingBreak = false
    @ObservationIgnored private var breakConfirmation: Task<Void, Never>?
    private(set) var hoverTarget: Target?
    private(set) var context: AppContext?
    private(set) var elapsed: TimeInterval = 0
    private(set) var recorder: SegmentedScreenRecorder?
    private(set) var captureProblem: String?
    private(set) var ledger = SessionLedger()
    private(set) var video: ExportedClip?
    private(set) var cards: [SnippetCard] = []
    private(set) var discardedRanges: [TimeRange] = []
    private(set) var capture = CaptureTimeline()
    let segmentation: Segmentation
    let walkthrough: WalkthroughRecorder?
    let debug: DebugRun?
    @ObservationIgnored private(set) var pointing: ApiaryPointing?

    var presentScope: ((ScopeChange, _ input: TimeInterval) -> Void)?
    var onFirstFrame: ((TimeInterval) -> Void)?

    var onSnippetClosed: ((Snippet, _ sendImmediately: Bool) -> Void)?
    var refineCard: ((SnippetCard, Snippet) -> Void)?
    var transcriptionEngine: any TranscriptionEngine = AppleTranscriptionEngine()
    var fallbackEngine: (any TranscriptionEngine)?
    var skippedEngines: [SkippedEngine] = []
    private(set) var transcriptPass: TranscriptPass?
    private(set) var secondPassFailures: [String] = []
    private(set) var finishing: FinishingProgress?
    var plannedFallbacks: [FallbackEvent] = []
    @ObservationIgnored private var secondPassStart: (request: TranscriptionRequest, limit: Double, at: SessionTime)?

    enum TranscriptPass {
        case refined(FinalTranscript)
        case keptLive(String)
    }
    var onSnippetDiscarded: ((String) -> SnippetCard?)?
    private(set) var runtimeEvents: [RuntimeEvent] = []

    struct RuntimeEvent {
        var at: SessionTime
        var source: String
        var signal: BridgeSignalMessage
    }

    private var segmenter: Segmenter
    private let log: SignalLog
    private let captureLog: SignalLog
    private let transcriptLog: SignalLog
    private var contextTracker: ContextTracker?
    private var pointerTracker: PointerTracker?
    private var ticker: Task<Void, Never>?
    private var sendNextClosedImmediately = false
    private var cuts: [SessionTime] { ledger.markedCuts ?? [] }
    private var commandRanges: [TimeRange] = []
    private var closedRanges: [TimeRange] = []
    private var startTask: Task<Void, Never>?
    private var recorderStart: Task<Void, Never>?
    private var stopRequested = false
    private var stopRequestedAt: SessionTime?
    private var gameSnapshots: [String: Task<Void, Never>] = [:]
    private var webProjects: [String: String] = [:]
    private var gameOwners: [String: String] = [:]
    private var stopGameState: (data: Data, clientID: String, projectRoot: String?)?
    private let bridge: BridgeServer
    private var webDwell: (target: Target, since: SessionTime)?
    private var activity: NSObjectProtocol?

    private static let idFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    private let recordsScreen: Bool

    var startedAt: Date { clock.originDate }

    init(bridge: BridgeServer, recordsScreen: Bool, segmentation: Segmentation, producesWalkthrough: Bool = false, keepsDebugData: Bool = false, apiary: ApiaryBridge? = nil) {
        self.bridge = bridge
        self.recordsScreen = recordsScreen
        self.segmentation = segmentation
        let started = Date()
        let id = "session-" + Self.idFormatter.string(from: started) + "-" + UUID().uuidString.prefix(4).lowercased()
        self.id = id
        directory = ScoutPaths.newSessionDirectory(id: id, at: started)
        log = SignalLog(url: directory.appendingPathComponent("signals.jsonl"))
        captureLog = SignalLog(url: directory.appendingPathComponent("capture.jsonl"))
        transcriptLog = SignalLog(url: directory.appendingPathComponent("transcript-events.jsonl"))
        segmenter = Segmenter(configuration: segmentation == .manual ? .manual : .default, idPrefix: "snippet-")
        transcriber = LiveTranscriber(clock: clock)
        transcriber.audioURL = directory.appendingPathComponent(SessionAudioWriter.fileName)
        aim = AimController(clock: clock)
        walkthrough = producesWalkthrough ? WalkthroughRecorder(startedAt: clock.originDate) : nil
        debug = keepsDebugData ? DebugRun(sessionID: id, sessionDirectory: directory, clock: clock, kind: producesWalkthrough ? "walkthrough" : "tasks") : nil
        follower = CaptureFollower(clock: clock)
        if let walkthrough, let apiary { pointing = ApiaryPointing(bridge: apiary, clock: clock, recorder: walkthrough) }
    }

    func begin() {
        guard startTask == nil else { return }
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Scouting")
        follower.onChange = { [weak self] change, input in self?.record(change, input: input) }
        follower.start()
        recorderStart = Task {
            await InteractionTimings.afterCommit()
            await startRecorder()
        }
        startTask = Task {
            await InteractionTimings.afterCommit()
            await start()
        }
    }

    func end(refiningTranscript: Bool = true) async {
        guard !stopRequested else { return }
        stopRequested = true
        stopRequestedAt = clock.now
        await startTask?.value
        await teardown(refiningTranscript: refiningTranscript)
    }

    private func start() async {
        transcriber.onUtterance = { [weak self] utterance in self?.hear(utterance) }
        transcriber.onEvent = { [weak self] event in self?.transcriptLog.append(event) }
        if let debug { transcriber.onResult = { [weak debug] entry in debug?.heard(entry) } }
        aim.onPin = { [weak self] mark in self?.ingest(.mark(mark)) }
        aim.onStroke = { [weak self] stroke in self?.record(stroke) }
        aim.onAimChanged = { [weak self] active in self?.bridge.setAim(active: active) }
        aim.enrich = { [weak self] mark, date in
            guard let self, let reply = await self.bridge.requestPin(id: mark.id, at: date) else { return nil }
            return reply.element.target(clientID: reply.client.id, viewport: reply.viewport)
        }
        aim.start()
        pointing?.onHit = { [weak self] hit in
            if let name = hit.stack.name { self?.transcriber.learn([name]) }
        }
        pointing?.start(watchesPointer: !SimulationMode.replaysEvents)
        bridge.onHover = { [weak self] client, element, viewport, date in
            guard let self else { return }
            if let root = client.hello?.project?.root { webProjects[client.id] = root }
            webHover(element.target(clientID: client.id, viewport: viewport), at: date)
        }
        bridge.onSignal = { [weak self] client, signal in
            guard let self else { return }
            let at = signal.at.map { self.clock.seconds(at: Date(timeIntervalSince1970: $0 / 1000)) } ?? self.clock.now
            self.runtimeEvents.append(RuntimeEvent(at: at, source: client.name, signal: signal))
        }
        bridge.onGameState = { [weak self] client, data, taskID, date in
            guard let self else { return }
            let folder = self.directory.appendingPathComponent("game-snapshots", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard var state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            state["_scoutProjectRoot"] = client.hello?.project?.root
            state["_scoutClientID"] = client.id
            if let taskID { state["_scoutTargetClientID"] = gameOwners[taskID] }
            guard let scoped = try? JSONSerialization.data(withJSONObject: state) else { return }
            if stopRequested && date == nil {
                stopGameState = (scoped, client.id, client.hello?.project?.root)
            }
            try? scoped.write(to: folder.appendingPathComponent("\(taskID ?? String(date.map { self.clock.seconds(at: $0) } ?? self.clock.now)).json"), options: .atomic)
            if let walkthrough = self.walkthrough {
                try? data.write(to: walkthrough.bundle.url(for: "game-latest.json"), options: .atomic)
            }
        }
        bridge.setSession(active: true)

        let contextTracker = ContextTracker(clock: clock) { [weak self] change in
            Task { @MainActor in self?.ingest(.context(change)) }
        }
        let pointerTracker = PointerTracker(
            clock: clock,
            onFocus: { [weak self] focus in
                Task { @MainActor in self?.accessibilityFocus(focus) }
            },
            onHover: { [weak self] target in
                Task { @MainActor in
                    self?.hoverTarget = target
                    if let target { self?.transcriber.note(target) }
                }
            }
        )
        self.contextTracker = contextTracker
        self.pointerTracker = pointerTracker
        if !SimulationMode.replaysEvents {
            contextTracker.start()
            pointerTracker.start()
        }

        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                self.elapsed = self.clock.now
                self.ingest(.clock(self.clock.now))
            }
        }

        await transcriber.start()
        transcriber.run?.write(to: directory)
        debug?.started(input: debugInput, live: liveSetupForDebug)
        await recorderStart?.value
        guard !stopRequested else { return }
        if case .failed(let message) = transcriber.phase {
            phase = .failed(message)
        } else {
            phase = .live
        }
    }

    private func teardown(refiningTranscript: Bool) async {
        ticker?.cancel()
        follower.stop()
        await aim.stop()
        pointing?.stop()
        bridge.onHover = nil
        bridge.onSignal = nil
        if let snippet = openSnippet {
            captureGameState(for: snippet)
            await waitForGameState(taskID: snippet.id)
        }
        if stopGameState == nil { await bridge.requestGameState() }
        for snapshot in Array(gameSnapshots.values) { await snapshot.value }
        bridge.setSession(active: false)
        bridge.onGameState = nil
        closeWebDwell(at: clock.now)
        contextTracker?.stop()
        pointerTracker?.stop()
        debug?.mark("stopRequested", at: stopRequestedAt)
        let finishingStarted = Date()
        var timings = FinishingTimings()
        await transcriber.stop()
        timings.transcriberStop = Date().timeIntervalSince(finishingStarted)
        transcriber.run?.write(to: directory)
        debug?.mark("transcriberStopped")
        debug?.updateLive(liveSetupForDebug)
        let secondPass = refiningTranscript ? startSecondPass() : nil
        let recorderStopStarted = Date()
        await recorder?.stop()
        timings.recorderStop = Date().timeIntervalSince(recorderStopStarted)
        let end = clock.now
        ledger.extend(to: end)
        let segmentationStarted = Date()
        handle(segmenter.finish(at: end))
        timings.segmentation = Date().timeIntervalSince(segmentationStarted)
        if let secondPass {
            let waitStarted = Date()
            let result = await secondPass.value
            timings.waitedForSecondPass = Date().timeIntervalSince(waitStarted)
            timings.secondPass = result.elapsed
            let writingStarted = Date()
            apply(result)
            timings.writing = Date().timeIntervalSince(writingStarted)
            recordSecondPassForDebug(result)
        }
        timings.total = Date().timeIntervalSince(finishingStarted)
        finishing?.timings = timings
        finishing?.phase = .done
        finishing?.fraction = 1
        NSLog("[scout-transcript] finishing: %@", timings.summary)
        log.close()
        captureLog.close()
        transcriptLog.close()
        debug?.sessionEnded(audioSeconds: transcriber.recordedAudio?.seconds)
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        phase = .ended
    }

    private var liveSetupForDebug: DebugTranscriberSetup {
        let run = transcriber.run
        return DebugTranscriberSetup(
            engine: run?.engine ?? TranscriptionRun.appleEngine,
            module: run?.module ?? transcriber.modulePreference.moduleName,
            preset: run?.preset,
            requestedLocale: run?.requestedLocale,
            locale: run?.locale ?? transcriber.localeIdentifier,
            contextualStrings: transcriber.terms.all
        )
    }

    private var debugInput: DebugRunRecord.Input {
        if let file = transcriber.inputFile { return .init(kind: "file", file: file.lastPathComponent) }
        return .init(kind: "microphone", microphone: transcriber.inputName)
    }

    func record(_ change: ScopeChange, input: TimeInterval) {
        capture.scopes.append(change)
        captureLog.append(CaptureLogEntry(scope: change))
        if let displayID = change.displayID, let recorder {
            Task { await recorder.show(display: displayID) }
        }
        presentScope?(change, input)
        if let scope = Walkthrough.Scope(rawValue: change.scope.rawValue) {
            walkthrough?.add(WalkthroughBuilder.ScopeChange(at: change.at, scope: scope, bounds: change.bounds, byUser: change.byUser))
        }
    }

    func record(_ stroke: Stroke) {
        capture.strokes.append(stroke)
        captureLog.append(CaptureLogEntry(stroke: stroke))
        walkthrough?.add(WalkthroughBuilder.Stroke(
            range: TimeRange(start: stroke.start, end: stroke.end),
            samples: stroke.points.map { WalkthroughBuilder.StrokeSample(point: Point(x: $0.x, y: $0.y), at: $0.at) },
            color: stroke.color,
            width: stroke.width
        ))
    }

    private var canvasTimes: [String: TimeRange] = [:]
    private var canvasMarks: Set<String> = []

    func syncCanvas(changed items: [CanvasItem], removed: Set<String>) {
        let now = clock.now
        if !removed.isEmpty {
            capture.strokes.removeAll { removed.contains(String($0.id.dropFirst(Self.canvasPrefix.count))) && $0.id.hasPrefix(Self.canvasPrefix) }
            walkthrough?.removeStrokes { $0.id.map(removed.contains) ?? false }
            removed.forEach { canvasTimes[$0] = nil }
        }
        for item in items {
            let range = canvasTimes[item.id] ?? TimeRange(start: max(0, now - min(Date().timeIntervalSince(item.createdAt), now)), end: now)
            canvasTimes[item.id] = range
            let outline = Self.outline(of: item)
            let count = max(1, outline.count - 1)
            let points = outline.enumerated().map { index, point in
                StrokePoint(x: point.x, y: point.y, at: range.start + (range.end - range.start) * Double(index) / Double(count))
            }
            let stroke = Stroke(id: Self.canvasPrefix + item.id, points: points, color: item.ink, width: item.width)
            let anchor = item.tool == .arrow ? item.end : item.target?.frame.map { CGPoint(x: $0.x + $0.width / 2, y: $0.y + $0.height / 2) } ?? item.start
            let built = WalkthroughBuilder.Stroke(
                range: range,
                samples: points.map { WalkthroughBuilder.StrokeSample(point: Point(x: $0.x, y: $0.y), at: $0.at) },
                color: item.ink,
                width: item.width,
                shape: CanvasExport.shape(of: item.tool),
                text: item.text,
                id: item.id,
                target: item.target,
                anchor: Point(x: anchor.x, y: anchor.y)
            )
            if let index = capture.strokes.firstIndex(where: { $0.id == stroke.id }) {
                guard capture.strokes[index] != stroke || walkthrough != nil else { continue }
                capture.strokes[index] = stroke
                if walkthrough?.replace(built) == false { walkthrough?.add(built) }
            } else {
                capture.strokes.append(stroke)
                captureLog.append(CaptureLogEntry(stroke: stroke))
                walkthrough?.add(built)
            }
            if walkthrough == nil, let target = item.target, !canvasMarks.contains(item.id) {
                canvasMarks.insert(item.id)
                ingest(.mark(Mark(id: Self.canvasPrefix + item.id, at: range.end, point: Point(x: anchor.x, y: anchor.y), target: target)))
            }
        }
    }

    private static let canvasPrefix = "canvas-"

    private static func outline(of item: CanvasItem) -> [CGPoint] {
        switch item.tool {
        case .box, .ellipse, .text:
            let rect = item.tool == .text ? item.bounds : item.rect
            return [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
        default:
            return item.points.map(\.cg)
        }
    }

    func waitForGameState(taskID: String) async {
        await gameSnapshots[taskID]?.value
    }

    private func captureGameState(for snippet: Snippet) {
        guard gameSnapshots[snippet.id] == nil else { return }
        let target = snippet.webTarget
        let clientID = snippet.webClientID
        let projectRoot = clientID.flatMap { webProjects[$0] }
            ?? target.flatMap { bridge.project(forTarget: $0) }?.rootPath
            ?? (clientID == nil ? bridge.project(forLocation: snippet.primaryContext?.location)?.rootPath : nil)
        if stopRequested, let state = stopGameState {
            let ownerDisconnected = clientID.map { id in !bridge.clients.contains { $0.id == id } } ?? true
            let sameProject = projectRoot != nil && projectRoot == state.projectRoot
            guard clientID == state.clientID || (ownerDisconnected && sameProject) else { return }
            let file = directory.appendingPathComponent("game-snapshots/\(snippet.id).json")
            if var payload = try? JSONSerialization.jsonObject(with: state.data) as? [String: Any] {
                payload["_scoutTargetClientID"] = clientID
                try? JSONSerialization.data(withJSONObject: payload).write(to: file, options: .atomic)
            }
            return
        }
        guard clientID != nil || projectRoot != nil else { return }
        gameOwners[snippet.id] = clientID
        gameSnapshots[snippet.id] = Task { [bridge] in
            await bridge.requestGameState(taskID: snippet.id, projectRoot: projectRoot, clientID: clientID)
        }
    }

    func adopt(_ card: SnippetCard) {
        cards.append(card)
    }

    func isFiller(_ utterance: Utterance) -> Bool {
        segmenter.isFiller(utterance)
    }

    func exportVideo() async {
        guard phase == .ended, video == nil, let recorder else { return }
        video = try? await recorder.exportClip(from: 0, to: ledger.end, padding: 0, into: directory.appendingPathComponent("session.mp4"))
        guard let video else { return }
        for card in cards {
            card.sessionVideo = video
            card.sessionDisplays = recorder.displays
            card.recorder = nil
        }
        self.recorder = nil
    }

    func splitNow() {
        ingest(.command(CommandSignal(at: clock.now, command: .split)))
        confirmBreak()
    }

    func confirmBreak() {
        breakConfirmation?.cancel()
        confirmingBreak = true
        breakConfirmation = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            self?.confirmingBreak = false
        }
    }

    func discardCurrent() {
        ingest(.command(CommandSignal(at: clock.now, command: .discardCurrent)))
    }

    private func startRecorder() async {
        guard recordsScreen else { return }
        guard CGPreflightScreenCaptureAccess() else {
            captureProblem = "Screen Recording is off, so tasks won't include clips."
            return
        }
        let recorder = SegmentedScreenRecorder(directory: directory)
        self.recorder = recorder
        recorder.onFrameDifference = { [weak self] at, magnitude in
            guard magnitude >= 0.05 else { return }
            Task { @MainActor in self?.ingest(.visualChange(VisualChange(at: at, magnitude: magnitude))) }
        }
        recorder.onError = { [weak self] error in
            Task { @MainActor in self?.captureProblem = error.localizedDescription }
        }
        recorder.onFirstFrame = { [weak self] uptime in
            Task { @MainActor in self?.onFirstFrame?(uptime) }
        }
        do {
            try await recorder.start(sessionStart: clock.originDate)
            if let walkthrough, !walkthrough.hasMedia { walkthrough.attach(LiveWalkthroughMedia(recorder: recorder)) }
        } catch {
            self.recorder = nil
            captureProblem = error.localizedDescription
        }
    }

    func runtimeEvents(around range: TimeRange) -> [RuntimeEvent] {
        runtimeEvents.filter { $0.at >= range.start - 3 && $0.at <= range.end + 1 }
    }

    private func accessibilityFocus(_ focus: Focus) {
        guard bridge.recentlyHovered(within: 1.0) == nil else { return }
        ingest(.focus(focus))
    }

    private func flushDwells(at now: SessionTime) {
        pointerTracker?.flushDwell()
        guard let dwell = webDwell else { return }
        closeWebDwell(at: now)
        webDwell = (dwell.target, now)
    }

    private func webHover(_ target: Target, at date: Date) {
        let at = clock.seconds(at: date)
        guard webDwell?.target.id != target.id else { return }
        closeWebDwell(at: at)
        webDwell = (target, at)
    }

    private func closeWebDwell(at end: SessionTime) {
        guard let dwell = webDwell else { return }
        webDwell = nil
        if end - dwell.since >= PointerTracker.dwellThreshold {
            ingest(.focus(Focus(range: TimeRange(start: dwell.since, end: end), target: dwell.target)))
        }
    }

    private func hear(_ utterance: Utterance) {
        switch VoiceCommand.match(utterance.text) {
        case .discard:
            commandRanges.append(utterance.range)
            ingest(.command(CommandSignal(at: utterance.range.end, command: .discardCurrent)))
        case .send:
            commandRanges.append(utterance.range)
            sendNextClosedImmediately = openSnippet != nil
            ingest(.command(CommandSignal(at: utterance.range.end, command: .split)))
        case nil:
            flushDwells(at: clock.now)
            for part in utterance.split(at: cuts) { ingest(.utterance(part)) }
        }
    }

    func replay(_ signal: Signal) {
        ingest(signal)
    }

    private func ingest(_ signal: Signal) {
        log.append(signal)
        if case .utterance(let utterance) = signal {
            let speech = segmenter.removingTaskPhrase(from: utterance)
            if !speech.text.isEmpty {
                ledger.record(.utterance(speech))
                walkthrough?.record(.utterance(speech))
            }
        } else {
            ledger.record(signal)
            walkthrough?.record(signal)
        }
        if case .mark(let mark) = signal {
            pointing?.pin(mark)
            if let target = mark.target { transcriber.note(target) }
        }
        if case .focus(let focus) = signal { transcriber.note(focus.target) }
        if case .context(let change) = signal {
            context = change.context
            transcriber.note(change.context)
        }
        handle(segmenter.ingest(signal))
    }

    private func handle(_ events: [SegmenterEvent]) {
        for event in events {
            switch event {
            case .opened(let snippet), .updated(let snippet):
                openSnippet = snippet
            case .closed(let snippet):
                closedRanges.append(snippet.range)
                if let boundary = snippet.closedBy { ledger.recordBoundary(boundary) }
                if openSnippet?.id == snippet.id { openSnippet = nil }
                closedCount += 1
                let immediate = sendNextClosedImmediately
                sendNextClosedImmediately = false
                captureGameState(for: snippet)
                onSnippetClosed?(snippet, immediate)
            case .discarded(let id):
                if let open = openSnippet, open.id == id {
                    discardedRanges.append(open.range)
                    openSnippet = nil
                } else if let card = onSnippetDiscarded?(id) {
                    discardedRanges.append(card.snippet.range)
                    cards.removeAll { $0 === card }
                }
            }
        }
    }
}

extension ScoutingSession {
    nonisolated struct SecondPassResult: Sendable {
        var transcript: EngineTranscript? = nil
        var failures: [String] = []
        var audioSeconds: Double
        var elapsed: Double
    }

    nonisolated struct SecondPassTimeout: LocalizedError {
        var seconds: Double
        var errorDescription: String? { "timed out after \(Int(seconds)) s" }
    }

    nonisolated struct EmptyTranscript: LocalizedError {
        var errorDescription: String? { "heard no words" }
    }

    nonisolated struct PrepareFailed: LocalizedError {
        var underlying: any Error
        var errorDescription: String? { "did not load: \(underlying.localizedDescription)" }
    }

    nonisolated static func fallbackReason(for error: any Error) -> FallbackReason {
        switch error {
        case is SecondPassTimeout: .timedOut
        case is EmptyTranscript: .emptyResult
        case let failed as PrepareFailed:
            switch failed.underlying {
            case is SecondPassTimeout: .timedOut
            case is CancellationError: .cancelled
            default: .loadFailed
            }
        case is CancellationError: .cancelled
        default: .failed
        }
    }

    nonisolated static let minimumSecondPassShare = 0.5

    static func secondPassLimit(forAudio seconds: Double) -> Double {
        30 + seconds
    }

    nonisolated static let prepareLimit: Double = 15

    private func startSecondPass() -> Task<SecondPassResult, Never>? {
        guard let audio = transcriber.recordedAudio else {
            transcriptPass = .keptLive("no session audio")
            return nil
        }
        let locale = transcriber.localeIdentifier.map(Locale.init(identifier:)) ?? Locale.current
        var request = TranscriptionRequest(audio: audio.url, locale: locale, contextualStrings: transcriber.terms.all, module: transcriber.modulePreference)
        request.progress = { [weak self] fraction in
            Task { @MainActor in self?.finishing?.fraction = fraction }
        }
        let engines = [transcriptionEngine] + (fallbackEngine.map { [$0] } ?? [])
        let limit = Self.secondPassLimit(forAudio: audio.seconds)
        secondPassStart = (request, limit, clock.now)
        finishing = FinishingProgress(phase: .preparing, engine: transcriptionEngine.name, fraction: 0, estimatedSeconds: audio.seconds * SecondPassSpeed.realTimeFactor(for: transcriptionEngine.name), fallbacks: plannedFallbacks)
        let audioSeconds = audio.seconds
        let update: @Sendable (@escaping @Sendable @MainActor (inout FinishingProgress) -> Void) -> Void = { [weak self] change in
            Task { @MainActor in
                guard let self, var progress = self.finishing else { return }
                change(&progress)
                self.finishing = progress
            }
        }
        return Task.detached(priority: .userInitiated) {
            let started = Date()
            var failures: [String] = []
            for (index, engine) in engines.enumerated() {
                update { progress in
                    progress.phase = .preparing
                    progress.engine = engine.name
                    progress.fraction = 0
                    progress.estimatedSeconds = audioSeconds * SecondPassSpeed.realTimeFactor(for: engine.name)
                }
                do {
                    let transcript = try await Self.run(engine, request, limit: limit) { update { $0.phase = .transcribing } }
                    update { $0.phase = .writing }
                    return SecondPassResult(transcript: transcript, failures: failures, audioSeconds: audioSeconds, elapsed: Date().timeIntervalSince(started))
                } catch {
                    let reason = Self.fallbackReason(for: error)
                    let next = engines.indices.contains(index + 1) ? engines[index + 1].name : "live transcript"
                    let event = FallbackEvent(from: engine.name, to: next, reason: reason, detail: error.localizedDescription)
                    update { $0.fallbacks.append(event) }
                    failures.append("\(engine.name): \(error.localizedDescription)")
                    NSLog("[scout-transcript] %@ second pass failed (%@): %@; next: %@", engine.name, reason.rawValue, error.localizedDescription, next)
                }
            }
            return SecondPassResult(failures: failures, audioSeconds: audioSeconds, elapsed: Date().timeIntervalSince(started))
        }
    }

    nonisolated private static func run(_ engine: any TranscriptionEngine, _ request: TranscriptionRequest, limit: Double, prepared: @escaping @Sendable () -> Void) async throws -> EngineTranscript {
        do {
            try await withTimeout(prepareLimit) { try await engine.prepare() }
        } catch {
            throw PrepareFailed(underlying: error)
        }
        prepared()
        let transcript = try await withTimeout(limit) { try await engine.transcribe(request) }
        guard transcript.segments.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { throw EmptyTranscript() }
        return transcript
    }

    nonisolated private static func withTimeout<T: Sendable>(_ seconds: Double, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let work = Task { try await body() }
        let timer = Task {
            try await Task.sleep(for: .seconds(seconds))
            work.cancel()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            do {
                return try await work.value
            } catch is CancellationError {
                throw SecondPassTimeout(seconds: seconds)
            }
        } onCancel: {
            work.cancel()
        }
    }

    private func apply(_ result: SecondPassResult) {
        secondPassFailures = result.failures
        guard let transcript = result.transcript else {
            keepLive(result.failures.isEmpty ? "no result" : result.failures.joined(separator: "; "), engine: transcriptionEngine.name)
            return
        }
        let utterances = FinalTranscript.utterances(from: transcript.segments, droppingSpeechIn: commandRanges, splittingAt: cuts + FinalTranscript.gaps(between: closedRanges + discardedRanges), transform: { utterance in
            if VoiceCommand.match(utterance.text) != nil {
                var command = utterance
                command.text = ""
                command.words = []
                return command
            }
            return self.segmenter.removingTaskPhrase(from: utterance)
        })
        guard !utterances.isEmpty || ledger.utterances.isEmpty else {
            keepLive("second pass heard no words", engine: transcript.engine)
            return
        }
        let liveWords = ledger.utterances.reduce(0) { $0 + max($1.words.count, $1.text.split(whereSeparator: \.isWhitespace).count) }
        let finalWords = utterances.reduce(0) { $0 + max($1.words.count, $1.text.split(whereSeparator: \.isWhitespace).count) }
        guard liveWords < 20 || Double(finalWords) >= Double(liveWords) * Self.minimumSecondPassShare else {
            finishing?.fallbacks.append(FallbackEvent(from: transcript.engine, to: "live transcript", reason: .underHalfOfLive, detail: "\(finalWords) words against \(liveWords) live"))
            keepLive("second pass has \(finalWords) words against \(liveWords) live", engine: transcript.engine)
            return
        }
        SecondPassSpeed.record(engine: transcript.engine, audioSeconds: result.audioSeconds, elapsed: result.elapsed)
        let final = FinalTranscript(engine: transcript.engine, locale: transcript.locale, audioSeconds: result.audioSeconds, elapsedSeconds: result.elapsed, utterances: utterances)
        do {
            try final.write(to: directory)
        } catch {
            keepLive("couldn't save the transcript: \(error.localizedDescription)", engine: transcript.engine)
            return
        }
        ledger.replaceUtterances(with: utterances)
        walkthrough?.replaceTranscript(with: utterances, engine: transcript.engine)
        transcriber.noteSecondPass(engine: transcript.engine)
        transcriber.run?.write(to: directory)
        for card in cards where !card.isLocked {
            let snippet = card.snippet
            refineCard?(card, ledger.snippet(id: snippet.id, range: snippet.range, closedBy: snippet.closedBy))
        }
        transcriptPass = .refined(final)
        NSLog("[scout-transcript] final transcript by %@ (%@): %d utterances from %.1f s of audio in %.1f s%@", transcript.engine, transcript.locale ?? "?", utterances.count, result.audioSeconds, result.elapsed, result.failures.isEmpty ? "" : "; after " + result.failures.joined(separator: "; "))
    }

    private func recordSecondPassForDebug(_ result: SecondPassResult) {
        guard let debug, let start = secondPassStart else { return }
        let outcome: (String, String?) = switch transcriptPass {
        case .refined: ("refined", nil)
        case .keptLive(let reason): ("keptLive", reason)
        case nil: ("none", nil)
        }
        debug.recordSecondPass(DebugSecondPass(
            engine: result.transcript?.engine ?? transcriptionEngine.name,
            requestedLocale: start.request.locale.identifier(.bcp47),
            locale: result.transcript?.locale,
            contextualStrings: start.request.contextualStrings,
            limitSeconds: start.limit,
            startedAt: start.at,
            finishedAt: start.at + result.elapsed,
            audioSeconds: result.audioSeconds,
            elapsedSeconds: result.elapsed,
            outcome: outcome.0,
            reason: outcome.1,
            engines: [transcriptionEngine.name] + (fallbackEngine.map { [$0.name] } ?? []),
            failures: result.failures,
            skipped: skippedEngines,
            segments: result.transcript?.segments ?? []
        ))
    }

    private func keepLive(_ reason: String, engine: String) {
        transcriptPass = .keptLive(reason)
        NSLog("[scout-transcript] kept the live transcript; %@ second pass failed: %@", engine, reason)
    }
}

nonisolated struct CaptureLogEntry: Encodable, Sendable {
    var scope: ScopeChange?
    var stroke: Stroke?
}

enum VoiceCommand: Equatable {
    case discard
    case send

    private static let leadingFillers: Set<String> = ["okay", "ok", "alright", "right", "so", "and", "um", "uh", "yeah", "actually", "no"]
    private static let commands: [String: VoiceCommand] = [
        "scratch that": .discard, "never mind": .discard, "nevermind": .discard, "forget that": .discard,
        "send it": .send, "send that": .send, "ship it": .send, "send it now": .send,
    ]

    static func match(_ text: String) -> VoiceCommand? {
        var words = text.lowercased()
            .split { !$0.isLetter && $0 != "'" }
            .map(String.init)
        while let first = words.first, words.count > 1, leadingFillers.contains(first) {
            words.removeFirst()
        }
        return commands[words.joined(separator: " ")]
    }
}
