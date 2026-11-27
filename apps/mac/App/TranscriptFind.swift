// Find in a note's transcript (docs/specs/note.md R26): the find bar's state on the note page, its text, the matches in the
// words the transcript shows and the one the user is on, as Windows' `Transcript.svelte` keeps them.

import AppKit
import DeliaCore
import Observation
import SwiftUI

/// The find bar of the note shown: open or not, its text, kept while that note is shown and never saved or sent, the
/// matches of that text in the transcript's shown words (`DeliaCore.Find`) while the bar is open, and the current one.
@MainActor @Observable final class TranscriptFind {
    /// The note the bar finds in; another note shown starts it again, closed and empty.
    private(set) var noteID: String?
    private(set) var open = false
    private(set) var query = ""
    private(set) var found: [Find.Match] = []
    /// The current match's index in `found`, nil with none.
    private(set) var at: Int?
    /// Each line's matches by line id, the current one apart; none while the bar is closed.
    private(set) var marks: [String: [Find.Mark]] = [:]
    /// Bumped by Find…: the field takes the focus, its text selected.
    private(set) var focusRequests = 0
    /// Bumped when the current match is to be brought into view: by Find…, a typed text, Next or Previous, and the first
    /// match to arrive.
    private(set) var revealRequests = 0
    /// The match the user is on, kept while the text finds nothing, so the match at its place is current again once the
    /// lines change.
    @ObservationIgnored private var kept: Find.Match?
    /// The transcript's lines as the note page last had them, the note they are of, and the filler words hidden (fillers R2).
    @ObservationIgnored private var source: (note: String, lines: [NoteLine], fillers: [String]?)?
    /// Each line's raw words and the words shown without its filler words, so a typed text never works them out again.
    @ObservationIgnored private var shownWords: [String: (raw: String, shown: String)] = [:]
    /// Where the focus was before the bar opened, for Escape and Close to give it back.
    @ObservationIgnored private weak var before: NSResponder?
    /// Reads the counter out to VoiceOver; tests keep what it says.
    @ObservationIgnored var announce: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    /// The window Find… is chosen in, whose focus Escape and Close give back; tests give their own.
    @ObservationIgnored var keyWindow: @MainActor () -> NSWindow? = { NSApp?.keyWindow }

    /// The counter after the field: “3 of 12”, “No results”, or nothing while the field holds no text to find.
    var counter: String {
        if whiteSpaceTrimmed(query).isEmpty { return "" }
        guard let at else { return S.noteFindNone() }
        return S.noteFindCount(String(at + 1), String(found.count))
    }
    /// The current match, for the transcript to bring into view.
    var current: Find.Match? { at.map { found[$0] } }

    /// The note page shows note `id`, or none: another note starts the bar again, closed and empty.
    func show(note id: String?) {
        guard id != noteID else { return }
        noteID = id; open = false; query = ""; kept = nil; before = nil
        refind()
    }
    /// The transcript's lines of note `id` and the filler words it hides now: found again while the bar is open. The first
    /// match to arrive while there was none becomes current, is read out and brought into view.
    func lines(_ lines: [NoteLine], fillers: [String]?, of id: String) {
        if source?.fillers != fillers { shownWords = [:] }
        source = (id, lines, fillers)
        guard open, id == noteID else { return }
        let first = kept == nil
        refind()
        if first, at != nil { say() }
    }
    /// Find… on note `id`: the bar opens on the match it was on, or, open already, its field takes the focus again with its
    /// text selected; the counter is read out and the current match brought into view.
    func start(_ id: String) {
        show(note: id)
        if !open {
            before = focusedResponder()
            open = true
            refind()
        }
        focusRequests += 1
        say()
    }
    /// The field's text changed: its first match is current.
    func type(_ text: String) {
        guard !text.unicodeScalars.elementsEqual(query.unicodeScalars) else { return }
        query = text; kept = nil
        refind()
        say()
    }
    /// Next (1) or Previous (-1), wrapping at the ends.
    func go(_ by: Int) {
        guard open, let at, !found.isEmpty else { return }
        self.at = Find.step(at, count: found.count, by: by); kept = current
        marks = Find.marks(found, current: self.at)
        say()
    }
    /// Escape or Close: the bar closes and its marks go; the focus goes back where it was when that still shows. The match
    /// the user was on is kept for the bar opened again.
    func close() {
        guard open else { return }
        open = false
        refind()
        // Once the bar has gone, so the page's own focus does not follow after.
        if let view = before as? NSView { Task { if let window = view.window, !view.isHiddenOrHasHiddenAncestor { window.makeFirstResponder(view) } } }
        before = nil
    }

    /// The matches found again in the shown words, while the bar is open; the current one stays the one it was.
    private func refind() {
        found = open ? Find.matches(shownLines(), query) : []
        at = Find.current(found, was: kept)
        if let at { kept = found[at] }
        marks = Find.marks(found, current: at)
    }
    /// The counter read out, unless the field is empty, and the current match brought into view.
    private func say() {
        if !counter.isEmpty { announce(counter) }
        revealRequests += 1
    }
    /// The lines of the note the bar finds in, each with the words the transcript shows; none while there is nothing to find.
    private func shownLines() -> [NoteLine] {
        guard let source, source.note == noteID, !whiteSpaceTrimmed(query).isEmpty else { return [] }
        guard let fillers = source.fillers else { return source.lines }
        var next: [String: (raw: String, shown: String)] = [:]
        let lines = source.lines.map { line in
            let kept = shownWords[line.id].flatMap { $0.raw.utf8.elementsEqual(line.text.utf8) ? $0.shown : nil }
            let shown = kept ?? withoutFillers(line.text, fillers: fillers)
            next[line.id] = (line.text, shown)
            return NoteLine(id: line.id, speaker: line.speaker, startMs: line.startMs, endMs: line.endMs, text: shown)
        }
        shownWords = next
        return lines
    }
    /// The view that has the focus in the key window: a text field rather than the editor it lends.
    private func focusedResponder() -> NSResponder? {
        let responder = keyWindow()?.firstResponder
        if let editor = responder as? NSTextView, editor.isFieldEditor { return editor.delegate as? NSResponder }
        return responder
    }
}
