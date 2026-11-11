import AppKit
import DeliaStore
import SwiftUI

/// The app's commands (Mac design 6): ⌘N New note, ⌘R Record or Stop, ⌘E Export, ⌘⌫ Move to Trash for the open note,
/// ⌥⌘T the transcript, and About with the wordmark; ⌘, Settings is the system's own item for the Settings window.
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
            Button(S.noteExport()) {
                guard let note = runtime.library.selected else { return }
                Task { runtime.ui.noteMessage = await exportNote(note, runtime: runtime, window: NSApp.keyWindow) ?? "" }
            }
            .keyboardShortcut("e")
            .disabled(!(runtime.library.selected.map { canExport($0.header) } ?? false))
            Divider()
            // While text is being typed, ⌘⌫ deletes to the start of the line, as it does in every Mac text field.
            Button(S.noteTrash()) {
                if let text = NSApp.keyWindow?.firstResponder as? NSTextView { text.deleteToBeginningOfLine(nil); return }
                guard let note = runtime.library.selected, trashRefusal(note.header) == nil else { return }
                show(); runtime.library.trashAsked = ListedNote(header: note.header, audioKept: false)
            }
            .keyboardShortcut(.delete)
            .disabled(runtime.library.selected.map { trashRefusal($0.header) != nil } ?? true)
        }
        CommandGroup(after: .toolbar) {
            Toggle(S.noteTranscriptShow(), isOn: Binding(get: { runtime.ui.showTranscript }, set: { runtime.ui.showTranscript = $0 }))
                .keyboardShortcut("t", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .appInfo) {
            Button(S.appAbout()) {
                let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                NSApp.orderFrontStandardAboutPanel(options: wordmark(dark: dark).map { [.applicationIcon: $0] } ?? [:])
            }
        }
    }
}

/// The horizontal wordmark for a dark or light background, bundled straight from `shared/brand/wordmarks/`.
@MainActor func wordmark(dark: Bool) -> NSImage? { NSImage(named: dark ? "delia-horizontal-dark" : "delia-horizontal-light") }
