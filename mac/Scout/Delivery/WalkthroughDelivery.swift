import CryptoKit
import Foundation
import ScoutCore

nonisolated enum ScoutUUID {
    static let namespace = UUID(uuidString: "e0aaba76-1ff7-5558-a034-b585db29a50a")!

    static func v5(_ name: String, namespace: UUID = ScoutUUID.namespace) -> String {
        var hasher = Insecure.SHA1()
        withUnsafeBytes(of: namespace.uuid) { hasher.update(bufferPointer: $0) }
        hasher.update(data: Data(name.utf8))
        var bytes = Array(hasher.finalize().prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7], bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
        return uuid.uuidString.lowercased()
    }
}

enum DeliveryMode: String, Sendable {
    case paste
    case send
}

struct DeliveryOutcome: Sendable {
    enum Route: String, Sendable {
        case apiary
        case hive
        case dryRun
    }

    var route: Route
    var mode: DeliveryMode
    var title: String
    var deliveryID: String
    var messageID: String
    var deduped: Bool
    var fallbackReason: String?
    var roundTripMs: Double
    var tracksDrops = false

    var confirmation: String {
        switch route {
        case .apiary: mode == .paste ? "Pasted into \(title)" : "Sent to \(title)"
        case .hive: deduped ? "Already sent to \(title)" : "Sent to \(title)"
        case .dryRun: "Dry run: not sent to \(title)"
        }
    }
}

struct WalkthroughDelivery {
    struct Failure: LocalizedError {
        var code: String
        var message: String
        var rejected = false
        var errorDescription: String? { message }

        static func unpasted(_ code: String) -> Failure {
            let message = switch code {
            case "absent": "Apiary isn't running"
            case "noRenderer": "No Apiary window is open"
            default: "Apiary didn't answer in time"
            }
            return Failure(code: code, message: message)
        }
    }

    let apiary: ApiaryBridge
    let hive: HiveClient

    static func urgency(_ intent: ScoutEnvelope.Intent) -> String {
        intent == .immediate ? "now" : "next"
    }

    static func deliveryID(walkthrough: String, target: ApiaryTarget, mode: DeliveryMode, intent: ScoutEnvelope.Intent = .polish) -> String {
        "scout:\(walkthrough):\(target.kind):\(target.id):\(mode.rawValue)" + (intent == .immediate ? ":immediate" : "")
    }

    static let transientRefusals = ["still being written", "no walkthrough.json in that folder", "no walkthrough at that path", "walkthrough.json is missing", "walkthrough.md is missing", "is not finished", "walkthrough.json is not JSON"]
    static let finishingWait: Duration = .seconds(90)
    static let refusalRetryWindow: Duration = .seconds(30)

    nonisolated static func isBundle(_ directory: URL) -> Bool {
        let name = directory.lastPathComponent
        return name.hasPrefix("wt_") && !name.hasSuffix(WalkthroughBundle.partialSuffix)
    }

    static let retiredNoteHeader = "[Attached note: "

    static func refreshText(_ directory: URL) {
        let text = directory.appendingPathComponent(WalkthroughBundle.textName)
        guard let current = try? String(contentsOf: text, encoding: .utf8), current.hasPrefix(retiredNoteHeader),
              let data = try? Data(contentsOf: directory.appendingPathComponent(WalkthroughBundle.entryName)),
              let walkthrough = try? JSONDecoder().decode(Walkthrough.self, from: data)
        else { return }
        do {
            try Data(WalkthroughText.render(walkthrough, bundle: directory).utf8).write(to: text, options: .atomic)
            DeliveryLog.note("[scout-delivery] rewrote %@'s note text in the form Apiary reads", walkthrough.id)
        } catch {
            DeliveryLog.note("[scout-delivery] couldn't rewrite %@'s note text: %@", walkthrough.id, error.localizedDescription)
        }
    }

    static func isReady(_ directory: URL) -> Bool {
        let manager = FileManager.default
        return isBundle(directory)
            && manager.fileExists(atPath: directory.appendingPathComponent(WalkthroughBundle.entryName).path)
            && manager.fileExists(atPath: directory.appendingPathComponent(WalkthroughBundle.textName).path)
    }

