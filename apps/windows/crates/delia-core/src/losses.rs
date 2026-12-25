// Spec: docs/specs/note.md
//! Where a recording lost sound (R29): the stretches a source missed, as the places its note names.

use crate::note::SourceKind;

/// R29: one place where `source` lost sound: where on the recording's timeline, and how much is missing there.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Loss {
    pub source: SourceKind,
    pub start_ms: u64,
    pub length_ms: u64,
}

/// R29: the places of the stretches `lost`, each from and to in ms, in a recording that ends at `end_ms`: stretches
/// less than `join_ms` apart are one place, whose length is only what is missing, and a place with less than `min_ms`
/// missing is left out.
pub fn places(
    source: SourceKind,
    lost: &[(u64, u64)],
    end_ms: u64,
    join_ms: u64,
    min_ms: u64,
) -> Vec<Loss> {
    let mut lost = lost.to_vec();
    lost.sort_unstable();
    let mut places: Vec<Loss> = Vec::new();
    // Where the last stretch taken ends.
    let mut until = 0;
    for (from, to) in lost {
        let (from, to) = (from.max(until), to.min(end_ms));
        if from >= to {
            continue;
        }
        match places.last_mut() {
            Some(place) if from - until < join_ms => place.length_ms += to - from,
            _ => places.push(Loss {
                source,
                start_ms: from,
                length_ms: to - from,
            }),
        }
        until = to;
    }
    places.retain(|place| place.length_ms >= min_ms);
    places
}
