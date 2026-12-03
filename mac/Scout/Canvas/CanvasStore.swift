import Foundation
import Synchronization

nonisolated enum CanvasStore {
    static var folder: URL {
        ScoutPaths.support.appendingPathComponent("Canvas", isDirectory: true)
    }

    static func draftURL(_ kind: CanvasKind) -> URL {
        folder.appendingPathComponent("draft-\(kind.rawValue).json")
    }

    nonisolated(unsafe) static var keepOverride: URL?

    static var sentFolder: URL {
        keepOverride ?? folder.appendingPathComponent("Sent", isDirectory: true)
    }

    static var clearedFolder: URL {
        keepOverride ?? folder.appendingPathComponent("Cleared", isDirectory: true)
    }

    private static let queue = DispatchQueue(label: "scout.canvas.store", qos: .utility)

    static func load(_ kind: CanvasKind) -> CanvasDocument? {
        guard let data = try? Data(contentsOf: draftURL(kind)) else { return nil }
        return try? decoder.decode(CanvasDocument.self, from: data)
    }

    private static let pending = Mutex<[CanvasKind: CanvasDocument]>([:])

    static func save(_ document: CanvasDocument) {
        let scheduled = pending.withLock { waiting in
            defer { waiting[document.kind] = document }
            return waiting[document.kind] != nil
        }
        guard !scheduled else { return }
        queue.async {
            guard let latest = pending.withLock({ $0.removeValue(forKey: document.kind) }) else { return }
            write(latest)
        }
    }


    static func roundTrip(_ item: CanvasItem) -> CanvasItem? {
        (try? encoder.encode(item)).flatMap { try? decoder.decode(CanvasItem.self, from: $0) }
    }

    static func decode(_ data: Data) throws -> CanvasDocument {
        try decoder.decode(CanvasDocument.self, from: data)
    }

    static func flush() {
        queue.sync {}
    }

    static func archive(_ document: CanvasDocument, into target: URL = sentFolder) {
        queue.async { _ = keep(document, in: target) }
    }

    static func archiveNow(_ document: CanvasDocument, into target: URL) -> Bool {
        queue.sync { keep(document, in: target) }
    }

    private static func keep(_ document: CanvasDocument, in target: URL) -> Bool {
        var copy = document
        copy.stashed = nil
        let name = "\(document.id)-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8).lowercased()).json"
        do {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            try encoder.encode(copy).write(to: target.appendingPathComponent(name), options: .atomic)
            return true
        } catch {
            NSLog("[scout-canvas] couldn't keep a copy in %@: %@", target.lastPathComponent, error.localizedDescription)
            return false
        }
    }

    private static func write(_ document: CanvasDocument) {
        let url = draftURL(document.kind)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if document.items.isEmpty, document.stashed?.isEmpty ?? true {
                try? FileManager.default.removeItem(at: url)
                return
            }
            try encoder.encode(document).write(to: url, options: .atomic)
        } catch {
            NSLog("[scout-canvas] couldn't save the %@ draft: %@", document.kind.rawValue, error.localizedDescription)
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
