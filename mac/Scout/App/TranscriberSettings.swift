import SwiftUI

struct VoiceSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        @Bindable var preferences = model.preferences
        ScrollViewReader { proxy in
            ScoutScroll {
                VStack(alignment: .leading, spacing: 16) {
                    if let parakeet = model.modelSnapshot(for: .parakeet), let whisper = model.modelSnapshot(for: .whisper) {
                        TranscriberSettingsContent(
                            engine: $preferences.transcriptionEngine,
                            models: [parakeet, whisper],
                            actions: model.modelActions(for:),
                            confirmingRemove: $model.confirmingModelRemoval
                        )
                    }
                    VoiceSection().id("recognition")
                }
                .padding(20)
            }
            .onAppear {
                model.parakeetModels.refresh()
                model.whisperModels.refresh()
                if let anchor = SnapshotMode.settingsScrollAnchor { proxy.scrollTo(anchor, anchor: .top) }
            }
        }
    }
}

struct TranscriberSettingsContent: View {
    @Binding var engine: TranscriptionEngineChoice
    var models: [ModelSnapshot]
    var actions: (TranscriptionEngineChoice) -> ModelActions
    @Binding var confirmingRemove: TranscriptionEngineChoice?

    private var selected: ModelSnapshot? {
        models.first { $0.choice == engine }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsSection(title: "Transcriber") {
                SettingRow(title: "Transcribe with", detail: nil, divider: false) {
                    SegmentedChoice(options: TranscriptionEngineChoice.allCases, selection: $engine, title: \.shortTitle)
                }
                SettingNote(text: engine.settingsNote)
                if let selected, !selected.isInstalled {
                    HStack(spacing: 6) {
                        StatusDot(tone: .caution)
                        Text("Scout uses Apple until the \(selected.shortName) model is installed.")
                            .font(Typography.caption)
                            .foregroundStyle(Palette.caution)
                    }
                    .padding(.bottom, 10)
                    .transition(.opacity)
                }
            }
            SettingsSection(title: "Models") {
                ForEach(Array(models.enumerated()), id: \.element.choice) { index, model in
                    ModelRow(model: model, actions: actions(model.choice), divider: index > 0, confirmingRemove: Binding(
                        get: { confirmingRemove == model.choice },
                        set: { confirmingRemove = $0 ? model.choice : nil }
                    ))
                }
                SettingNote(text: "Downloaded once, checked before use, and kept on this Mac. Your audio never leaves it.")
            }
        }
        .animation(Motion.smooth, value: models)
        .animation(Motion.smooth, value: engine)
    }
}

private struct ModelRow: View {
    var model: ModelSnapshot
    var actions: ModelActions
    var divider: Bool
    @Binding var confirmingRemove: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(model.name)
                            .font(Typography.headline)
                            .foregroundStyle(Palette.text)
                        Text(model.downloadSize)
                            .font(Typography.caption.monospacedDigit())
                            .foregroundStyle(Palette.textTertiary)
                    }
                    status
                }
                Spacer(minLength: 12)
                trailing
            }
            .padding(.vertical, 10)
            if let progress = model.progress {
                DownloadMeter(progress: progress)
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }
            if case .preparing = model.state {
                SettingNote(text: "Scout loads the model onto this Mac's Neural Engine. \(PreparingLine.expectation) You can close Settings.")
            }
            if !model.attribution.isEmpty {
                Text(model.attribution)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.bottom, 10)
            }
        }
        .overlay(alignment: .top) {
            if divider { Rectangle().fill(Palette.hairline).frame(height: 1) }
        }
        .onChange(of: model.state) { _, state in
            if !model.isInstalled || state.isBusy { confirmingRemove = false }
        }
        .task(id: confirmingRemove) {
            guard confirmingRemove else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { confirmingRemove = false }
        }
    }

    @ViewBuilder
    private var status: some View {
        if case .preparing = model.state, let since = model.preparingSince {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                statusText(Text("Preparing model… \(PreparingLine.elapsed(from: since, to: context.date))"))
            }
        } else {
            statusText(statusLine)
        }
    }

    private var statusLine: Text {
        switch model.state {
        case .notInstalled where model.isPaused: Text(model.pausedLine)
        case .notInstalled: Text("Not installed")
        case .downloading: Text(model.downloadingLine)
        case .verifying: Text(model.verifyingLine)
        case .preparing: Text("Preparing model…")
        case .installed, .ready: Text(model.installedLine)
        case .failed(let reason): Text("\(Text("Scout couldn't set up \(model.shortName).").foregroundStyle(Palette.negative)) \(reason)")
        }
    }

    private func statusText(_ line: Text) -> some View {
        line
            .font(Typography.caption.monospacedDigit())
            .foregroundStyle(Palette.textSecondary)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.numericText())
    }

    @ViewBuilder
    private var trailing: some View {
        HStack(spacing: 8) {
            switch model.state {
            case .notInstalled where model.isPaused:
                Button("Remove", action: actions.remove)
                    .buttonStyle(QuietButtonStyle())
                Button("Resume", action: actions.download)
                    .buttonStyle(SecondaryButtonStyle())
            case .notInstalled:
                Button("Download", action: actions.download)
                    .buttonStyle(SecondaryButtonStyle())
            case .downloading, .verifying:
                Button("Cancel", action: actions.cancel)
                    .buttonStyle(SecondaryButtonStyle())
            case .preparing:
                WaitingDots()
            case .installed where confirmingRemove, .ready where confirmingRemove:
                Text("Remove the model?")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(Palette.negative)
                Button("Keep") { confirmingRemove = false }
                    .buttonStyle(QuietButtonStyle())
                Button("Remove") {
                    confirmingRemove = false
                    actions.remove()
                }
                .buttonStyle(DangerButtonStyle())
            case .installed, .ready:
                Button("Remove") { confirmingRemove = true }
                    .buttonStyle(SecondaryButtonStyle())
            case .failed:
                if model.partialBytes > 0 {
                    Button("Remove", action: actions.remove)
                        .buttonStyle(QuietButtonStyle())
                }
                Button("Try again", action: actions.download)
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .fixedSize()
    }
}

extension TranscriptionEngineChoice {
    var shortTitle: String {
        switch self {
        case .apple: "Apple"
        case .whisper: "Whisper"
        case .parakeet: "Parakeet"
        }
    }

    var settingsNote: String {
        switch self {
        case .apple: "Apple's built-in transcriber writes down your words live, on this Mac."
        case .whisper: "Apple still shows your words live. After you stop, Whisper writes the whole transcript again on this Mac."
        case .parakeet: "Apple still shows your words live. After you stop, Parakeet writes the whole transcript again on this Mac."
        }
    }
}
