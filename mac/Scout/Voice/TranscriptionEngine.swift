@preconcurrency import AVFoundation
import ScoutCore
import Speech

nonisolated struct TranscriptionRequest: Sendable {
    var audio: URL
    var locale: Locale
    var contextualStrings: [String] = []
    var module: TranscriptionModule = .speech
    var progress: (@Sendable (Double) -> Void)? = nil
}

nonisolated struct EngineTranscript: Sendable {
    var engine: String
    var locale: String?
    var segments: [TranscribedSegment]
}

nonisolated protocol TranscriptionEngine: Sendable {
    var name: String { get }
    func prepare() async throws
    func transcribe(_ request: TranscriptionRequest) async throws -> EngineTranscript
}

extension TranscriptionEngine {
    func prepare() async throws {}
}
