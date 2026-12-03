import AppKit
import Observation
import ScoutCore

@Observable
final class Dispatcher {
    private(set) var cards: [SnippetCard] = []
    private(set) var sessions: [HiveSession] = []
    var autoSendDelay: TimeInterval { preferences.autoSendDelay }
    var defaultAgent: String { preferences.defaultAgent }
    var dryRun = false
    var collects: () -> Bool = { false }
    var onCardChanged: ((SnippetCard) -> Void)?
    var linearParent: ((SnippetCard) async throws -> (issue: LinearIssueRef, position: Int)?)?

    let linear: LinearAccount
    private let integrations: Integrations
    private let bridge: BridgeServer
    private let preferences: Preferences
    private let resolver = ProjectResolver()
    private var clipboardBatch: [ComposedTask]?

    init(integrations: Integrations, bridge: BridgeServer, preferences: Preferences, linear: LinearAccount) {
        self.linear = linear
        self.integrations = integrations
        self.bridge = bridge
        self.preferences = preferences
    }

    @discardableResult
    func accept(_ snippet: Snippet, from session: ScoutingSession, sendImmediately: Bool) -> SnippetCard {
        let card = SnippetCard(snippet: Self.widened(snippet), sessionID: session.id, sessionDirectory: session.directory)
        card.runtimeNotes = session.runtimeEvents(around: snippet.range).map(Self.describe)
        card.recorder = session.recorder
        cards.append(card)
        suggestTitle(for: card)
        Task {
            await session.waitForGameState(taskID: snippet.id)
            await resolve(card)
            guard card.state == .preparing else { return }
            if collects() {
                card.state = card.destination == nil ? .needsDestination : .held
            } else if card.destination == nil {
                card.state = .needsDestination
            } else if card.holdRequested {
                card.state = .held
            } else if sendImmediately, card.destination?.linearTarget == nil {
                await send(card)
            } else if preferences.autoSend, card.destination?.allowsAutoSend == true {
                await countdown(card)
            } else {
                card.state = .held
            }
            onCardChanged?(card)
        }
        return card
    }

    func refine(_ card: SnippetCard, to snippet: Snippet) {
        guard !card.isLocked, card.snippet != snippet else { return }
        let transcriptChanged = card.snippet.transcript != snippet.transcript
        card.replaceSnippet(snippet)
        if transcriptChanged { suggestTitle(for: card) }
        onCardChanged?(card)
    }

    func prepare(_ card: SnippetCard) {
        Task {
            await resolve(card)
            if !card.isLocked, card.state != .withdrawn {
                card.state = card.destination == nil ? .needsDestination : .held
            }
            onCardChanged?(card)
        }
    }

    func sendAll(_ cards: [SnippetCard]) async {
        clipboardBatch = []
        for card in cards {
            await send(card)
        }
        clipboardBatch = nil
    }

    func send(_ card: SnippetCard) async {
        guard !card.state.isClosed, card.state != .sending else { return }
        guard let destination = card.destination else {
            card.state = .needsDestination
            return
        }
        if let target = destination.linearTarget {
            await file(card, in: target)
            onCardChanged?(card)
            return
        }
        card.state = .sending
        let task: ComposedTask
        do {
            task = try await composeWithMedia(card)
        } catch {
            card.state = .failed(error.localizedDescription)
            onCardChanged?(card)
            return
        }
        let envelope = Self.envelope(for: card, task: task, destination: destination)
        let body = envelope.markdown { _ in task.message }
        let urgency = WalkthroughDelivery.urgency(envelope.intent)
        let key = "scout:\(card.sessionID):\(card.snippet.id):\(Self.fingerprint(body + destination.key))"
        do {
            if dryRun {
                try body.write(to: task.directory.appendingPathComponent("message.txt"), atomically: true, encoding: .utf8)
                card.state = .sent("\(destination.label) (dry run)")
            } else {
                switch destination {
                case .session(let id, let title, _):
                    try await integrations.hiveClient.send(to: id, body: body, urgency: urgency, idempotencyKey: key)
                    card.state = .sent(title)
                case .newSession(let cwd, let agent):
                    let name = "scout-" + Self.slug(card.title) + "-" + String(card.snippet.id.suffix(4))
                    try await integrations.hiveClient.spawn(name: name, agent: agent, cwd: cwd, title: card.title, prompt: body, idempotencyKey: key)
                    card.state = .sent("new \(agent) session")
                case .clipboard:
                    copy(task, body: body)
                    card.state = .sent("clipboard")
                case .linear:
                    break
                }
            }
        } catch {
            if dryRun || destination == .clipboard {
                card.state = .failed(error.localizedDescription)
            } else {
                copy(task, body: body)
                card.state = .copiedInstead(error.localizedDescription)
            }
        }
        onCardChanged?(card)
    }

