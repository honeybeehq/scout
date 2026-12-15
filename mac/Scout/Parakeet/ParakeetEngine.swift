@preconcurrency import AVFoundation
import FluidAudio
import Foundation
import os
import ScoutCore

actor ParakeetEngine: ModelEngine {
    struct LoadError: LocalizedError {
        var detail: String
        var errorDescription: String? { detail }
    }

    nonisolated let name = ParakeetPins.engineName
    let modelFolder: URL
    private var manager: AsrManager?
    private var decoderLayers = 2
    private var loading: Task<Void, Never>?
    private var loadFailure: (any Error)?
    private var generation = 0
    private var verified = false

    init(modelFolder: URL) {
        self.modelFolder = modelFolder
    }

    var isLoaded: Bool { manager != nil }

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
        manager = nil
        loadFailure = nil
    }

    func transcribe(_ request: TranscriptionRequest) async throws -> EngineTranscript {
        let manager = try await load()
        try Task.checkCancellation()
        let duration = Self.duration(of: request.audio)
        let estimate = max(0.5, duration * SecondPassSpeed.realTimeFactor(for: name))
        let started = Date()
        let reporter = request.progress
        let stream = await manager.transcriptionProgressStream
        let fromModel = OSAllocatedUnfairLock(initialState: 0.0)
        let ticker = Task { @Sendable in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                let guess = min(0.95, Date().timeIntervalSince(started) / estimate)
                reporter?(max(fromModel.withLock { $0 }, guess))
            }
        }
        let watcher = Task { @Sendable in
            for try await fraction in stream {
                let clamped = min(0.99, fraction)
                fromModel.withLock { $0 = clamped }
                reporter?(clamped)
            }
        }
        defer {
            ticker.cancel()
            watcher.cancel()
        }
        var state = try TdtDecoderState(decoderLayers: decoderLayers)
        let result = try await manager.transcribe(request.audio, decoderState: &state)
        let timings = result.tokenTimings ?? []
        let words: [Word] = buildWordTimings(from: timings).compactMap { timing in
            let text = timing.word.trimmingCharacters(in: .whitespacesAndNewlines)
            let start = timing.startTime
            guard !text.isEmpty, start < duration else { return nil }
            return Word(text: text, range: TimeRange(start: start, end: min(duration, max(start, timing.endTime))))
        }
        let segments = WordGapSplitter.groups(words).map { group in
            TranscribedSegment(range: TimeRange(start: group.first!.range.start, end: group.last!.range.end), text: group.map(\.text).joined(separator: " "), words: group)
        }
        let elapsed = Date().timeIntervalSince(started)
        NSLog("[scout-transcript] %@ decoded %d tokens into %d words and %d segments in %.2f s (rtf %.4f, confidence %.2f); kept within %.1f s of audio", name, timings.count, words.count, segments.count, elapsed, duration > 0 ? elapsed / duration : 0, result.confidence, duration)
        return EngineTranscript(engine: name, locale: "en", segments: segments)
    }

    private func load() async throws -> AsrManager {
        if let manager { return manager }
        guard verified else { throw ModelNotVerified() }
        if loading == nil {
            loadFailure = nil
            let folder = modelFolder
            let requested = generation
            loading = Task {
                let started = Date()
                let outcome = await Task.detached(priority: .userInitiated) { () -> Result<Transfer<(AsrManager, Int)>, any Error> in
                    do {
                        for required in ParakeetPins.requiredFolders + [ParakeetPins.vocabulary] where !FileManager.default.fileExists(atPath: folder.appendingPathComponent(required).path) {
                            throw LoadError(detail: "\(required) is missing from the model folder")
                        }
                        let models = try AsrModels.loadLocal(from: folder, version: .v2)
                        let loaded = AsrManager(config: .default)
                        try await loaded.loadModels(models)
                        return .success(Transfer((loaded, models.version.decoderLayers)))
                    } catch {
                        return .failure(error)
                    }
                }.value
                publish(outcome, requested: requested, started: started)
            }
        }
        while manager == nil, loadFailure == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        if let manager { return manager }
        throw loadFailure ?? LoadError(detail: "The model did not load.")
    }

    private func publish(_ outcome: Result<Transfer<(AsrManager, Int)>, any Error>, requested: Int, started: Date) {
        loading = nil
        guard requested == generation else { return }
        switch outcome {
        case .success(let transfer):
            manager = transfer.value.0
            decoderLayers = transfer.value.1
            NSLog("[scout-transcript] %@ loaded from %@ in %.1f s", name, modelFolder.lastPathComponent, Date().timeIntervalSince(started))
        case .failure(let error):
            loadFailure = error
        }
    }

    static func duration(of audio: URL) -> Double {
        guard let file = try? AVAudioFile(forReading: audio), file.processingFormat.sampleRate > 0 else { return .infinity }
        return Double(file.length) / file.processingFormat.sampleRate
    }
}
