import Foundation

public struct ScoutEnvelope: Codable, Hashable, Sendable {
    public static let schemaName = "scout.envelope/1"

    public enum Intent: String, Codable, Hashable, Sendable {
        case polish
        case immediate
    }

    public enum RouteReason: String, Codable, Hashable, Sendable {
        case user
        case suggestion
        case standard = "default"
        case proof
    }

    public struct Destination: Codable, Hashable, Sendable {
        public var kind: String
        public var id: String
        public var title: String

        public init(kind: String, id: String, title: String) {
            self.kind = kind
            self.id = id
            self.title = title
        }
    }

    public struct Context: Codable, Hashable, Sendable {
        public var app: String?
        public var bundleId: String?
        public var url: String?
        public var windowTitle: String?
        public var project: Walkthrough.Project?
        public var gameState: String?

        public init(app: String? = nil, bundleId: String? = nil, url: String? = nil, windowTitle: String? = nil, project: Walkthrough.Project? = nil, gameState: String? = nil) {
            self.app = app
            self.bundleId = bundleId
            self.url = url
            self.windowTitle = windowTitle
            self.project = project
            self.gameState = gameState
        }
    }

    public struct Media: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Hashable, Sendable {
            case walkthrough
            case text
            case frame
            case image
            case clip
            case file
        }

        public var kind: Kind
        public var path: String
        public var t: Int?
        public var mime: String?
        public var name: String?

