// Spec: docs/specs/recording.md
//! R31: which note's kept audio the budget sweeps next. Reading sizes and deleting files is the app's job.

/// One note's kept audio as the sweep sees it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct KeptAudio {
    pub id: String,
    pub start_ms: i64,
    /// Only a ready note's audio counts against the budget and can be swept.
    pub ready: bool,
    /// The bytes of its WAVs now.
    pub bytes: u64,
    /// Its audio could not be deleted in this sweep: it still counts, but the sweep goes on with the next note.
    pub stuck: bool,
}

/// The note whose audio goes next: while the ready notes' audio is over `budget`, the oldest ready note that still
/// has audio and is not stuck. Notes with the same start go in id order.
pub fn next_to_sweep(notes: &[KeptAudio], budget: u64) -> Option<&str> {
    let total: u64 = notes.iter().filter(|n| n.ready).map(|n| n.bytes).sum();
    if total <= budget {
        return None;
    }
    notes
        .iter()
        .filter(|n| n.ready && n.bytes > 0 && !n.stuck)
        .min_by(|a, b| a.start_ms.cmp(&b.start_ms).then_with(|| a.id.cmp(&b.id)))
        .map(|n| n.id.as_str())
}
