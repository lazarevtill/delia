// Spec: docs/specs/note.md
// Two speakers of a note that are one person (R19): one's lines go to the other, and Undo takes them back.

/// What a merge changed, for its Undo.
public struct SpeakerMerge: Sendable, Equatable {
    /// The speaker that went, and where they were in the list.
    public let gone: NoteSpeaker, at: Int
    /// The other as they were, and the name they have since.
    public let into: NoteSpeaker, name: String
    /// The lines that went from one to the other, by id and start.
    let lines: [Line]
    struct Line: Sendable, Hashable { let id: String, startMs: Int64 }
}

/// R19: gives every line of `from` to `into` and takes `from` off the note. `into` keeps its name, unless `automatic` says
/// Delia gave it and not `from`'s, and its voice print, unless it has none; Me keeps both as they are. Nil, changing nothing,
/// when `from` is Me, is `into`, or either is not there.
public func mergeSpeakers(_ body: inout NoteBody, from: String, into: String, automatic: (NoteSpeaker) -> Bool) -> SpeakerMerge? {
    guard from != into, let at = body.speakers.firstIndex(where: { $0.id == from }), let kept = body.speakers.firstIndex(where: { $0.id == into }),
          !body.speakers[at].isMe else { return nil }
    let gone = body.speakers[at], before = body.speakers[kept]
    if !before.isMe {
        if automatic(before), !automatic(gone) { body.speakers[kept].name = gone.name }
        if before.voicePrint == nil { body.speakers[kept].voicePrint = gone.voicePrint }
    }
    let name = body.speakers[kept].name
    body.speakers.remove(at: at)
    var lines: [SpeakerMerge.Line] = []
    for i in body.lines.indices where body.lines[i].speaker == from {
        body.lines[i].speaker = into
        lines.append(.init(id: body.lines[i].id, startMs: body.lines[i].startMs))
    }
    return SpeakerMerge(gone: gone, at: at, into: before, name: name, lines: lines)
}

/// R19: Undo of `merge`: its lines and the speaker that went come back, and the other's name and print, unless the name was
/// changed since. False, changing nothing, when the note no longer has the other speaker or has the one that went, as after a
/// new transcript.
public func unmergeSpeakers(_ body: inout NoteBody, _ merge: SpeakerMerge) -> Bool {
    guard !body.speakers.contains(where: { $0.id == merge.gone.id }), let kept = body.speakers.firstIndex(where: { $0.id == merge.into.id }) else { return false }
    if body.speakers[kept].name == merge.name { body.speakers[kept].name = merge.into.name }
    body.speakers[kept].voicePrint = merge.into.voicePrint
    body.speakers.insert(merge.gone, at: min(merge.at, body.speakers.count))
    let moved = Set(merge.lines)
    for i in body.lines.indices where body.lines[i].speaker == merge.into.id && moved.contains(.init(id: body.lines[i].id, startMs: body.lines[i].startMs)) {
        body.lines[i].speaker = merge.gone.id
    }
    return true
}
