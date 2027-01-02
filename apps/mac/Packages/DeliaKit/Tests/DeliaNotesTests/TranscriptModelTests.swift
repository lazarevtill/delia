// The selected note's observable transcript (docs/specs/recording.md R34, R35): the view follows only from the bottom,
// the final transcript replaces every live line and keeps the reader's place by time, and an update for another
// selection or with an older sequence, such as a live publication that arrives after the final transcript, changes
// nothing.
import Foundation
import Testing
import DeliaCore
@testable import DeliaNotes

private func line(_ id:String,_ speaker:String,_ startMs:Int64,_ text:String)->NoteLine {
    NoteLine(id:id,speaker:speaker,startMs:startMs,endMs:startMs+400,text:text)
}
private func note(_ id:String,status:NoteStatus = .recording)->StoredNote {
    var note=StoredNote(header:NoteHeader(id:id,title:"",startMs:0,startLocal:""));note.header.status=status;return note
}
private let live=liveSpeakers(me:"Me",others:"Others")

@Suite(.timeLimit(.minutes(1))) @MainActor struct TranscriptModelTests {
    // spec: playback R2. A replacement can reuse an old id and still move its time.
    @Test func playbackTracksTheCurrentTranscriptAndNoteOnly() throws {
        let model = TranscriptModel()
        var saved = note("one", status: .ready)
        saved.body.lines = [line("same", "me", 0, "A")]
        model.select(saved)
        #expect(model.heard(in: "one", at: 0) == "same")
        saved.body.lines[0] = line("same", "me", 500, "B")
        model.edited(saved, stamp: try #require(model.stamp("one")))
        #expect(model.heard(in: "one", at: 0) == nil)
        #expect(model.heard(in: "one", at: 500) == "same")
        var other = note("two", status: .ready)
        other.body.lines = [line("same", "me", 0, "C")]
        model.select(other)
        #expect(model.heard(in: "one", at: 0) == nil)
        #expect(model.heard(in: "two", at: 500) == nil)
        #expect(model.heard(in: "two", at: 0) == "same")
    }

    // spec: recording R34 R35, fillers R2. The store has already interleaved both sources.
    @Test func aSavedLiveSnapshotKeepsTheReadersPlaceAndReusesUnchangedRows() {
        var saved = note("1")
        let first = line("live-microphone-0", "me", 500, "a")
        let second = line("live-system-0", "others", 500, "b")
        saved.body.lines = [first, second]
        saved.body.speakers = live
        let model = TranscriptModel()
        model.select(note("1"))
        let anchor = ViewportAnchor(timeMs: 600, offset: 7)
        let stamp = model.stamp("1", count: 3)!
        #expect(model.apply(saved, stamp: stamp, wasAtBottom: false, anchor: anchor))
        #expect(model.lines == [first, second])
        #expect(model.follow == .anchor(lineID: second.id, offset: 7))
        let before = model.display(fillers: nil, paragraphChars: 6)
        saved.body.error = NoteFailure(code: "audio-unreadable")
        let next = model.stamp("1", count: 3)!
        #expect(model.apply(saved, stamp: next, wasAtBottom: true, anchor: nil))
        #expect(model.failureCode == "audio-unreadable" && model.follow == .bottom)
        #expect(model.display(fillers: nil, paragraphChars: 6) === before)
        saved.body.lines[0].text = "corrected"
        saved.body.error = nil
        #expect(!model.apply(saved, stamp: stamp, wasAtBottom: false, anchor: anchor))
        #expect(model.lines.first?.text == "a")
        let current = model.stamp("1", count: 3)!
        #expect(model.apply(saved, stamp: current, wasAtBottom: false, anchor: anchor))
        #expect(model.display(fillers: nil, paragraphChars: 6).words == ["corrected", "b"])
        #expect(model.failureCode == nil)
        // Swift String equality alone would keep the old spelling across this replacement.
        for text in ["caf\u{E9}", "cafe\u{301}"] {
            saved.body.lines[0].text = text
            #expect(model.apply(saved, stamp: model.stamp("1", count: 3)!, wasAtBottom: true, anchor: nil))
            let shown = model.display(fillers: nil, paragraphChars: 6)
            #expect(shown.words[0].utf8.elementsEqual(text.utf8))
        }
        saved.body.lines.removeAll()
        #expect(model.apply(saved, stamp: model.stamp("1", count: 3)!, wasAtBottom: false, anchor: anchor))
        #expect(model.lines.isEmpty && model.follow == .none)
    }

    // spec: recording R34 R35. A malformed source cannot erase the other source or a final line.
    @Test func anUnorderedOrMalformedLiveSnapshotStillChecksEachSource() {
        var selected = note("1")
        let earlier = line("live-system-0", "others", 500, "earlier")
        let first = line("live-microphone-0", "me", 100, "first")
        let second = line("live-microphone-1", "me", 700, "second")
        let final = line("f1", "me", 400, "final")
        selected.body.lines = [earlier]
        let model = TranscriptModel()
        model.select(selected)
        var stored = selected
        stored.body.lines = [second, first, earlier]
        #expect(model.apply(stored, stamp: model.stamp("1", count: 3)!, wasAtBottom: true, anchor: nil))
        #expect(model.lines == [first, earlier, second])
        let duplicate = line("live-system-0", "others", 200, "invalid")
        stored.body.lines = [duplicate, earlier, second]
        #expect(model.apply(stored, stamp: model.stamp("1", count: 3)!, wasAtBottom: true, anchor: nil))
        #expect(model.lines == [earlier, second])
        selected.body.lines = [final]
        model.select(selected)
        stored.body.lines = [first, earlier]
        #expect(model.apply(stored, stamp: model.stamp("1", count: 3)!, wasAtBottom: true, anchor: nil))
        #expect(model.lines == [first, final, earlier])
    }

    // spec: fillers R2, note R20 R28, recording R35
    @Test func onlyTheCurrentTranscriptReusesItsDisplayedWordsAndTurns() {
        let model = TranscriptModel()
        var first = note("1")
        first.body.lines = [line("1", "a", 0, "Um, hello."), line("2", "b", 500, "uh"), line("3", "a", 900, "World.")]
        let epoch = model.select(first)
        let hidden = ["um", "uh"]
        let rows = model.display(fillers: hidden, paragraphChars: 6)
        #expect(rows.ids == ["1", "3"] && rows.lines.first?.text == "Um, hello.")
        #expect(rows.words == ["Hello.", "World."] && rows.starts == [.turn, .paragraph])
        #expect(model.display(fillers: hidden, paragraphChars: 6) === rows)
        #expect(model.display(fillers: hidden, paragraphChars: 7).starts == [.turn, .none])
        #expect(model.display(fillers: nil, paragraphChars: 6).lines == first.body.lines)
        let change = BuiltTranscript(speakers: [], lines: [line("1", "a", 0, "Edited.")])
        model.apply(.replace(change), stamp: TranscriptStamp(noteID: "1", epoch: epoch, sequence: 1), wasAtBottom: false, anchor: nil)
        #expect(model.display(fillers: hidden, paragraphChars: 6).words == ["Edited."])
        model.select(note("2"))
        #expect(model.display(fillers: hidden, paragraphChars: 6).lines.isEmpty)
    }

    // spec: recording R34, fillers R1 R2, note R28. A saved line retains its original
    // spelling. Visibility, paragraph starts and visible text belong to the latest view.
    @Test func liveFilteringKeepsHiddenAndCorrectedLinesInStep() {
        var saved = note("1")
        saved.body.speakers = live
        saved.body.lines = [line("live-microphone-0", "me", 0, "Um, hello."),
                            line("live-system-0", "others", 500, "uh"),
                            line("live-microphone-1", "me", 900, "World.")]
        let model = TranscriptModel()
        model.select(saved)
        let hidden = ["um", "uh"]
        #expect(model.display(fillers: hidden, paragraphChars: 6).words == ["Hello.", "World."])
        saved.body.lines[2].speaker = "others"
        saved.body.lines.append(line("live-system-1", "others", 1100, "Uh, yes."))
        #expect(model.apply(saved, stamp: model.stamp("1", count: 3)!, wasAtBottom: true, anchor: nil))
        let rows = model.display(fillers: hidden, paragraphChars: 6)
        #expect(rows.words == ["Hello.", "World.", "Yes."])
        #expect(rows.starts == [.turn, .turn, .paragraph])
        #expect(rows.lines.last?.text == "Uh, yes.")
        saved.body.lines[0].text = "Um, changed."
        saved.body.lines.remove(at: 1)
        #expect(model.apply(saved, stamp: model.stamp("1", count: 3)!, wasAtBottom: true, anchor: nil))
        #expect(model.display(fillers: hidden, paragraphChars: 6).words == ["Changed.", "World.", "Yes."])
        saved.body.lines.removeLast()
        #expect(model.apply(saved, stamp: model.stamp("1", count: 3)!, wasAtBottom: true, anchor: nil))
        #expect(model.display(fillers: ["uh"], paragraphChars: 6).words == ["Um, changed.", "World."])
        #expect(model.display(fillers: nil, paragraphChars: 6).lines == saved.body.lines)
    }

    // spec: recording R34, fillers R2. Both sources can publish before the next layout.
    @Test func twoLivePublicationsShareAtMostTheLastFilteredLayout() {
        let model = TranscriptModel(), hidden = ["um", "uh"]
        var saved = note("1")
        saved.body.lines = [line("live-microphone-0", "me", 0, "Um, hello.")]
        model.select(saved)
        weak var previous = model.display(fillers: hidden, paragraphChars: 6)
        for row in [line("live-system-0", "others", 100, "uh"), line("live-microphone-1", "me", 500, "World.")] {
            saved.body.lines.append(row)
            #expect(model.apply(saved, stamp: model.stamp("1", count: 3)!, wasAtBottom: true, anchor: nil))
        }
        #expect(previous != nil)
        #expect(model.display(fillers: hidden, paragraphChars: 6).words == ["Hello.", "World."])
        #expect(previous == nil)
        previous = model.display(fillers: hidden, paragraphChars: 6)
        saved.body.lines.removeLast()
        #expect(model.apply(saved, stamp: model.stamp("1", count: 3)!, wasAtBottom: true, anchor: nil))
        #expect(previous != nil)
        model.select(note("2"))
        #expect(previous == nil)
    }

    // spec: fillers R1 R2. Exact lowercased spelling also applies to a cached word list.
    @Test func aDifferentSpellingInTheFillerListChangesWhichWordsShow() {
        var saved = note("1")
        let text = "a\u{308}hm done"
        saved.body.lines = [line("live-microphone-0", "me", 0, text)]
        let model = TranscriptModel()
        model.select(saved)
        #expect(model.display(fillers: ["a\u{308}hm"], paragraphChars: 6).words == ["done"])
        #expect(model.display(fillers: ["ähm"], paragraphChars: 6).words == [text])
        saved.body.lines.append(line("live-microphone-1", "me", 1000, "yes"))
        #expect(model.apply(saved, stamp: model.stamp("1", count: 3)!, wasAtBottom: true, anchor: nil))
        #expect(model.display(fillers: ["a\u{308}hm"], paragraphChars: 6).words == ["done", "yes"])
    }

    // spec: recording R34
    @Test func followOnlyIfPreviouslyAtBottom() {
        let model=TranscriptModel(),epoch=model.select(note("1"))
        model.apply(.live(.microphone,[line("live-microphone-0","me",1000,"a")],live),stamp:.init(noteID:"1",epoch:epoch,sequence:1),wasAtBottom:true,anchor:nil)
        #expect(model.follow == .bottom);#expect(model.followRevision==1)
        // The same action again is a new revision, so the view scrolls to the bottom again.
        model.apply(.live(.microphone,[line("live-microphone-0","me",1000,"a"),line("live-microphone-1","me",2000,"b")],live),stamp:.init(noteID:"1",epoch:epoch,sequence:2),wasAtBottom:true,anchor:nil)
        #expect(model.follow == .bottom);#expect(model.followRevision==2)
        // A reader of earlier text is not moved: the line that holds the anchor's time keeps the place.
        model.apply(.live(.system,[line("live-system-0","others",3000,"c")],live),stamp:.init(noteID:"1",epoch:epoch,sequence:3),
            wasAtBottom:false,anchor:ViewportAnchor(timeMs:1200,offset:9))
        #expect(model.follow == .anchor(lineID:"live-microphone-0",offset:9));#expect(model.followRevision==3)
        model.apply(.live(.system,[line("live-system-0","others",3000,"c"),line("live-system-1","others",4000,"d")],live),
            stamp:.init(noteID:"1",epoch:epoch,sequence:4),wasAtBottom:false,anchor:nil)
        #expect(model.follow == FollowAction.none)
        #expect(model.lines.map(\.id)==["live-microphone-0","live-microphone-1","live-system-0","live-system-1"])
    }
    // spec: recording R34 R35
    @Test func finalReplacementRemovesLiveIDsAndOthersAndAnchorsByTime() {
        let model=TranscriptModel(),epoch=model.select(note("1"))
        model.apply(.live(.microphone,[line("live-microphone-0","me",1000,"hello")],live),stamp:.init(noteID:"1",epoch:epoch,sequence:1),wasAtBottom:true,anchor:nil)
        model.apply(.live(.system,[line("live-system-0","others",5000,"there"),line("live-system-1","others",9000,"again")],live),
            stamp:.init(noteID:"1",epoch:epoch,sequence:2),wasAtBottom:true,anchor:nil)
        #expect(model.speakers.map(\.id)==["me","others"])
        let final=BuiltTranscript(speakers:[NoteSpeaker(id:"me",name:"Me",color:0,isMe:true),NoteSpeaker(id:"p2",name:"Person 2",color:1,isMe:false)],
            lines:[line("l1","me",1000,"hello"),line("l2","p2",4800,"there"),line("l3","p2",9100,"again")])
        // The reader was 40 points into the line at 5.2 s; the final line holding that time is l2.
        model.apply(.replace(final),stamp:.init(noteID:"1",epoch:epoch,sequence:3),wasAtBottom:false,anchor:ViewportAnchor(timeMs:5200,offset:40))
        #expect(model.lines.map(\.id)==["l1","l2","l3"]);#expect(!model.lines.contains{$0.id.hasPrefix("live-")})
        #expect(model.speakers.map(\.id)==["me","p2"]);#expect(!model.speakers.contains{$0.id=="others"})
        #expect(model.follow == .anchor(lineID:"l2",offset:40))
    }
    // spec: recording R34 R35
    @Test func liveLateAppendAfterFinalIsIgnored() {
        let model=TranscriptModel(),epoch=model.select(note("1"))
        model.apply(.live(.microphone,[line("live-microphone-0","me",1000,"hello")],live),stamp:.init(noteID:"1",epoch:epoch,sequence:1),wasAtBottom:true,anchor:nil)
        // A live publication taken before the final transcript's reaches the model after it: its sequence is the one
        // it took before its work, older than the final one's, so it changes nothing.
        model.apply(.replace(BuiltTranscript(speakers:[live[0]],lines:[line("l1","me",1000,"hello")])),stamp:.init(noteID:"1",epoch:epoch,sequence:3),wasAtBottom:true,anchor:nil)
        let revision=model.followRevision
        model.apply(.live(.microphone,[line("live-microphone-0","me",1000,"hello"),line("live-microphone-1","me",2000,"late")],live),
            stamp:.init(noteID:"1",epoch:epoch,sequence:2),wasAtBottom:true,anchor:nil)
        #expect(model.lines.map(\.id)==["l1"]);#expect(model.speakers.map(\.id)==["me"]);#expect(model.followRevision==revision)
    }
    // spec: recording R34
    @Test func aNewerLiveUpdateStillAppliesAfterTheFinalTranscript() {
        // A note selected ready, with its final transcript, then a newer live update, as the window's own check sends.
        var ready=note("1",status:.ready);ready.body.lines=[line("l1","me",1000,"final")];ready.body.speakers=[live[0]]
        let model=TranscriptModel(),epoch=model.select(ready)
        model.apply(.replace(BuiltTranscript(speakers:[live[0]],lines:[line("f1","me",1000,"final")])),stamp:.init(noteID:"1",epoch:epoch,sequence:1),
            wasAtBottom:false,anchor:ViewportAnchor(timeMs:1000,offset:5))
        model.apply(.live(.microphone,[line("live-microphone-0","me",2000,"live")],[live[0]]),stamp:.init(noteID:"1",epoch:epoch,sequence:2),wasAtBottom:true,anchor:nil)
        #expect(model.lines.map(\.id)==["f1","live-microphone-0"]);#expect(model.follow == .bottom)
    }
    // spec: note R19 R20: the user's change shows in place: no follow, no restore, so the reader stays where they are and
    // only the changed row lays out again; a change older than an update already shown changes nothing
    @Test func aChangeOfTheUsersShowsInPlaceWithoutMovingTheReader() {
        var ready=note("1",status:.ready);ready.body.lines=[line("l1","me",1000,"helo"),line("l2","me",2000,"two")];ready.body.speakers=[live[0]]
        let model=TranscriptModel();model.select(ready)
        let stamp=model.stamp("1")!,revision=model.followRevision
        var changed=ready;changed.body.lines[0].text="hello";changed.body.speakers[0].name="Anna";changed.body.edited=true
        model.edited(changed,stamp:stamp)
        #expect(model.lines.map(\.text)==["hello","two"]);#expect(model.speakers[0].name=="Anna")
        #expect(model.followRevision==revision);#expect(model.follow == FollowAction.none)
        // Taken before a newer update was shown: dropped.
        let late=model.stamp("1")!,newer=model.stamp("1")!
        model.edited(ready,stamp:newer)
        changed.body.lines[1].text="late";model.edited(changed,stamp:late)
        #expect(model.lines.map(\.text)==["helo","two"])
        #expect(model.stamp("2")==nil)
    }
    // spec: recording R34 R35
    @Test func selectingAnotherNoteRejectsOldDeltas() {
        let model=TranscriptModel(),first=model.select(note("a")),second=model.select(note("b"))
        #expect(first != second)
        model.apply(.live(.microphone,[line("live-microphone-0","me",1000,"for a")],live),stamp:.init(noteID:"a",epoch:first,sequence:1),wasAtBottom:true,anchor:nil)
        model.apply(.live(.microphone,[line("live-microphone-0","me",1000,"old epoch")],live),stamp:.init(noteID:"b",epoch:first,sequence:1),wasAtBottom:true,anchor:nil)
        model.pending(true,stamp:.init(noteID:"a",epoch:first,sequence:2));model.failure("decode-failed",stamp:.init(noteID:"a",epoch:first,sequence:3))
        #expect(model.noteID=="b");#expect(model.lines.isEmpty);#expect(!model.transcriptionPending);#expect(model.failureCode==nil);#expect(model.followRevision==0)
        model.apply(.live(.microphone,[line("live-microphone-0","me",1000,"for b")],live),stamp:.init(noteID:"b",epoch:second,sequence:1),wasAtBottom:true,anchor:nil)
        #expect(model.lines.map(\.text)==["for b"])
        // Selecting the first note again starts a third epoch: the first one's late update still changes nothing.
        let third=model.select(note("a"))
        model.apply(.live(.microphone,[line("live-microphone-0","me",1000,"late")],live),stamp:.init(noteID:"a",epoch:first,sequence:9),wasAtBottom:true,anchor:nil)
        #expect(third != first);#expect(model.lines.isEmpty)
    }
}
