// Spec: docs/specs/note.md R17
// Move to Trash on the Mac asks nothing: the notes leave the list at once and wait under a notice with Undo; they go to the
// Trash only when the notice ends, and Undo, Quit or sleep before then moves nothing.

/// R17: the notes waiting under the notice, and where their deletes took the page. `Page` is what the window shows.
public struct PendingTrash<Page: Equatable & Sendable>: Sendable {
    /// The notice's notes, in the order deleted; empty while no notice shows.
    public private(set) var notes: [String] = []
    /// The pointer is over the notice, which then stays.
    public private(set) var held = false
    /// Counts each start and stop of the notice's time: a time that started before the last one ends nothing (`due`).
    public private(set) var round = 0
    private var moves: [Move] = []
    private struct Move: Sendable { let from: Page, to: Page }
    public init() {}

    /// The notice's time runs: it shows and the pointer is not over it.
    public var timing: Bool { !notes.isEmpty && !held }
    /// The time that started at `round` ended: true while it is still the notice's time, so the notice ends.
    public func due(_ round: Int) -> Bool { timing && round == self.round }
    /// A delete: of `ids`, those not waiting yet join the notice, whose whole time starts again; `from` and `to` are where the
    /// delete took the page, when it did. Returns those that joined; with none, nothing changes.
    public mutating func add(_ ids: [String], from: Page? = nil, to: Page? = nil) -> [String] {
        var fresh: [String] = []
        for id in ids where !notes.contains(id) && !fresh.contains(id) { fresh.append(id) }
        guard !fresh.isEmpty else { return [] }
        notes += fresh
        if let from, let to { moves.append(Move(from: from, to: to)) }
        round += 1
        return fresh
    }
    /// Undo: every note back, and the page to show: each delete's move undone, the last first, while the page still shows
    /// where that delete took it; nil when the page stays.
    public mutating func undo(shown: Page) -> (notes: [String], page: Page?) {
        var page = shown
        for move in moves.reversed() where move.to == page { page = move.from }
        return (take(), page == shown ? nil : page)
    }
    /// The notice ends, by its time, by Quit or by sleep: its notes, and no notice, whose next one starts unheld.
    public mutating func take() -> [String] {
        defer { notes = []; moves = []; held = false; round += 1 }
        return notes
    }
    /// The pointer over the notice holds it; leaving it starts its whole time again. True when the time must start again.
    public mutating func hold(_ on: Bool) -> Bool {
        guard on != held else { return false }
        held = on; round += 1
        return timing
    }
}
