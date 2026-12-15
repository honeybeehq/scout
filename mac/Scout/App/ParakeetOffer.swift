import Foundation
import Observation

@Observable
final class ParakeetOffer {
    enum Stage: String {
        case none
        case armed
        case due
        case done
    }

    private static let key = "voice.parakeetOffer"
    private let defaults: UserDefaults

    private(set) var stage: Stage {
        didSet {
            guard stage != oldValue else { return }
            defaults.set(stage.rawValue, forKey: Self.key)
            NSLog("[scout-engine] Parakeet offer %@ → %@", oldValue.rawValue, stage.rawValue)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        stage = Stage(rawValue: defaults.string(forKey: Self.key) ?? "") ?? .none
    }

    func arm() {
        if stage == .none { stage = .armed }
    }

    func sessionFinished() {
        if stage == .armed { stage = .due }
    }

    func close() {
        if stage == .due { stage = .done }
    }

    func isShown(engine: TranscriptionEngineChoice, parakeetInstalled: Bool, isScouting: Bool) -> Bool {
        stage == .due && engine == .apple && !parakeetInstalled && !isScouting
    }
}

enum EngineMigration {
    private static let key = "voice.engineMigration"

    static func run(preferences: Preferences, offer: ParakeetOffer, defaults: UserDefaults = .standard) {
        guard defaults.integer(forKey: key) < 1 else { return }
        defaults.set(1, forKey: key)
        let stored = Bundle.main.bundleIdentifier.flatMap { defaults.persistentDomain(forName: $0)?["voice.engine"] as? String }
        let onboarded = defaults.bool(forKey: "onboarding.complete")
        switch stored {
        case nil where onboarded:
            defaults.set(TranscriptionEngineChoice.apple.rawValue, forKey: "voice.engine")
            if TranscriptionEngineChoice.requested == nil { preferences.transcriptionEngine = .apple }
            offer.arm()
        case TranscriptionEngineChoice.apple.rawValue?:
            offer.arm()
        default:
            break
        }
        NSLog("[scout-engine] migration: stored engine %@, onboarded %@ → engine %@, Parakeet offer %@", stored ?? "none", onboarded ? "yes" : "no", preferences.transcriptionEngine.rawValue, offer.stage.rawValue)
    }
}
