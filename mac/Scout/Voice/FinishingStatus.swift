import SwiftUI

enum FinishingText {
    static func engineTitle(_ engine: String) -> String {
        if engine.hasPrefix("FluidAudio") { return "Parakeet" }
        if engine.hasPrefix("WhisperKit") { return "Whisper" }
        if engine.hasPrefix("Apple") || engine == "SpeechAnalyzer" { return "Apple" }
        if engine == "live transcript" { return "the live transcript" }
        return engine
    }

    static func reason(_ reason: FallbackReason) -> String {
        switch reason {
        case .notInstalled: "isn't downloaded"
        case .loadFailed: "didn't load"
        case .emptyResult: "returned nothing"
        case .underHalfOfLive: "missed too many words"
        case .timedOut: "took too long"
        case .cancelled: "was stopped"
        case .failed: "failed"
        }
    }

    static func remaining(_ progress: FinishingProgress) -> Double? {
        guard let estimate = progress.estimatedSeconds else { return nil }
        return max(0, estimate * (1 - min(1, max(0, progress.fraction ?? 0))))
    }

    static func remainingText(_ seconds: Double) -> String {
        if seconds < 1.5 { return "almost done" }
        if seconds < 60 { return "about \(Int(seconds.rounded(.up))) s left" }
        return "about \(Int((seconds / 60).rounded(.up))) min left"
    }

    static func fallbackLine(_ progress: FinishingProgress) -> String? {
        guard let fallback = progress.fallbacks.last else { return nil }
        let from = "\(engineTitle(fallback.from)) \(reason(fallback.reason))"
        return keepsLive(progress) ? "Using the live transcript: \(from)" : from
    }

    static func keepsLive(_ progress: FinishingProgress) -> Bool {
        progress.fallbacks.last?.to == "live transcript"
    }

    static func statusLine(_ progress: FinishingProgress) -> String {
        let engine = engineTitle(progress.engine)
        switch progress.phase {
        case .preparing:
            return "Loading \(engine)…"
        case .transcribing:
            return (["\(engine) is transcribing"] + [remaining(progress).map(remainingText)].compactMap { $0 }).joined(separator: " · ")
        case .writing:
            return "Writing the asks…"
        case .done:
            return "Done"
        }
    }

    static func line(_ progress: FinishingProgress) -> String {
        guard let fallback = fallbackLine(progress) else { return statusLine(progress) }
        return keepsLive(progress) ? fallback : "\(fallback) · \(statusLine(progress))"
    }

    static func summary(_ progress: FinishingProgress) -> Text {
        guard let fallback = fallbackLine(progress) else { return Text(statusLine(progress)) }
        let warning = Text(fallback).foregroundStyle(Palette.caution)
        return keepsLive(progress) ? warning : Text("\(warning) · \(statusLine(progress))")
    }
}

struct FinishingBadge: View {
    var progress: FinishingProgress?

    var body: some View {
        HStack(spacing: 6) {
            if let fraction = progress?.fraction {
                DownloadMeter(progress: fraction, label: "Transcript progress")
                    .frame(width: 44)
            } else {
                ProgressView().controlSize(.mini)
            }
            Text(progress.map { FinishingText.engineTitle($0.engine) } ?? "Finishing")
        }
        .font(Typography.caption)
        .foregroundStyle(Palette.textSecondary)
        .fixedSize()
    }
}
