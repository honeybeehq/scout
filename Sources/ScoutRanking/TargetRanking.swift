import Foundation

public struct RankFeedback: Sendable, Hashable {
    public var transcript: String
    public var pageURL: String?
    public var pageTitle: String?
    public var appName: String?

    public init(transcript: String, pageURL: String? = nil, pageTitle: String? = nil, appName: String? = nil) {
        self.transcript = transcript
        self.pageURL = pageURL
        self.pageTitle = pageTitle
        self.appName = appName
    }

    public static let transcriptLimit = 500

    public var transcriptPrefix: String {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > Self.transcriptLimit else { return text }
        let cut = text.prefix(Self.transcriptLimit)
        if let space = cut.lastIndex(where: \.isWhitespace), cut.distance(from: cut.startIndex, to: space) > Self.transcriptLimit * 3 / 4 {
            return String(cut[..<space])
        }
        return String(cut)
    }

    public var urlHost: String? {
        guard let pageURL, let components = URLComponents(string: pageURL), let host = components.host, !host.isEmpty else { return nil }
        return host.lowercased()
    }
}

public struct RankCandidate: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        case champion
        case project
        case session

        public var label: String {
            switch self {
            case .champion: "Champion"
            case .project: "Project"
            case .session: "Session"
            }
        }
    }

    public var key: String
    public var kind: Kind
    public var name: String
    public var bio: String?
    public var project: String?
    public var workspace: String?
    public var lastActiveAt: Date?
    public var focused: Bool

    public var id: String { key }

    public init(key: String, kind: Kind, name: String, bio: String? = nil, project: String? = nil, workspace: String? = nil, lastActiveAt: Date? = nil, focused: Bool = false) {
        self.key = key
        self.kind = kind
        self.name = name
        self.bio = bio
        self.project = project
        self.workspace = workspace
        self.lastActiveAt = lastActiveAt
        self.focused = focused
    }

    /// The purpose line Jev reads. A Champion's or Project's hive session title is how its chat
    /// started ("Champion Introduction Protocol"), not what it owns, so only a Session falls back to it.
    /// A Champion without a bio is described by the titles of its own recent sessions instead, which say what it works on.
    public static func bio(_ bio: String?, sessionTitle: String?, name: String, kind: Kind, workTitles: [String] = []) -> String? {
        if let bio = bio?.trimmingCharacters(in: .whitespacesAndNewlines), !bio.isEmpty { return bio }
        if kind == .session {
            guard let title = sessionTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, title != name else { return nil }
            return title
        }
        return workSummary(workTitles)
    }

    public static let workSummaryLimit = 200

    /// "Recent work: A; B; C", newest first, without repeats, within `workSummaryLimit` characters.
    public static func workSummary(_ titles: [String]) -> String? {
        let prefix = "Recent work: "
        var seen = Set<String>()
        var parts: [String] = []
        var length = prefix.count
        for title in titles {
            let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, seen.insert(text.lowercased()).inserted else { continue }
            let added = text.count + (parts.isEmpty ? 0 : 2)
            if length + added > workSummaryLimit { break }
            parts.append(text)
            length += added
        }
        return parts.isEmpty ? nil : prefix + parts.joined(separator: "; ")
    }

    /// Candidates in the order a tie should go: the focused chat, then the most recently active, then list order.
    public static func preferenceOrder(_ candidates: [RankCandidate]) -> [RankCandidate] {
        candidates.enumerated().sorted { a, b in
            if a.element.focused != b.element.focused { return a.element.focused }
            let left = a.element.lastActiveAt ?? .distantPast
            let right = b.element.lastActiveAt ?? .distantPast
            if left != right { return left > right }
            return a.offset < b.offset
        }.map(\.element)
    }
}

/// What goes to TypeSafe when the picker lists more chats than a request can hold.
/// The picker still lists everything; only the request is capped.
public enum Shortlist {
    public static let defaultLimit = 60
    /// TypeSafe refuses a Choice with more criteria than this (HTTP 422).
    public static let apiLimit = 255

    /// How many slots go to the chats whose names and bios best match what was said, whatever their age.
    public static let matchSlots = 20

