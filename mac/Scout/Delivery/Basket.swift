import Foundation
import Observation
import ScoutCore
import ScoutRanking

nonisolated struct BasketContext: Codable, Hashable, Sendable {
    nonisolated enum Source: String, Codable, Hashable, Sendable {
        case voice
        case task
        case written
        case canvas
    }

    var source: Source
    var destination: ScoutEnvelope.Destination?

    init(source: Source, destination: ScoutEnvelope.Destination? = nil) {
        self.source = source
        self.destination = destination
    }
}

nonisolated struct BasketItem: Codable, Identifiable, Hashable, Sendable {
    nonisolated struct Assignment: Codable, Hashable, Sendable {
        var destination: ScoutEnvelope.Destination
        var reason: ScoutEnvelope.RouteReason

        var key: String { "\(destination.kind):\(destination.id)" }
    }

    var id: String
    var capture: ScoutEnvelope.Capture
    var context: BasketContext
    var addedAt: Date
    var assignment: Assignment?
    var batchId: String?
    var batchKey: String?
    var batchIntent: ScoutEnvelope.Intent?
    var batchFormat: Int?
    var requestedIntent: ScoutEnvelope.Intent?
    var attempts: Int?
    var problem: String?

    static let currentBatchFormat = 2

    var isAttempted: Bool { batchId != nil }

    var isLegacyAttempt: Bool { batchId != nil && batchFormat == nil }

    var hasBundle: Bool { capture.bundlePath.map { WalkthroughDelivery.isBundle(URL(fileURLWithPath: $0, isDirectory: true)) } ?? false }

    mutating func release() {
        batchId = nil
        batchKey = nil
        batchIntent = nil
        batchFormat = nil
        attempts = nil
    }

    var title: String {
        let words = capture.words.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        if let title = capture.title, !title.isEmpty, title != "Walkthrough" { return title }
        return words.isEmpty ? (capture.kind == .written ? "Note" : "Recording") : words
    }

    var lead: String {
        if capture.kind == .walkthrough, let title = capture.title, !title.isEmpty, title != "Walkthrough" { return title }
        return excerpt.isEmpty ? title : excerpt
    }

    var excerpt: String {
        capture.words.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    var place: String? {
        let host = capture.context.url.flatMap { URLComponents(string: $0)?.host }
        let parts = [capture.context.app, host].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var routeKey: String? {
        if let root = capture.context.project?.root { return "project:" + root }
        if let host = capture.context.url.flatMap({ URLComponents(string: $0)?.host }) { return "host:" + host.lowercased() }
        return capture.context.bundleId.map { "app:" + $0 }
    }
}

@Observable
final class Basket {
    private struct Stored: Codable {
        var items: [BasketItem]
        var routes: [String: ScoutEnvelope.Destination]
        var lastAddedAt: Date?
    }

    static let collectingKey = "basket.collecting"

    private(set) var items: [BasketItem] = []
    private(set) var lastAddedAt: Date?
    private(set) var routes: [String: ScoutEnvelope.Destination] = [:]
    private(set) var saveProblem: String?
    var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            UserDefaults.standard.set(isOn, forKey: Self.collectingKey)
            DeliveryLog.note("[scout-basket] dogfood mode %@", isOn ? "on" : "off")
        }
    }
    @ObservationIgnored var onAdd: ((BasketItem) -> Void)?
    @ObservationIgnored private let file: URL?

    init(file: URL?) {
        self.file = file
        let requested = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--basket=") }.map { $0.dropFirst("--basket=".count) == "on" }
        isOn = requested ?? UserDefaults.standard.bool(forKey: Self.collectingKey)
        guard let file, let data = try? Data(contentsOf: file), let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        items = stored.items
        routes = stored.routes
        lastAddedAt = stored.lastAddedAt
        let legacy = items.filter(\.isLegacyAttempt).map(\.id)
        if !legacy.isEmpty { DeliveryLog.note("[scout-basket] %@ may have reached hive under the old delivery ID, so it is resent the old way", legacy.joined(separator: ", ")) }
        if !items.isEmpty { DeliveryLog.note("[scout-basket] %d captures waiting in the basket", items.count) }
    }

    nonisolated static var file: URL { ScoutPaths.support.appendingPathComponent("basket.json") }

    var count: Int { items.count }

    @discardableResult
    func add(captures: [ScoutEnvelope.Capture], context: BasketContext, intent: ScoutEnvelope.Intent? = nil) -> Bool {
        let now = Date()
        var added: [BasketItem] = []
        for capture in captures where !items.contains(where: { $0.id == capture.id }) {
            var item = BasketItem(id: capture.id, capture: capture, context: context, addedAt: now)
            item.requestedIntent = intent == .immediate ? .immediate : nil
            if let destination = context.destination {
                item.assignment = .init(destination: destination, reason: .user)
            }
            items.append(item)
            added.append(item)
        }
        let previous = lastAddedAt
        lastAddedAt = now
        guard save() else {
            items.removeAll { item in added.contains { $0.id == item.id } }
            lastAddedAt = previous
            DeliveryLog.note("[scout-basket] couldn't add %d (%@): the basket couldn't be saved", added.count, context.source.rawValue)
            return false
        }
        DeliveryLog.note("[scout-basket] added %d (%@), %d in the basket", added.count, context.source.rawValue, items.count)
        if let last = added.last { onAdd?(last) }
        return true
    }

    struct Emptied {
        var copy: URL
        var items: [BasketItem]
        var kept: Int
        var order: [String]
    }

    private struct EmptiedCopy: Codable {
        var emptiedAt: Date
        var items: [BasketItem]
    }

    nonisolated static func emptiedFolder(beside file: URL = Basket.file) -> URL {
        file.deletingLastPathComponent().appendingPathComponent("Basket", isDirectory: true).appendingPathComponent("Emptied", isDirectory: true)
    }

    nonisolated static func withLock<T>(beside file: URL, _ body: () -> T) -> T? {
        let folder = file.deletingLastPathComponent().appendingPathComponent("Basket", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else {
            NSLog("[scout-basket] couldn't open the basket lock: errno %d", errno)
            return nil
        }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else {
            NSLog("[scout-basket] couldn't take the basket lock: errno %d", errno)
            return nil
        }
        defer { flock(descriptor, LOCK_UN) }
        return body()
    }

    func empty(keeping locked: Set<String>) -> Emptied? {
        guard let file else { return nil }
        return Self.withLock(beside: file) { emptyLocked(keeping: locked) } ?? nil
    }

    @discardableResult
    func restore(_ emptied: Emptied) -> Bool {
        guard let file else { return false }
        return Self.withLock(beside: file) { restoreLocked(emptied) } ?? false
    }

    private func emptyLocked(keeping locked: Set<String>) -> Emptied? {
        let removed = items.filter { !locked.contains($0.id) }
        guard !removed.isEmpty, let file else { return nil }
        let folder = Self.emptiedFolder(beside: file)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime]
        let copy = folder.appendingPathComponent("\(formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-"))-\(UUID().uuidString.prefix(8)).json")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(EmptiedCopy(emptiedAt: Date(), items: removed)).write(to: copy, options: .atomic)
        } catch {
            NSLog("[scout-basket] couldn't keep a copy before emptying: %@", error.localizedDescription)
            return nil
        }
        let before = items
        items.removeAll { item in removed.contains { $0.id == item.id } }
        guard save() else {
            items = before
            try? FileManager.default.removeItem(at: copy)
            return nil
        }
        NSLog("[scout-basket] emptied %d, kept %d sending or waiting to retry, copy at %@", removed.count, items.count, copy.path)
        return Emptied(copy: copy, items: removed, kept: items.count, order: before.map(\.id))
    }

    private func restoreLocked(_ emptied: Emptied) -> Bool {
        let before = items
        let returning = emptied.items.filter { item in !items.contains { $0.id == item.id } }
        let rank = Dictionary(emptied.order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        items = (items + returning).enumerated().sorted { a, b in
            let ra = rank[a.element.id] ?? Int.max, rb = rank[b.element.id] ?? Int.max
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
        guard save() else {
            items = before
            return false
        }
        do {
            try FileManager.default.removeItem(at: emptied.copy)
        } catch {
            NSLog("[scout-basket] put them back but couldn't remove the copy %@: %@", emptied.copy.path, error.localizedDescription)
        }
        NSLog("[scout-basket] put %d back after emptying", returning.count)
        return true
    }

    func remove(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        items.removeAll { ids.contains($0.id) }
        save()
    }

    func assign(_ id: String, to destination: ScoutEnvelope.Destination, reason: ScoutEnvelope.RouteReason) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let assignment = BasketItem.Assignment(destination: destination, reason: reason)
        if items[index].isAttempted, let pinned = items[index].batchKey, pinned != assignment.key {
            DeliveryLog.note("[scout-basket] %@ moved off %@, whose destination is gone; it sends as new to %@", id, pinned, assignment.key)
            items[index].release()
        }
        items[index].assignment = assignment
        save()
    }

    @discardableResult
    func mark(_ submissions: [BasketSubmission]) -> Bool {
        let before = items
        for submission in submissions {
            let ids = Set(submission.items.map(\.id))
            for index in items.indices where ids.contains(items[index].id) {
                if items[index].batchId == nil { items[index].batchFormat = BasketItem.currentBatchFormat }
                items[index].attempts = (items[index].attempts ?? 0) + 1
                items[index].batchId = submission.batch
                items[index].batchKey = submission.target.key
                items[index].batchIntent = submission.intent
            }
        }
        guard save() else {
            items = before
            return false
        }
        return true
    }

    func failed(_ ids: Set<String>, problem: String, rejected: Bool = false) {
        for index in items.indices where ids.contains(items[index].id) {
            let legacy = items[index].isLegacyAttempt
            items[index].problem = problem
            if rejected && !legacy && (items[index].attempts ?? 0) <= 1 {
                items[index].release()
            }
        }
        save()
    }

    func request(_ id: String, intent: ScoutEnvelope.Intent) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].requestedIntent = intent
        save()
    }

    func submissions(for group: BasketGroup, fresh: String, intent: ScoutEnvelope.Intent) -> [BasketSubmission] {
        let key = group.target.key
        var rest = group.items
        var result: [BasketSubmission] = []
        let approved = Set(group.items.map(\.id))
        for batch in Set(group.items.compactMap { $0.batchKey == key ? $0.batchId : nil }).sorted() {
            let members = items.filter { $0.batchId == batch && $0.batchKey == key }
            let ids = Set(members.map(\.id))
            rest.removeAll { ids.contains($0.id) }
            if members.contains(where: { $0.isLegacyAttempt || !$0.hasBundle }), !ids.isSubset(of: approved) {
                DeliveryLog.note("[scout-basket] batch %@ shares one delivery ID, but only part of it was chosen; it stays in the basket", batch)
                continue
            }
            let marked = members.filter { approved.contains($0.id) }
            result.append(BasketSubmission(target: group.target, batch: batch, items: marked, reason: group.reason, intent: marked.first?.batchIntent ?? intent))
        }
        if !rest.isEmpty {
            let requested = rest.contains { $0.requestedIntent == .immediate } ? .immediate : intent
            result.append(BasketSubmission(target: group.target, batch: fresh, items: rest, reason: group.reason, intent: ScoutEnvelope.intent(for: rest.map(\.capture), requested: requested)))
        }
        return result
    }

    nonisolated static func protectedFolders(in file: URL = Basket.file) -> [String]? {
        func missing(_ error: Error) -> Bool {
            let error = error as NSError
            return (error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError)
                || (error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT))
                || ((error.userInfo[NSUnderlyingErrorKey] as? NSError).map { $0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOENT) } ?? false)
        }
        func paths(_ url: URL) -> [String]? {
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                return missing(error) ? [] : nil
            }
            guard let stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let items = stored["items"] as? [Any] else { return nil }
            var found: [String] = []
            for item in items {
                guard let item = item as? [String: Any], let capture = item["capture"] as? [String: Any] else { return nil }
                if let bundle = capture["bundlePath"] {
                    guard let bundle = bundle as? String else { return nil }
                    found.append(bundle)
                }
                guard let media = capture["media"] as? [Any] else { return nil }
                for entry in media {
                    guard let entry = entry as? [String: Any], let path = entry["path"] as? String else { return nil }
                    found.append(path)
                }
            }
            return found
        }
        return withLock(beside: file) { () -> [String]? in
            let copies: [URL]
            do {
                copies = try FileManager.default.contentsOfDirectory(at: emptiedFolder(beside: file), includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
            } catch {
                guard missing(error) else {
                    NSLog("[scout-basket] couldn't list the emptied copies: %@", error.localizedDescription)
                    return nil
                }
                copies = []
            }
            var all: [String] = []
            for url in [file] + copies {
                guard let found = paths(url) else {
                    NSLog("[scout-basket] couldn't read %@", url.path)
                    return nil
                }
                all += found
            }
            return all
        } ?? nil
    }

    func delivered(_ sent: [BasketItem], to destination: ScoutEnvelope.Destination) {
        for item in sent {
            if let key = item.routeKey { routes[key] = destination }
        }
        items.removeAll { item in sent.contains { $0.id == item.id } }
        save()
    }

    func learned(_ item: BasketItem) -> ScoutEnvelope.Destination? {
        item.routeKey.flatMap { routes[$0] }
    }

    @discardableResult
    private func save() -> Bool {
        guard let file else { return true }
        let stored = Stored(items: items, routes: routes, lastAddedAt: lastAddedAt)
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(stored).write(to: file, options: .atomic)
            saveProblem = nil
            return true
        } catch {
            saveProblem = "The basket couldn't be saved: \(error.localizedDescription)"
            DeliveryLog.note("[scout-basket] couldn't save the basket: %@", error.localizedDescription)
            return false
        }
    }
}