    private func composeWithMedia(_ card: SnippetCard) async throws -> ComposedTask {
        if card.attachments.isEmpty, preferences.includeClips {
            let directory = card.sessionDirectory.appendingPathComponent("snippets/\(card.snippet.id)", isDirectory: true)
            if let recorder = card.recorder {
                card.attachments = await SnippetMedia.attachments(for: card.deliverableSnippet, recorder: recorder, into: directory)
            } else if let video = card.sessionVideo {
                card.attachments = await SnippetMedia.attachments(for: card.deliverableSnippet, video: video, displays: card.sessionDisplays, into: directory)
            }
        }
        card.attachments = try await SnippetMedia.optimiseAttachments(for: card, existing: card.attachments, into: card.sessionDirectory.appendingPathComponent("snippets/\(card.snippet.id)"))
        return try compose(card)
    }

    func capture(for card: SnippetCard) async throws -> ScoutEnvelope.Capture {
        let task = try await composeWithMedia(card)
        let envelope = Self.envelope(for: card, task: task, destination: card.destination ?? .clipboard)
        try task.message.write(to: task.directory.appendingPathComponent(WalkthroughBundle.textName), atomically: true, encoding: .utf8)
        var capture = envelope.captures[0]
        capture.id = card.id
        return capture
    }

    func collected(_ card: SnippetCard) {
        card.state = .sent("the basket")
        onCardChanged?(card)
    }

    func compose(_ card: SnippetCard) throws -> ComposedTask {
        try TaskComposer.compose(card.deliverableSnippet, title: card.title, project: card.project, runtimeNotes: card.runtimeNotes, openQuestion: card.optimiseAttachments?.question, sessionDirectory: card.sessionDirectory, extraAttachments: card.attachments)
    }

    func hold(_ card: SnippetCard) {
        card.holdRequested = true
        if case .countdown = card.state { card.state = .held }
    }

    func choose(_ destination: Destination, for card: SnippetCard) {
        guard !card.isLocked else { return }
        card.destination = destination
        card.destinationChosenByUser = true
        if card.state == .needsDestination || card.state == .held {
            card.state = .held
        }
        onCardChanged?(card)
    }

    func withdraw(_ card: SnippetCard) {
        guard !card.state.isFinished else { return }
        card.state = .withdrawn
        cards.removeAll { $0 === card }
        onCardChanged?(card)
    }

    func removeFromStack(_ card: SnippetCard) {
        cards.removeAll { $0 === card }
    }

    func retract(snippetID: String, sessionID: String) -> SnippetCard? {
        guard let card = cards.first(where: { $0.snippet.id == snippetID && $0.sessionID == sessionID }) else { return nil }
        withdraw(card)
        return card
    }

    func dismissDelivered() {
        cards.removeAll { $0.state.isFinished }
    }

    func destinations(for card: SnippetCard) -> [Destination] {
        var options: [Destination] = []
        let matching = sessions.filter { session in
            guard let root = card.project?.rootPath, let cwd = session.cwd else { return false }
            return Self.path(cwd, isInside: root)
        }
        let others = sessions.filter { session in !matching.contains { $0.id == session.id } }
        options += (matching + others).prefix(8).map { .session(id: $0.id, title: $0.displayTitle, agent: $0.agent) }
        if let root = card.project?.rootPath {
            options.append(.newSession(cwd: root, agent: defaultAgent))
        }
        options.append(.clipboard)
        if linear.isConnected {
            let routed = LinearRouting.target(for: card, preferences: linear.preferences)
            let teams = (linear.teams.value ?? []).filter { $0.id != routed?.team.id }.prefix(8)
            options += ([routed].compactMap { $0 } + teams.map { LinearTarget(team: $0, project: nil, reason: .defaultTeam) }).map(Destination.linear)
        }
        if let destination = card.destination, !options.contains(destination) {
            options.insert(destination, at: 0)
        }
        return options
    }

    private func resolve(_ card: SnippetCard) async {
        let snippet = card.snippet
        if card.project == nil {
            card.project = bridge.project(for: snippet)
        }
        if card.project == nil {
            card.project = await resolver.resolve(snippet.primaryContext)
        }
        let refreshed = await refreshSessions()
        if refreshed, !card.destinationChosenByUser, !card.isLocked, case .session(let id, _, _) = card.destination, !sessions.contains(where: { $0.id == id }) {
            card.destination = nil
        }
        if card.destination == nil, !card.destinationChosenByUser, !card.isLocked {
            card.destination = chooseDestination(for: card.project)
        }
    }

    private func suggestTitle(for card: SnippetCard) {
        let original = card.snippet
        let input = card.briefInput
        Task {
            guard let title = await TaskSummarisers.current.title(for: input) else { return }
            guard !card.titleIsCustom, card.snippet == original, !card.isLocked, card.state != .withdrawn else { return }
            card.title = title
        }
    }

    private func countdown(_ card: SnippetCard) async {
        let deadline = Date().addingTimeInterval(autoSendDelay)
        card.state = .countdown(until: deadline)
        try? await Task.sleep(for: .seconds(autoSendDelay))
        guard card.state == .countdown(until: deadline), !card.holdRequested else { return }
        await send(card)
    }

