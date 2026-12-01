import Foundation
import ScoutCore

nonisolated struct LinearReceipt: Codable, Hashable, Sendable {
    enum Status: Codable, Hashable, Sendable {
        case pending
        case filed(LinearIssueRef)
        case deletedRemotely
    }

    var key: String
    var status: Status
    var assets: [StoredAsset]
    var clipAttachmentID: String?
    var unlinkedClip: Bool?
    var parent: LinearIssueRef?
    var comment: LinearCommentRef?
    var agentStarted: Bool?
    var agentSession: String?

    var assetsByContentHash: [String: StoredAsset] {
        Dictionary(assets.map { ($0.contentHash, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    func asset(contentHash: String, provider: StorageProviderID) -> StoredAsset? {
        assetsByContentHash[contentHash].flatMap {
            $0.provider == provider && ($0.expiresAt.map { $0 > .now } ?? true) ? $0 : nil
        }
    }

    var video: StoredAsset? {
        assets.first(where: \.isVideo)
    }

    var issue: LinearIssueRef? {
        if case .filed(let issue) = status { issue } else { nil }
    }

    var addedTo: LinearIssueRef? {
        comment == nil ? nil : issue
    }

    var link: URL? {
        comment?.url ?? issue?.url
    }

    var sentText: String? {
        if let added = addedTo { return "Added to \(added.identifier)" }
        guard let issue else { return nil }
        switch agentStarted {
        case true?: return "Filed as \(issue.identifier) · agent started"
        case false?: return "Filed as \(issue.identifier) · agent didn't start"
        case nil: return "Filed as \(issue.identifier)"
        }
    }
}

nonisolated struct LinearTaskOptions: Codable, Hashable, Sendable {
    var labelIDs: [String]?
    var priority: Int?
    var includeVideo: Bool?
    var redaction: ClipRedaction?
    var addTo: LinearCandidate?
    var fileNew: Bool?
    var startAgent: Bool?
}

nonisolated enum LinearPriority: Int, CaseIterable, Identifiable, Sendable {
    case none = 0, urgent, high, medium, low

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .none: "No priority"
        case .urgent: "Urgent"
        case .high: "High"
        case .medium: "Medium"
        case .low: "Low"
        }
    }

    init(_ urgency: TaskBrief.Urgency) {
        switch urgency {
        case .none: self = .none
        case .low: self = .low
        case .medium: self = .medium
        case .high: self = .high
        case .urgent: self = .urgent
        }
    }
}

nonisolated enum LinearInference {
    static func labelIDs(for kind: TaskBrief.Kind, in labels: [LinearLabel]) -> [String] {
        let names: [String] = switch kind {
        case .bug: ["bug"]
        case .polish: ["improvement", "polish"]
        case .feature: ["feature"]
        case .question: ["question"]
        }
        for name in names {
            if let label = labels.first(where: { $0.name.lowercased() == name }) { return [label.id] }
        }
        return []
    }
}
