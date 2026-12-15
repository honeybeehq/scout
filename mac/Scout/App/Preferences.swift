import AppKit
import Observation
import ScoutCore

enum Segmentation: String, CaseIterable, Identifiable {
    case automatic
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .manual: "Manual"
        }
    }

    var explanation: String {
        switch self {
        case .automatic: "Scout starts a new task when you pause, move on, switch apps or point somewhere else."
        case .manual: "Scout only starts a new task when you press the break shortcut or say “new task”."
        }
    }
}

enum ReviewOpening: String, CaseIterable, Identifiable {
    case always
    case whenNeeded
    case never

    var id: String { rawValue }

    var title: String {
        switch self {
        case .always: "Always"
        case .whenNeeded: "When tasks are waiting"
        case .never: "Never"
        }
    }
}

enum ColorMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var appearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    static var requested: ColorMode? {
        let prefix = "--appearance="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.flatMap { ColorMode(rawValue: String($0.dropFirst(prefix.count))) }
    }
}

enum UISize: String, CaseIterable, Identifiable {
    case small
    case standard
    case large
    case extraLarge

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: "Small"
        case .standard: "Default"
        case .large: "Large"
        case .extraLarge: "Extra large"
        }
    }

    var scale: CGFloat {
        switch self {
        case .small: 0.86
        case .standard: 1
        case .large: 1.15
        case .extraLarge: 1.25
        }
    }

    static var requested: UISize? {
        let prefix = "--ui-size="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.flatMap { UISize(rawValue: String($0.dropFirst(prefix.count))) }
    }
}

enum TranscriptionEngineChoice: String, CaseIterable, Identifiable {
    case parakeet
    case whisper
    case apple

    var id: String { rawValue }

    static let defaultChoice: TranscriptionEngineChoice = .parakeet

    var title: String {
        switch self {
        case .apple: "Built-in Apple transcriber"
        case .whisper: WhisperPins.displayName
        case .parakeet: ParakeetPins.displayName
        }
    }

    var explanation: String {
        switch self {
        case .apple: "Transcribes live on this Mac with Apple's speech recognizer."
        case .whisper: "Transcribes the whole recording again on this Mac with Whisper once you stop. Needs a one-time download of about 650 MB."
        case .parakeet: "Transcribes the whole recording again on this Mac with Parakeet once you stop. Needs a one-time download of about 465 MB."
        }
    }

    var usesDownloadedModel: Bool {
        self != .apple
    }

    static var requested: TranscriptionEngineChoice? {
        let prefix = "--transcription-engine="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.flatMap { TranscriptionEngineChoice(rawValue: String($0.dropFirst(prefix.count))) }
    }
}

@Observable
final class Preferences {
    private let defaults = UserDefaults.standard

    var autoSend: Bool {
        didSet { defaults.set(autoSend, forKey: "delivery.autoSend") }
    }

    var autoSendDelay: Double {
        didSet { defaults.set(autoSendDelay, forKey: "delivery.autoSendDelay") }
    }

    var defaultAgent: String {
        didSet { defaults.set(defaultAgent, forKey: "delivery.defaultAgent") }
    }

    var immediateShortcut: KeyShortcut {
        didSet { defaults.set(try? JSONEncoder().encode(immediateShortcut), forKey: "delivery.immediateShortcut") }
    }

    var basketQuietMinutes: Int {
        didSet { defaults.set(basketQuietMinutes, forKey: "basket.quietMinutes") }
    }

    static let basketQuietChoices = [0, 5, 10, 15, 30, 60]

    var includeClips: Bool {
        didSet { defaults.set(includeClips, forKey: "capture.includeClips") }
    }

    var segmentation: Segmentation {
        didSet { defaults.set(segmentation.rawValue, forKey: "scouting.segmentation") }
    }

    var reviewOpening: ReviewOpening {
        didSet { defaults.set(reviewOpening.rawValue, forKey: "review.opening") }
    }

