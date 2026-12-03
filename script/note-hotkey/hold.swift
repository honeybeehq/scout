import AppKit
import Carbon.HIToolbox

let seconds = CommandLine.arguments.dropFirst().first.flatMap(Double.init) ?? 40
let exclusive = CommandLine.arguments.contains("--exclusive")
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
var reference: EventHotKeyRef?
let status = RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(controlKey | optionKey), EventHotKeyID(signature: OSType(0x484F_4C44), id: 1), GetApplicationEventTarget(), exclusive ? OptionBits(kEventHotKeyExclusive) : 0, &reference)
print("hold ⌃⌥N\(exclusive ? " exclusively" : "") status \(status) for \(Int(seconds)) s")
fflush(stdout)
DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
    if let reference { UnregisterEventHotKey(reference) }
    print("released ⌃⌥N")
    fflush(stdout)
    exit(0)
}
app.run()
