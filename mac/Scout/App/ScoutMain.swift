import AppKit
import ScoutCore
import SwiftUI

@main
enum ScoutMain {
    static func main() {
        LaunchGuard.refuseLaunchFlagsOnTheReleaseBundle()
        ScoutApp.main()
    }
}

nonisolated enum LaunchGuard {
    static func refuseLaunchFlagsOnTheReleaseBundle() {
        let bundle = Bundle.main.bundleIdentifier ?? "none"
        let resolution = ScoutDataRoot.current
        let flags = ScoutDataRoot.launchFlags(in: ProcessInfo.processInfo.arguments)
        NSLog("[scout-data] defaults domain %@ (%@)", bundle, resolution.isRelease ? "release" : "test build")
        guard resolution.isRelease, !flags.isEmpty else { return }
        if flags.contains(ScoutDataRoot.allowReleaseSimulationFlag) {
            NSLog("[scout-data] WARNING: launch flags on the release bundle, opted in with %@; the release defaults domain %@ and data root %@ are in use", ScoutDataRoot.allowReleaseSimulationFlag, bundle, resolution.root.path)
            return
        }
        let message = "Scout refuses launch flags under the release bundle id \(bundle): \(flags.joined(separator: " ")). Build a test copy with PRODUCT_BUNDLE_IDENTIFIER=com.trmdy.scout.dev.<task> (every xcodebuild line, tests included), or pass \(ScoutDataRoot.allowReleaseSimulationFlag) to use the release defaults and data on purpose."
        NSLog("[scout-data] %@", message)
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(2)
    }
}
