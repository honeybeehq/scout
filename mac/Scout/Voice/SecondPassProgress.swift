import Foundation

nonisolated enum FallbackReason: String, Sendable, Codable {
    case notInstalled
    case loadFailed
    case emptyResult
    case underHalfOfLive
    case timedOut
    case cancelled
    case failed
}

nonisolated struct FallbackEvent: Equatable, Sendable, Codable {
    var from: String
    var to: String
    var reason: FallbackReason
    var detail: String
}

nonisolated struct FinishingProgress: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case preparing
        case transcribing
        case writing
        case done
    }

    var phase: Phase
    var engine: String
    var fraction: Double?
    var estimatedSeconds: Double?
    var fallbacks: [FallbackEvent] = []
    var timings = FinishingTimings()
}

nonisolated struct FinishingTimings: Equatable, Sendable {
    var transcriberStop: Double?
    var recorderStop: Double?
    var segmentation: Double?
    var secondPass: Double?
    var waitedForSecondPass: Double?
    var writing: Double?
    var total: Double?

    var summary: String {
        func f(_ value: Double?) -> String { value.map { String(format: "%.2f", $0) } ?? "-" }
        return "stop \(f(transcriberStop)) s, recorder \(f(recorderStop)) s, segmentation \(f(segmentation)) s, second pass \(f(secondPass)) s (waited \(f(waitedForSecondPass)) s after segmentation), writing \(f(writing)) s, total \(f(total)) s"
    }
}

nonisolated enum SecondPassSpeed {
    static func realTimeFactor(for engine: String) -> Double {
        if let stored = UserDefaults.standard.object(forKey: key(engine)) as? Double, stored > 0 { return stored }
        if engine.hasPrefix("FluidAudio") { return 0.01 }
        if engine.hasPrefix("WhisperKit") { return 0.15 }
        return 0.1
    }

    static func record(engine: String, audioSeconds: Double, elapsed: Double) {
        guard audioSeconds > 5, elapsed > 0 else { return }
        let measured = elapsed / audioSeconds
        let previous = UserDefaults.standard.object(forKey: key(engine)) as? Double
        let smoothed = previous.map { $0 * 0.5 + measured * 0.5 } ?? measured
        UserDefaults.standard.set(smoothed, forKey: key(engine))
    }

    private static func key(_ engine: String) -> String { "secondPass.rtf.\(engine)" }
}
