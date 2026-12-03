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
    var trackable = 0
    var viaHive = 0
    var copied = 0
    var unreported = 0

    var closed: Int { handled + dismissed }
    var isDone: Bool { tracksHandled && trackable > 0 && closed == trackable }

    var summary: String {
        tracksHandled ? "\(dropped) dropped · \(closed) handled" : "\(dropped) dropped"
    }

    var detail: String? {
        tracksHandled && dismissed > 0 ? "(\(dismissed) dismissed)" : nil
    }

    private var untrackedParts: [String] {
        [
            viaHive > 0 ? "\(viaHive) sent via hive" : nil,
            copied > 0 ? "\(copied) copied" : nil,
            unreported > 0 ? "\(unreported) sent before tracking" : nil,
        ].compactMap { $0 }
    }

    var untrackedLine: String? {
        untrackedParts.isEmpty ? nil : untrackedParts.joined(separator: ", ") + " (not tracked)"
    }

    var explanation: String {
        let drops = dropped == 1 ? "Today you dropped 1 recording." : "Today you dropped \(dropped) recordings."
        var text = drops
        if tracksHandled {
            text += " Apiary reports \(closed) of \(trackable) handled"
            text += dismissed > 0 ? ", \(dismissed) of them dismissed at one or more destinations." : "."
        } else {
            text += " Handled status is unavailable."
        }
        if !untrackedParts.isEmpty { text += " \(untrackedParts.joined(separator: ", ")) can't report handled." }
        return text
    }
}

@Observable
final class DropLedger {
    enum Route: String, Codable {
        case apiary, hive, clipboard
    }

    struct Record: Codable, Equatable {
        var capture: String
        var dropId: String
        var at: Date
        var tracked: Bool
        var state: DropState
        var unknown: Bool?
        var route: Route?
    }

    private struct Stored: Codable {
        var version: Int?
        var tracksHandled: Bool
        var records: [Record]
    }

    private static let version = 2

    private(set) var records: [Record] = []
    private(set) var tracksHandled = false
    private(set) var today = Calendar.current.startOfDay(for: Date())
    @ObservationIgnored private let file: URL?

    init(file: URL?) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        tracksHandled = stored.tracksHandled
        records = stored.records.filter { $0.at > Self.horizon }
        if (stored.version ?? 1) < Self.version {
            for index in records.indices where records[index].route == nil {
                if !records[index].tracked {
                    records[index].route = .clipboard
                } else if records[index].state != .received {
                    records[index].route = .apiary
                } else if records[index].unknown == true {
                    records[index].tracked = false
                    records[index].route = .hive
                }
            }
            save()
        }
    }

    func dropped(capture: String, dropId: String, route: Route, tracked: Bool, at: Date = Date()) {
        tick(at)
        if let index = records.firstIndex(where: { $0.dropId == dropId && $0.capture == capture }) {
            records[index].tracked = records[index].tracked || tracked
            if records[index].route != .apiary { records[index].route = route }
        } else {
            records.append(Record(capture: capture, dropId: dropId, at: at, tracked: tracked, state: .received, route: route))
        }
        save()
    }

    var openIDs: [String] {
        records.filter { $0.tracked && !$0.state.isClosed && $0.at >= today }.map(\.dropId).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }

    func tick(_ now: Date = Date()) {
        let day = Calendar.current.startOfDay(for: now)
        if day != today { today = day }
    }

    func apply(_ answer: ApiaryDrops?) {
        var changed = tracksHandled != (answer != nil)
        tracksHandled = answer != nil
        for index in records.indices {
            let dropId = records[index].dropId
            if answer?.unknown.contains(dropId) == true {
                if records[index].route == nil {
                    records[index].tracked = false
                    records[index].route = .hive
                    changed = true
                } else if records[index].unknown != true {
                    records[index].unknown = true
                    changed = true
                }
            } else if let state = answer?.states[dropId] {
                if records[index].route == nil {
                    records[index].route = .apiary
                    changed = true
                }
                if records[index].unknown != nil {
                    records[index].unknown = nil
                    changed = true
                }
                if records[index].state != state, !records[index].state.isClosed {
                    records[index].state = state
                    changed = true
                }
            }
        }
        if changed { save() }
    }

    var tally: DropTally {
        var tally = DropTally(tracksHandled: tracksHandled)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: today) ?? .distantFuture
        let current = records.filter { $0.at >= today && $0.at < end }
        for capture in Dictionary(grouping: current, by: \.capture).values {
            tally.dropped += 1
            if capture.contains(where: { $0.route == .hive && !$0.tracked }) { tally.viaHive += 1 }
            if capture.contains(where: { $0.route == .clipboard }) { tally.copied += 1 }
            if capture.contains(where: { $0.route == .apiary && !$0.tracked }) { tally.unreported += 1 }
            let tracked = capture.filter(\.tracked)
            guard !tracked.isEmpty else { continue }
            tally.trackable += 1
            guard tracksHandled, tracked.allSatisfy(\.state.isClosed) else { continue }
            if tracked.contains(where: { $0.state == .dismissed }) { tally.dismissed += 1 } else { tally.handled += 1 }
        }
        return tally
    }

    private static var horizon: Date { Date().addingTimeInterval(-3 * 86_400) }

    private func save() {
        guard let file else { return }
        records.removeAll { $0.at <= Self.horizon }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Stored(version: Self.version, tracksHandled: tracksHandled, records: records)).write(to: file, options: .atomic)
    }
}
