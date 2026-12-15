import AppKit
import SwiftUI

enum EngineGallery {
    static var directory: URL? {
        let prefix = "--engine-gallery="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { URL(fileURLWithPath: String($0.dropFirst(prefix.count)), isDirectory: true) }
    }

    private static let megabyte: Int64 = 1_000_000

    private static func snapshot(_ choice: TranscriptionEngineChoice, _ state: ModelStore.State, partial: Int64 = 0, since: Date? = nil) -> ModelSnapshot {
        let model = choice == .whisper ? WhisperPins.model : ParakeetPins.model
        let installed: Bool = switch state {
        case .installed, .preparing, .ready: true
        default: false
        }
        return ModelSnapshot(choice: choice, name: model.displayName, state: state, installedBytes: installed ? model.totalBytes : 0, partialBytes: partial, preparingSince: since, downloadBytes: model.totalBytes, attribution: model.attribution)
    }

    private static func parakeet(_ state: ModelStore.State, partial: Int64 = 0, since: Date? = nil) -> ModelSnapshot {
        snapshot(.parakeet, state, partial: partial, since: since)
    }

    private static func whisper(_ state: ModelStore.State, partial: Int64 = 0) -> ModelSnapshot {
        snapshot(.whisper, state, partial: partial)
    }

    private struct OnboardingFixture {
        var name: String
        var engine: TranscriptionEngineChoice
        var parakeet: ModelSnapshot
        var whisper: ModelSnapshot
        var otherOptions = false
    }

    private static var onboarding: [OnboardingFixture] {
        [
            .init(name: "01-offer", engine: .parakeet, parakeet: parakeet(.notInstalled), whisper: whisper(.notInstalled)),
            .init(name: "02-other-options", engine: .parakeet, parakeet: parakeet(.notInstalled), whisper: whisper(.notInstalled), otherOptions: true),
            .init(name: "03-downloading", engine: .parakeet, parakeet: parakeet(.downloading(progress: 0.42)), whisper: whisper(.notInstalled)),
            .init(name: "04-verifying", engine: .parakeet, parakeet: parakeet(.verifying(progress: 0.7)), whisper: whisper(.notInstalled)),
            .init(name: "05-preparing", engine: .parakeet, parakeet: parakeet(.preparing, since: .now.addingTimeInterval(-42)), whisper: whisper(.notInstalled)),
            .init(name: "06-ready", engine: .parakeet, parakeet: parakeet(.ready), whisper: whisper(.notInstalled)),
            .init(name: "07-paused", engine: .parakeet, parakeet: parakeet(.notInstalled, partial: 190 * megabyte), whisper: whisper(.notInstalled)),
            .init(name: "08-failed", engine: .parakeet, parakeet: parakeet(.failed("The network connection was lost."), partial: 120 * megabyte), whisper: whisper(.notInstalled)),
            .init(name: "09-whisper-downloading", engine: .whisper, parakeet: parakeet(.notInstalled), whisper: whisper(.downloading(progress: 0.3)), otherOptions: true),
            .init(name: "10-apple-chosen", engine: .apple, parakeet: parakeet(.notInstalled), whisper: whisper(.notInstalled)),
        ]
    }

    private struct SettingsFixture {
        var name: String
        var engine: TranscriptionEngineChoice
        var parakeet: ModelSnapshot
        var whisper: ModelSnapshot
        var confirming: TranscriptionEngineChoice? = nil
    }

    private static var settings: [SettingsFixture] {
        [
            .init(name: "01-parakeet-not-installed", engine: .parakeet, parakeet: parakeet(.notInstalled), whisper: whisper(.notInstalled)),
            .init(name: "02-apple", engine: .apple, parakeet: parakeet(.notInstalled), whisper: whisper(.notInstalled)),
            .init(name: "03-downloading", engine: .parakeet, parakeet: parakeet(.downloading(progress: 0.42)), whisper: whisper(.notInstalled)),
            .init(name: "04-paused", engine: .parakeet, parakeet: parakeet(.notInstalled, partial: 190 * megabyte), whisper: whisper(.notInstalled)),
            .init(name: "05-verifying", engine: .parakeet, parakeet: parakeet(.verifying(progress: 0.7)), whisper: whisper(.notInstalled)),
            .init(name: "06-preparing", engine: .parakeet, parakeet: parakeet(.preparing, since: .now.addingTimeInterval(-42)), whisper: whisper(.notInstalled)),
            .init(name: "07-ready", engine: .parakeet, parakeet: parakeet(.ready), whisper: whisper(.notInstalled)),
            .init(name: "08-remove-confirm", engine: .parakeet, parakeet: parakeet(.ready), whisper: whisper(.notInstalled), confirming: .parakeet),
            .init(name: "09-failed", engine: .parakeet, parakeet: parakeet(.failed("Encoder.mlmodelc/weights/weight.bin failed its SHA-256 check"), partial: 226 * megabyte), whisper: whisper(.notInstalled)),
            .init(name: "10-whisper-kept", engine: .whisper, parakeet: parakeet(.notInstalled), whisper: whisper(.ready)),
            .init(name: "11-both-installed", engine: .parakeet, parakeet: parakeet(.ready), whisper: whisper(.installed)),
        ]
    }

