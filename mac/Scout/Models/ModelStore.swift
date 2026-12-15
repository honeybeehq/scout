import Foundation
import Observation

nonisolated protocol ModelEngine: TranscriptionEngine {
    var isLoaded: Bool { get async }
    func allowLoading() async
    func unload() async
}

nonisolated struct ModelNotVerified: LocalizedError {
    var errorDescription: String? { "the model files have not been verified yet" }
}

@MainActor
@Observable
final class ModelStore {
    enum State: Equatable {
        case notInstalled
        case downloading(progress: Double)
        case verifying(progress: Double)
        case installed
        case preparing
        case ready
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .downloading, .verifying, .preparing: true
            case .notInstalled, .installed, .ready, .failed: false
            }
        }

        var summary: String {
            switch self {
            case .notInstalled: "not installed"
            case .downloading(let progress): "downloading \(Int(progress * 100))%"
            case .verifying(let progress): "verifying \(Int(progress * 100))%"
            case .installed: "installed, not loaded"
            case .preparing: "preparing"
            case .ready: "ready"
            case .failed(let reason): "failed: \(reason)"
            }
        }

        fileprivate var logStep: Int? {
            switch self {
            case .downloading(let progress), .verifying(let progress): Int(progress * 20)
            default: nil
            }
        }
    }

    let model: PinnedModel
    let folder: URL
    let tokenizerFolder: URL
    let partialFolder: URL
    let managesFolder: Bool
    private let makeEngine: @Sendable (URL, URL) -> any ModelEngine
    private(set) var state: State = .notInstalled {
        didSet {
            guard logsStateChanges, state != oldValue else { return }
            switch (oldValue, state) {
            case (.downloading, .downloading(let progress)), (.verifying, .verifying(let progress)):
                guard oldValue.logStep != state.logStep else { return }
                NSLog("[scout-%@] %@ (%lld of %lld bytes)", model.id, state.summary, Int64(progress * Double(downloadBytes)), downloadBytes)
            case (_, .downloading(let progress)), (_, .verifying(let progress)):
                NSLog("[scout-%@] %@ (%lld of %lld bytes)", model.id, state.summary, Int64(progress * Double(downloadBytes)), downloadBytes)
            default:
                NSLog("[scout-%@] %@", model.id, state.summary)
            }
        }
    }
    private(set) var installedBytes: Int64 = 0
    private(set) var partialBytes: Int64 = 0
    private(set) var preparingSince: Date?
    private var engine: (any ModelEngine)? {
        didSet { verifiedThisLaunch = false }
    }
    private(set) var isLoaded = false
    private(set) var lastLoadSeconds: Double?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var verifiedThisLaunch = false
    @ObservationIgnored private var logsStateChanges = false

    var displayName: String { model.displayName }
    var downloadBytes: Int64 { model.totalBytes }
    var attribution: String { model.attribution }

    init(model: PinnedModel, folder: URL, tokenizerFolder: URL? = nil, managesFolder: Bool = true, makeEngine: @escaping @Sendable (URL, URL) -> any ModelEngine) {
        self.model = model
        self.folder = folder
        self.tokenizerFolder = tokenizerFolder ?? folder
        self.managesFolder = managesFolder
        self.makeEngine = makeEngine
        partialFolder = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + ".partial", isDirectory: true)
        installedBytes = PinnedModelFiles.diskUsage(of: folder)
        partialBytes = PinnedModelFiles.diskUsage(of: partialFolder)
        state = installedEngine() == nil ? .notInstalled : .installed
        NSLog("[scout-%@] %@ at %@", model.id, state.summary, folder.path)
        logsStateChanges = true
    }

    var isInstalled: Bool {
        switch state {
        case .installed, .preparing, .ready: true
        case .notInstalled, .downloading, .verifying, .failed: false
        }
    }

    var readyEngine: (any ModelEngine)? {
        isInstalled ? engine : nil
    }

    func refresh() {
        installedBytes = PinnedModelFiles.diskUsage(of: folder)
        partialBytes = PinnedModelFiles.diskUsage(of: partialFolder)
        guard !state.isBusy else { return }
        if case .failed = state { return }
        state = installedEngine() == nil ? .notInstalled : (isLoaded ? .ready : .installed)
    }

    private func locate(_ file: PinnedFile) -> URL {
        file.isTokenizer ? tokenizerFolder : folder
    }

    private var filesComplete: Bool {
        PinnedModelFiles.isComplete(model.files, in: folder, locate: locate)
    }

    private func installedEngine() -> (any ModelEngine)? {
        guard filesComplete else {
            engine = nil
            return nil
        }
        if engine == nil { engine = makeEngine(folder, tokenizerFolder) }
        return engine
    }

    func download() {
        guard !state.isBusy else { return }
        job = Task { await install() }
    }

    func warmUp() {
        guard !state.isBusy, !isLoaded, let engine = installedEngine() else { return }
        job = Task { await prepare(engine) }
    }

    func cancel() {
        switch state {
        case .downloading, .verifying: job?.cancel()
        case .notInstalled, .installed, .preparing, .ready, .failed: break
        }
    }

    func remove() {
        let running = job
        running?.cancel()
        job = nil
        Task {
            await running?.value
            await engine?.unload()
            engine = nil
            isLoaded = false
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: partialFolder)
            state = .notInstalled
            refresh()
        }
    }

    private func install() async {
        if !filesComplete {
            do {
                try await downloadFiles()
                let partial = partialFolder
                try await verifyFiles(removingMismatches: true) { _ in partial }
                try moveIntoPlace()
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled {
                    NSLog("[scout-%@] download cancelled with %lld bytes kept for resume", model.id, PinnedModelFiles.diskUsage(of: partialFolder))
                    state = .notInstalled
                    refresh()
                    return
                }
                NSLog("[scout-%@] install failed: %@", model.id, error.localizedDescription)
                state = .failed(error.localizedDescription)
                refresh()
                return
            }
        }
        guard let engine = installedEngine() else {
            state = .failed("The model files are incomplete.")
            refresh()
            return
        }
        await prepare(engine)
    }

    private func downloadFiles() async throws {
        partialBytes = PinnedModelFiles.diskUsage(of: partialFolder)
        state = .downloading(progress: fraction(of: partialBytes))
        let downloader = ModelDownloader(files: model.files, destination: partialFolder, tag: model.id) { [weak self] bytes in
            Task { @MainActor in
                guard let self, self.state.isBusy else { return }
                self.partialBytes = bytes
                self.state = .downloading(progress: self.fraction(of: bytes))
            }
        }
        try await Self.detachedCancellable { try await downloader.run() }
    }

    private func fraction(of bytes: Int64) -> Double {
        min(1, Double(bytes) / Double(downloadBytes))
    }

    private static func detachedCancellable(_ body: @escaping @Sendable () async throws -> Void) async throws {
        let work = Task.detached(priority: .utility) { try await body() }
        try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private func verifyFiles(removingMismatches: Bool, locate: @escaping @Sendable (PinnedFile) -> URL) async throws {
        state = .verifying(progress: 0)
        let files = model.files
        let tag = model.id
        let reporter: @Sendable (Int64) -> Void = { [weak self] bytes in
            Task { @MainActor in
                guard let self, self.state.isBusy else { return }
                self.state = .verifying(progress: self.fraction(of: bytes))
            }
        }
        try await Self.detachedCancellable {
            var hashed: Int64 = 0
            var lastReport: Int64 = 0
            for file in files {
                let home = locate(file)
                do {
                    try PinnedModelFiles.verify(file, in: home) { bytes in
                        hashed += bytes
                        if hashed - lastReport >= 8 << 20 {
                            lastReport = hashed
                            reporter(hashed)
                        }
                    }
                } catch let mismatch as PinnedModelFiles.Mismatch {
                    if removingMismatches {
                        try? FileManager.default.removeItem(at: home.appendingPathComponent(file.path))
                        NSLog("[scout-%@] removed %@ after a failed check", tag, file.path)
                    }
                    throw mismatch
                }
            }
        }
    }

    private func verifyInstalledFiles() async throws {
        let started = Date()
        let modelFolder = folder
        let tokenizer = tokenizerFolder
        do {
            try await verifyFiles(removingMismatches: managesFolder) { $0.isTokenizer ? tokenizer : modelFolder }
            NSLog("[scout-%@] verified %d installed files in %.2f s", model.id, model.files.count, Date().timeIntervalSince(started))
        } catch let mismatch as PinnedModelFiles.Mismatch {
            await engine?.unload()
            engine = nil
            isLoaded = false
            if managesFolder, !FileManager.default.fileExists(atPath: partialFolder.path) {
                try? FileManager.default.moveItem(at: folder, to: partialFolder)
            }
            throw mismatch
        }
    }

    private func moveIntoPlace() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        if manager.fileExists(atPath: folder.path) { try manager.removeItem(at: folder) }
        try manager.moveItem(at: partialFolder, to: folder)
    }

    private func prepare(_ engine: any ModelEngine) async {
        if !verifiedThisLaunch {
            do {
                try await verifyInstalledFiles()
                verifiedThisLaunch = true
                await engine.allowLoading()
            } catch {
                NSLog("[scout-%@] installed files failed verification: %@", model.id, error.localizedDescription)
                state = .failed(error.localizedDescription)
                refresh()
                return
            }
        }
        if await engine.isLoaded {
            isLoaded = true
            state = .ready
            refresh()
            return
        }
        state = .preparing
        preparingSince = .now
        defer { preparingSince = nil }
        let started = Date()
        do {
            try await engine.prepare()
            lastLoadSeconds = Date().timeIntervalSince(started)
            isLoaded = true
            state = .ready
        } catch {
            NSLog("[scout-%@] the model did not load: %@", model.id, error.localizedDescription)
            state = .failed("The model did not load: \(error.localizedDescription)")
        }
        refresh()
    }
}
