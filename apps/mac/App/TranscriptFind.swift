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
    /// Each line's matches by line id, the current one apart, with the words they were found in; none while the bar is closed.
    private(set) var marks: [String: FoundWords] = [:]
    /// Bumped by Find…: the field takes the focus, its text selected.
    private(set) var focusRequests = 0
    /// The last focus request a field served, so a bar made again, as when the transcript moves between the inspector and
    /// the page, does not take the cursor.
    @ObservationIgnored var servedFocus = 0
    /// The last reveal request a transcript served, so a transcript made again keeps the reader's place.
    @ObservationIgnored var servedReveal = 0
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
    /// The words each line was last searched in, by id.
    @ObservationIgnored private var searched: [String: String] = [:]
    /// Where the focus was, in the bar's own window, before the bar opened, for Escape and Close to give it back; taken by the
    /// field as it first takes the cursor (`remember`).
    @ObservationIgnored private weak var before: NSResponder?
    @ObservationIgnored private var remembering = false
    /// Reads the counter out to VoiceOver; tests keep what it says.
    @ObservationIgnored var announce: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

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
        noteID = id; open = false; query = ""; kept = nil; before = nil; remembering = false
        refind()
    }
    /// The transcript's lines of note `id` and the filler words it hides now: found again while the bar is open. The first
    /// match to arrive while there was none becomes current, is read out and brought into view.
    func lines(_ lines: [NoteLine], fillers: [String]?, of id: String) {
        if source?.fillers != fillers { shownWords = [:] }
        source = (id, lines, fillers)
        guard open, id == noteID else { return }
        let first = found.isEmpty // none before, as after the lines lost every match, whatever place is kept
        refind()
        if first, at != nil { say() }
    }
    /// Find… on note `id`: the bar opens on the match it was on, or, open already, its field takes the focus again with its
    /// text selected; the counter is read out and the current match brought into view.
    func start(_ id: String) {
        show(note: id)
        if !open {
            before = nil; remembering = true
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
        marks = words(Find.marks(found, current: self.at))
        say()
    }
    /// Escape or Close: the bar closes and its marks go; the focus goes back where it was when that still shows. The match
    /// the user was on is kept for the bar opened again.
    func close() {
        guard open else { return }
        open = false
        refind()
        if let view = before as? NSView, let window = view.window, !view.isHiddenOrHasHiddenAncestor { window.makeFirstResponder(view) }
        before = nil; remembering = false
    }

    /// The matches found again in the shown words, while the bar is open; the current one stays the one it was.
    private func refind() {
        let lines = open ? shownLines() : []
        searched = Dictionary(lines.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        found = Find.matches(lines, query)
        at = Find.current(found, was: kept)
        if let at { kept = found[at] }
        marks = words(Find.marks(found, current: at))
    }
    /// Each line's marks with the words they were found in.
    private func words(_ marks: [String: [Find.Mark]]) -> [String: FoundWords] {
        marks.reduce(into: [:]) { $0[$1.key] = FoundWords(words: searched[$1.key] ?? "", marks: $1.value) }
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
    /// The bar's field takes the cursor from `responder` in its own window as the bar opens: kept for Escape and Close, a text
    /// field rather than the editor it lends.
    func remember(_ responder: NSResponder?) {
        guard remembering else { return }
        remembering = false
        before = (responder as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSResponder : nil } ?? responder
    }
}

/// Note R26: a line's matches with the words they were found in: a row draws them only over those very words, so after the
/// words change, by an edit, filler words hidden or a new transcript, it draws none until the find runs again.
struct FoundWords: Equatable {
    let words: String
    let marks: [Find.Mark]
    /// The marks to draw over `shown`, compared by Unicode scalars, as the offsets are.
    func marks(over shown: String) -> [Find.Mark] { words.unicodeScalars.elementsEqual(shown.unicodeScalars) ? marks : [] }
}