    private static var finishing: [(String, FinishingProgress)] {
        let parakeet = ParakeetPins.engineName
        let whisper = WhisperPins.engineName
        let apple = "Apple.file"
        return [
            ("1-loading", FinishingProgress(phase: .preparing, engine: parakeet, fraction: 0, estimatedSeconds: 3)),
            ("2-transcribing", FinishingProgress(phase: .transcribing, engine: whisper, fraction: 0.4, estimatedSeconds: 45)),
            ("3-writing", FinishingProgress(phase: .writing, engine: parakeet, fraction: 1, estimatedSeconds: 3)),
            ("4-fallback", FinishingProgress(phase: .transcribing, engine: apple, fraction: 0.3, estimatedSeconds: 30, fallbacks: [FallbackEvent(from: parakeet, to: apple, reason: .timedOut, detail: "")])),
            ("5-not-downloaded", FinishingProgress(phase: .transcribing, engine: apple, fraction: 0.6, estimatedSeconds: 30, fallbacks: [FallbackEvent(from: parakeet, to: apple, reason: .notInstalled, detail: "model is not installed")])),
            ("6-kept-live", FinishingProgress(phase: .writing, engine: apple, fraction: 1, estimatedSeconds: 30, fallbacks: [FallbackEvent(from: apple, to: "live transcript", reason: .underHalfOfLive, detail: "")])),
            ("7-cancelled", FinishingProgress(phase: .transcribing, engine: apple, fraction: 0.1, estimatedSeconds: 30, fallbacks: [FallbackEvent(from: parakeet, to: apple, reason: .cancelled, detail: "")])),
        ]
    }

    static func run(model: AppModel, into directory: URL) async {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? await Task.sleep(for: .milliseconds(300))
        for scheme in DesignGallery.schemes {
            NSApp.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            try? await Task.sleep(for: .milliseconds(80))
            for size in UISize.allCases {
                let suffix = "\(scheme == .dark ? "dark" : "light")-\(size.rawValue)"
                for fixture in onboarding {
                    let view = OnboardingFrame(fixture: fixture).environment(model).scaled(by: size.scale)
                    render(view, scheme: scheme, to: directory.appendingPathComponent("onboarding-\(fixture.name)-\(suffix).png"))
                }
                for fixture in settings {
                    let view = SettingsFrame(fixture: fixture).scaled(by: size.scale)
                    render(view, scheme: scheme, to: directory.appendingPathComponent("settings-\(fixture.name)-\(suffix).png"))
                }
                let offer = MenuBarPanelState(parakeetOffer: "On device, about \(ModelSnapshot.roundedMegabytes(ParakeetPins.model.totalBytes)) MB. Nothing downloads until you set it up.")
                render(MenuBarPanelContent(state: offer, segmentation: .constant(.automatic), actions: MenuBarPanelActions()).scaled(by: size.scale), scheme: scheme, to: directory.appendingPathComponent("menu-parakeet-offer-\(suffix).png"))
                for (name, progress) in finishing {
                    let picker = TargetPickerModel()
                    picker.reset()
                    picker.finishing = progress
                    let view = TargetPickerView().environment(picker).frame(width: TargetPickerController.size.width, height: TargetPickerController.size.height).scaled(by: size.scale)
                    render(view, scheme: scheme, to: directory.appendingPathComponent("finishing-\(name)-\(suffix).png"))
                }
            }
        }
        NSApp.terminate(nil)
    }

    private static func render(_ view: some View, scheme: ColorScheme, to url: URL) {
        let renderer = ImageRenderer(content: view.environment(\.stillRender, true).environment(\.colorScheme, scheme))
        renderer.scale = 2
        guard let image = renderer.cgImage else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
    }

    private struct OnboardingFrame: View {
        var fixture: OnboardingFixture

        var body: some View {
            ZStack {
                SignalBackdrop(intensity: OnboardingModel.Step.transcriber.glowIntensity)
                VStack(spacing: 0) {
                    StepRail(current: .transcriber)
                        .padding(.top, 22)
                    TranscriberStepContent(engine: fixture.engine, parakeet: fixture.parakeet, whisper: fixture.whisper, actions: TranscriberStepActions(), showsOtherOptions: fixture.otherOptions)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: OnboardingView.size.width, height: OnboardingView.size.height)
        }
    }

    private struct SettingsFrame: View {
        var fixture: SettingsFixture

        var body: some View {
            TranscriberSettingsContent(engine: .constant(fixture.engine), models: [fixture.parakeet, fixture.whisper], actions: { _ in ModelActions() }, confirmingRemove: .constant(fixture.confirming))
                .padding(20)
                .frame(width: SettingsView.size.width, alignment: .top)
                .background(Palette.canvas)
        }
    }
}
