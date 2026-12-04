import AppKit
import ScoutCore

nonisolated enum TargetResolver {
    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton", "AXPopUpButton",
        "AXComboBox", "AXMenuButton", "AXMenuItem", "AXSlider", "AXTab", "AXDisclosureTriangle", "AXCell", "AXImage",
    ]
    private static let containerRoles: Set<String> = ["AXGroup", "AXStaticText", "AXUnknown"]
    private static let anonymousRoles: Set<String> = ["AXGroup", "AXUnknown", "AXSplitGroup", "AXLayoutArea", "AXLayoutItem", "AXList", "AXOutline", "AXTable", "AXWebArea", "AXToolbar"]
    private static let ownProcessID = ProcessInfo.processInfo.processIdentifier

    static func target(at point: CGPoint) -> Target? {
        guard let element = element(at: point), let pid = element.processID else { return nil }
        let role = element.role ?? "AXUnknown"
        let frame = element.frame
        let label = element.label
        let identifier = element.identifier
        let frameKey = frame.map { "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.width))x\(Int($0.height))" } ?? "-"
        return Target(
            id: "\(pid):\(role):\(label ?? ""):\(identifier ?? ""):\(frameKey)",
            provider: .accessibility,
            role: readableRole(role, description: element.roleDescription),
            label: label,
            identifier: identifier,
            frame: frame.map { Rect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) },
            ancestry: ancestry(of: element)
        )
    }

    private static let structuralRoles: Set<String> = ["AXWindow", "AXApplication", "AXScrollArea", "AXMenuBar", "AXWebArea"]

    private static func element(at point: CGPoint) -> AXElement? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let under = windows.compactMap { window -> (pid: pid_t, layer: Int, rect: CGRect)? in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { return nil }
            let rect = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0, width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
            return rect.contains(point) ? (pid, window[kCGWindowLayer as String] as? Int ?? 0, rect) : nil
        }
        if !under.contains(where: { $0.pid == ownProcessID }), let hit = AXElement.systemWide.element(at: point), hit.processID != ownProcessID, let found = normalized(hit, point) {
            return found
        }
        var tried: Set<pid_t> = []
        for owner in under where owner.pid != ownProcessID && owner.layer < 25 && tried.count < 4 {
            if let found = element(in: owner, at: point, tried: &tried) { return found }
        }
        return nil
    }

    private static func element(in owner: (pid: pid_t, layer: Int, rect: CGRect), at point: CGPoint, tried: inout Set<pid_t>) -> AXElement? {
        let app = AXElement.application(owner.pid)
        if !tried.contains(owner.pid) {
            tried.insert(owner.pid)
            if let hit = app.element(at: point), let found = normalized(hit, point) { return found }
        }
        let axWindows = (app.attribute(kAXWindowsAttribute, as: [AXUIElement].self) ?? []).map(AXElement.init)
        let matching = axWindows.first { window in window.frame.map { abs($0.minX - owner.rect.minX) < 2 && abs($0.minY - owner.rect.minY) < 2 && abs($0.width - owner.rect.width) < 2 } ?? false }
        guard var current = matching else { return nil }
        var best: AXElement?
        for _ in 0..<40 {
            guard let next = current.children.last(where: { contains($0, point) }) else { break }
            current = next
            if let found = normalized(next, point) { best = found }
        }
        return best
    }

    private static func normalized(_ hit: AXElement, _ point: CGPoint) -> AXElement? {
        var element = hit
        for _ in 0..<3 {
            guard let role = element.role, containerRoles.contains(role) || element.label == nil,
                  let parent = element.parent, let parentRole = parent.role,
                  interactiveRoles.contains(parentRole)
            else { break }
            element = parent
        }
        guard let role = element.role, !structuralRoles.contains(role), contains(element, point) else { return nil }
        guard element.label != nil || element.identifier != nil || !anonymousRoles.contains(role) else { return nil }
        return element
    }

    private static func contains(_ element: AXElement, _ point: CGPoint) -> Bool {
        element.frame.map { $0.insetBy(dx: -2, dy: -2).contains(point) } ?? false
    }

    private static func ancestry(of element: AXElement) -> [String] {
        var names: [String] = []
        var current = element.parent
        while let node = current, names.count < 4 {
            let role = node.role ?? "?"
            if role == "AXApplication" { break }
            if role != "AXGroup" || node.label != nil {
                names.append([readableRole(role, description: node.roleDescription), node.label.map { "“\($0)”" }].compactMap { $0 }.joined(separator: " "))
            }
            current = node.parent
        }
        return names
    }

    static func readableRole(_ role: String, description: String?) -> String {
        if let description, !description.isEmpty { return description.prefix(1).uppercased() + description.dropFirst() }
        return role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
    }
}
