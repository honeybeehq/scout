@preconcurrency import AVFoundation
import Foundation
import ScoutCore
import WhisperKit

actor WhisperEngine: ModelEngine {
    nonisolated let name = WhisperPins.engineName
    let modelFolder: URL
    let tokenizerFolder: URL
    private var whisper: WhisperKit?
    private var loading: Task<Void, Never>?
    private var loadFailure: (any Error)?
    private var generation = 0
    private var verified = false

    init(modelFolder: URL, tokenizerFolder: URL) {
        self.modelFolder = modelFolder
        self.tokenizerFolder = tokenizerFolder
    }

    var isLoaded: Bool { whisper != nil }

    func prepare() async throws {
        _ = try await load()
    }

    func allowLoading() {
        verified = true
    }

    func unload() {
        generation += 1
        loading?.cancel()
        loading = nil
        whisper = nil
        loadFailure = nil
    }

    func encode(_ text: String) async throws -> [Int] {
        let whisper = try await load()
        guard let tokenizer = whisper.tokenizer else { throw WhisperError.tokenizerUnavailable() }
        return tokenizer.encode(text: text)
    }

    func transcribe(_ request: TranscriptionRequest) async throws -> EngineTranscript {
        let whisper = try await load()
        try Task.checkCancellation()
        var options = DecodingOptions(wordTimestamps: true)
        options.skipSpecialTokens = true
        options.firstTokenLogProbThreshold = nil
        options.language = Self.language(for: request.locale)
        options.detectLanguage = options.language == nil
        if !request.contextualStrings.isEmpty {
            NSLog("[scout-transcript] %@ ignores %d contextual strings: a decoder prompt shares the %d-token window budget and truncates speech", name, request.contextualStrings.count, Constants.maxTokenContext)
        }
        let started = Date()
        let results: [TranscriptionResult]
        let reporter = request.progress
        let progress = whisper.progress
        let poller = Task { @Sendable in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                reporter?(min(0.99, progress.fractionCompleted))
            }
        }
        defer { poller.cancel() }
        do {
            results = try await whisper.transcribe(audioPath: request.audio.path, decodeOptions: options)
        } catch {
            whisper.clearState()
            throw error
        }
        let duration = Self.duration(of: request.audio)
        let decoded = results.flatMap(\.segments)
        let segments = decoded.compactMap { Self.segment(from: $0, within: duration) }
        let words = segments.reduce(0) { $0 + $1.words.count }
        let fallbacks = results.reduce(0.0) { $0 + $1.timings.totalDecodingFallbacks }
        NSLog("[scout-transcript] %@ decoded %d segments (%d words, %.0f fallbacks) in %.1f s (language %@); kept %d within %.1f s of audio", name, decoded.count, words, fallbacks, Date().timeIntervalSince(started), results.first?.language ?? "?", segments.count, duration)
        return EngineTranscript(engine: name, locale: results.first?.language, segments: segments)
    }

    private func load() async throws -> WhisperKit {
        if let whisper { return whisper }
        guard verified else { throw ModelNotVerified() }
        if loading == nil {
            loadFailure = nil
            let config = WhisperKitConfig(
                modelFolder: modelFolder.path,
                tokenizerFolder: tokenizerFolder,
                verbose: false,
                logLevel: .none,
                prewarm: false,
                load: true,
                download: false
            )
            let requested = generation
            loading = Task {
                let started = Date()
                let outcome = await Task.detached(priority: .userInitiated) { () -> Result<Transfer<WhisperKit>, any Error> in
                    do {
                        let loaded = try await WhisperKit(config)
                        guard loaded.tokenizer != nil else { throw WhisperError.tokenizerUnavailable() }
                        return .success(Transfer(loaded))
                    } catch {
                        return .failure(error)
                    }
                }.value
                publish(outcome, requested: requested, started: started)
            }
        }
        while whisper == nil, loadFailure == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        if let whisper { return whisper }
        throw loadFailure ?? WhisperError.modelsUnavailable("The model did not load.")
    }

    private func publish(_ outcome: Result<Transfer<WhisperKit>, any Error>, requested: Int, started: Date) {
        loading = nil
        guard requested == generation else { return }
        switch outcome {
        case .success(let transfer):
            whisper = transfer.value
            NSLog("[scout-transcript] %@ loaded from %@ in %.1f s", name, modelFolder.lastPathComponent, Date().timeIntervalSince(started))
        case .failure(let error):
            loadFailure = error
        }
    }

    static func language(for locale: Locale) -> String? {
        guard var code = locale.language.languageCode?.identifier.lowercased() else { return nil }
        if code == "nb" || code == "nn" { code = "no" }
        return Constants.languageCodes.contains(code) ? code : nil
    }

    static func duration(of audio: URL) -> Double {
        guard let file = try? AVAudioFile(forReading: audio), file.processingFormat.sampleRate > 0 else { return .infinity }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    static func segment(from segment: TranscriptionSegment, within duration: Double) -> TranscribedSegment? {
        guard Double(segment.start) < duration else { return nil }
        let words: [Word] = (segment.words ?? []).compactMap { timing in
            let text = timing.word.trimmingCharacters(in: .whitespacesAndNewlines)
            let start = Double(timing.start)
            guard !text.isEmpty, start < duration else { return nil }
            return Word(text: text, range: TimeRange(start: start, end: min(duration, max(start, Double(timing.end)))), confidence: Double(timing.probability))
        }
        if words.isEmpty, segment.words?.isEmpty == false { return nil }
        let text = words.isEmpty ? segment.text.trimmingCharacters(in: .whitespacesAndNewlines) : words.map(\.text).joined(separator: " ")
        guard !text.isEmpty else { return nil }
        let start = words.first.map(\.range.start) ?? Double(segment.start)
        let end = min(duration, words.last.map(\.range.end) ?? Double(segment.end))
        return TranscribedSegment(range: TimeRange(start: start, end: max(start, end)), text: text, words: words)
    }
}
