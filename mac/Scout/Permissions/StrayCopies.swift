import Foundation
import Security

nonisolated struct StrayCopy: Encodable, Sendable {
    var path: String
    var version: String?
    var build: String?
    var signedLikeThisScout: Bool
}

enum StrayCopies {
    private(set) static var found: [StrayCopy] = []

    static func scan() {
        Task.detached(priority: .utility) {
            let copies = list()
            for copy in copies {
                NSLog("[scout-permissions] stray copy of Scout %@ (%@) at %@, signed like this Scout: %@", copy.version ?? "?", copy.build ?? "?", copy.path, copy.signedLikeThisScout ? "yes" : "no")
            }
            await MainActor.run { found = copies }
        }
    }

    nonisolated private static func list() -> [StrayCopy] {
        let manager = FileManager.default
        guard let identifier = Bundle.main.bundleIdentifier,
              let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let folders = try? manager.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil)
        else { return [] }
        let requirement = ownRequirement()
        return folders
            .filter { $0.lastPathComponent.hasPrefix("com.apple.SwiftUI.Drag-") }
            .flatMap { (try? manager.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension == "app" }
            .compactMap { app in
                guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
                      info["CFBundleIdentifier"] as? String == identifier
                else { return nil }
                return StrayCopy(
                    path: app.path,
                    version: info["CFBundleShortVersionString"] as? String,
                    build: info["CFBundleVersion"] as? String,
                    signedLikeThisScout: satisfies(app, requirement)
                )
            }
    }

    nonisolated private static func ownRequirement() -> SecRequirement? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess
        else { return nil }
        return requirement
    }

    nonisolated private static func satisfies(_ app: URL, _ requirement: SecRequirement?) -> Bool {
        var code: SecStaticCode?
        guard let requirement, SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources | kSecCSDoNotValidateExecutable), requirement) == errSecSuccess
    }
}
