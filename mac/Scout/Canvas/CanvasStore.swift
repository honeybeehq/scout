import Foundation
import Synchronization

nonisolated enum CanvasStore {
    static var folder: URL {
        ScoutPaths.support.appendingPathComponent("Canvas", isDirectory: true)
    }

    static func draftURL(_ kind: CanvasKind) -> URL {
        folder.appendingPathComponent("draft-\(kind.rawValue).json")
    }

    static var sentFolder: URL {
        folder.appendingPathComponent("Sent", isDirectory: true)
    }

    static var clearedFolder: URL {
        folder.appendingPathComponent("Cleared", isDirectory: true)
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


    static func flush() {
        queue.sync {}
    }

    static func archive(_ document: CanvasDocument, into target: URL = sentFolder) {
        queue.async {
            try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            guard let data = try? encoder.encode(document) else { return }
            try? data.write(to: target.appendingPathComponent("\(document.id)-\(Int(document.updatedAt.timeIntervalSince1970)).json"), options: .atomic)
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
