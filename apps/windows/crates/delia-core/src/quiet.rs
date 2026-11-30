// Spec: docs/specs/recording.md
//! R34: how long a recording has been quiet, as the live transcript found it: only audio it examined and found
//! without speech counts, so speech, a stretch it could not decode, and a stretch no one examined, as a lost
//! microphone or audio dropped before it was reached leaves, each start the quiet again, as does a Pause. A track that
//! caught up, as a loopback with nothing playing, holds the others back no more. Pure: the live worker feeds it.

/// Each track's examined audio and whether it caught up, and where the quiet began, in ms on the recording's timeline.
#[derive(Clone, Debug, Default)]
pub struct QuietClock {
    from: u64,
    tracks: [Option<(u64, bool)>; 2],
}

impl QuietClock {
    /// A clock whose quiet starts at `at`, as after a Pause.
    pub fn starting(at: u64) -> QuietClock {
        QuietClock {
            from: at,
            tracks: [None; 2],
        }
    }

    /// Track `track` (0 the microphone, 1 the computer's sound) was examined up to `examined`, its latest unexamined
    /// stretch ending at `broken`, from which the quiet starts again, and `caught_up` when nothing of it waits; `None`
    /// for a track not recorded now, which counts no more.
    pub fn reached(&mut self, track: usize, seen: Option<(u64, u64, bool)>) {
        self.tracks[track] = seen.map(|(examined, broken, caught_up)| {
            self.from = self.from.max(broken);
            let before = self.tracks[track].map_or(examined, |(before, _)| before.max(examined));
            (before, caught_up)
        });
    }

    /// Speech that ended at `until`, or a stretch that could not be decoded and ended there.
    pub fn spoke(&mut self, until: u64) {
        self.from = self.from.max(until);
    }

    /// The furthest any track was examined.
    pub fn furthest(&self) -> u64 {
        self.tracks
            .iter()
            .flatten()
            .map(|&(examined, _)| examined)
            .max()
            .unwrap_or(0)
    }

    /// How long every track has been quiet: the least of their examined audio past the quiet's start, a track that
    /// caught up counting as far as the furthest one; none while no track was examined.
    pub fn quiet_ms(&self) -> u64 {
        let furthest = self.furthest();
        self.tracks
            .iter()
            .flatten()
            .map(|&(examined, caught_up)| {
                if caught_up { furthest } else { examined }.saturating_sub(self.from)
            })
            .min()
            .unwrap_or(0)
    }
}
