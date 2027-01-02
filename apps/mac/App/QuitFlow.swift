import AppKit

enum QuitChoice { case retry, quitAnyway }

/// Quit never silently loses text: every pending My notes buffer is flushed, after the title, speaker and line changes
/// already asked for are saved; while a My notes save still fails, the user chooses Retry or Quit Anyway. Returns true
/// when the app may terminate.
@MainActor func flushBeforeQuit(saver: NoteSaver, ask: () -> QuitChoice) async -> Bool {
    while true {
        await saver.flush()
        guard saver.hasPending else { return true }
        if saver.changes > 0 { continue } // a change asked for during the wait: wait for it too; only My notes ask
        if ask() == .quitAnyway { return true }
    }
}

/// Whether Quit has anything to wait for: a recording, settings changes still being saved and applied, Delia's own settings
/// saves (`AppSettings.keep`), My notes, a title, speaker or line change being saved, or On this Mac's program ending
/// (summary R28). A title, a line's words or a speaker's name still being typed ends first,
/// as Return would end it, so its save is queued and counted (note R12, R18 to R20).
@MainActor func quitMustWait(_ runtime: AppRuntime) -> Bool {
    runtime.ui.finishEdits()
    return runtime.recording.state != .idle || !runtime.settingsWork.isEmpty || runtime.appSettings.keeping || runtime.saver.hasPending
        || runtime.onThisMac.ending != nil || runtime.transcription.fastSpeakers.mustWait
}

/// Quit's first step (summary R24): admission of automatic summaries closes at once and the run going on stops, also on the
/// path that terminates at once, then On this Mac's download stops and its program ends (R28), and the notes waiting under the
/// Trash notice stay, moved by nothing (note R17); then whether Quit has anything to wait for.
@MainActor func closeThenMustWait(_ runtime: AppRuntime) -> Bool {
    runtime.auto.close()
    runtime.onThisMac.quit()
    runtime.transcription.fastSpeakers.quit()
    runtime.library.dropTrash()
    return quitMustWait(runtime)
}

/// Quit's wait: a recording stops and ends, the settings changes are saved and applied, then My notes are saved
/// (`flushBeforeQuit`), then Delia's own settings saves asked for so far end, the automatic summary's list among them
/// (summary R24). True when the app may terminate.
@MainActor func settleBeforeQuit(runtime: AppRuntime, ask: () -> QuitChoice) async -> Bool {
    let recording = runtime.recording
    if recording.state != .idle { recording.stop() }
    while recording.state != .idle { try? await Task.sleep(for: .milliseconds(recording.config.mac.writerPollMs)) }
    await runtime.settingsWork.settle()
    let allowed = await flushBeforeQuit(saver: runtime.saver, ask: ask)
    await runtime.appSettings.settle()
    await runtime.onThisMac.ending?.value
    await runtime.transcription.fastSpeakers.settle()
    return allowed
}

/// The alert of `flushBeforeQuit` in the app.
@MainActor func askAboutUnsavedNotes() -> QuitChoice {
    let alert = NSAlert()
    alert.messageText = S.quitUnsavedTitle(); alert.informativeText = S.quitUnsavedBody()
    alert.addButton(withTitle: S.notesActionRetry()); alert.addButton(withTitle: S.quitAnyway())
    return alert.runModal() == .alertFirstButtonReturn ? .retry : .quitAnyway
}
