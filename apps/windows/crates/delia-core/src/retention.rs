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

/// R31, R43, R47. Visit the oldest ready notes first, breaking ties by id. A held or
/// partially deleted recording still counts. Ask how many bytes remain after each attempt
/// without sorting again or retrying that note in this sweep.
pub fn sweep_in_order(
    notes: &[KeptAudio],
    budget: u64,
    before_ms: Option<i64>,
    mut bytes_left: impl FnMut(&KeptAudio) -> u64,
) {
    let mut ready: Vec<_> = notes.iter().filter(|n| n.ready && n.bytes > 0).collect();
    let mut total: u128 = ready.iter().map(|n| u128::from(n.bytes)).sum();
    let budget = u128::from(budget);
    if total <= budget && before_ms.is_none() {
        return;
    }
    ready.sort_unstable_by_key(|n| (n.start_ms, n.id.as_str()));
    for note in ready.into_iter().filter(|n| !n.stuck) {
        if total <= budget && before_ms.is_none_or(|cut| note.start_ms >= cut) {
            break;
        }
        total = total - u128::from(note.bytes) + u128::from(bytes_left(note));
    }
}
