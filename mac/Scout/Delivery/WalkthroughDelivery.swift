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

    func deliver(bundle directory: URL, walkthrough: String, envelope: ScoutEnvelope, to target: ApiaryTarget, mode: DeliveryMode, viaApiary: Bool, dryRun: Bool) async throws -> DeliveryOutcome {
        let deliveryID = Self.deliveryID(walkthrough: envelope.batchId ?? walkthrough, target: target, mode: mode, intent: envelope.intent)
        let messageID = ScoutUUID.v5(deliveryID)
        let started = ContinuousClock.now
        func outcome(_ route: DeliveryOutcome.Route, title: String, deduped: Bool = false, reason: String? = nil) -> DeliveryOutcome {
            DeliveryOutcome(route: route, mode: mode, title: title, deliveryID: deliveryID, messageID: messageID, deduped: deduped, fallbackReason: reason, roundTripMs: ApiaryBridge.milliseconds(ContinuousClock.now - started))
        }
        if dryRun {
            NSLog("[scout-delivery] dry run: not delivering %@ to %@ %@ as %@", walkthrough, target.kind, target.id, envelope.intent.rawValue)
            return outcome(.dryRun, title: target.title, reason: "dry run")
        }
        var reason = "apiary absent"
        if !viaApiary, mode == .paste {
            throw Failure.unpasted("absent")
        }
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
                let answer = try await apiary.deliver(params)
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
                    throw Failure(code: error.code, message: error.localizedDescription)
                }
            }
            if mode == .paste {
                throw Failure.unpasted(reason)
            }
        }
        guard let session = target.sessionID else {
            throw Failure(code: "noSession", message: "\(target.title) has no session to send to.")
        }
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(WalkthroughBundle.textName).path) else {
            throw Failure(code: "noBundle", message: "The walkthrough's text is missing.")
        }
        let body = envelope.markdown().replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        let receipt = try await hive.send(to: session, body: body, urgency: Self.urgency(envelope.intent), idempotencyKey: messageID)
        return outcome(.hive, title: target.title, deduped: receipt.deduped, reason: reason)
    }
}
