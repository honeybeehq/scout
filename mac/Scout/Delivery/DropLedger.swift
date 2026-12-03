import Foundation
import Observation

nonisolated enum DropState: String, Codable, Sendable {
    case received, working, handled, dismissed

    var isClosed: Bool { self == .handled || self == .dismissed }
}

struct DropTally: Equatable {
    var dropped = 0
    var handled = 0
    var dismissed = 0
    var tracksHandled = false

    var closed: Int { handled + dismissed }

    var summary: String {
        tracksHandled ? "\(dropped) dropped · \(closed) handled" : "\(dropped) dropped"
    }

    var detail: String? {
        tracksHandled && dismissed > 0 ? "(\(dismissed) dismissed)" : nil
    }

    var explanation: String {
        let drops = dropped == 1 ? "1 recording" : "\(dropped) recordings"
        guard tracksHandled else { return "Today you dropped \(drops) to agents. This Apiary doesn't report when a drop is handled." }
        return "Today you dropped \(drops) to agents. Apiary reports \(handled) handled and \(dismissed) dismissed."
    }
}

@Observable
final class DropLedger {
    struct Record: Codable, Equatable {
        var capture: String
        var dropId: String
        var at: Date
        var tracked: Bool
        var state: DropState
    }

    private struct Stored: Codable {
        var tracksHandled: Bool
        var records: [Record]
    }

    private(set) var records: [Record] = []
    private(set) var tracksHandled = false
    @ObservationIgnored private let file: URL?

    init(file: URL?) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        tracksHandled = stored.tracksHandled
        records = stored.records.filter { $0.at > Self.horizon }
    }

    func dropped(capture: String, dropId: String, tracked: Bool, at: Date = Date()) {
        if let index = records.firstIndex(where: { $0.dropId == dropId }) {
            records[index].tracked = records[index].tracked || tracked
        } else {
            records.append(Record(capture: capture, dropId: dropId, at: at, tracked: tracked, state: .received))
        }
        save()
    }

    var openIDs: [String] {
        Array(records.filter { $0.tracked && !$0.state.isClosed && Calendar.current.isDateInToday($0.at) }.map(\.dropId).suffix(200))
    }

    func apply(_ states: [String: DropState]?) {
        var changed = tracksHandled != (states != nil)
        tracksHandled = states != nil
        for (dropId, state) in states ?? [:] {
            guard let index = records.firstIndex(where: { $0.dropId == dropId }), records[index].state != state, !records[index].state.isClosed else { continue }
            records[index].state = state
            changed = true
        }
        if changed { save() }
    }

    var tally: DropTally {
        var tally = DropTally(tracksHandled: tracksHandled)
        let today = records.filter { Calendar.current.isDateInToday($0.at) }
        for capture in Dictionary(grouping: today, by: \.capture).values {
            tally.dropped += 1
            let tracked = capture.filter(\.tracked)
            guard tracksHandled, !tracked.isEmpty, tracked.allSatisfy(\.state.isClosed) else { continue }
            if tracked.contains(where: { $0.state == .handled }) { tally.handled += 1 } else { tally.dismissed += 1 }
        }
        return tally
    }

    private static var horizon: Date { Date().addingTimeInterval(-3 * 86_400) }

    private func save() {
        guard let file else { return }
        records.removeAll { $0.at <= Self.horizon }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Stored(tracksHandled: tracksHandled, records: records)).write(to: file, options: .atomic)
    }
}
