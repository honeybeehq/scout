import Foundation
import ScoutCore

struct FinalizeState: Codable {
    var id: String
    var root: URL
    var sessionDirectory: URL?
    var builder: WalkthroughBuilder
    var end: SessionTime
    var sources: WalkthroughRecorder.Sources
    var transcriptEngine: String?
    var media: MediaSnapshot?
    var startedAt: Date
    var stage: String?
}

enum FinalizeJournal {
    static var folder: URL { ScoutPaths.support.appendingPathComponent("Finalizing", isDirectory: true) }

    static func file(_ id: String) -> URL { folder.appendingPathComponent(id + ".json") }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return decoder
    }

    @discardableResult
    static func save(_ state: FinalizeState) -> Bool {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try encoder.encode(state).write(to: file(state.id), options: .atomic)
            return true
        } catch {
            DeliveryLog.note("[scout-finalize] couldn't save the finalize state of %@: %@", state.id, String(describing: error))
            return false
        }
    }

    static func load(_ id: String) -> FinalizeState? {
        guard let data = try? Data(contentsOf: file(id)) else { return nil }
        return try? decoder.decode(FinalizeState.self, from: data)
    }

    static func ids() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }
    }

    static func remove(_ id: String) {
        try? FileManager.default.removeItem(at: file(id))
    }

    static var keptMediaFile: URL { ScoutPaths.support.appendingPathComponent("kept-media.json") }

    @discardableResult
    static func keepMedia(of session: URL) -> Bool {
        var kept = keptMedia()
        guard !kept.contains(session.path) else { return true }
        kept.append(session.path)
        return writeKept(kept)
    }

    static func releaseMedia(of session: URL) {
        let kept = keptMedia()
        guard kept.contains(session.path) else { return }
        writeKept(kept.filter { $0 != session.path })
    }

    @discardableResult
    private static func writeKept(_ kept: [String]) -> Bool {
        do {
            try FileManager.default.createDirectory(at: keptMediaFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(kept).write(to: keptMediaFile, options: .atomic)
            return true
        } catch {
            DeliveryLog.note("[scout-finalize] couldn't save the kept-media list: %@", String(describing: error))
            return false
        }
    }

    static func keptMedia() -> [String] {
        guard let data = try? Data(contentsOf: keptMediaFile) else { return [] }
        return ((try? JSONDecoder().decode([String].self, from: data)) ?? []).filter { FileManager.default.fileExists(atPath: $0) }
    }

    static func protectedSessions() -> [String] {
        ids().compactMap { load($0)?.sessionDirectory?.path } + keptMedia()
    }
}

struct PendingWalkthrough: Codable, Equatable {
    enum Choice: String, Codable {
        case none
        case send
        case clipboard
        case basket
        case dismissed
    }

    var id: String
    var directory: URL
    var title: String?
    var choice: Choice = .none
    var target: ApiaryTarget?
    var mode: String?
    var viaApiary: Bool?
    var bound: Bool?
    var intent: ScoutEnvelope.Intent?
    var reason: ScoutEnvelope.RouteReason?
    var at: Date

    var queued: QueuedSend? {
        guard let target, let mode = mode.flatMap(DeliveryMode.init(rawValue:)) else { return nil }
        return QueuedSend(target: target, mode: mode, viaApiary: viaApiary ?? target.viaApiary, bound: bound ?? false, intent: intent ?? .polish, reason: reason ?? .user)
    }

    mutating func record(_ send: QueuedSend) {
        choice = send.target.kind == TargetPickerModel.clipboardKind ? .clipboard : .send
        target = send.target
        mode = send.mode.rawValue
        viaApiary = send.viaApiary
        bound = send.bound
        intent = send.intent
        reason = send.reason
    }
}

enum PendingWalkthroughs {
    static var file: URL { ScoutPaths.support.appendingPathComponent("pending-walkthroughs.json") }

    static func load() -> [PendingWalkthrough] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([PendingWalkthrough].self, from: data)) ?? []
    }

    @discardableResult
    static func save(_ items: [PendingWalkthrough]) -> Bool {
        if items.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return true
        }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: file, options: .atomic)
            return true
        } catch {
            DeliveryLog.note("[scout-finalize] couldn't save the pending walkthroughs: %@", String(describing: error))
            return false
        }
    }
}
