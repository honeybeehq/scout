import Foundation
import ScoutRanking
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A replay set built from real recordings. It holds transcripts, so it lives only on the machine
/// that recorded them and is never committed. Layout of the directory:
///
/// - `cases.json`: `{"cases": [{"id", "walkthrough": "/abs/path/to/bundle", "gold": "kind:id" | null, "label": "sent|named|judged", "focused": "kind:id" | null}]}`
/// - `apiary-targets.json`: the bridge's raw `listTargets` answer, `{"targets": [...]}`
/// - `hive-views.json`: hived's raw `list` answer for active sessions, `{"views": [...]}`
/// - `snapshot.json` (optional): `{"at": <epoch ms>}`, the time the two lists were read; recency is measured from it.
///
/// The directory is turned into candidates the way the app does it (`TargetDirectory.merge`,
/// `TargetSuggestions.candidate`, `Shortlist`), so the replay sends what the app would send.
struct ReplaySet {
    struct Case {
        var id: String
        var gold: String?
        var label: String
        var focused: String?
        var feedback: RankFeedback
    }

    var cases: [Case]
    var directory: [Row]
    var now: Date
    var problems: [String]

    /// The app's `ApiaryTarget`, reduced to what ranking reads.
    struct Row {
        var kind: String
        var id: String
        var sessionID: String?
        var title: String
        var subtitle: String?
        var sessionTitle: String?
        var championName: String?
        var workspaceName: String?
        var bio: String?
        var lastActiveAt: Date?
        var focused = false
        var championID: String?
        var workTitles: [String] = []

        var key: String { "\(kind):\(id)" }
        var isProject: Bool { kind == "project" }

        var candidate: RankCandidate {
            let kind: RankCandidate.Kind = isProject ? .project : (self.kind == "champion" || championName != nil) ? .champion : .session
            return RankCandidate(
                key: key,
                kind: kind,
                name: title,
                bio: RankCandidate.bio(bio, sessionTitle: sessionTitle, name: title, kind: kind, workTitles: workTitles),
                project: kind == .project ? nil : subtitle.map(ReplaySet.scrubbed),
                workspace: workspaceName,
                lastActiveAt: lastActiveAt,
                focused: focused
            )
        }
    }

