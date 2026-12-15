import Foundation

extension AppModel {
    func modelSnapshot(for choice: TranscriptionEngineChoice) -> ModelSnapshot? {
        modelStore(for: choice)?.snapshot(as: choice)
    }

    func modelActions(for choice: TranscriptionEngineChoice) -> ModelActions {
        ModelActions(
            download: { [weak self] in self?.install(choice) },
            cancel: { [weak self] in self?.modelStore(for: choice)?.cancel() },
            remove: { [weak self] in self?.removeModel(choice) }
        )
    }

    func useAppleTranscriber() {
        preferences.transcriptionEngine = .apple
        whisperModels.cancel()
        parakeetModels.cancel()
    }

    func use(_ choice: TranscriptionEngineChoice) {
        preferences.transcriptionEngine = choice
    }

    func install(_ choice: TranscriptionEngineChoice) {
        preferences.transcriptionEngine = choice
        modelStore(for: choice)?.download()
    }

    func removeModel(_ choice: TranscriptionEngineChoice) {
        confirmingModelRemoval = nil
        if preferences.transcriptionEngine == choice { preferences.transcriptionEngine = .apple }
        modelStore(for: choice)?.remove()
    }

    func openVoiceSettings() {
        requestedSettingsPane = .voice
        openSettingsWindow?()
    }
}