    /// The focused chat; then up to `matchSlots` chats whose name or bio overlaps the feedback;
    /// then Champions and Projects; then Sessions; each group by recency, then list order.
    /// Keeps the picked rows in their original list order.
    public static func make(_ candidates: [RankCandidate], feedback: RankFeedback? = nil, limit: Int = defaultLimit) -> [RankCandidate] {
        let limit = max(0, min(limit, apiLimit))
        guard candidates.count > limit else { return candidates }
        var matched = Set<Int>()
        if let feedback {
            let relevance = HeuristicRanker().relevance(feedback)
            let scores: [(index: Int, score: Double)] = candidates.indices.map { ($0, relevance(candidates[$0])) }
            let ranked = scores.filter { $0.score > 0 }.sorted { a, b in a.score != b.score ? a.score > b.score : a.index < b.index }
            matched = Set(ranked.prefix(matchSlots).map(\.index))
        }
        func tier(_ index: Int) -> Int {
            let candidate = candidates[index]
            if candidate.focused { return 0 }
            if matched.contains(index) { return 1 }
            return candidate.kind == .session ? 3 : 2
        }
        let picked = candidates.indices.sorted { a, b in
            let (ta, tb) = (tier(a), tier(b))
            if ta != tb { return ta < tb }
            let left = candidates[a].lastActiveAt ?? .distantPast
            let right = candidates[b].lastActiveAt ?? .distantPast
            if left != right { return left > right }
            return a < b
        }.prefix(limit)
        return picked.sorted().map { candidates[$0] }
    }
}

public enum RecencyBucket: String, Sendable, CaseIterable {
    case now = "active in the last 15 minutes"
    case hour = "active in the last 2 hours"
    case today = "active today"
    case week = "active this week"
    case idle = "idle for over a week"
    case unknown = "unknown"

    public init(lastActiveAt: Date?, now: Date) {
        guard let lastActiveAt else { self = .unknown; return }
        let minutes = max(0, now.timeIntervalSince(lastActiveAt) / 60)
        switch minutes {
        case ..<15: self = .now
        case ..<120: self = .hour
        case ..<1440: self = .today
        case ..<10080: self = .week
        default: self = .idle
        }
    }

    public var weight: Double {
        switch self {
        case .now: 1.0
        case .hour: 0.7
        case .today: 0.4
        case .week: 0.15
        case .idle, .unknown: 0
        }
    }
}

public struct ScoredTarget: Sendable, Hashable {
    public var key: String
    public var probability: Double
    public var fit: Double?
}

public struct TargetRanking: Sendable {
    public enum Source: String, Sendable {
        case heuristic
        case jev
    }

    public var source: Source
    public var ranked: [ScoredTarget]
    public var confidence: Double
    public var anyFits: Double?
    public var model: String?
    public var elapsed: Duration
    public var inputTokens: Int?

    public var top: ScoredTarget? { ranked.first }

    /// Set on 24 of Tormod's recordings replayed against a 458-chat directory (Eval/README.md, 2026-12-15).
    /// The any-fits Noul never passed 0.63 on real data, so the old any-fits ≥ 0.5 bar hid almost every pick;
    /// the pick's own Noul separates the no-target recordings instead.
    public static let suggestedMinimumProbability = 0.7
    public static let suggestedMinimumFit = 0.5

    public func suggestion(minimumProbability: Double = TargetRanking.suggestedMinimumProbability, minimumFit: Double = TargetRanking.suggestedMinimumFit) -> ScoredTarget? {
        guard source == .jev, let top, top.probability >= minimumProbability, let fit = top.fit, fit >= minimumFit else { return nil }
        return top
    }
}

public protocol TargetRanker: Sendable {
    func rank(_ feedback: RankFeedback, candidates: [RankCandidate], now: Date) async throws -> TargetRanking
}

extension TargetRanking {
    static func normalized(_ scores: [(String, Double)], source: Source, elapsed: Duration, fits: [String: Double] = [:], anyFits: Double? = nil, model: String? = nil, inputTokens: Int? = nil) -> TargetRanking {
        let total = scores.reduce(0) { $0 + max(0, $1.1) }
        let ranked = scores
            .map { ScoredTarget(key: $0.0, probability: total > 0 ? max(0, $0.1) / total : 1 / Double(max(scores.count, 1)), fit: fits[$0.0]) }
            .enumerated()
            .sorted { $0.element.probability != $1.element.probability ? $0.element.probability > $1.element.probability : $0.offset < $1.offset }
            .map(\.element)
        let n = Double(ranked.count)
        let top = ranked.first?.probability ?? 0
        let confidence = n > 1 ? max(0, (top - 1 / n) / (1 - 1 / n)) : 1
        return TargetRanking(source: source, ranked: ranked, confidence: confidence, anyFits: anyFits, model: model, elapsed: elapsed, inputTokens: inputTokens)
    }
}
