import CryptoKit
import Foundation

nonisolated struct PinnedFile: Hashable, Sendable {
    var path: String
    var bytes: Int64
    var sha256: String
    var url: URL
}

nonisolated struct PinnedModel: Sendable {
    var id: String
    var displayName: String
    var engineName: String
    var folderName: String
    var installName: String
    var files: [PinnedFile]
    var attribution: String

    var totalBytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    func installFolder(under support: URL) -> URL {
        support.appendingPathComponent("Models/\(folderName)/\(installName)", isDirectory: true)
    }

    static func files(base: String, _ entries: [(String, Int64, String)]) -> [PinnedFile] {
        entries.map { PinnedFile(path: $0.0, bytes: $0.1, sha256: $0.2, url: URL(string: base + $0.0)!) }
    }
}

nonisolated enum PinnedModelFiles {
    struct Mismatch: LocalizedError {
        var path: String
        var detail: String

        var errorDescription: String? { "\(path) \(detail)" }
    }

    static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64
    }

    static func isComplete(_ files: [PinnedFile], in folder: URL, locate: (PinnedFile) -> URL) -> Bool {
        files.allSatisfy { size(of: locate($0).appendingPathComponent($0.path)) == $0.bytes }
    }

    static func diskUsage(of folder: URL) -> Int64 {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    static func verify(_ file: PinnedFile, in folder: URL, progress: (Int64) -> Void = { _ in }) throws {
        let url = folder.appendingPathComponent(file.path)
        guard size(of: url) == file.bytes else {
            throw Mismatch(path: file.path, detail: "has \(size(of: url) ?? 0) bytes, expected \(file.bytes)")
        }
        let digest = try sha256(of: url, progress: progress)
        guard digest == file.sha256 else {
            NSLog("[scout-models] rejected %@: sha256 %@, expected %@", file.path, digest, file.sha256)
            throw Mismatch(path: file.path, detail: "failed its SHA-256 check")
        }
    }

    static func sha256(of url: URL, progress: (Int64) -> Void = { _ in }) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: 4 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
            progress(Int64(chunk.count))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