    static func waitUntilReady(_ directory: URL, within limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !isReady(directory) {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return true
    }

    static func isTransient(_ error: ApiaryBridgeError) -> Bool {
        guard case .refused(let code, let message) = error, code == "bundleInvalid" || code == "bundleNotFound" else { return false }
        return transientRefusals.contains { message.contains($0) }
    }

    static func refusal(_ error: ApiaryBridgeError) -> Failure {
        let message = (error.errorDescription ?? error.code).trimmingCharacters(in: CharacterSet(charactersIn: ". \n"))
        switch error.code {
        case "bundleInvalid", "bundleNotFound", "outsideRoot":
            return Failure(code: error.code, message: "Apiary couldn't open the recording: \(message)", rejected: true)
        default:
            return Failure(code: error.code, message: message, rejected: true)
        }
    }

    static func deliveryKey(walkthrough: String, batch: String?) -> String {
        guard let batch, batch != walkthrough else { return walkthrough }
        return "\(batch):\(walkthrough)"
    }

    func deliver(bundle directory: URL, walkthrough: String, envelope: ScoutEnvelope, to target: ApiaryTarget, mode: DeliveryMode, viaApiary: Bool, dryRun: Bool) async throws -> DeliveryOutcome {
        let deliveryID = Self.deliveryID(walkthrough: Self.deliveryKey(walkthrough: walkthrough, batch: envelope.batchId), target: target, mode: mode, intent: envelope.intent)
        let messageID = ScoutUUID.v5(deliveryID)
        let started = ContinuousClock.now
        func outcome(_ route: DeliveryOutcome.Route, title: String, deduped: Bool = false, reason: String? = nil) -> DeliveryOutcome {
            DeliveryOutcome(route: route, mode: mode, title: title, deliveryID: deliveryID, messageID: messageID, deduped: deduped, fallbackReason: reason, roundTripMs: ApiaryBridge.milliseconds(ContinuousClock.now - started))
        }
        if dryRun {
            DeliveryLog.note("[scout-delivery] dry run: not delivering %@ to %@ %@ as %@", walkthrough, target.kind, target.id, envelope.intent.rawValue)
            return outcome(.dryRun, title: target.title, reason: "dry run")
        }
        var reason = "apiary absent"
        if !viaApiary, mode == .paste {
            throw Failure.unpasted("absent")
        }
        if Self.isBundle(directory), !Self.isReady(directory) {
            DeliveryLog.note("[scout-delivery] %@ is still finishing; %@ waits for it", walkthrough, deliveryID)
            guard await Self.waitUntilReady(directory, within: Self.finishingWait) else {
                throw Failure(code: "stillFinishing", message: "The recording didn't finish saving, so it wasn't sent", rejected: true)
            }
        }
        if Self.isBundle(directory) { Self.refreshText(directory) }
        if viaApiary {
            var fields: [String: JSONValue] = [
                "deliveryId": .string(deliveryID),
                "bundlePath": .string(directory.path),
                "target": target.reference,
                "mode": .string(mode.rawValue),
                "urgency": .string(Self.urgency(envelope.intent)),
                "envelope": envelope.json,
            ]
            if envelope.routeReason != .proof { fields["note"] = .string(envelope.note) }
            let params: JSONValue = .object(fields)
            do {
                let answer = try await deliverRetryingTransient(params, directory: directory, deliveryID: deliveryID)
                var title = target.title
                if case .object(let resolved)? = answer["target"], case .string(let name)? = resolved["title"], !name.isEmpty { title = name }
                if case .string(let returned)? = answer["messageId"], returned != messageID {
                    throw Failure(code: "messageIdMismatch", message: "Apiary derived \(returned), Scout derived \(messageID).")
                }
                var delivered = outcome(.apiary, title: title)
                delivered.tracksDrops = answer[ApiaryBridge.tracksDropsField] == .bool(true)
                return delivered
            } catch let error as ApiaryBridgeError {
                switch error.code {
                case "noRenderer", "notReady", "timeout", "unreachable", "absent":
                    reason = error.code
                default:
                    throw Self.refusal(error)
                }
            }
            if mode == .paste {
                throw Failure.unpasted(reason)
            }
        }
        guard let session = target.sessionID else {
            throw Failure(code: "noSession", message: "\(target.title) has no session to send to.", rejected: true)
        }
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(WalkthroughBundle.textName).path) else {
            throw Failure(code: "noBundle", message: "The walkthrough's text is missing.", rejected: true)
        }
        let body = envelope.markdown().replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        let receipt = try await hive.send(to: session, body: body, urgency: Self.urgency(envelope.intent), idempotencyKey: messageID)
        return outcome(.hive, title: target.title, deduped: receipt.deduped, reason: reason)
    }

    private func deliverRetryingTransient(_ params: JSONValue, directory: URL, deliveryID: String) async throws -> [String: JSONValue] {
        let deadline = ContinuousClock.now + Self.refusalRetryWindow
        var attempt = 0
        while true {
            do {
                return try await apiary.deliver(params)
            } catch let error as ApiaryBridgeError where Self.isTransient(error) && !Task.isCancelled {
                attempt += 1
                guard deadline - ContinuousClock.now > .zero else { throw error }
                DeliveryLog.note("[scout-delivery] Apiary isn't ready to read %@ yet (%@); retry %d once it's saved", deliveryID, error.errorDescription ?? error.code, attempt)
                _ = await Self.waitUntilReady(directory, within: deadline - ContinuousClock.now)
                let pause = min(Duration.milliseconds(min(4000, 250 << min(attempt, 4))), deadline - ContinuousClock.now)
                guard pause > .zero else { throw error }
                try? await Task.sleep(for: pause)
                guard ContinuousClock.now < deadline else { throw error }
            }
        }
    }
}