        public init(kind: Kind, path: String, t: Int? = nil, mime: String? = nil, name: String? = nil) {
            self.kind = kind
            self.path = path
            self.t = t
            self.mime = mime
            self.name = name
        }
    }

    public struct Capture: Codable, Hashable, Sendable {
        public enum Kind: String, Codable, Hashable, Sendable {
            case walkthrough
            case written
        }

        public static let typedEngine = "typed"

        public var id: String
        public var kind: Kind
        public var title: String?
        public var capturedAt: String
        public var transcript: String
        public var typed: String?
        public var context: Context
        public var media: [Media]
        public var bundlePath: String?

        public init(id: String, kind: Kind = .walkthrough, title: String?, capturedAt: String, transcript: String = "", typed: String? = nil, context: Context, media: [Media], bundlePath: String?) {
            self.id = id
            self.kind = kind
            self.title = title
            self.capturedAt = capturedAt
            self.transcript = transcript
            self.typed = typed
            self.context = context
            self.media = media
            self.bundlePath = bundlePath
        }

        public static func written(id: String, capturedAt: String, typed: String, images: [URL], attachments: [Media] = [], context: Context, folder: URL? = nil) -> Capture {
            Capture(id: id, kind: .written, title: nil, capturedAt: capturedAt, typed: typed, context: context, media: images.map { Media(kind: .image, path: $0.path, mime: "image/png", name: $0.lastPathComponent) } + attachments, bundlePath: folder?.path)
        }

        public var words: String {
            [typed, transcript].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        }

        public init(walkthrough: Walkthrough, bundle: URL) {
            let apps = walkthrough.context?.apps ?? []
            let main = apps.last { $0.url != nil } ?? apps.last
            let manager = FileManager.default
            let game = bundle.appendingPathComponent("game-state.json")
            var media = [
                Media(kind: .walkthrough, path: bundle.appendingPathComponent(WalkthroughBundle.entryName).path),
                Media(kind: .text, path: bundle.appendingPathComponent(WalkthroughBundle.textName).path),
            ]
            media += walkthrough.frames.map { Media(kind: .frame, path: bundle.appendingPathComponent($0.file).path, t: $0.t) }
            if let clip = walkthrough.clip {
                media.append(Media(kind: .clip, path: bundle.appendingPathComponent(clip.file).path, mime: "video/mp4"))
            }
            for name in ["game-state.json", "save.json", "canvas.json"] where manager.fileExists(atPath: bundle.appendingPathComponent(name).path) {
                media.append(Media(kind: .file, path: bundle.appendingPathComponent(name).path, mime: "application/json", name: name))
            }
            let attachments = bundle.appendingPathComponent("attachments", isDirectory: true)
            for name in ((try? manager.contentsOfDirectory(atPath: attachments.path)) ?? []).sorted() where !name.hasPrefix(".") {
                media.append(Media(kind: .file, path: attachments.appendingPathComponent(name).path, mime: name.hasSuffix(".json") ? "application/json" : nil, name: name))
            }
            let drawn = walkthrough.asks.engine == "canvas"
            let words = drawn ? walkthrough.drawings.compactMap(\.text).filter { !$0.isEmpty }.joined(separator: "\n") : walkthrough.transcript.segments.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            let typed = drawn || walkthrough.transcript.engine == Self.typedEngine
            self.init(
                id: walkthrough.id,
                kind: typed ? .written : .walkthrough,
                title: walkthrough.title,
                capturedAt: walkthrough.createdAt,
                transcript: typed ? "" : words,
                typed: typed ? words : nil,
                context: Context(
                    app: main?.name,
                    bundleId: main?.bundleId,
                    url: main?.url,
                    windowTitle: main?.windowTitle,
                    project: walkthrough.context?.project,
                    gameState: manager.fileExists(atPath: game.path) ? game.path : nil
                ),
                media: media,
                bundlePath: bundle.path
            )
        }
    }

    public var schema = ScoutEnvelope.schemaName
    public var intent: Intent
    public var batchId: String?
    public var routeReason: RouteReason
    public var destination: Destination?
    public var instructions: String
    public var captures: [Capture]

    public init(intent: Intent, batchId: String? = nil, routeReason: RouteReason, destination: Destination?, captures: [Capture]) {
        self.intent = intent
        self.batchId = batchId
        self.routeReason = routeReason
        self.destination = destination
        self.instructions = Self.instructions(for: intent)
        self.captures = captures
    }

    private enum CodingKeys: String, CodingKey {
        case schema, intent, batchId, routeReason, destination, instructions, captures
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schema, forKey: .schema)
        try container.encode(intent, forKey: .intent)
        try container.encode(batchId, forKey: .batchId)
        try container.encode(routeReason, forKey: .routeReason)
        try container.encode(destination, forKey: .destination)
        try container.encode(instructions, forKey: .instructions)
        try container.encode(captures, forKey: .captures)
    }

    public static func instructions(for intent: Intent) -> String {
        switch intent {
        case .polish:
            "Polish drop: fire-and-forget feedback. Act on it yourself and make the taste call. Don't reply or ask questions unless you're truly blocked. Then sweep the surrounding surface and fix the same kind of flaw wherever it shows up."
        case .immediate:
            "Immediate: interrupt what you're doing and fix this now, then report back."
        }
    }

    public static func intent(for captures: [Capture], requested: Intent) -> Intent {
        requested == .immediate || captures.contains { saysFixNow($0.words) } ? .immediate : .polish
    }

    public static func saysFixNow(_ transcript: String) -> Bool {
        let words = transcript.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard words.count >= 2 else { return false }
        return Array(words.prefix(2)) == ["fix", "now"] || Array(words.suffix(2)) == ["fix", "now"]
    }

    public var header: String {
        let label = intent == .polish ? "polish drop" : "immediate"
        let apps = captures.compactMap(\.context.app).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        var parts = ["Scout", label]
        if captures.count > 1 { parts.append("\(captures.count) captures") }
        if let app = apps.first { parts.append(apps.count > 1 ? "\(app) +\(apps.count - 1)" : app) }
        if let at = captures.first?.capturedAt { parts.append(at) }
        return parts.joined(separator: " · ")
    }

    public var note: String {
        header + "\n\n" + instructions
    }

    public func markdown(body: (Capture) -> String) -> String {
        let bodies = captures.map { body($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        return note + "\n\n" + bodies.joined(separator: "\n\n---\n\n") + "\n"
    }

    public func markdown() -> String {
        markdown { capture in
            if let folder = capture.bundlePath,
               let text = try? String(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent(WalkthroughBundle.textName), encoding: .utf8) {
                return text
            }
            let attached = capture.media.map { "[Attached \($0.name ?? $0.kind.rawValue): \($0.path)]" }
            return ([capture.words] + attached).filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    public var json: JSONValue {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self), let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .null }
        return value
    }
}
