import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

@Observable
final class CanvasHotkeys {
    enum Slot: String, CaseIterable {
        case screen
        case board

        var fallback: KeyShortcut { self == .screen ? .canvas : .whiteboard }
        var defaultsKey: String { "shortcut.canvas.\(rawValue)" }
        var title: String { self == .screen ? "Draw on screen" : "Whiteboard" }
        var detail: String {
            self == .screen
                ? "Draw over any app. Press again to keep the drawing on screen and use the app. Esc puts it away."
                : "A blank board for sketching layouts and flows. Space-drag pans."
        }
    }

    private(set) var shortcuts: [Slot: KeyShortcut] = [:]
    private(set) var registered: [Slot: Bool] = [:]
    @ObservationIgnored private var hotkeys: [Slot: GlobalHotkey] = [:]
    @ObservationIgnored var reserved: () -> [KeyShortcut] = { [] }
    @ObservationIgnored var onUpdate: () -> Void = {}

    init(screen: @escaping () -> Void, board: @escaping () -> Void) {
        for slot in Slot.allCases {
            if let data = UserDefaults.standard.data(forKey: slot.defaultsKey), let saved = try? JSONDecoder().decode(KeyShortcut.self, from: data) {
                shortcuts[slot] = saved
            } else {
                shortcuts[slot] = slot.fallback
            }
            hotkeys[slot] = GlobalHotkey(action: slot == .screen ? screen : board)
        }
    }

    func shortcut(_ slot: Slot) -> KeyShortcut {
        shortcuts[slot] ?? slot.fallback
    }

    func registerAll() {
        for slot in Slot.allCases { register(slot) }
    }

    private func register(_ slot: Slot) {
        let shortcut = shortcut(slot)
        let ok = hotkeys[slot]?.register(shortcut) ?? false
        registered[slot] = ok
        if !ok { NSLog("[scout-canvas] couldn't register %@ for %@; another app may own it", shortcut.label, slot.rawValue) }
    }

    func conflict(for shortcut: KeyShortcut, in slot: Slot) -> String? {
        let others = Slot.allCases.filter { $0 != slot }.map { self.shortcut($0) }
        if others.contains(where: { $0.keyCode == shortcut.keyCode && $0.carbonModifiers == shortcut.carbonModifiers }) { return "The other canvas shortcut already uses \(shortcut.label)." }
        if reserved().contains(where: { $0.keyCode == shortcut.keyCode && $0.carbonModifiers == shortcut.carbonModifiers }) { return "Scout already uses \(shortcut.label)." }
        return nil
    }

    func update(_ slot: Slot, to shortcut: KeyShortcut) {
        shortcuts[slot] = shortcut
        if let data = try? JSONEncoder().encode(shortcut) { UserDefaults.standard.set(data, forKey: slot.defaultsKey) }
        register(slot)
        onUpdate()
    }

    func suspend(_ slot: Slot) {
        hotkeys[slot]?.unregister()
    }

    func resume(_ slot: Slot) {
        register(slot)
    }

    func press(_ slot: Slot) -> OSStatus {
        hotkeys[slot]?.sendPressedEvent() ?? OSStatus(eventNotHandledErr)
    }
}

struct CanvasShortcutsSection: View {
    let hotkeys: CanvasHotkeys

    var body: some View {
        SettingsSection(title: "Canvas") {
            ForEach(Array(CanvasHotkeys.Slot.allCases.enumerated()), id: \.element) { index, slot in
                CanvasShortcutRow(hotkeys: hotkeys, slot: slot, divider: index > 0)
            }
        }
    }
}

private struct CanvasShortcutRow: View {
    let hotkeys: CanvasHotkeys
    let slot: CanvasHotkeys.Slot
    let divider: Bool
    @State private var recording = false
    @State private var problem: String?
    @State private var monitor: Any?

    var body: some View {
        SettingRow(title: slot.title, detail: problem ?? (hotkeys.registered[slot] == false ? "Another app is using \(hotkeys.shortcut(slot).label). Pick a different shortcut." : slot.detail), divider: divider) {
            HStack(spacing: 8) {
                KeyHint(recording ? "Press keys…" : hotkeys.shortcut(slot).label, large: true)
                Button(recording ? "Cancel" : "Change") { recording ? stop() : start() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        problem = nil
        hotkeys.suspend(slot)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stop()
                return nil
            }
            guard let shortcut = KeyShortcut(event: event) else {
                NSSound.beep()
                return nil
            }
            if let conflict = hotkeys.conflict(for: shortcut, in: slot) {
                problem = conflict
                NSSound.beep()
                return nil
            }
            hotkeys.update(slot, to: shortcut)
            recording = false
            stop()
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { hotkeys.resume(slot) }
        recording = false
    }
}