    static func load(_ folder: URL) throws -> ReplaySet {
        func json(_ name: String) throws -> [String: Any] {
            let data = try Data(contentsOf: folder.appendingPathComponent(name))
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
            return object
        }
        var problems: [String] = []
        let listed = ((try json("apiary-targets.json"))["targets"] as? [[String: Any]] ?? []).compactMap(Self.apiaryRow)
        let views = (try json("hive-views.json"))["views"] as? [[String: Any]] ?? []
        let sessions = views.compactMap(Self.hiveSession).sorted { ($0.lastOutputAt ?? .distantPast) > ($1.lastOutputAt ?? .distantPast) }
        let now = ((try? json("snapshot.json"))?["at"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
        let directory = merge(listed: listed, sessions: sessions)
        let keys = Set(directory.map(\.key))
        var cases: [Case] = []
        for item in (try json("cases.json"))["cases"] as? [[String: Any]] ?? [] {
            guard let id = item["id"] as? String, let path = item["walkthrough"] as? String else { problems.append("a case without id or walkthrough"); continue }
            guard let feedback = Self.feedback(walkthrough: URL(fileURLWithPath: path)) else { problems.append("\(id): no readable transcript"); continue }
            let gold = item["gold"] as? String
            if let gold, !keys.contains(gold) { problems.append("\(id): gold \(gold) is not in the directory, skipped"); continue }
            cases.append(Case(id: id, gold: gold, label: item["label"] as? String ?? "judged", focused: item["focused"] as? String, feedback: feedback))
        }
        return ReplaySet(cases: cases, directory: directory, now: now, problems: problems)
    }

    /// The rows the app would offer for a case: the directory with the case's focused chat moved to the top.
    func rows(for item: Case) -> [Row] {
        var rows = directory
        if let focused = item.focused, let index = rows.firstIndex(where: { $0.key == focused }) {
            var row = rows.remove(at: index)
            row.focused = true
            rows.insert(row, at: 0)
        }
        return rows
    }

    // MARK: - Ports of the app's directory code

    static func apiaryRow(_ fields: [String: Any]) -> Row? {
        guard let kind = fields["kind"] as? String, let id = fields["id"] as? String else { return nil }
        func text(_ key: String) -> String? { (fields[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let title = text("title") ?? text("championName") ?? text("displayName") ?? text("name") ?? text("handle") ?? id
        var lastActive: Date?
        if let ms = fields["lastActiveAt"] as? Double, ms > 0 { lastActive = Date(timeIntervalSince1970: ms / 1000) }
        if let string = fields["lastActiveAt"] as? String {
            let formatter = ISO8601DateFormatter()
            lastActive = formatter.date(from: string) ?? { formatter.formatOptions.insert(.withFractionalSeconds); return formatter.date(from: string) }()
        }
        return Row(
            kind: kind, id: id,
            sessionID: text("sessionId") ?? (kind == "session" ? id : nil),
            title: title,
            subtitle: text("subtitle"),
            sessionTitle: text("sessionTitle"),
            championName: text("championName") ?? (kind == "champion" ? title : nil),
            workspaceName: text("workspaceName"),
            bio: text("bio"),
            lastActiveAt: lastActive,
            championID: text("championId") ?? (kind == "champion" ? id : nil)
        )
    }

    struct HiveSession {
        var id: String
        var name: String
        var title: String?
        var cwd: String?
        var lastOutputAt: Date?
        var isChampion: Bool
        var championTag: String?

        var row: Row {
            Row(
                kind: "session", id: id, sessionID: id,
                title: isChampion ? name : (title.flatMap { $0.isEmpty ? nil : $0 } ?? name),
                subtitle: cwd.map { URL(fileURLWithPath: $0).lastPathComponent },
                sessionTitle: title,
                championName: isChampion ? name : nil,
                lastActiveAt: lastOutputAt
            )
        }
    }

    static func hiveSession(_ view: [String: Any]) -> HiveSession? {
        guard let bee = view["bee"] as? [String: Any], let id = bee["id"] as? String, (bee["lifecycle"] as? String) == "active" else { return nil }
        let tags = bee["tags"] as? [String] ?? []
        return HiveSession(
            id: id,
            name: bee["name"] as? String ?? id,
            title: bee["title"] as? String,
            cwd: bee["cwd"] as? String,
            lastOutputAt: (bee["lastOutputAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) },
            isChampion: tags.contains("apiary:role=champion"),
            championTag: tags.first { $0.hasPrefix("apiary:champion=") }.map { String($0.dropFirst("apiary:champion=".count)) }
        )
    }

    static func merge(listed: [Row], sessions: [HiveSession]) -> [Row] {
        var projects: [String: Int] = [:]
        for (index, row) in listed.enumerated() where row.isProject {
            if let session = row.sessionID { projects[session] = index }
        }
        var rows = listed.filter { row in row.isProject || row.sessionID.map { projects[$0] == nil } ?? true }
        var bySession: [String: Int] = [:]
        for (index, row) in rows.enumerated() {
            if let id = row.sessionID, bySession[id] == nil || row.isProject { bySession[id] = index }
        }
        for session in sessions {
            if let index = bySession[session.id] {
                rows[index].sessionTitle = session.title
                rows[index].lastActiveAt = rows[index].lastActiveAt ?? session.lastOutputAt
                rows[index].subtitle = rows[index].subtitle ?? session.row.subtitle
                if rows[index].isProject { continue }
                rows[index].championName = rows[index].championName ?? (session.isChampion ? session.name : nil)
                if session.isChampion { rows[index].title = rows[index].championName ?? rows[index].title }
            } else {
                bySession[session.id] = rows.count
                rows.append(session.row)
            }
        }
        var work: [String: [String]] = [:]
        for session in sessions where !session.isChampion {
            if let champion = session.championTag, let title = session.title { work[champion, default: []].append(title) }
        }
        for index in rows.indices where !rows[index].isProject && (rows[index].kind == "champion" || rows[index].championName != nil) {
            if let champion = rows[index].championID, let titles = work[champion] { rows[index].workTitles = titles }
        }
        return rows
    }

    static func scrubbed(_ text: String) -> String {
        text.split(separator: " ", omittingEmptySubsequences: true)
            .filter { !$0.contains("/") && !$0.hasPrefix("~") && !$0.contains("\\") }
            .joined(separator: " ")
    }

    /// `TargetSuggestions.feedback(from:)`: the final transcript and the last app the recording saw.
    static func feedback(walkthrough folder: URL) -> RankFeedback? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("walkthrough.json")),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let segments = (root["transcript"] as? [String: Any])?["segments"] as? [[String: Any]] ?? []
        let transcript = segments.compactMap { $0["text"] as? String }.joined(separator: " ")
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let app = ((root["context"] as? [String: Any])?["apps"] as? [[String: Any]])?.last
        return RankFeedback(
            transcript: transcript,
            pageURL: app?["url"] as? String,
            pageTitle: (app?["windowTitle"] as? String).map(scrubbed),
            appName: app?["name"] as? String
        )
    }
}

/// One replayed request. Holds no transcript text.
struct ReplayRun: Codable {
    var caseID: String
    var variant: String
    var gold: String?
    var label: String
    var listed: Int
    var sent: Int
    var goldSent: Bool
    var top: String?
    var probability: Double?
    var second: Double?
    var anyFits: Double?
    var topFit: Double?
    var milliseconds: Double
    var error: String?
}

enum ReplayEval {
    struct Variant {
        var name: String
        var limit: Int?
        var asksFits: Bool
    }

    static func run(folder: URL, key: String, endpoint: URL, model: String, variants: [Variant], record: URL?) async throws -> [ReplayRun] {
        let set = try ReplaySet.load(folder)
        for problem in set.problems { FileHandle.standardError.write(Data("replay: \(problem)\n".utf8)) }
        print("replay set: \(set.cases.count) cases (\(set.cases.filter { $0.gold == nil }.count) without a clear target), directory \(set.directory.count) rows")
        var runs: [ReplayRun] = []
        for variant in variants {
            let jev = JevRanker(apiKey: key, model: model, endpoint: endpoint, timeout: 20, asksFits: variant.asksFits)
            if let first = set.cases.first {
                _ = try? await jev.rank(first.feedback, candidates: Shortlist.make(set.rows(for: first).map(\.candidate), feedback: first.feedback), now: set.now)
            }
            for item in set.cases {
                let all = set.rows(for: item).map(\.candidate)
                let sent = variant.limit.map { Shortlist.make(all, feedback: item.feedback, limit: $0) } ?? all
                var run = ReplayRun(caseID: item.id, variant: variant.name, gold: item.gold, label: item.label, listed: all.count, sent: sent.count, goldSent: item.gold.map { gold in sent.contains { $0.key == gold } } ?? false, milliseconds: 0)
                let started = ContinuousClock.now
                do {
                    let ranking = try await jev.rank(item.feedback, candidates: sent, now: set.now)
                    run.top = ranking.top?.key
                    run.probability = ranking.top?.probability
                    run.second = ranking.ranked.dropFirst().first?.probability
                    run.anyFits = ranking.anyFits
                    run.topFit = ranking.top?.fit
                    run.milliseconds = ranking.elapsed.milliseconds
                } catch let error as JevRankerError {
                    run.error = switch error {
                    case .http(let status, _): "HTTP \(status)"
                    case .tooManyCandidates(let count): "\(count) candidates, over the limit"
                    case .missingKey: "no key"
                    case .malformed: "malformed"
                    }
                    run.milliseconds = (ContinuousClock.now - started).milliseconds
                } catch {
                    run.error = String(describing: type(of: error))
                    run.milliseconds = (ContinuousClock.now - started).milliseconds
                }
                runs.append(run)
            }
        }
        if let record {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(runs).write(to: record)
        }
        return runs
    }

    struct Gate: Sendable {
        var name: String
        var passes: @Sendable (ReplayRun) -> Bool
    }

    static let gates: [Gate] = {
        var gates = [
            Gate(name: "old: p ≥ 0.8 and any_fits ≥ 0.5") { ($0.probability ?? 0) >= 0.8 && ($0.anyFits ?? 0) >= 0.5 },
            Gate(name: "current: p ≥ \(TargetRanking.suggestedMinimumProbability) and top fit ≥ \(TargetRanking.suggestedMinimumFit)") { ($0.probability ?? 0) >= TargetRanking.suggestedMinimumProbability && ($0.topFit ?? 0) >= TargetRanking.suggestedMinimumFit },
        ]
        for p in [0.5, 0.6, 0.7, 0.8, 0.9] {
            gates.append(Gate(name: "p ≥ \(p)") { ($0.probability ?? 0) >= p })
        }
        for p in [0.6, 0.7, 0.8] {
            for any in [0.2, 0.3] {
                gates.append(Gate(name: "p ≥ \(p) and any_fits ≥ \(any)") { ($0.probability ?? 0) >= p && ($0.anyFits ?? 0) >= any })
            }
        }
        for p in [0.5, 0.6, 0.7] {
            for fit in [0.5, 0.7] {
                gates.append(Gate(name: "p ≥ \(p) and top fit ≥ \(fit)") { ($0.probability ?? 0) >= p && ($0.topFit ?? 0) >= fit })
            }
        }
        for margin in [0.3, 0.5] {
            gates.append(Gate(name: "p − second ≥ \(margin)") { ($0.probability ?? 0) - ($0.second ?? 0) >= margin })
        }
        return gates
    }()

    static func report(_ runs: [ReplayRun]) -> String {
        var out: [String] = []
        func pct(_ a: Int, _ b: Int) -> String { b == 0 ? "–" : String(format: "%.0f%% (%d/%d)", 100 * Double(a) / Double(b), a, b) }
        for variant in Array(NSOrderedSet(array: runs.map(\.variant))) as? [String] ?? [] {
            let subset = runs.filter { $0.variant == variant }
            let labelled = subset.filter { $0.gold != nil }
            let noFit = subset.filter { $0.gold == nil }
            let ok = subset.filter { $0.error == nil }
            let ms = ok.map(\.milliseconds).sorted()
            func q(_ p: Double) -> Double { ms.isEmpty ? 0 : ms[min(ms.count - 1, max(0, Int((p * Double(ms.count)).rounded(.up)) - 1))] }
            out.append("## \(variant)\n")
            out.append("Sent \(subset.map(\.sent).min() ?? 0)–\(subset.map(\.sent).max() ?? 0) of \(subset.map(\.listed).max() ?? 0) listed. Requests failed: \(subset.count - ok.count) (\(Set(subset.compactMap(\.error)).sorted().joined(separator: ", "))). Gold in the request: \(pct(labelled.filter(\.goldSent).count, labelled.count)). Top-1: \(pct(labelled.filter { $0.top == $0.gold }.count, labelled.count)). Latency p50 \(Int(q(0.5))) ms, p95 \(Int(q(0.95))) ms, max \(Int(ms.last ?? 0)) ms.\n")
            out.append("| Gate | Precision | Recall | Wrong badges | Badges on no-fit |")
            out.append("|---|---|---|---|---|")
            for gate in gates {
                let shown = labelled.filter { $0.error == nil && gate.passes($0) }
                let right = shown.filter { $0.top == $0.gold }.count
                let falseNoFit = noFit.filter { $0.error == nil && gate.passes($0) }.count
                out.append("| \(gate.name) | \(pct(right, shown.count)) | \(pct(right, labelled.count)) | \(shown.count - right) | \(falseNoFit)/\(noFit.count) |")
            }
            out.append("\n| Case | Label | Gold | Top | p | second | any_fits | top fit | ms |")
            out.append("|---|---|---|---|---|---|---|---|---|")
            for run in subset {
                func f(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "–" }
                out.append("| \(run.caseID) | \(run.label) | \(run.gold ?? "none") | \(run.error ?? run.top ?? "–")\(run.top != nil && run.top == run.gold ? " ✓" : "") | \(f(run.probability)) | \(f(run.second)) | \(f(run.anyFits)) | \(f(run.topFit)) | \(Int(run.milliseconds)) |")
            }
            out.append("")
        }
        return out.joined(separator: "\n")
    }
}

extension Duration {
    var milliseconds: Double { Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15 }
}
