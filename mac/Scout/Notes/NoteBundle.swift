import Foundation
import ScoutCore

nonisolated enum NoteBundle {
    static let engine = NoteText.engine
    static let emptyNote = "(No note. See the marked image.)"

    @concurrent
    static func write(_ draft: NoteDraft, root: URL = WalkthroughBundle.defaultRoot()) async throws -> (URL, Walkthrough) {
        let id = WalkthroughBundle.newID()
        let bundle = WalkthroughBundle(id: id, root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try bundle.prepare()
        do {
            let walkthrough = try build(draft, id: id, bundle: bundle)
            let directory = try bundle.finish(walkthrough)
            return (directory, walkthrough)
        } catch {
            bundle.discard()
            throw error
        }
    }

    @concurrent
    static func reuse(_ id: String?, root: URL = WalkthroughBundle.defaultRoot()) async -> (URL, Walkthrough)? {
        guard let id else { return nil }
        let directory = WalkthroughBundle(id: id, root: root).directory
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(WalkthroughBundle.entryName)),
              let walkthrough = try? JSONDecoder().decode(Walkthrough.self, from: data)
        else { return nil }
        return (directory, walkthrough)
    }

    static func build(_ draft: NoteDraft, id: String, bundle: WalkthroughBundle) throws -> Walkthrough {
        let manager = FileManager.default
        let start = draft.captures.map(\.capturedAt).min().map { min($0, draft.createdAt) } ?? draft.createdAt
        func t(_ date: Date) -> Int { max(0, Int((date.timeIntervalSince(start) * 1000).rounded())) }
        var frames: [Walkthrough.Frame] = []
        var pointers: [Walkthrough.Pointer] = []
        var apps: [Walkthrough.AppMoment] = []
        for (index, capture) in draft.captures.enumerated() {
            let number = index + 1
            let frameID = "f\(number)"
            let source = NoteStore.file(capture.file, in: draft.id)
            let ext = source.pathExtension.isEmpty ? "png" : source.pathExtension
            let file = "frames/\(frameID).\(ext)"
            try manager.copyItem(at: source, to: bundle.url(for: file))
            let bbox = capture.crop ?? capture.mark ?? Walkthrough.Box(x: 0, y: 0, w: 0, h: 0)
            let pointerID = "p\(number)"
            let pointed = capture.kind == .element || capture.stack != nil || capture.place?.proofID != nil
            frames.append(Walkthrough.Frame(id: frameID, file: file, thumb: nil, t: t(capture.capturedAt), bbox: bbox, scale: capture.scale, reason: capture.kind == .window ? .scope : .pin, pointers: pointed ? [pointerID] : nil))
            if let windowFile = capture.windowFile {
                let windowSource = NoteStore.file(windowFile, in: draft.id)
                let windowFrame = "f\(number)w"
                let path = "frames/\(windowFrame).png"
                if (try? manager.copyItem(at: windowSource, to: bundle.url(for: path))) != nil {
                    frames.append(Walkthrough.Frame(id: windowFrame, file: path, thumb: nil, t: t(capture.capturedAt), bbox: capture.windowBox ?? bbox, scale: capture.windowScale ?? capture.scale, reason: .scope))
                }
            }
            for attachment in capture.attachments {
                try? manager.createDirectory(at: bundle.url(for: "attachments"), withIntermediateDirectories: true)
                try? manager.copyItem(at: NoteStore.file(attachment, in: draft.id), to: bundle.url(for: "attachments/\(attachment)"))
            }
            if pointed {
                let mark = capture.mark ?? bbox
                pointers.append(Walkthrough.Pointer(
                    id: pointerID,
                    t: t(capture.capturedAt),
                    via: .pin,
                    at: Walkthrough.Spot(x: mark.x + mark.w / 2, y: mark.y + mark.h / 2),
                    frame: frameID,
                    source: capture.stack == nil ? (capture.kind == .element ? .ax : .none) : .apiary,
                    label: capture.label,
                    stack: stack(for: capture),
                    ax: capture.kind == .element ? Walkthrough.AXElement(role: capture.role, title: capture.label, app: capture.place?.app, bounds: capture.mark) : nil,
                    url: capture.place?.url
                ))
            }
            for (offset, target) in (capture.targets ?? []).enumerated() {
                pointers.append(pointer(for: target, id: "\(pointerID)t\(offset + 1)", t: t(capture.capturedAt), frame: frameID, url: capture.place?.url))
            }
            if let place = capture.place {
                apps.append(Walkthrough.AppMoment(t: t(capture.capturedAt), bundleId: place.bundleID, name: place.app, windowTitle: place.windowTitle, url: place.url))
            }
        }
        if apps.isEmpty, let place = draft.place {
            apps.append(Walkthrough.AppMoment(t: 0, bundleId: place.bundleID, name: place.app, windowTitle: place.windowTitle, url: place.url))
        }
        let text = draft.trimmed
        let end = t(Date())
        let segments = text.isEmpty ? [] : [Walkthrough.Segment(id: "s1", start: 0, end: end, text: text, pointers: pointers.isEmpty ? nil : pointers.map(\.id))]
        let ask = Walkthrough.Ask(
            id: "a1",
            text: text.isEmpty ? emptyNote : text,
            segments: segments.isEmpty ? nil : ["s1"],
            pointers: pointers.isEmpty ? nil : pointers.map(\.id),
            frame: frames.first?.id,
            frames: frames.isEmpty ? nil : frames.map(\.id)
        )
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init)
        let title = firstLine.map { WalkthroughText.truncated($0, to: 80) } ?? draft.captures.first.map { "Note on \($0.title)" } ?? "Note"
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return Walkthrough(
            id: id,
            createdAt: formatter.string(from: start),
            duration: end,
            title: title,
            status: .ready,
            recorder: Walkthrough.Recorder(version: version, platform: "macos", osVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"),
            capture: Walkthrough.Capture(permissions: Walkthrough.Permissions(screen: draft.captures.contains { $0.kind != .pasted && $0.kind != .canvas } ? .granted : nil)),
            context: apps.isEmpty ? nil : Walkthrough.Context(apps: apps),
            transcript: Walkthrough.Transcript(status: .ready, engine: engine, segments: segments),
            frames: frames,
            pointers: pointers,
            drawings: [],
            asks: Walkthrough.Asks(status: .ready, engine: engine, items: [ask]),
            clip: nil,
            events: nil
        )
    }

    static func pointer(for target: Target, id: String, t: Int, frame: String, url: String?) -> Walkthrough.Pointer {
        let rect = target.frame
        let source: Walkthrough.PointerSource = switch target.provider {
        case .accessibility: .ax
        case .web, .native: .sdk
        case .region: .none
        }
        let sdk = target.component != nil || target.selector != nil || target.source != nil ? Walkthrough.SDKElement(component: target.component, source: target.source?.description, selector: target.selector) : nil
        return Walkthrough.Pointer(
            id: id,
            t: t,
            via: .pin,
            at: Walkthrough.Spot(x: rect.map { $0.x + $0.width / 2 } ?? 0, y: rect.map { $0.y + $0.height / 2 } ?? 0),
            frame: frame,
            source: source,
            label: target.displayName,
            ax: Walkthrough.AXElement(role: target.role, title: target.label, bounds: rect.map(Walkthrough.Box.init)),
            sdk: sdk,
            url: url
        )
    }

    static func stack(for capture: NoteCapture) -> [JSONValue]? {
        var levels = capture.stack ?? []
        guard let place = capture.place else { return levels.isEmpty ? nil : levels }
        let known = Set(levels.compactMap { level -> String? in
            guard case .object(let fields) = level, case .string("entity")? = fields["level"], case .string(let kind)? = fields["kind"] else { return nil }
            return kind
        })
        var prefix: [JSONValue] = []
        if let project = place.projectID ?? place.projectTitle, !known.contains("project") {
            var fields: [String: JSONValue] = ["level": .string("entity"), "kind": .string("project"), "id": .string(place.projectID ?? project)]
            if let title = place.projectTitle { fields["title"] = .string(title) }
            prefix.append(.object(fields))
        }
        if let proof = place.proofID ?? place.proofTitle, place.proofID != nil, !known.contains("proof") {
            var fields: [String: JSONValue] = ["level": .string("entity"), "kind": .string("proof"), "id": .string(proof)]
            if let title = place.proofTitle { fields["title"] = .string(title) }
            prefix.append(.object(fields))
        }
        levels = prefix + levels
        return levels.isEmpty ? nil : levels
    }
}
