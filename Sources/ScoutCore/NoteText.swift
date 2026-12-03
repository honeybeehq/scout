import Foundation

public enum NoteText {
    public static let engine = "typed"

    public static func isNote(_ walkthrough: Walkthrough) -> Bool {
        walkthrough.transcript.engine == engine
    }

    public static func render(_ walkthrough: Walkthrough, bundle: URL) -> String {
        let entry = bundle.appendingPathComponent(WalkthroughBundle.entryName).path
        var attributes = ["id=\"\(walkthrough.id)\"", "written=\"\(walkthrough.createdAt)\""]
        if let place = WalkthroughText.place(of: walkthrough) { attributes.append("where=\"\(WalkthroughText.attribute(place))\"") }
        var lines = ["[Attached note: \(entry)]", "<note \(attributes.joined(separator: " "))>"]
        let text = walkthrough.transcript.segments.map(\.text).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append(text.isEmpty ? (walkthrough.asks.items.first?.text ?? "(No note.)") : text)
        lines.append("")
        var flagged = "Written with Scout's note shortcut"
        if let place = WalkthroughText.place(of: walkthrough) { flagged += " in \(place)" }
        lines.append(flagged + ".")
        let stacks = walkthrough.pointers.compactMap(\.stack)
        if let proof = entity("proof", in: stacks) { lines.append("proof: \(proof)") }
        if let project = entity("project", in: stacks) { lines.append("project: \(project)") }
        let images = walkthrough.frames.filter { !$0.id.hasSuffix("w") }
        if !images.isEmpty {
            lines.append("")
            lines.append("Captures (images in the bundle folder; the mark is outlined)")
            for frame in images {
                let pointer = walkthrough.pointers.first { $0.frame == frame.id }
                let window = walkthrough.frames.first { $0.id == frame.id + "w" }
                var parts = ["\(frame.id) \(frame.file)"]
                if let pointer { parts.append(describe(pointer, apps: walkthrough.context?.apps ?? [])) }
                if let window { parts.append("whole window \(window.file)") }
                lines.append(parts.joined(separator: " · "))
            }
        }
        if walkthrough.events?.contains(where: { $0.kind == .key && $0.detail == "fix now" }) == true {
            lines.append("")
            lines.append("Marked fix now.")
        }
        lines.append("</note>")
        return lines.joined(separator: "\n") + "\n"
    }

    static func describe(_ pointer: Walkthrough.Pointer, apps: [Walkthrough.AppMoment]) -> String {
        WalkthroughText.pointerLine(pointer, apps: apps).split(separator: "·", maxSplits: 1).dropFirst().first.map { $0.trimmingCharacters(in: .whitespaces) } ?? (pointer.label ?? "element")
    }

    static func entity(_ kind: String, in stacks: [[JSONValue]]) -> String? {
        for stack in stacks {
            for level in stack {
                guard case .object(let fields) = level, case .string("entity")? = fields["level"], case .string(kind)? = fields["kind"] else { continue }
                let id: String? = if case .string(let value)? = fields["id"] { value } else { nil }
                let title: String? = if case .string(let value)? = fields["title"] { value } else { nil }
                switch (id, title) {
                case (let id?, let title?) where id != title: return "\(id) (\(title))"
                case (let id?, _): return id
                case (nil, let title?): return title
                default: continue
                }
            }
        }
        return nil
    }
}