    @discardableResult
    private func refreshSessions() async -> Bool {
        guard integrations.hiveClient.isInstalled, let active = try? await integrations.hiveClient.activeSessions(limit: .max) else { return false }
        sessions = active
        return true
    }

    private func chooseDestination(for project: ProjectReference?) -> Destination? {
        guard integrations.hiveClient.isInstalled else { return .clipboard }
        switch integrations.route {
        case .askEachTime:
            return nil
        case .newSession:
            return project.map { .newSession(cwd: $0.rootPath, agent: defaultAgent) }
        case .matchProject:
            guard let project else { return nil }
            if let best = Self.preferredSession(among: sessions, in: project.rootPath) { return .session(id: best.id, title: best.displayTitle, agent: best.agent) }
            return .newSession(cwd: project.rootPath, agent: defaultAgent)
        }
    }

    static func preferredSession(among sessions: [HiveSession], in root: String) -> HiveSession? {
        func rank(_ session: HiveSession) -> Int {
            session.isWaitingForYou ? 0 : session.isWorking ? 1 : 2
        }
        return sessions
            .filter { session in
                guard let cwd = session.cwd else { return false }
                return path(cwd, isInside: root)
            }
            .sorted { lhs, rhs in
                if rank(lhs) != rank(rhs) { return rank(lhs) < rank(rhs) }
                return (lhs.lastOutputAt ?? .distantPast) > (rhs.lastOutputAt ?? .distantPast)
            }
            .first
    }

    static func path(_ path: String, isInside root: String) -> Bool {
        let path = canonical(path), root = canonical(root)
        return path == root || path.hasPrefix(root + "/")
    }

    private static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func widened(_ snippet: Snippet) -> Snippet {
        guard snippet.range.duration < 1 else { return snippet }
        var widened = snippet
        widened.range = TimeRange(start: max(0, snippet.range.start - 0.5), end: snippet.range.end + 0.5)
        return widened
    }

    nonisolated static func fingerprint(_ text: String) -> String {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return String(hash, radix: 16)
    }

    static func describe(_ event: ScoutingSession.RuntimeEvent) -> String {
        let signal = event.signal
        switch signal.kind {
        case "network":
            return "\(signal.method ?? "GET") \(signal.url ?? "?") failed with \(signal.status.map(String.init) ?? "no response") (\(event.source))"
        case "console":
            return "console.\(signal.level ?? "log"): \(signal.message ?? "")  (\(event.source))"
        default:
            let firstFrame = signal.stack?.split(separator: "\n").first { $0.contains("at ") }.map { " — " + $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return "\(signal.kind): \(signal.message ?? "unknown")\(firstFrame) (\(event.source))"
        }
    }

    private func copy(_ task: ComposedTask, body: String) {
        var composed = task
        composed.markdown = body
        composed.attachments = []
        clipboardBatch?.append(composed)
        let tasks = clipboardBatch ?? [composed]
        let text = tasks.map(\.markdown).joined(separator: "\n\n---\n\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([text as NSString] + tasks.map { $0.directory as NSURL })
    }

    static func envelope(for card: SnippetCard, task: ComposedTask, destination: Destination) -> ScoutEnvelope {
        let snippet = card.deliverableSnippet
        let context = snippet.primaryContext
        let project = card.project ?? context?.project
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        let media = task.attachments.map { attachment -> ScoutEnvelope.Media in
            let kind: ScoutEnvelope.Media.Kind = switch attachment.kind {
            case .video: .clip
            case .image: .image
            case .file: .file
            }
            return ScoutEnvelope.Media(kind: kind, path: attachment.url.path, name: attachment.url.lastPathComponent)
        }
        let capture = ScoutEnvelope.Capture(
            id: snippet.id,
            title: card.title,
            capturedAt: formatter.string(from: card.capturedAt),
            transcript: snippet.transcript.trimmingCharacters(in: .whitespacesAndNewlines),
            context: ScoutEnvelope.Context(
                app: context?.app.name,
                bundleId: context?.app.bundleID,
                url: context?.location,
                windowTitle: context?.windowTitle,
                project: project.map { Walkthrough.Project(root: $0.rootPath, branch: $0.gitBranch) },
                gameState: FileManager.default.fileExists(atPath: task.directory.appendingPathComponent("game-state.json").path) ? task.directory.appendingPathComponent("game-state.json").path : nil
            ),
            media: media,
            bundlePath: task.directory.path
        )
        let reason: ScoutEnvelope.RouteReason = card.destinationChosenByUser ? .user : .standard
        return ScoutEnvelope(intent: ScoutEnvelope.intent(for: [capture], requested: .polish), routeReason: reason, destination: ScoutEnvelope.Destination(kind: destination.kind, id: destination.key, title: destination.label), captures: [capture])
    }

    private static func slug(_ text: String) -> String {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(4)
        return words.isEmpty ? "task" : words.joined(separator: "-")
    }
}
