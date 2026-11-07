import AppKit

enum QuitChoice { case retry, quitAnyway }

/// Quit never silently loses text: every pending My notes buffer is flushed; while one still fails, the user chooses
/// Retry or Quit Anyway. Returns true when the app may terminate.
@MainActor func flushBeforeQuit(saver: NoteSaver, ask: () -> QuitChoice) async -> Bool {
    while true {
        await saver.flush()
        guard saver.hasPending else { return true }
        if ask() == .quitAnyway { return true }
    }
}

/// The alert of `flushBeforeQuit` in the app.
@MainActor func askAboutUnsavedNotes() -> QuitChoice {
    let alert = NSAlert()
    alert.messageText = S.quitUnsavedTitle(); alert.informativeText = S.quitUnsavedBody()
    alert.addButton(withTitle: S.notesActionRetry()); alert.addButton(withTitle: S.quitAnyway())
    return alert.runModal() == .alertFirstButtonReturn ? .retry : .quitAnyway
}