nonisolated struct BasketSubmission: Hashable {
    var target: ApiaryTarget
    var batch: String
    var items: [BasketItem]
    var reason: ScoutEnvelope.RouteReason
    var intent: ScoutEnvelope.Intent
}

nonisolated struct BasketGroup: Identifiable, Hashable {
    var target: ApiaryTarget
    var items: [BasketItem]

    var id: String { target.key }

    var reason: ScoutEnvelope.RouteReason {
        let reasons = items.compactMap { $0.assignment?.reason }
        if reasons.contains(.user) { return .user }
        if !reasons.isEmpty, reasons.allSatisfy({ $0 == .suggestion }) { return .suggestion }
        return .standard
    }
}

enum BasketRouter {
    static func destination(_ target: ApiaryTarget) -> ScoutEnvelope.Destination {
        ScoutEnvelope.Destination(kind: target.kind, id: target.id, title: target.title)
    }

    static func feedback(_ item: BasketItem) -> RankFeedback {
        RankFeedback(
            transcript: item.capture.words,
            pageURL: item.capture.context.url,
            pageTitle: item.capture.context.windowTitle.map(TargetSuggestions.scrubbed),
            appName: item.capture.context.app
        )
    }

    static func resolve(_ items: [BasketItem], among targets: [ApiaryTarget], basket: Basket, suggestions: TargetSuggestions) async -> [String: BasketItem.Assignment] {
        let rows = targets.filter { $0.kind != TargetPickerModel.clipboardKind }
        guard !rows.isEmpty else { return [:] }
        let byKey = Dictionary(rows.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates = rows.map(TargetSuggestions.candidate)
        let now = Date()
        var result: [String: BasketItem.Assignment] = [:]
        var open: [BasketItem] = []
        for item in items {
            if let key = item.batchKey {
                if let target = byKey[key] { result[item.id] = .init(destination: destination(target), reason: item.assignment?.reason ?? .standard) }
            } else if let assignment = item.assignment, assignment.reason == .user, byKey[assignment.key] != nil {
                result[item.id] = assignment
            } else {
                open.append(item)
            }
        }
        let asks = open.map { ($0.id, feedback($0)) }
        let confident = await withTaskGroup(of: (String, String?).self) { group in
            for (id, words) in asks {
                group.addTask { (id, await suggestions.confidentKey(for: words, candidates: rows)) }
            }
            var keys: [String: String] = [:]
            for await (id, key) in group { if let key { keys[id] = key } }
            return keys
        }
        for item in open {
            if let key = confident[item.id], let target = byKey[key] {
                result[item.id] = .init(destination: destination(target), reason: .suggestion)
                continue
            }
            if let learned = basket.learned(item), let target = byKey["\(learned.kind):\(learned.id)"] {
                result[item.id] = .init(destination: destination(target), reason: .standard)
                continue
            }
            if let ranking = try? await HeuristicRanker().rank(feedback(item), candidates: candidates, now: now), let key = ranking.top?.key, let target = byKey[key] {
                result[item.id] = .init(destination: destination(target), reason: .standard)
            }
        }
        return result
    }

    static func groups(_ items: [BasketItem], targets: [ApiaryTarget]) -> [BasketGroup] {
        var order: [String] = []
        var buckets: [String: BasketGroup] = [:]
        for item in items {
            guard let assignment = item.assignment else { continue }
            let key = assignment.key
            let target = targets.first { $0.key == key } ?? ApiaryTarget(kind: assignment.destination.kind, id: assignment.destination.id, sessionID: nil, title: assignment.destination.title)
            if buckets[key] == nil {
                order.append(key)
                buckets[key] = BasketGroup(target: target, items: [])
            }
            buckets[key]?.items.append(item)
        }
        return order.compactMap { buckets[$0] }
    }

    static func folder(batch: String, target: ApiaryTarget, envelope: ScoutEnvelope) throws -> URL {
        let folder = ScoutPaths.support.appendingPathComponent("Basket/\(batch)/\(target.kind)-\(Dispatcher.fingerprint(target.key))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try envelope.markdown().write(to: folder.appendingPathComponent(WalkthroughBundle.textName), atomically: true, encoding: .utf8)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(envelope).write(to: folder.appendingPathComponent("envelope.json"), options: .atomic)
        return folder
    }
}
