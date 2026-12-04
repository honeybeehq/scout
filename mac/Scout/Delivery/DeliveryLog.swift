import Foundation
import os
import ScoutCore

nonisolated enum DeliveryLog {
    static let subsystem = Bundle.main.bundleIdentifier ?? "com.trmdy.scout"
    private static let logger = Logger(subsystem: subsystem, category: "delivery")
    private static let queue = DispatchQueue(label: "scout.delivery-log")
    private static let limit = 2 * 1024 * 1024

    static var file: URL { ScoutPaths.support.appendingPathComponent("Logs/delivery.log") }

    static func note(_ format: String, _ arguments: CVarArg...) {
        let text = String(format: format, arguments: arguments)
        NSLog("%@", text)
        logger.notice("\(text, privacy: .public)")
        let line = "\(Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))) \(text)\n"
        let url = file
        queue.async {
            let manager = FileManager.default
            try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let size = (try? manager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue, size > limit {
                let older = url.deletingPathExtension().appendingPathExtension("1.log")
                try? manager.removeItem(at: older)
                try? manager.moveItem(at: url, to: older)
            }
            guard let data = line.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url, options: .atomic)
            }
        }
    }
}
