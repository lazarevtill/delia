import AppKit
import DeliaCore
import DeliaStore
import SwiftUI

/// The app's commands (Mac design 6): ⌘N New note, Import Audio or Video… (import R1), ⌘R Record or Stop, ⌘E Export, ⌘⌫ Move to Trash for the open note
/// or the notes chosen in Notes, and ⌘Z its Undo while the notice shows (note R7, R17),
/// ⌘F Find…, ⌘G Find Next and ⇧⌘G Find Previous in its transcript (note R26), ⌥⌘T the transcript, ⌘K the sidebar's search
/// (search R3), and About with the wordmark; ⌘, Settings is the system's own item for the Settings window.
struct AppCommands: Commands {
    let runtime: AppRuntime
    let show: @MainActor () -> Void
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(S.noteNew()) { show(); Task { await runtime.library.newNote() } }.keyboardShortcut("n")
            Button(S.notesImport()) { show(); Task { await chooseImport(runtime.importer, window: NSApp.keyWindow) } }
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
            Button(S.noteTrash()) { show(); trashCommand(runtime) }
                .keyboardShortcut(trashShortcut(textFocused: runtime.ui.textFocused))
                .disabled(!trashCommandEnabled(runtime, textFocused: runtime.ui.textFocused))
        }
        CommandGroup(before: .undoRedo) {
            // Above the system's Undo, so its ⌘Z is this one while the notice shows and no text has the cursor (note R17).
            if !runtime.library.pending.notes.isEmpty {
                Button(S.notesNoticeUndoMenuMac()) { runtime.library.undoTrash() }
                    .keyboardShortcut(undoTrashShortcut(textFocused: runtime.ui.textFocused))
            }
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button(S.noteFindMac()) { show(); findCommand(runtime) }.keyboardShortcut("f").disabled(!findCommandEnabled(runtime))
            Button(S.noteFindNextMac()) { runtime.ui.find.go(1) }.keyboardShortcut("g").disabled(!findStepEnabled(runtime))
            Button(S.noteFindPreviousMac()) { runtime.ui.find.go(-1) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(!findStepEnabled(runtime))
        }
        CommandGroup(after: .toolbar) {
            Toggle(S.noteTranscriptShow(), isOn: Binding(get: { runtime.ui.showTranscript }, set: { runtime.ui.showTranscript = $0 }))
                .keyboardShortcut("t", modifiers: [.command, .option])
        }
        CommandGroup(after: .textEditing) {
            Button(S.searchSidebar()) { show(); searchCommand(runtime) }
                .keyboardShortcut("k").disabled(!runtime.appSettings.value.welcomed)
        }
        CommandGroup(replacing: .appInfo) {
            Button(S.appAbout()) {
                let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                NSApp.orderFrontStandardAboutPanel(options: wordmark(dark: dark).map { [.applicationIcon: $0] } ?? [:])
            }
        }
    }
}

/// File → Move to Trash for the note shown, or on Notes for the notes chosen (note R7, R17). While text has the cursor it is
/// off and has no ⌘⌫, so the key deletes to the start of the line there, as in every Mac text field: an item that is off but
/// keeps its key takes the key and only beeps.
@MainActor func trashCommandEnabled(_ runtime: AppRuntime, textFocused: Bool) -> Bool {
    let going = trashCommandTargets(runtime.library)
    return !textFocused && !going.isEmpty && going.allSatisfy { runtime.library.trashRefusal($0) == nil }
}
func trashShortcut(textFocused: Bool) -> KeyboardShortcut? { textFocused ? nil : KeyboardShortcut(.delete) }
/// The item's action moves the note shown, or the notes chosen, to the Trash, asking nothing; it never edits text.
@MainActor func trashCommand(_ runtime: AppRuntime) {
    let going = trashCommandTargets(runtime.library)
    guard !going.isEmpty, going.allSatisfy({ runtime.library.trashRefusal($0) == nil }) else { return }
    runtime.library.trash(going.map(\.id))
}
/// The notes File → Move to Trash takes: the note shown, else the notes chosen in Notes, in the list's order.
@MainActor private func trashCommandTargets(_ library: NotesLibrary) -> [NoteHeader] {
    if let note = library.selected { return [note.header] }
    return library.rows.filter { library.chosen.contains($0.id) }.map(\.header)
}
/// Edit → Undo Move to Trash, while the notice shows (note R17): ⌘Z, except while text has the cursor, where the key stays the
/// text's own undo.
func undoTrashShortcut(textFocused: Bool) -> KeyboardShortcut? { textFocused ? nil : KeyboardShortcut("z") }

/// Edit → Find… (note R26, shortcuts R7): for the note shown, unless it is a draft, which has no transcript.
@MainActor func findCommandEnabled(_ runtime: AppRuntime) -> Bool { runtime.library.selected.map { !$0.header.isDraft } ?? false }
/// Find… shows the transcript, in the inspector or inline as the window's width has it, and opens its find bar, or puts the
/// focus back in the bar's field.
@MainActor func findCommand(_ runtime: AppRuntime) {
    guard findCommandEnabled(runtime), let note = runtime.library.selected else { return }
    runtime.ui.showTranscript = true
    runtime.ui.find.start(note.header.id)
}
/// Find Next and Find Previous, while the bar of the note shown is open and has a match.
@MainActor func findStepEnabled(_ runtime: AppRuntime) -> Bool {
    let find = runtime.ui.find
    return find.open && find.noteID == runtime.library.selected?.header.id && !find.found.isEmpty
}

/// Edit → Search or ask, ⌘K (shortcuts R7, search R3): the sidebar shown when it was hidden, then the cursor in its search field
/// with its words selected.
@MainActor func searchCommand(_ runtime: AppRuntime) {
    runtime.ui.sidebarColumns = .all
    focusSidebarSearch(runtime.ui)
}

/// Whether text has the cursor, a text view or field being typed in, in the window `window` gives: the key window, else
/// the main window. Followed through that window's first responder, again whenever a window becomes or stops being key,
/// and when asked (`follow`).
@MainActor final class TextFocus {
    private let window: @MainActor () -> NSWindow?
    private let changed: @MainActor (Bool) -> Void
    private var observers: [NSObjectProtocol] = []
    private var responder: NSKeyValueObservation?
    init(window: @escaping @MainActor () -> NSWindow?, changed: @escaping @MainActor (Bool) -> Void) {
        self.window = window; self.changed = changed
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.follow() }
            })
        }
        follow()
    }
    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    func follow() {
        let changed = changed
        guard let current = window() else { responder = nil; changed(false); return }
        responder = current.observe(\.firstResponder, options: [.initial, .new]) { window, _ in
            MainActor.assumeIsolated { changed(window.firstResponder is NSText || window.firstResponder is NSTextField) }
        }
    }
}

/// The horizontal wordmark for a dark or light background, bundled straight from `shared/brand/wordmarks/`.
@MainActor func wordmark(dark: Bool) -> NSImage? { NSImage(named: dark ? "delia-horizontal-dark" : "delia-horizontal-light") }
