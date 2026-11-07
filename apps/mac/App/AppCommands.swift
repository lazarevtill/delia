import AppKit
import SwiftUI

/// The app's commands (Mac design 6): ⌘N New note, ⌘R Record or Stop, ⌘E Export, ⌥⌘T the transcript, ⌘, Settings,
/// and About with the wordmark.
struct AppCommands: Commands {
    let runtime: AppRuntime
    let show: @MainActor () -> Void
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(S.noteNew()) { show(); Task { await runtime.library.newNote() } }.keyboardShortcut("n")
        }
        CommandGroup(after: .saveItem) {
            Button(runtime.recording.state == .idle ? S.recordStart() : S.recordStop()) { toggleRecording(runtime, runtime.library) }
                .keyboardShortcut("r")
                .disabled(runtime.recording.state == .stopping)
            Button(S.notesActionExport()) {
                guard let note = runtime.library.selected else { return }
                Task { runtime.ui.noteMessage = await exportNote(note, runtime: runtime, window: NSApp.keyWindow) ?? "" }
            }
            .keyboardShortcut("e")
            .disabled(!(runtime.library.selected.map { canExport($0.header) } ?? false))
        }
        CommandGroup(after: .toolbar) {
            Toggle(S.noteTranscriptShow(), isOn: Binding(get: { runtime.ui.showTranscript }, set: { runtime.ui.showTranscript = $0 }))
                .keyboardShortcut("t", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .appSettings) {
            Button(S.pageSettings()) { show(); runtime.library.selection = .page(.settings) }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .appInfo) {
            Button(S.appAbout()) {
                let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                NSApp.orderFrontStandardAboutPanel(options: wordmark(dark: dark).map { [.applicationIcon: $0] } ?? [:])
            }
        }
    }
}
