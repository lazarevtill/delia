// Spec: docs/specs/recording.md
//! R34: how long a recording has been quiet, as the live transcript found it: only audio it examined and found
//! without speech counts, on every track it examined, so a track it has not reached yet, a stretch it could not decode,
//! a gap in a track's audio, as a Pause leaves, and speech each start the quiet again. Pure: the live worker feeds it.

/// The live transcript's examined audio of each track and where the quiet began, in ms on the recording's timeline.
#[derive(Clone, Debug, Default)]
pub struct QuietClock {
    from: u64,
    examined: [Option<u64>; 2],
}

/// A track's audio counts as one stretch when its next one starts no later than this after the last one's end.
const GAP_MS: u64 = 1000;

impl QuietClock {
    /// Track `track` (0 the microphone, 1 the computer's sound) had its stretch `start`..`end` examined: `spoke_until`
    /// the end of the speech found in it, or `failed` when it could not be decoded.
    pub fn heard(
        &mut self,
        track: usize,
        start: u64,
        end: u64,
        spoke_until: Option<u64>,
        failed: bool,
    ) {
        if let Some(before) = self.examined[track]
            && start > before + GAP_MS
        {
            self.from = self.from.max(start);
        }
        if failed {
            self.from = self.from.max(end);
        }
        if let Some(spoke) = spoke_until {
            self.from = self.from.max(spoke);
        }
        self.examined[track] = Some(self.examined[track].map_or(end, |before| before.max(end)));
    }

    /// How long both tracks have been quiet: the least of each examined track's quiet, none while no track was.
    pub fn quiet_ms(&self) -> u64 {
        self.examined
            .iter()
            .flatten()
            .map(|&examined| examined.saturating_sub(self.from))
            .min()
            .unwrap_or(0)
    }
}
