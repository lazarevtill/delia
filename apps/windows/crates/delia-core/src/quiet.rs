// Spec: docs/specs/recording.md
//! R34: how long a recording has been quiet, as the live transcript found it: from the end of the last speech on any
//! track, or of a stretch it could not decode, or from the latest moment it could not vouch for the quiet, as during a
//! Pause, while a source is not connected or while it is behind, to now. Pure: the live worker feeds it.

/// Where the quiet began, in ms on the recording's timeline.
#[derive(Clone, Copy, Debug, Default)]
pub struct QuietClock {
    from: u64,
}

impl QuietClock {
    /// Speech that ended at `until`, or a stretch that could not be decoded and ended there.
    pub fn spoke(&mut self, until: u64) {
        self.from = self.from.max(until);
    }

    /// The live transcript could not vouch for the quiet at `at`: it starts again there.
    pub fn restart(&mut self, at: u64) {
        self.from = self.from.max(at);
    }

    /// How long the recording has been quiet at `now`.
    pub fn quiet_ms(&self, now: u64) -> u64 {
        now.saturating_sub(self.from)
    }

    /// Where the quiet began.
    pub fn since(&self) -> u64 {
        self.from
    }
}