    var uiSize: UISize {
        didSet {
            defaults.set(uiSize.rawValue, forKey: "appearance.uiSize")
            if uiSize != oldValue { NotificationCenter.default.post(name: LiveUIScale.changed, object: nil) }
        }
    }

    var keepsDebugData: Bool {
        didSet { defaults.set(keepsDebugData, forKey: "debug.keepData") }
    }

    var colorMode: ColorMode {
        didSet {
            defaults.set(colorMode.rawValue, forKey: "appearance.colorMode")
            applyAppearance()
        }
    }

    func applyAppearance() {
        NSApp?.appearance = colorMode.appearance
    }

    var transcriptionEngine: TranscriptionEngineChoice {
        didSet { defaults.set(transcriptionEngine.rawValue, forKey: "voice.engine") }
    }

    var transcriptionModule: TranscriptionModule {
        didSet { defaults.set(transcriptionModule.rawValue, forKey: "voice.module") }
    }

    var transcriptionLocale: String {
        didSet { defaults.set(transcriptionLocale, forKey: "voice.locale") }
    }

    var transcriptionTerms: String {
        didSet { defaults.set(transcriptionTerms, forKey: "voice.terms") }
    }

    var transcriptionTermList: [String] {
        SpeechContextTerms.userTerms(from: transcriptionTerms)
    }

    static let agents = ["claude", "codex", "grok", "kimi"]

    init() {
        defaults.register(defaults: [
            "delivery.autoSend": true,
            "delivery.autoSendDelay": 5.0,
            "delivery.defaultAgent": "claude",
            "capture.includeClips": true,
            "basket.quietMinutes": 0,
            "scouting.segmentation": Segmentation.automatic.rawValue,
            "review.opening": ReviewOpening.whenNeeded.rawValue,
            "appearance.uiSize": UISize.standard.rawValue,
            "appearance.colorMode": ColorMode.system.rawValue,
            "voice.engine": TranscriptionEngineChoice.defaultChoice.rawValue,
            "voice.module": TranscriptionModule.speech.rawValue,
            "voice.locale": TranscriptionLocale.automatic,
            "voice.terms": "",
            "debug.keepData": !ScoutDataRoot.current.isRelease,
        ])
        autoSend = defaults.bool(forKey: "delivery.autoSend")
        autoSendDelay = defaults.double(forKey: "delivery.autoSendDelay")
        defaultAgent = defaults.string(forKey: "delivery.defaultAgent") ?? "claude"
        immediateShortcut = defaults.data(forKey: "delivery.immediateShortcut").flatMap { try? JSONDecoder().decode(KeyShortcut.self, from: $0) } ?? .immediateSend
        includeClips = defaults.bool(forKey: "capture.includeClips")
        basketQuietMinutes = ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--basket-quiet-minutes=") }.flatMap { Int($0.dropFirst("--basket-quiet-minutes=".count)) } ?? defaults.integer(forKey: "basket.quietMinutes")
        segmentation = Segmentation(rawValue: defaults.string(forKey: "scouting.segmentation") ?? "") ?? .automatic
        reviewOpening = ReviewOpening(rawValue: defaults.string(forKey: "review.opening") ?? "") ?? .whenNeeded
        keepsDebugData = defaults.bool(forKey: "debug.keepData")
        uiSize = UISize.requested ?? UISize(rawValue: defaults.string(forKey: "appearance.uiSize") ?? "") ?? .standard
        colorMode = ColorMode.requested ?? ColorMode(rawValue: defaults.string(forKey: "appearance.colorMode") ?? "") ?? .system
        transcriptionEngine = TranscriptionEngineChoice.requested ?? TranscriptionEngineChoice(rawValue: defaults.string(forKey: "voice.engine") ?? "") ?? .defaultChoice
        transcriptionModule = TranscriptionModule(rawValue: defaults.string(forKey: "voice.module") ?? "") ?? .speech
        transcriptionLocale = defaults.string(forKey: "voice.locale") ?? TranscriptionLocale.automatic
        transcriptionTerms = defaults.string(forKey: "voice.terms") ?? ""
        applyAppearance()
    }
}
