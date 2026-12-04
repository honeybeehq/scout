import Foundation
import ScoutCore

struct UnsentWalkthrough: Codable, Identifiable, Equatable {
    var id: String
    var directory: URL
    var title: String
    var target: String
    var reason: String
    var at: Date
    var needsFinalize: Bool? = nil
}

enum UnsentWalkthroughs {
    static var file: URL { ScoutPaths.support.appendingPathComponent("unsent.json") }

    static func load() -> [UnsentWalkthrough] {
        guard let data = try? Data(contentsOf: file), let items = try? JSONDecoder().decode([UnsentWalkthrough].self, from: data) else { return [] }
        return items.filter { item in
            let entry = item.directory.appendingPathComponent(WalkthroughBundle.entryName).path
            let partial = item.needsFinalize == true || item.directory.lastPathComponent.hasSuffix(WalkthroughBundle.partialSuffix)
            return FileManager.default.fileExists(atPath: partial ? item.directory.path : entry)
        }
    }

    @discardableResult
    static func save(_ items: [UnsentWalkthrough]) -> Bool {
        if items.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return true
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try JSONEncoder().encode(items).write(to: file, options: .atomic)
            return true
        } catch {
            DeliveryLog.note("[scout-safe-send] couldn't save the not-delivered list: %@", String(describing: error))
            return false
        }
    }

    static func finished(_ item: UnsentWalkthrough) -> FinishedWalkthrough? {
        guard let data = try? Data(contentsOf: item.directory.appendingPathComponent(WalkthroughBundle.entryName)),
              let walkthrough = try? JSONDecoder().decode(Walkthrough.self, from: data)
        else { return nil }
        return FinishedWalkthrough(directory: item.directory, walkthrough: walkthrough, timings: [:])
    }
}
