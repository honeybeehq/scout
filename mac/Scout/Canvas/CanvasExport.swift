import AppKit
import ScoutCore
import ScreenCaptureKit
import UniformTypeIdentifiers

nonisolated enum CanvasExport {
    struct Output: @unchecked Sendable {
        let directory: URL
        let walkthrough: Walkthrough
        let images: [URL]
    }

    struct Shot: @unchecked Sendable {
        let region: CGRect
        let scale: CGFloat
        let display: String?
        let image: CGImage?
        let background: NSColor?
        var expectsScreen = false

        var captureFailed: Bool { expectsScreen && image == nil }
    }

    static let documentName = "canvas.json"
    nonisolated(unsafe) static var backdrop: ((CGRect, CGFloat) -> CGImage?)?

    @MainActor
    static func screenShots(for items: [CanvasItem]) async -> [Shot] {
        let screens = NSScreen.screens
        let primaryHeight = screens.first?.frame.height ?? 0
        let globals = screens.map { screen -> (NSScreen, CGRect) in
            (screen, CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY, width: screen.frame.width, height: screen.frame.height))
        }
        let inked = globals.filter { _, rect in items.contains { $0.bounds.intersects(rect) } }
        let stranded = items.filter { item in !globals.contains { item.bounds.intersects($0.1) } }
        if inked.isEmpty, !items.isEmpty {
            return drawingOnly(for: items)
        }
        let pointer = CGEvent(source: nil)?.location ?? .zero
        let chosen = inked.isEmpty ? Array(globals.filter { $0.1.contains(pointer) }.prefix(1)) + (globals.contains { $0.1.contains(pointer) } ? [] : Array(globals.prefix(1))) : inked
        let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var shots: [Shot] = []
        for (screen, rect) in chosen {
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
            let scale = screen.backingScaleFactor
            var image: CGImage? = backdrop?(rect, scale)
            if image == nil, let content, let display = content.displays.first(where: { $0.displayID == id }) {
                let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
                let configuration = SCStreamConfiguration()
                configuration.width = Int(rect.width * scale)
                configuration.height = Int(rect.height * scale)
                configuration.showsCursor = false
                configuration.captureResolution = .best
                image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            }
            if image == nil { NSLog("[scout-canvas] couldn't capture display %u", id) }
            shots.append(Shot(region: rect, scale: scale, display: String(id), image: image, background: image == nil ? NSColor(white: 0.96, alpha: 1) : nil, expectsScreen: true))
        }
        return shots + (stranded.isEmpty ? [] : drawingOnly(for: stranded))
    }

    static func drawingOnly(for items: [CanvasItem]) -> [Shot] {
        let union = items.reduce(CGRect.null) { $0.union($1.bounds) }
        let region = (union.isNull ? CGRect(x: 0, y: 0, width: 800, height: 500) : union).insetBy(dx: -60, dy: -60).integral
        return [Shot(region: region, scale: 2, display: nil, image: nil, background: NSColor(white: 0.96, alpha: 1))]
    }

    static func boardShot(for items: [CanvasItem], dark: Bool) -> Shot {
        let union = items.reduce(CGRect.null) { $0.union($1.bounds) }
        let content = union.isNull ? CGRect(x: 0, y: 0, width: 800, height: 500) : union
        let margin = max(48, min(content.width, content.height) * 0.08)
        var region = content.insetBy(dx: -margin, dy: -margin)
        if region.width < 640 { region = region.insetBy(dx: -(640 - region.width) / 2, dy: 0) }
        if region.height < 400 { region = region.insetBy(dx: 0, dy: -(400 - region.height) / 2) }
        let scale: CGFloat = min(2, 4096 / max(region.width, region.height))
        let background = dark ? NSColor(hex: "#0A0A0C") : NSColor(hex: "#F6F6F4")
        return Shot(region: region.integral, scale: scale, display: nil, image: nil, background: background)
    }

    static func write(_ document: CanvasDocument, shots: [Shot], root: URL = WalkthroughBundle.defaultRoot()) throws -> Output {
        let id = WalkthroughBundle.newID()
        let bundle = WalkthroughBundle(id: id, root: root)
        try bundle.prepare()
        let items = document.items
        let context = document.context
        var frames: [Walkthrough.Frame] = []
        var images: [String] = []
        var crops: [Walkthrough.Frame] = []
        for (index, shot) in shots.enumerated() {
            guard let image = CanvasRenderer.image(of: items, over: shot.image, region: shot.region, scale: shot.scale, background: shot.background) else { continue }
            let name = "frames/canvas-\(index + 1).png"
            try png(image).write(to: bundle.url(for: name))
            images.append(name)
            frames.append(Walkthrough.Frame(id: "f\(frames.count + crops.count + 1)", file: name, thumb: nil, t: 0, bbox: Walkthrough.Box(Rect(shot.region)), scale: Double(shot.scale), display: shot.display, reason: .stroke))
            guard document.kind == .screen else { continue }
            let inked = items.filter { $0.bounds.intersects(shot.region) }.reduce(CGRect.null) { $0.union($1.bounds) }
            guard !inked.isNull else { continue }
            let pad = max(80, max(inked.width, inked.height) * 0.25)
            var crop = inked.insetBy(dx: -pad, dy: -pad).intersection(shot.region)
            if crop.width < 720 { crop = crop.insetBy(dx: -(720 - crop.width) / 2, dy: 0).intersection(shot.region) }
            if crop.height < 450 { crop = crop.insetBy(dx: 0, dy: -(450 - crop.height) / 2).intersection(shot.region) }
            crop = crop.integral
            guard crop.width * crop.height < shot.region.width * shot.region.height * 0.55,
                  let base = shot.image,
                  let piece = base.cropping(to: CGRect(x: (crop.minX - shot.region.minX) * shot.scale, y: (crop.minY - shot.region.minY) * shot.scale, width: crop.width * shot.scale, height: crop.height * shot.scale)),
                  let detail = CanvasRenderer.image(of: items, over: piece, region: crop, scale: shot.scale)
            else { continue }
            let cropName = "frames/canvas-\(index + 1)-detail.png"
            try png(detail).write(to: bundle.url(for: cropName))
            images.append(cropName)
            crops.append(Walkthrough.Frame(id: "f\(frames.count + crops.count + 1)", file: cropName, thumb: nil, t: 0, bbox: Walkthrough.Box(Rect(crop)), scale: Double(shot.scale), display: shot.display, reason: .stroke))
        }
        frames = crops + frames
        func frameID(for rect: CGRect) -> String? {
            frames.first { $0.bbox.rect.contains(rect) }?.id ?? frames.first { $0.bbox.rect.intersects(rect) }?.id
        }

        var pointers: [Walkthrough.Pointer] = []
        var drawings: [Walkthrough.Drawing] = []
        for (index, item) in items.enumerated() {
            var near: String?
            if let target = item.target, document.kind == .screen {
                let anchor: CGPoint = switch item.tool {
                case .arrow: item.end
                default: target.frame.map { CGPoint(x: $0.x + $0.width / 2, y: $0.y + $0.height / 2) } ?? item.start
                }
                if let existing = pointers.first(where: { $0.label == target.displayName && $0.ax?.bounds == target.frame.map(Walkthrough.Box.init) }) {
                    near = existing.id
                } else {
                    var pointer = WalkthroughBuilder.pointer(id: "p\(pointers.count + 1)", t: 0, via: .pin, at: Point(x: anchor.x, y: anchor.y), target: target, context: context)
                    pointer.frame = frameID(for: item.bounds)
                    pointers.append(pointer)
                    near = pointer.id
                }
            }
            let bbox = item.bounds
            drawings.append(Walkthrough.Drawing(
                id: "d\(index + 1)",
                t: 0,
                end: 0,
                points: item.points.map { Walkthrough.StrokePoint(x: ($0.x * 10).rounded() / 10, y: ($0.y * 10).rounded() / 10, t: 0) },
                bbox: Walkthrough.Box(Rect(bbox)),
                color: item.ink,
                width: item.width,
                shape: shape(of: item.tool),
                near: near,
                frame: frameID(for: bbox),
                text: item.text
            ))
        }
        for i in frames.indices {
            let rect = frames[i].bbox.rect
            let inside = drawings.filter { rect.intersects($0.bbox.rect) }.map(\.id)
            frames[i].drawings = inside.isEmpty ? nil : inside
            let pointed = pointers.filter { rect.contains(CGPoint(x: $0.at.x, y: $0.at.y)) }.map(\.id)
            frames[i].pointers = pointed.isEmpty ? nil : pointed
        }

        let labels = items.enumerated().filter { $0.element.tool == .text && !($0.element.text ?? "").isEmpty }
        let title = labels.first.flatMap { $0.element.text.map { String($0.prefix(80)) } } ?? (document.kind == .board ? "Sketch" : "Annotated screenshot\(context.map { " of \($0.app.name)" } ?? "")")
        var asks: [Walkthrough.Ask] = []
        if document.kind == .screen, !labels.isEmpty {
            for (index, label) in labels {
                let frame = label.bounds.insetBy(dx: -90, dy: -90)
                var linked = [index]
                linked += items.indices.filter { i in items[i].tool == .arrow && frame.contains(items[i].start) }
                let tips = linked.compactMap { items[$0].tool == .arrow ? items[$0].end : nil }
                linked += items.indices.filter { i in [.box, .ellipse, .highlighter].contains(items[i].tool) && (items[i].bounds.intersects(label.bounds) || tips.contains { items[i].bounds.insetBy(dx: -12, dy: -12).contains($0) }) }
                let drawn = Array(Set(linked)).sorted().map { drawings[$0] }
                let pointed = Array(Set(drawn.compactMap(\.near))).sorted()
                let frameID = drawn.compactMap(\.frame).first ?? frames.first?.id
                asks.append(Walkthrough.Ask(id: "a\(asks.count + 1)", text: label.text ?? "", pointers: pointed.isEmpty ? nil : pointed, drawings: drawn.map(\.id), frame: frameID, frames: frames.count > 1 ? frames.map(\.id) : nil))
            }
            let covered = Set(asks.flatMap { $0.drawings ?? [] })
            let rest = drawings.filter { !covered.contains($0.id) }
            if !rest.isEmpty {
                let named = rest.compactMap { drawing in drawing.near.flatMap { id in pointers.first { $0.id == id }?.label } }
                let text = named.isEmpty ? "Also marked on the screenshot." : "Also marked: " + Array(NSOrderedSet(array: named)).compactMap { $0 as? String }.joined(separator: ", ") + "."
                let pointed = Array(Set(rest.compactMap(\.near))).sorted()
                asks.append(Walkthrough.Ask(id: "a\(asks.count + 1)", text: text, pointers: pointed.isEmpty ? nil : pointed, drawings: rest.map(\.id), frame: frames.first?.id))
            }
        } else {
            let text = document.kind == .board ? "See the attached sketch." : "See the annotated screenshot."
            asks.append(Walkthrough.Ask(id: "a1", text: text, pointers: pointers.isEmpty ? nil : pointers.map(\.id), drawings: drawings.isEmpty ? nil : drawings.map(\.id), frame: frames.first?.id, frames: frames.count > 1 ? frames.map(\.id) : nil))
        }
        let apps = context.map { [Walkthrough.AppMoment(t: 0, bundleId: $0.app.bundleID, name: $0.app.name, windowTitle: $0.windowTitle, url: $0.location)] } ?? []
        let displays = shots.compactMap { shot in shot.display.map { Walkthrough.Display(id: $0, bounds: Walkthrough.Box(Rect(shot.region)), scale: Double(shot.scale)) } }
        let walkthrough = Walkthrough(
            id: id,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            duration: 0,
            title: title,
            status: .ready,
            recorder: recorder,
            capture: Walkthrough.Capture(permissions: Walkthrough.Permissions(screen: shots.contains { $0.image != nil } ? .granted : nil, accessibility: AXIsProcessTrusted() ? .granted : .denied), displays: displays.isEmpty ? nil : displays),
            context: apps.isEmpty ? nil : Walkthrough.Context(apps: apps, project: context?.project.map { Walkthrough.Project(root: $0.rootPath, branch: $0.gitBranch) }),
            transcript: Walkthrough.Transcript(status: .unavailable, segments: []),
            frames: frames,
            pointers: pointers,
            drawings: drawings,
            asks: Walkthrough.Asks(status: .ready, engine: "canvas", items: asks),
            clip: nil,
            events: nil
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        var vectors = document
        vectors.stashed = nil
        try encoder.encode(vectors).write(to: bundle.url(for: documentName))
        let directory = try bundle.finish(walkthrough)
        return Output(directory: directory, walkthrough: walkthrough, images: images.map { directory.appendingPathComponent($0) })
    }

    static func shape(of tool: CanvasTool) -> Walkthrough.Shape {
        switch tool {
        case .arrow: .arrow
        case .box: .box
        case .ellipse: .ellipse
        case .highlighter: .highlight
        case .text: .label
        default: .free
        }
    }

    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }

    private static var recorder: Walkthrough.Recorder {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return Walkthrough.Recorder(version: version, platform: "macos", osVersion: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
    }
}

nonisolated extension Walkthrough.Box {
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}
