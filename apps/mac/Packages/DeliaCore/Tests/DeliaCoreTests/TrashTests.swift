// Move to Trash with an Undo notice (docs/specs/note.md R17): the notes waiting, case by case.
import DeliaCore
import Testing

// spec: note R17
@Test func deletedNotesWaitUnderOneNoticeAndGoOnlyWhenItEnds() {
    var trash = PendingTrash<String>()
    #expect(!trash.timing && trash.notes.isEmpty, "no notice, no time")
    let joined = trash.add(["a", "b", "a"])
    #expect(joined == ["a", "b"])
    #expect(trash.notes == ["a", "b"] && trash.timing, "one notice for both")
    let started = trash.round
    #expect(trash.due(started))
    let ended = trash.take()
    #expect(ended == ["a", "b"], "the time ended: all of them go")
    #expect(trash.notes.isEmpty && !trash.timing && !trash.due(started), "no notice once it ended")
    let again = trash.take()
    #expect(again.isEmpty, "nothing more to move")
}

// spec: note R17
@Test func aDeleteWhileTheNoticeShowsJoinsItAndItsTimeStartsAgain() {
    var trash = PendingTrash<String>()
    _ = trash.add(["a"])
    let first = trash.round
    let same = trash.add(["a"])
    #expect(same.isEmpty && trash.round == first, "the same note again changes nothing")
    let fresh = trash.add(["b", "a"])
    #expect(fresh == ["b"])
    #expect(trash.notes == ["a", "b"], "the notice counts both")
    #expect(!trash.due(first) && trash.due(trash.round), "the time that started before the join ends nothing")
    let ended = trash.take()
    #expect(ended == ["a", "b"], "all of the notice when it ends")
}

// spec: note R17
@Test func undoPutsEveryNoteBackAndThePageWhereTheFirstDeleteFoundIt() {
    var trash = PendingTrash<String>()
    _ = trash.add(["a"], from: "a", to: "b")
    _ = trash.add(["b"], from: "b", to: "c")
    let undone = trash.undo(shown: "c")
    #expect(undone.notes == ["a", "b"] && undone.page == "a", "each move undone, the last first")
    #expect(trash.notes.isEmpty && !trash.timing, "Undo ends the notice")
    let none = trash.undo(shown: "c")
    #expect(none.notes.isEmpty && none.page == nil, "no notice, nothing to undo")

    // The page left where the deletes took it stays.
    _ = trash.add(["a"], from: "a", to: "b")
    let stays = trash.undo(shown: "home")
    #expect(stays.page == nil)
    // A delete that moved no page: only the move of the one that did is undone.
    _ = trash.add(["x"])
    _ = trash.add(["d"], from: "d", to: "e")
    let one = trash.undo(shown: "e")
    #expect(one.notes == ["x", "d"] && one.page == "d")
    // The user went elsewhere between two deletes: Undo goes back to where the last delete found the page.
    _ = trash.add(["a"], from: "a", to: "b")
    _ = trash.add(["x"], from: "x", to: "y")
    let last = trash.undo(shown: "y")
    #expect(last.page == "x")
}

// spec: note R17
@Test func theNoticeStaysWhileThePointerIsOverItAndItsWholeTimeStartsAgainAfter() {
    var trash = PendingTrash<String>()
    let early = trash.hold(true)
    #expect(!early, "holding with no notice starts nothing")
    _ = trash.add(["a"])
    #expect(!trash.timing, "held from the start")
    let left = trash.hold(false)
    #expect(left && trash.timing, "leaving it starts its time")
    let started = trash.round
    let twice = trash.hold(false)
    #expect(!twice && trash.round == started, "a leave that changes nothing starts nothing again")
    let back = trash.hold(true)
    #expect(!back && !trash.due(started), "the pointer back over it stops the time")
    let again = trash.hold(false)
    #expect(again && trash.due(trash.round) && trash.round != started, "the whole time again")
    // A notice that ended under the pointer: the next one is not held.
    _ = trash.hold(true)
    _ = trash.take()
    _ = trash.add(["b"])
    #expect(trash.timing && !trash.held)
}

// spec: note R17
@Test func quitOrSleepDuringTheNoticeMovesNothingAndLeavesNoNotice() {
    var trash = PendingTrash<String>()
    _ = trash.add(["a"], from: "a", to: "b")
    let started = trash.round
    let back = trash.take()
    #expect(back == ["a"], "the notes the caller puts back")
    let undone = trash.undo(shown: "b")
    #expect(!trash.due(started) && undone.notes.isEmpty && undone.page == nil)
}
