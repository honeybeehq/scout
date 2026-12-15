import SwiftUI

struct TranscriberStep: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let parakeet = model.modelSnapshot(for: .parakeet), let whisper = model.modelSnapshot(for: .whisper) {
            TranscriberStepContent(
                engine: model.preferences.transcriptionEngine,
                parakeet: parakeet,
                whisper: whisper,
                actions: TranscriberStepActions(
                    useApple: {
                        model.useAppleTranscriber()
                        model.onboarding.next()
                    },
                    use: model.use,
                    install: model.install,
                    cancel: { model.modelStore(for: $0)?.cancel() },
                    next: model.onboarding.next
                )
            )
            .onAppear {
                model.parakeetModels.refresh()
                model.whisperModels.refresh()
            }
        }
    }
}

struct TranscriberStepActions {
    var useApple: () -> Void = {}
    var use: (TranscriptionEngineChoice) -> Void = { _ in }
    var install: (TranscriptionEngineChoice) -> Void = { _ in }
    var cancel: (TranscriptionEngineChoice) -> Void = { _ in }
    var next: () -> Void = {}
}

struct TranscriberStepContent: View {
    var engine: TranscriptionEngineChoice
    var parakeet: ModelSnapshot
    var whisper: ModelSnapshot
    var actions: TranscriberStepActions
    @State private var showsOtherOptions: Bool

    init(engine: TranscriptionEngineChoice, parakeet: ModelSnapshot, whisper: ModelSnapshot, actions: TranscriberStepActions, showsOtherOptions: Bool? = nil) {
        self.engine = engine
        self.parakeet = parakeet
        self.whisper = whisper
        self.actions = actions
        _showsOtherOptions = State(initialValue: showsOtherOptions ?? (engine == .whisper || whisper.state != .notInstalled || whisper.isPaused))
    }

    private var selected: ModelSnapshot? {
        switch engine {
        case .parakeet: parakeet
        case .whisper: whisper
        case .apple: nil
        }
    }

    var body: some View {
        StepLayout(
            eyebrow: "Transcriber",
            title: "Choose how Scout writes down your words.",
            message: "Everything runs on this Mac. You can change this later in Settings."
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 16) {
                    EngineCard(
                        symbol: "bird",
                        title: "\(parakeet.name), on device",
                        subtitle: "\(parakeet.downloadSize) download",
                        message: "Writes the whole transcript again after you stop. Apple still shows your words live.",
                        selected: engine == .parakeet
                    ) {
                        ModelCardAction(model: parakeet, selected: engine == .parakeet, actions: actions)
                    }
                    EngineCard(
                        symbol: "waveform",
                        title: "Built-in Apple transcriber",
                        subtitle: "Ready now · nothing to download",
                        message: "Writes down your words live while you talk.",
                        selected: engine == .apple
                    ) {
                        EmptyView()
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                OtherOptions(expanded: $showsOtherOptions) {
                    WhisperOption(model: whisper, selected: engine == .whisper, actions: actions)
                }
                Spacer(minLength: 0)
            }
        } footer: {
            BackButton()
            Spacer()
            if let selected, selected.state.isBusy {
                Text("\(selected.shortName) keeps installing if you continue.")
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .transition(.opacity)
            }
            if engine != .apple {
                Button("Use Apple", action: actions.useApple)
                    .buttonStyle(SecondaryButtonStyle())
            }
            primary
        }
        .animation(Motion.smooth, value: parakeet)
        .animation(Motion.smooth, value: whisper)
        .animation(Motion.smooth, value: engine)
    }

    @ViewBuilder
    private var primary: some View {
        if let selected, !selected.isInstalled, !selected.state.isBusy {
            Button(Self.installTitle(selected)) { actions.install(selected.choice) }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
        } else {
            Button("Continue", action: actions.next)
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
        }
    }

