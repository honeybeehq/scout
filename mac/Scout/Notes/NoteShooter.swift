import AppKit
@preconcurrency import ScreenCaptureKit
import ScoutCore
import UniformTypeIdentifiers

nonisolated struct NoteImage: @unchecked Sendable {
    let image: CGImage
}

nonisolated struct NoteWindow: Sendable, Equatable {
    var id: CGWindowID
    var frame: CGRect
    var pid: pid_t
    var owner: String?
    var title: String?
}

nonisolated struct NoteShot: Sendable {
    var crop: NoteImage
    var cropRect: CGRect
    var window: NoteImage?
    var scale: Double
    var windowRect: CGRect? = nil
    var windowScale: Double? = nil
}

enum NoteShotError: LocalizedError {
    case noPermission
    case offScreen
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noPermission: "Scout needs Screen Recording to capture the screen."
        case .offScreen: "That area isn't on a screen Scout can capture."
        case .failed(let message): "The capture failed: \(message)"
        }
    }
}

nonisolated enum NoteShooter {
    static let padding: CGFloat = 40
    static let ownPID = ProcessInfo.processInfo.processIdentifier

    static var canCapture: Bool { CGPreflightScreenCaptureAccess() }

    static func window(at point: CGPoint) -> NoteWindow? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in windows {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  (info[kCGWindowLayer as String] as? Int ?? 0) == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds),
                  rect.width > 40, rect.height > 40, rect.contains(point)
            else { continue }
            return NoteWindow(id: number, frame: rect, pid: pid, owner: info[kCGWindowOwnerName as String] as? String, title: info[kCGWindowName as String] as? String)
        }
        return nil
    }

    static let systemOverlayOwners: Set<String> = ["Window Server", "Notification Center", "NotificationCenter"]

    private static func overlay(_ info: [String: Any], rect: CGRect) -> Bool {
        guard let owner = info[kCGWindowOwnerName as String] as? String, systemOverlayOwners.contains(owner) else { return false }
        var count: UInt32 = 0
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &displays, &count) == .success else { return false }
        return displays.prefix(Int(count)).contains { display in
            let bounds = CGDisplayBounds(display)
            return abs(rect.minX - bounds.minX) < 2 && abs(rect.minY - bounds.minY) < 2 && abs(rect.width - bounds.width) < 2 && abs(rect.height - bounds.height) < 2
        }
    }

    private static func topmost(at point: CGPoint, maxLayer: Int) -> (pid: pid_t, id: CGWindowID)? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for info in windows {
            guard let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  (info[kCGWindowLayer as String] as? Int ?? 0) < maxLayer,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.contains(point),
                  !overlay(info, rect: rect),
                  let id = info[kCGWindowNumber as String] as? CGWindowID
            else { continue }
            return (pid, id)
        }
        return nil
    }

    static func topWindowID(at point: CGPoint) -> CGWindowID? {
        topmost(at: point, maxLayer: 1000)?.id
    }

    static func captureWindow(at point: CGPoint) -> NoteWindow? {
        guard let window = window(at: point), topWindowID(at: point) == window.id else { return nil }
        return window
    }

    static func ownerPID(at point: CGPoint) -> pid_t? {
        topmost(at: point, maxLayer: 25)?.pid
    }

    static func place(of window: NoteWindow?, fallback: pid_t?) -> NotePlace {
        let pid = window?.pid ?? fallback
        let running = pid.flatMap { NSRunningApplication(processIdentifier: $0) }
        var place = NotePlace(app: running?.localizedName ?? window?.owner, bundleID: running?.bundleIdentifier, windowTitle: window?.title)
        guard let pid else { return place }
        let application = AXElement.application(pid)
        let focused = application.child(kAXFocusedWindowAttribute)
        let axWindow = window.flatMap { target in
            application.attribute(kAXWindowsAttribute, as: [AXUIElement].self)?.lazy.map { AXElement(element: $0) }.first { element in
                guard let frame = element.frame else { return false }
                return abs(frame.minX - target.frame.minX) < 2 && abs(frame.minY - target.frame.minY) < 2 && abs(frame.width - target.frame.width) < 2
            }
        } ?? focused
        if let title = axWindow?.title, !title.isEmpty { place.windowTitle = title }
        if let webArea = axWindow?.firstDescendant(maxDepth: 14, where: { $0.role == "AXWebArea" }),
           let url: URL = webArea.attribute("AXURL") {
            place.url = ContextTracker.displayLocation(url)
        }
        if place.isApiary { readApiaryTitle(into: &place) }
        if let url = place.url, let id = apiaryLink(url, kind: "proof") { place.proofID = id }
        return place
    }

    static func readApiaryTitle(into place: inout NotePlace) {
        guard let title = place.windowTitle else { return }
        let parts = title.components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.first?.lowercased().hasPrefix("apiary") == true, parts.count >= 2 else { return }
        place.workspace = parts[1]
        if parts.count >= 3 { place.product = parts[2] }
    }

    static func apiaryLink(_ text: String, kind: String) -> String? {
        guard let range = text.range(of: "apiary://\(kind)/") else { return nil }
        let id = text[range.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return id.isEmpty ? nil : String(id)
    }

    static func apply(stack: [JSONValue], to place: inout NotePlace) {
        for level in stack {
            guard case .object(let fields) = level else { continue }
            func text(_ key: String) -> String? {
                if case .string(let value)? = fields[key], !value.isEmpty { return value }
                return nil
            }
            for key in ["proofId", "proof", "dataProofCard", "dataProofPanel", "dataProofLink"] {
                if let value = text(key) { place.proofID = String(value.split(separator: "/").first ?? Substring(value)) }
            }
            if let value = text("projectId") { place.projectID = value }
            if let value = text("projectTitle") ?? text("projectName") { place.projectTitle = value }
            if let value = text("proofTitle") { place.proofTitle = value }
            if text("level") == "entity" {
                switch text("kind") {
                case "proof":
                    place.proofID = text("id") ?? place.proofID
                    place.proofTitle = text("title") ?? place.proofTitle
                case "project":
                    place.projectID = text("id") ?? place.projectID
                    place.projectTitle = text("title") ?? place.projectTitle
                default:
                    break
                }
            }
            if let url = text("url") ?? text("href"), let id = apiaryLink(url, kind: "proof") { place.proofID = id }
        }
    }

    static func shareable() async throws -> SCShareableContent {
        guard canCapture else { throw NoteShotError.noPermission }
        return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    }

    static func capture(mark: CGRect, window: NoteWindow?, includeWindow: Bool, content: SCShareableContent?) async throws -> NoteShot {
        let content = if let content { content } else { try await shareable() }
        guard let display = content.displays.max(by: { $0.frame.intersection(mark).area < $1.frame.intersection(mark).area }), display.frame.intersects(mark) else { throw NoteShotError.offScreen }
        var bounds = display.frame
        if let window, window.frame.intersects(mark) { bounds = bounds.intersection(window.frame.union(mark)) }
        let cropRect = mark.insetBy(dx: -padding, dy: -padding).intersection(bounds).integral
        guard cropRect.width >= 2, cropRect.height >= 2 else { throw NoteShotError.offScreen }
        let own = content.applications.filter { $0.processID == ownPID }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let scale = Double(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.sourceRect = cropRect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        config.width = Int((cropRect.width * scale).rounded())
        config.height = Int((cropRect.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        let raw: CGImage
        do {
            raw = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw NoteShotError.failed(error.localizedDescription)
        }
        let marked = outline(raw, mark: mark, in: cropRect, scale: scale) ?? raw
        var windowImage: (NoteImage, Double)?
        if includeWindow, let window, let scWindow = content.windows.first(where: { $0.windowID == window.id }) {
            windowImage = try? await capture(scWindow)
        }
        return NoteShot(crop: NoteImage(image: marked), cropRect: cropRect, window: windowImage?.0, scale: scale, windowRect: windowImage == nil ? nil : window?.frame, windowScale: windowImage?.1)
    }

    static func capture(window: NoteWindow, content: SCShareableContent?) async throws -> NoteShot {
        let content = if let content { content } else { try await shareable() }
        guard let scWindow = content.windows.first(where: { $0.windowID == window.id }) else { throw NoteShotError.offScreen }
        let (image, scale) = try await capture(scWindow)
        return NoteShot(crop: image, cropRect: window.frame, window: nil, scale: scale)
    }

    private static func capture(_ window: SCWindow) async throws -> (NoteImage, Double) {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = Double(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = Int((filter.contentRect.width * scale).rounded())
        config.height = Int((filter.contentRect.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best
        config.ignoreShadowsSingleWindow = true
        do {
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return (NoteImage(image: image), scale)
        } catch {
            throw NoteShotError.failed(error.localizedDescription)
        }
    }

    static func outline(_ image: CGImage, mark: CGRect, in crop: CGRect, scale: Double) -> CGImage? {
        guard mark.width < crop.width - 1 || mark.height < crop.height - 1 else { return image }
        let width = image.width
        let height = image.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let s = CGFloat(scale)
        let local = CGRect(x: (mark.minX - crop.minX) * s, y: CGFloat(height) - (mark.maxY - crop.minY) * s, width: mark.width * s, height: mark.height * s).insetBy(dx: -3 * s, dy: -3 * s)
        context.setStrokeColor(CGColor(srgbRed: 0.94, green: 0.28, blue: 0.16, alpha: 1))
        context.setLineWidth(3 * s)
        context.addPath(CGPath(roundedRect: local, cornerWidth: 5 * s, cornerHeight: 5 * s, transform: nil))
        context.strokePath()
        return context.makeImage()
    }

    @concurrent
    static func writePNG(_ image: NoteImage, to url: URL) async -> Bool {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, image.image, nil)
        return CGImageDestinationFinalize(destination)
    }
}

nonisolated extension CGRect {
    var area: CGFloat { isNull || isEmpty ? 0 : width * height }
}
