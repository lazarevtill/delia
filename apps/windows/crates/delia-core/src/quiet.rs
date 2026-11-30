// Spec: docs/specs/recording.md
//! R34: how long a recording has been quiet, as the live transcript found it: only audio it examined and found
//! without speech counts, on every track it examined, so speech, a stretch it could not decode, and a stretch no one
//! examined, as a Pause, a lost device or audio dropped before it was reached leaves, each start the quiet again. Pure:
//! the live worker feeds it.

/// Each track's examined audio and where the quiet began, in ms on the recording's timeline.
#[derive(Clone, Debug, Default)]
pub struct QuietClock {
    from: u64,
    examined: [Option<u64>; 2],
}

impl QuietClock {
    /// Track `track` (0 the microphone, 1 the computer's sound) was examined up to `examined`, its latest unexamined
    /// stretch ending at `broken`, from which the quiet starts again.
    pub fn reached(&mut self, track: usize, examined: u64, broken: u64) {
        self.from = self.from.max(broken);
        self.examined[track] =
            Some(self.examined[track].map_or(examined, |before| before.max(examined)));
    }

    /// Speech that ended at `until`, or a stretch that could not be decoded and ended there.
    pub fn spoke(&mut self, until: u64) {
        self.from = self.from.max(until);
    }

    /// How long every examined track has been quiet: the least of their quiets, none while no track was examined.
    pub fn quiet_ms(&self) -> u64 {
        self.examined
            .iter()
            .flatten()
            .map(|&examined| examined.saturating_sub(self.from))
            .min()
            .unwrap_or(0)
    }
}