    static func installTitle(_ model: ModelSnapshot) -> String {
        if model.state.isFailed { return "Try again" }
        if model.isPaused { return "Resume download" }
        return "Download \(model.shortName) (~\(ModelSnapshot.roundedMegabytes(model.downloadBytes)) MB)"
    }
}

private struct EngineCard<Action: View>: View {
    var symbol: String
    var title: String
    var subtitle: String
    var message: String
    var selected: Bool
    @ViewBuilder var action: Action

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                IconOrb(symbol: symbol, size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(Typography.headline)
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(Typography.caption.monospacedDigit())
                        .foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: 8)
                if selected {
                    StateTag(text: "Selected", tone: .neutral)
                        .transition(.opacity)
                }
            }
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            action
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .bottomLeading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .surfaceCard(Palette.surface, radius: Radius.panel, stroke: selected ? Palette.strokeStrong : Palette.hairline)
    }
}

private struct OtherOptions<Content: View>: View {
    @Binding var expanded: Bool
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(Motion.snappy) { expanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text("Other options")
                }
            }
            .buttonStyle(QuietButtonStyle())
            .padding(.leading, -8)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                content
                    .transition(.opacity)
            }
        }
    }
}

private struct WhisperOption: View {
    var model: ModelSnapshot
    var selected: Bool
    var actions: TranscriberStepActions

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            IconOrb(symbol: "text.magnifyingglass", size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(model.name), on device")
                    .font(Typography.headline)
                    .foregroundStyle(Palette.text)
                Text("\(model.downloadSize) download · Writes the whole transcript again after you stop.")
                    .font(Typography.caption.monospacedDigit())
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: 12)
            ModelCardAction(model: model, selected: selected, actions: actions)
                .frame(width: 250, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .surfaceCard(Palette.surface, radius: Radius.card, stroke: selected ? Palette.strokeStrong : Palette.hairline)
    }
}

struct ModelCardAction: View {
    var model: ModelSnapshot
    var selected: Bool
    var actions: TranscriberStepActions

    var body: some View {
        switch model.state {
        case .notInstalled:
            VStack(alignment: .leading, spacing: 8) {
                if model.isPaused {
                    Text(model.pausedLine)
                        .font(Typography.caption.monospacedDigit())
                        .foregroundStyle(Palette.textSecondary)
                } else if selected {
                    Text("Nothing downloads until you choose it.")
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textSecondary)
                }
                if !selected {
                    Button(model.isPaused ? "Resume download" : "Download \(model.shortName)") { actions.install(model.choice) }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        case .downloading, .verifying:
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Text(model.state.isDownloading ? model.downloadingLine : model.verifyingLine)
                        .font(Typography.caption.monospacedDigit())
                        .foregroundStyle(Palette.text)
                        .contentTransition(.numericText())
                    Spacer(minLength: 8)
                    Button("Cancel") { actions.cancel(model.choice) }
                        .buttonStyle(QuietButtonStyle())
                }
                DownloadMeter(progress: model.progress ?? 0)
            }
        case .preparing:
            VStack(alignment: .leading, spacing: 4) {
                PreparingLine(since: model.preparingSince)
                Text(PreparingLine.expectation)
                    .font(Typography.caption)
                    .foregroundStyle(Palette.textSecondary)
            }
        case .installed, .ready:
            if selected {
                HStack(spacing: 8) {
                    Checkmark(size: 20)
                    Text(model.state == .ready ? "Ready" : "Installed")
                        .font(Typography.headline)
                        .foregroundStyle(Palette.text)
                }
            } else {
                Button("Use \(model.shortName)") { actions.use(model.choice) }
                    .buttonStyle(SecondaryButtonStyle())
            }
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        StatusDot(tone: .negative)
                        Text("Scout couldn't set up \(model.shortName).")
                            .font(Typography.headline)
                            .foregroundStyle(Palette.negative)
                    }
                    Text(reason)
                        .font(Typography.caption)
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !selected {
                    Button("Try again") { actions.install(model.choice) }
                        .buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }
}
