import AppKit
import SwiftUI

struct NoteShortcutRow: View {
    @Environment(AppModel.self) private var model
    @State private var recording = false
    @State private var monitor: Any?
    @State private var message: String?

    private var notes: WrittenFeedback { model.notes }

    private var detail: String {
        if recording { return "Press the new shortcut. Esc cancels." }
        if let message { return message }
        if notes.isShortcutTaken { return "\(notes.shortcut.label) is taken by another app, so it does nothing in Scout. Pick another shortcut, or free it in the other app and Scout picks it up within 20 s." }
        return "Works in any app, full screen too. Point at something, type a note, press ↩. \(model.preferences.immediateShortcut.label) sends it as immediate."
    }

    var body: some View {
        SettingRow(title: "Write a note", detail: detail, divider: false) {
            HStack(spacing: 8) {
                if notes.isShortcutTaken, !recording {
                    StatusBadge(text: "Taken", tone: .caution)
                }
                KeyHint(notes.shortcut.label, large: true)
                    .opacity(recording ? 0.4 : 1)
                if notes.shortcut != WrittenFeedback.defaultShortcut, !recording {
                    Button("Reset") { apply(WrittenFeedback.defaultShortcut) }
                        .buttonStyle(QuietButtonStyle())
                }
                Button(recording ? "Cancel" : "Change") { recording ? stopRecording() : startRecording() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .onAppear { notes.retryHotkey() }
        .onDisappear(perform: stopRecording)
    }

    private func apply(_ shortcut: KeyShortcut) {
        message = notes.updateShortcut(shortcut)
    }

    private func startRecording() {
        message = nil
        recording = true
        notes.suspendShortcut()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stopRecording()
                return nil
            }
            guard let shortcut = KeyShortcut(event: event) else {
                NSSound.beep()
                return nil
            }
            recording = false
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            apply(shortcut)
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { notes.resumeShortcut() }
        recording = false
    }
}
