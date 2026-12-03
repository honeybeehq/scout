import Foundation
import ScoutCore

nonisolated struct NotePlace: Codable, Hashable, Sendable {
    var app: String?
    var bundleID: String?
    var windowTitle: String?
    var url: String?
    var proofID: String?
    var proofTitle: String?
    var projectID: String?
    var projectTitle: String?
    var workspace: String?
    var product: String?

    var isApiary: Bool {
        bundleID?.lowercased().contains("apiary") == true || app?.lowercased().hasPrefix("apiary") == true
    }

    var summary: String? {
        let location = url.flatMap(WalkthroughText.shortLocation) ?? windowTitle
        let parts = [app, location == app ? nil : location].compactMap { $0?.isEmpty == false ? $0 : nil }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

nonisolated struct NoteCapture: Codable, Hashable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case element
        case region
        case window
        case pasted
        case canvas
    }

    var id: String
    var kind: Kind
    var file: String
    var windowFile: String?
    var attachments: [String] = []
    var capturedAt: Date
    var mark: Walkthrough.Box?
    var crop: Walkthrough.Box?
    var scale: Double?
    var windowBox: Walkthrough.Box?
    var windowScale: Double?
    var label: String?
    var role: String?
    var ancestry: [String] = []
    var stack: [JSONValue]?
    var place: NotePlace?
    var targets: [Target]?

    var title: String {
        switch kind {
        case .element: label ?? role ?? "Element"
        case .region: mark.map { "Area \(Int($0.w.rounded()))×\(Int($0.h.rounded()))" } ?? "Area"
        case .window: place?.windowTitle ?? place?.app ?? "Window"
        case .pasted: label ?? "Pasted image"
        case .canvas: label ?? "Annotated capture"
        }
    }
}

nonisolated struct NoteDraft: Codable, Sendable, Identifiable {
    var id: String
    var text = ""
    var captures: [NoteCapture] = []
    var place: NotePlace?
    var createdAt: Date
    var updatedAt: Date
    var sending: String?
    var immediate = false
    var interrupted: Bool?
    var lastBundle: String?

    init(id: String = "note_" + String(UUID().uuidString.lowercased().prefix(12)), place: NotePlace? = nil, at date: Date = Date()) {
        self.id = id
        self.place = place
        createdAt = date
        updatedAt = date
    }

    var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isEmpty: Bool { trimmed.isEmpty && captures.isEmpty }

    var proofCapture: NoteCapture? { captures.last { $0.place?.proofID != nil } }
}

nonisolated enum NoteStore {
    static let draftName = "draft.json"

    static var root: URL { ScoutDataRoot.url.appendingPathComponent("Notes", isDirectory: true) }

    static func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    static func file(_ name: String, in id: String) -> URL { folder(id).appendingPathComponent(name) }

    static func loadAll() -> [NoteDraft] {
        let manager = FileManager.default
        let names = (try? manager.contentsOfDirectory(atPath: root.path)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return names.compactMap { name -> NoteDraft? in
            guard let data = try? Data(contentsOf: root.appendingPathComponent(name).appendingPathComponent(draftName)) else { return nil }
            return try? decoder.decode(NoteDraft.self, from: data)
        }
        .sorted { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    static func save(_ draft: NoteDraft) -> Bool {
        do {
            try FileManager.default.createDirectory(at: folder(draft.id), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(draft).write(to: file(draftName, in: draft.id), options: .atomic)
            return true
        } catch {
            NSLog("[scout-note] couldn't save draft %@: %@", draft.id, String(describing: error))
            return false
        }
    }

    static func remove(_ id: String) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    static func removeFile(_ name: String, in id: String) {
        try? FileManager.default.removeItem(at: file(name, in: id))
    }
}
