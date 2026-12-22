// Spec: docs/specs/note.md
//! Two speakers of a note that are one person (R19): one's lines go to the other, and Undo takes them back.

use crate::note::{Note, Speaker};

/// What a merge changed, for its Undo.
#[derive(Clone, Debug, PartialEq)]
pub struct Merged {
    /// The speaker that went, and where it was in the list.
    from: (usize, Speaker),
    /// The other as it was.
    into: Speaker,
    /// The lines that went from one to the other, by id and start.
    lines: Vec<(String, u64)>,
}

impl Merged {
    /// The id of the speaker that went.
    pub fn gone(&self) -> &str {
        &self.from.1.id
    }
}

/// R19: gives every line of `from` to `into` and takes `from` off the note. `into` keeps its name, unless `automatic`
/// says Delia gave it and not `from`'s, and its voice print, unless it has none; Me keeps both as they are. `None`,
/// changing nothing, when `from` is Me, is `into`, or either is not there.
pub fn merge(
    note: &mut Note,
    from: &str,
    into: &str,
    automatic: impl Fn(&Speaker) -> bool,
) -> Option<Merged> {
    let at = |id: &str| note.speakers.iter().position(|s| s.id == id);
    let (gone, kept) = (at(from)?, at(into)?);
    if gone == kept || note.speakers[gone].is_me {
        return None;
    }
    let before = note.speakers[kept].clone();
    let speaker = note.speakers[gone].clone();
    let target = &mut note.speakers[kept];
    if !target.is_me {
        if automatic(target) && !automatic(&speaker) {
            target.name = speaker.name.clone();
        }
        if target.voice_print.is_none() {
            target.voice_print = speaker.voice_print.clone();
        }
    }
    note.speakers.remove(gone);
    let mut lines = Vec::new();
    for line in note.lines.iter_mut().filter(|l| l.speaker == from) {
        line.speaker = into.to_string();
        lines.push((line.id.clone(), line.start_ms));
    }
    Some(Merged {
        from: (gone, speaker),
        into: before,
        lines,
    })
}

/// R19: Undo of `merged`: its lines and the speaker that went come back, and the other's name and print, unless the
/// name was changed since. `None`, changing nothing, when the note no longer has the other speaker or has the one that
/// went, as after a new transcript.
pub fn unmerge(note: &mut Note, merged: &Merged, name_given: &str) -> Option<()> {
    let Merged {
        from: (at, speaker),
        into,
        lines,
    } = merged;
    if note.speakers.iter().any(|s| s.id == speaker.id) {
        return None;
    }
    let target = note.speakers.iter_mut().find(|s| s.id == into.id)?;
    if target.name == name_given {
        target.name = into.name.clone();
    }
    target.voice_print = into.voice_print.clone();
    let at = (*at).min(note.speakers.len());
    note.speakers.insert(at, speaker.clone());
    for line in note.lines.iter_mut().filter(|l| l.speaker == into.id) {
        if lines
            .iter()
            .any(|(id, start)| *id == line.id && *start == line.start_ms)
        {
            line.speaker = speaker.id.clone();
        }
    }
    Some(())
}
