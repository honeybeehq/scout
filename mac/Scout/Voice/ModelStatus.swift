import SwiftUI

struct ModelSnapshot: Equatable {
    var choice: TranscriptionEngineChoice
    var name: String
    var state: ModelStore.State
    var installedBytes: Int64 = 0
    var partialBytes: Int64 = 0
    var preparingSince: Date?
    var downloadBytes: Int64
    var attribution = ""

    var shortName: String { choice.shortTitle }

    var isPaused: Bool {
        state == .notInstalled && partialBytes > 0
    }

    var isInstalled: Bool {
        switch state {
        case .installed, .preparing, .ready: true
        case .notInstalled, .downloading, .verifying, .failed: false
        }
    }

    var progress: Double? {
        switch state {
        case .downloading(let progress), .verifying(let progress): min(1, max(0, progress))
        case .notInstalled, .installed, .preparing, .ready, .failed: nil
        }
    }

    var downloadSize: String {
        "About \(Self.roundedMegabytes(downloadBytes)) MB"
    }

    var pausedLine: String {
        "Paused at \(Self.megabytes(partialBytes)) of \(Self.megabytes(downloadBytes)) MB · \(Self.megabytes(max(0, downloadBytes - partialBytes))) MB to go"
    }

    var downloadingLine: String {
        let done = Int64((progress ?? 0) * Double(downloadBytes))
        return "Downloading · \(Self.megabytes(done)) of \(Self.megabytes(downloadBytes)) MB"
    }

    var verifyingLine: String {
        let what = installedBytes > 0 && partialBytes == 0 ? "Checking the model files" : "Checking the download"
        return "\(what) · \(Int((progress ?? 0) * 100))%"
    }

    var installedLine: String {
        "Installed · \(Self.megabytes(installedBytes)) MB on disk"
    }

    static func megabytes(_ bytes: Int64) -> Int {
        Int((Double(bytes) / 1_000_000).rounded())
    }

    static func roundedMegabytes(_ bytes: Int64) -> Int {
        Int((Double(bytes) / 5_000_000).rounded()) * 5
    }
}

extension ModelStore {
    func snapshot(as choice: TranscriptionEngineChoice) -> ModelSnapshot {
        ModelSnapshot(choice: choice, name: displayName, state: state, installedBytes: installedBytes, partialBytes: partialBytes, preparingSince: preparingSince, downloadBytes: downloadBytes, attribution: attribution)
    }
}

extension ModelStore.State {
    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    var isVerifying: Bool {
        if case .verifying = self { return true }
        return false
    }
}

struct ModelActions {
    var download: () -> Void = {}
    var cancel: () -> Void = {}
    var remove: () -> Void = {}
}

struct DownloadMeter: View {
    var progress: Double
    var label = "Download progress"

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(Palette.fillStrong)
                Rectangle()
                    .fill(Palette.text)
                    .frame(width: proxy.size.width * progress)
            }
        }
        .frame(height: 3)
        .clipShape(.rect(cornerRadius: 1.5))
        .animation(Motion.smooth, value: progress)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(progress * 100)) percent")
    }
}

struct PreparingLine: View {
    var since: Date?

    var body: some View {
        HStack(spacing: 8) {
            WaitingDots()
            Text("Preparing model…")
                .font(Typography.headline)
                .foregroundStyle(Palette.text)
            if let since {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Self.elapsed(from: since, to: context.date))
                        .font(Typography.numeric)
                        .foregroundStyle(Palette.textSecondary)
                }
            }
        }
    }

    static func elapsed(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    static let expectation = "The first time takes 2 to 4 minutes."
}
