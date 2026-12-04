import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

@Observable
final class SlotHotkeys {
    enum Slot: String, CaseIterable {
        case screen
        case board
        case dogfood
        case basket

        static let canvas: [Slot] = [.screen, .board]
        static let basketSlots: [Slot] = [.dogfood, .basket]

        var fallback: KeyShortcut {
            switch self {
            case .screen: .canvas
            case .board: .whiteboard
            case .dogfood: .dogfood
            case .basket: .reviewBasket
            }
        }

        var defaultsKey: String {
            switch self {
            case .screen, .board: "shortcut.canvas.\(rawValue)"
            case .dogfood: "shortcut.basket.dogfood"
            case .basket: "shortcut.basket.review"
            }
        }

        var title: String {
            switch self {
            case .screen: "Draw on screen"
            case .board: "Whiteboard"
            case .dogfood: "Turn Dogfood mode on or off"
            case .basket: "Review & send the basket"
            }
        }

        var detail: String {
            switch self {
            case .screen: "Draw over any app. Press again to keep the drawing on screen and use the app. Esc puts it away."
            case .board: "A blank board for sketching layouts and flows. Space-drag pans."
            case .dogfood: "Works in any app. Scout shows whether it's on, without taking focus."
            case .basket: "Works in any app. Says so if the basket is empty."
            }
        }
    }

    private(set) var shortcuts: [Slot: KeyShortcut] = [:]
    private(set) var registered: [Slot: Bool] = [:]
    private(set) var blockedBy: [Slot: String] = [:]
    @ObservationIgnored private var suspended: Set<Slot> = []
    @ObservationIgnored private var hotkeys: [Slot: GlobalHotkey] = [:]
    @ObservationIgnored var reserved: () -> [(shortcut: KeyShortcut, use: String)] = { [] }
    @ObservationIgnored var onUpdate: () -> Void = {}

    init(actions: [Slot: () -> Void]) {
        for slot in Slot.allCases {
            if let data = UserDefaults.standard.data(forKey: slot.defaultsKey), let saved = try? JSONDecoder().decode(KeyShortcut.self, from: data) {
                shortcuts[slot] = saved
            } else {
                shortcuts[slot] = slot.fallback
            }
            hotkeys[slot] = GlobalHotkey(action: actions[slot] ?? {})
        }
    }

    func shortcut(_ slot: Slot) -> KeyShortcut {
        shortcuts[slot] ?? slot.fallback
    }

    func registerAll() {
        for slot in Slot.allCases { register(slot) }
    }

    func refreshBlocked() {
        for slot in Slot.basketSlots where !suspended.contains(slot) { register(slot) }
    }

    func isLive(_ slot: Slot) -> Bool {
        registered[slot] == true
    }

    private func owner(of shortcut: KeyShortcut, before slot: Slot) -> String? {
        let same = { (other: KeyShortcut) in other.keyCode == shortcut.keyCode && other.carbonModifiers == shortcut.carbonModifiers }
        if let use = reserved().first(where: { same($0.shortcut) })?.use { return use }
        return Slot.allCases.prefix { $0 != slot }.first { same(self.shortcut($0)) }?.title
    }

    private func register(_ slot: Slot) {
        let shortcut = shortcut(slot)
        if Slot.basketSlots.contains(slot), let owner = owner(of: shortcut, before: slot) {
            hotkeys[slot]?.unregister()
            registered[slot] = false
            blockedBy[slot] = owner
            NSLog("[scout-hotkeys] left %@ for %@ off: Scout already uses it for %@", shortcut.label, slot.rawValue, owner)
            return
        }
        blockedBy[slot] = nil
        let ok = hotkeys[slot]?.register(shortcut) ?? false
        registered[slot] = ok
        if !ok { NSLog("[scout-hotkeys] couldn't register %@ for %@; another app may own it", shortcut.label, slot.rawValue) }
    }

    func conflict(for shortcut: KeyShortcut, in slot: Slot) -> String? {
        if let other = Slot.allCases.first(where: { $0 != slot && self.shortcut($0).keyCode == shortcut.keyCode && self.shortcut($0).carbonModifiers == shortcut.carbonModifiers }) { return "\(shortcut.label) is already used for \(other.title)." }
        if let use = reserved().first(where: { $0.shortcut.keyCode == shortcut.keyCode && $0.shortcut.carbonModifiers == shortcut.carbonModifiers })?.use { return "\(shortcut.label) is already used for \(use)." }
        return nil
    }

    func update(_ slot: Slot, to shortcut: KeyShortcut) {
        shortcuts[slot] = shortcut
        if let data = try? JSONEncoder().encode(shortcut) { UserDefaults.standard.set(data, forKey: slot.defaultsKey) }
        suspended.remove(slot)
        register(slot)
        refreshBlocked()
        onUpdate()
    }

    func suspend(_ slot: Slot) {
        suspended.insert(slot)
        hotkeys[slot]?.unregister()
        registered[slot] = false
    }

    func resume(_ slot: Slot) {
        suspended.remove(slot)
        register(slot)
    }

    func press(_ slot: Slot) -> OSStatus {
        hotkeys[slot]?.sendPressedEvent() ?? OSStatus(eventNotHandledErr)
    }
}

struct CanvasShortcutsSection: View {
    let hotkeys: SlotHotkeys

    var body: some View {
        SettingsSection(title: "Canvas") {
            ForEach(Array(SlotHotkeys.Slot.canvas.enumerated()), id: \.element) { index, slot in
                SlotShortcutRow(hotkeys: hotkeys, slot: slot, divider: index > 0)
            }
        }
    }
}

struct SlotShortcutRow: View {
    let hotkeys: SlotHotkeys
    let slot: SlotHotkeys.Slot
    let divider: Bool
    @State private var recording = false
    @State private var problem: String?
    @State private var monitor: Any?

    var body: some View {
        SettingRow(title: slot.title, detail: problem ?? hotkeys.blockedBy[slot].map { "\(hotkeys.shortcut(slot).label) is already used for \($0), so it does nothing here. Pick a different shortcut." } ?? (hotkeys.registered[slot] == false ? "Another app is using \(hotkeys.shortcut(slot).label). Pick a different shortcut." : slot.detail), divider: divider) {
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
