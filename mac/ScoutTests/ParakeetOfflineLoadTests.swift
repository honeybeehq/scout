import Foundation
import XCTest

nonisolated enum ParakeetTestFolders {
    static let variable = "SCOUT_PARAKEET_MODEL_FOLDER"

    static func model() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment[variable] else {
            throw XCTSkip("SKIPPED, NOT PASSED: \(variable) is not set. Export it as an environment variable (TEST_RUNNER_\(variable)=… in the shell before xcodebuild test, not as a build setting) pointing at the verified Parakeet folder.")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent(ParakeetPins.vocabulary).path) else {
            throw XCTSkip("SKIPPED, NOT PASSED: \(variable)=\(path) has no \(ParakeetPins.vocabulary); point it at the verified Parakeet folder.")
        }
        return folder
    }
}

nonisolated final class ParakeetOfflineLoadTests: XCTestCase {
    override func setUp() {
        super.setUp()
        NetworkBlock.reset()
        URLProtocol.registerClass(NetworkBlock.self)
    }

    override func tearDown() {
        URLProtocol.unregisterClass(NetworkBlock.self)
        super.tearDown()
    }

    func testModelLoadsWithoutAnyNetworkRequest() async throws {
        let engine = ParakeetEngine(modelFolder: try ParakeetTestFolders.model())
        await engine.allowLoading()
        try await engine.prepare()
        let loaded = await engine.isLoaded
        XCTAssertTrue(loaded, "FluidAudio did not finish loading")
        XCTAssertEqual(NetworkBlock.attempted, [], "FluidAudio reached for the network while loading: \(NetworkBlock.attempted)")
        await engine.unload()
    }

    func testMissingFileFailsInsteadOfFetching() async throws {
        let model = try ParakeetTestFolders.model()
        let partial = FileManager.default.temporaryDirectory.appendingPathComponent("scout-parakeet-partial-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: partial) }
        for name in ParakeetPins.requiredFolders.dropLast() {
            try FileManager.default.createSymbolicLink(at: partial.appendingPathComponent(name), withDestinationURL: model.appendingPathComponent(name))
        }
        let engine = ParakeetEngine(modelFolder: partial)
        await engine.allowLoading()
        do {
            try await engine.prepare()
            XCTFail("loading succeeded without every pinned file")
        } catch {
            let loaded = await engine.isLoaded
            XCTAssertFalse(loaded)
        }
        XCTAssertEqual(NetworkBlock.attempted, [], "a missing file must fail locally, never fetch: \(NetworkBlock.attempted)")
    }

    func testPinnedTableMatchesTheVerifiedFiles() throws {
        let model = try ParakeetTestFolders.model()
        XCTAssertEqual(ParakeetPins.model.files.count, 22)
        XCTAssertEqual(ParakeetPins.model.totalBytes, 464_413_250)
        for file in ParakeetPins.model.files {
            XCTAssertTrue(file.url.absoluteString.hasPrefix("https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v2-coreml/resolve/\(ParakeetPins.revision)/"), file.url.absoluteString)
            XCTAssertNoThrow(try PinnedModelFiles.verify(file, in: model), file.path)
        }
    }

    func testResolvedFluidAudioIsThePinnedFork() throws {
        let here = URL(fileURLWithPath: #filePath)
        let resolved = here.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Scout.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        let data = try Data(contentsOf: resolved)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let pins = try XCTUnwrap(json["pins"] as? [[String: Any]])
        let pin = try XCTUnwrap(pins.first { ($0["identity"] as? String) == "fluidaudio" }, "no fluidaudio pin in Package.resolved")
        let state = try XCTUnwrap(pin["state"] as? [String: Any])
        XCTAssertEqual(pin["location"] as? String, FluidAudioPins.forkRepository)
        XCTAssertEqual(state["version"] as? String, FluidAudioPins.forkVersion)
        XCTAssertEqual(state["revision"] as? String, FluidAudioPins.forkRevision, "Package.resolved pins a different FluidAudio commit than whisper-pins.md §7.7")
    }
}
