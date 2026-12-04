import AppKit
import ApplicationServices
import CoreGraphics

let source = CGEventSource(stateID: .hidSystemState)
let modifierKeys: [(String, CGKeyCode, CGEventFlags)] = [("ctrl", 59, .maskControl), ("opt", 58, .maskAlternate), ("shift", 56, .maskShift), ("cmd", 55, .maskCommand)]

func post(_ event: CGEvent?) {
    event?.post(tap: .cghidEventTap)
    usleep(12_000)
}

func flags(_ names: [String]) -> CGEventFlags {
    modifierKeys.filter { names.contains($0.0) }.reduce(CGEventFlags()) { $0.union($1.2) }
}

func hold(_ names: [String], down: Bool) {
    var current: CGEventFlags = down ? [] : flags(names)
    for key in (down ? modifierKeys : modifierKeys.reversed()) where names.contains(key.0) {
        if down { current.insert(key.2) } else { current.remove(key.2) }
        let event = CGEvent(keyboardEventSource: source, virtualKey: key.1, keyDown: down)
        event?.type = .flagsChanged
        event?.flags = current
        post(event)
    }
}

func chord(_ code: CGKeyCode, _ names: [String]) {
    hold(names, down: true)
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        event?.flags = flags(names)
        post(event)
    }
    hold(names, down: false)
}

func mouse(_ type: CGEventType, _ point: CGPoint, _ names: [String] = [], clicks: Int64 = 1) {
    let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
    event?.flags = flags(names)
    event?.setIntegerValueField(.mouseEventClickState, value: clicks)
    post(event)
}

func glide(from: CGPoint, to: CGPoint, steps: Int, dragging: Bool, _ names: [String]) {
    for step in 1...max(1, steps) {
        let t = Double(step) / Double(max(1, steps))
        let point = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
        mouse(dragging ? .leftMouseDragged : .mouseMoved, point, names)
        usleep(8_000)
    }
}

func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func frame(_ element: AXUIElement) -> CGRect? {
    guard let position = attribute(element, kAXPositionAttribute), let size = attribute(element, kAXSizeAttribute) else { return nil }
    var point = CGPoint.zero
    var extent = CGSize.zero
    AXValueGetValue(position as! AXValue, .cgPoint, &point)
    AXValueGetValue(size as! AXValue, .cgSize, &extent)
    return CGRect(origin: point, size: extent)
}

func find(_ element: AXUIElement, _ text: String, depth: Int) -> CGRect? {
    let texts = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attribute(element, $0) as? String }
    if texts.contains(text), let rect = frame(element), rect.width > 2 { return rect }
    guard depth < 40, let children = attribute(element, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
    for child in children {
        if let rect = find(child, text, depth: depth + 1) { return rect }
    }
    return nil
}

func point(_ x: String, _ y: String) -> CGPoint {
    CGPoint(x: Double(x)!, y: Double(y)!)
}

func extras(_ from: Int) -> [String] {
    CommandLine.arguments.count > from ? CommandLine.arguments[from].split(separator: ",").map(String.init) : []
}

let args = CommandLine.arguments
let here = CGEvent(source: nil)?.location ?? .zero
switch args.count > 1 ? args[1] : "" {
case "key":
    chord(CGKeyCode(args[2])!, extras(3))
case "type":
    let pause = args.count > 3 ? UInt32(args[3])! : 45
    for character in args[2] {
        let units = Array(String(character).utf16)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            event?.flags = []
            units.withUnsafeBufferPointer { event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: $0.baseAddress) }
            post(event)
        }
        usleep(pause * 1000)
    }
case "move":
    glide(from: here, to: point(args[2], args[3]), steps: 14, dragging: false, [])
case "click":
    let target = point(args[2], args[3])
    let names = extras(4)
    glide(from: here, to: target, steps: 14, dragging: false, [])
    if !names.isEmpty { hold(names, down: true) }
    mouse(.leftMouseDown, target, names)
    usleep(50_000)
    mouse(.leftMouseUp, target, names)
    if !names.isEmpty { hold(names, down: false) }
case "drag":
    let start = point(args[2], args[3])
    let end = point(args[4], args[5])
    let names = extras(6)
    glide(from: here, to: start, steps: 10, dragging: false, [])
    if !names.isEmpty { hold(names, down: true) }
    mouse(.leftMouseDown, start, names)
    usleep(40_000)
    glide(from: start, to: end, steps: 24, dragging: true, names)
    usleep(40_000)
    mouse(.leftMouseUp, end, names)
    if !names.isEmpty { hold(names, down: false) }
case "find":
    let app = AXUIElementCreateApplication(pid_t(args[2])!)
    AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    guard let rect = find(app, args[3], depth: 0) else {
        print("missing")
        exit(1)
    }
    print("\(Int(rect.minX)) \(Int(rect.minY)) \(Int(rect.width)) \(Int(rect.height))")
    exit(0)
default:
    print("usage: hid key <code> [mods] | type <text> [ms] | move x y | click x y [mods] | drag x1 y1 x2 y2 [mods] | find <pid> <title>")
    exit(2)
}
print(Int(Date().timeIntervalSince1970 * 1000))
