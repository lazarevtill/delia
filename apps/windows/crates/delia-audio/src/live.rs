// Spec: docs/specs/recording.md
//! The live buffer of one source (recording R34): the newest audio on the recording's timeline, at most `keepSeconds`
//! of it, handed out a stretch at a time for the live transcript. The WAV keeps everything.

use std::collections::VecDeque;

/// R34 in samples, from `live` of `shared/config/recording.json`.
#[derive(Clone, Debug, PartialEq)]
pub(crate) struct LiveParams {
    pub min: usize,
    pub quiet_tail: usize,
    pub quiet_peak: f32,
    pub max: usize,
    pub keep: usize,
    /// A stretch at the limit is cut in the middle of its quietest `cut_window` in its last `cut_search`.
    pub cut_window: usize,
    pub cut_search: usize,
}

#[derive(Debug, Default)]
pub(crate) struct LiveBuffer {
    /// The timeline position of `samples[0]`.
    start: usize,
    /// A ring, so dropping the oldest samples moves none of the rest.
    samples: VecDeque<f32>,
    /// The first position not yet handed out or skipped.
    next: usize,
    /// R36: no audio follows until Resume, so the stretch in progress ends at `end()`.
    ended: bool,
    /// R34: the end of the latest stretch the live transcript never examined: a gap filled with digital silence, or
    /// samples dropped before they were handed out or skipped.
    lost: usize,
    /// When samples last came, so a loopback that went idle ends its stretch in progress (R34).
    appended: Option<std::time::Instant>,
}

impl LiveBuffer {
    pub(crate) fn append(&mut self, samples: &[f32], p: &LiveParams) {
        self.ended = false;
        self.appended = Some(std::time::Instant::now());
        self.samples.extend(samples);
        self.trim(p);
    }

    /// R36: the source paused, so the stretch in progress is complete as it is.
    pub(crate) fn end_stretch(&mut self) {
        self.ended = true;
    }

    /// R34: no samples came for `idle`, as from a loopback with nothing playing: the stretch in progress is complete as
    /// it is, so its sound is examined and never waits for a pause that will not come.
    pub(crate) fn end_if_idle(&mut self, idle: std::time::Duration) {
        if self.appended.is_some_and(|at| at.elapsed() >= idle) {
            self.ended = true;
        }
    }

    /// Digital silence the WAV got for a gap on the timeline. Silence older than the newest `keep` samples is never
    /// held, however long the gap.
    pub(crate) fn append_silence(&mut self, count: usize, p: &LiveParams) {
        self.ended = false;
        let dropped = count.saturating_sub(p.keep);
        if dropped > 0 {
            self.start = self.end() + dropped;
            self.samples.clear();
        }
        self.samples
            .resize(self.samples.len() + count - dropped, 0.0);
        self.trim(p);
        self.lost = self.end();
    }

    /// R34: how far the live transcript examined this audio, stretches skipped as quiet included, and where the latest
    /// stretch it never examined ended, as timeline positions.
    pub(crate) fn examined(&self) -> (usize, usize) {
        (self.next.max(self.start), self.lost)
    }

    /// R34: how many samples wait to be handed out or skipped, as the live transcript has not reached them yet.
    pub(crate) fn pending(&self) -> usize {
        self.end().saturating_sub(self.next.max(self.start))
    }

    /// Detection R2, R5: no samples wait and none came for `idle`, as from a loopback with nothing playing.
    pub(crate) fn idle_for(&self, idle: std::time::Duration) -> bool {
        self.pending() == 0 && self.appended.is_some_and(|at| at.elapsed() >= idle)
    }

    /// R34: whether the samples waiting hold any sound at or over `quiet_peak`, as speech not decoded yet may.
    pub(crate) fn pending_audible(&self, p: &LiveParams) -> bool {
        let from = self.next.max(self.start) - self.start;
        self.samples
            .iter()
            .skip(from)
            .any(|x| x.abs() >= p.quiet_peak)
    }

    /// The timeline position after the newest sample.
    pub(crate) fn end(&self) -> usize {
        self.start + self.samples.len()
    }

    #[cfg(test)]
    pub(crate) fn len(&self) -> usize {
        self.samples.len()
    }

    #[cfg(test)]
    pub(crate) fn capacity(&self) -> usize {
        self.samples.capacity()
    }

    /// Keeps at most `keep` samples, dropping the oldest, whether handed out or not.
    fn trim(&mut self, p: &LiveParams) {
        if self.samples.len() > p.keep {
            let dropped = self.samples.len() - p.keep;
            self.samples.drain(..dropped);
            self.start += dropped;
            if self.next < self.start {
                self.lost = self.lost.max(self.start);
            }
        }
    }

    /// After a failed write the WAV holds `total` samples, and the timeline goes on from there.
    pub(crate) fn rewind(&mut self, total: usize) {
        if total < self.end() {
            self.samples.truncate(total.saturating_sub(self.start));
            self.start = self.start.min(total);
            self.next = self.next.min(total);
        }
    }

    /// R34: the newest stretch not handed out yet, as (its timeline position, its samples), once it is at least `min`
    /// long and ends on a pause (its last `quiet_tail` under `quiet_peak`) or at a Pause (R36), or reaches `max`; at
    /// the limit it is cut at its quietest point, so neither piece starts or ends inside a word. A stretch under
    /// `quiet_peak` throughout is skipped.
    pub(crate) fn take(&mut self, p: &LiveParams) -> Option<(usize, Vec<f32>)> {
        let samples = &*self.samples.make_contiguous();
        loop {
            let from = self.next.max(self.start);
            self.next = from;
            let pending = &samples[from - self.start..];
            // A stretch shorter than `min` waits for more, unless its source ended it, as at a Pause or once idle.
            if pending.is_empty() || (pending.len() < p.min && !self.ended) {
                return None;
            }
            let quiet = |s: &[f32]| s.iter().all(|x| x.abs() < p.quiet_peak);
            let len = if pending.len() >= p.max {
                delia_core::cut::quietest(&pending[..p.max], p.cut_window, p.cut_search)
            } else if self.ended || quiet(&pending[pending.len().saturating_sub(p.quiet_tail)..]) {
                pending.len()
            } else {
                return None;
            };
            self.next = from + len;
            if !quiet(&pending[..len]) {
                return Some((from, pending[..len].to_vec()));
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{LiveBuffer, LiveParams};

    const RATE: usize = 16_000;

    fn params() -> LiveParams {
        LiveParams {
            min: RATE * 3 / 2,
            quiet_tail: RATE / 2,
            quiet_peak: 0.01,
            max: RATE * 12,
            keep: RATE * 30,
            cut_window: RATE / 10,
            cut_search: RATE * 8,
        }
    }

    // spec: detection R2 R5
    #[test]
    fn the_buffer_is_idle_once_nothing_waits_and_nothing_came_for_the_idle_time() {
        let p = params();
        let idle = std::time::Duration::from_millis(20);
        let mut live = LiveBuffer::default();
        assert!(!live.idle_for(idle), "nothing came yet");
        live.append(&vec![0.0; RATE * 2], &p);
        assert!(!live.idle_for(idle), "samples wait");
        assert_eq!(live.take(&p), None, "a quiet stretch is skipped");
        assert!(!live.idle_for(idle), "samples came a moment ago");
        std::thread::sleep(idle);
        assert!(live.idle_for(idle));
        live.append(&vec![0.5; RATE / 2], &p);
        std::thread::sleep(idle);
        assert!(!live.idle_for(idle), "sound waits to be examined");
    }

    // spec: recording R34. What waits for the live transcript, how far it examined, quiet stretches skipped
    // included, and where the latest stretch it never examined ended: a gap's silence, or samples dropped unread.
    #[test]
    fn the_buffer_says_what_the_live_transcript_examined_and_what_it_never_did() {
        let p = params();
        let mut live = LiveBuffer::default();
        live.append(&vec![0.0; RATE], &p);
        assert_eq!(live.pending(), RATE, "under minSeconds, not reached yet");
        live.append(&vec![0.0; RATE * 2], &p);
        assert_eq!(live.take(&p), None, "a quiet stretch is skipped");
        assert_eq!(live.pending(), 0);
        assert_eq!(live.examined(), (RATE * 3, 0));
        assert!(!live.pending_audible(&p));
        live.append(&vec![0.5; RATE / 2], &p);
        assert!(
            live.pending_audible(&p),
            "sound waits, as speech not decoded yet may"
        );
        live.append_silence(RATE * 2, &p);
        assert_eq!(
            live.examined().1,
            RATE * 11 / 2,
            "a gap's silence is never examined"
        );
        live.append(&vec![0.0; RATE * 40], &p);
        assert_eq!(
            live.examined(),
            (RATE * 31 / 2, RATE * 31 / 2),
            "dropped unread"
        );
    }

    // spec: recording R34. A loopback gone idle ends its stretch in progress, so its last sound is examined.
    #[test]
    fn an_idle_source_ends_its_stretch_in_progress() {
        let p = params();
        let mut live = LiveBuffer::default();
        live.append(&vec![0.5; RATE * 2], &p);
        assert_eq!(live.take(&p), None, "no pause yet");
        live.end_if_idle(std::time::Duration::from_secs(3600));
        assert_eq!(live.take(&p), None, "not idle long enough");
        live.end_if_idle(std::time::Duration::ZERO);
        assert_eq!(
            live.take(&p).map(|(at, samples)| (at, samples.len())),
            Some((0, RATE * 2))
        );
        live.append(&vec![0.5; RATE / 2], &p);
        assert_eq!(live.take(&p), None, "new samples, not ended");
        live.end_if_idle(std::time::Duration::ZERO);
        assert_eq!(
            live.take(&p).map(|(at, samples)| (at, samples.len())),
            Some((RATE * 2, RATE / 2)),
            "a tail under minSeconds too, once idle"
        );
        assert!(!live.pending_audible(&p));
    }

    // spec: recording R34
    #[test]
    fn live_chunks_end_on_a_pause_or_at_the_limit() {
        let p = params();
        let mut live = LiveBuffer::default();
        // 2 s of speech: no pause at its end yet, so it waits.
        live.append(&vec![0.2; RATE * 2], &p);
        assert_eq!(live.take(&p), None);
        // 0.6 s of quiet ends it: the stretch is the speech and the pause.
        live.append(&vec![0.0; RATE * 6 / 10], &p);
        let (start, chunk) = live.take(&p).expect("a stretch that ends on a pause");
        assert_eq!((start, chunk.len()), (0, RATE * 26 / 10));
        assert_eq!(live.take(&p), None, "taken once");

        // 13 s of speech with no pause long enough: at the limit it is cut in the middle of its quietest 0.1 s, a dip
        // 9 s in, and the rest waits for its pause.
        live.append(&vec![0.2; RATE * 9], &p);
        live.append(&vec![0.001; RATE / 5], &p);
        live.append(&vec![0.2; RATE * 38 / 10], &p);
        let (start, chunk) = live.take(&p).expect("a stretch at the limit");
        assert_eq!((start, chunk.len()), (RATE * 26 / 10, RATE * 9 + RATE / 20));
        assert_eq!(live.take(&p), None, "the rest does not end on a pause yet");

        // The rest ends on the pause that follows it, which goes with it.
        live.append(&vec![0.0; RATE * 3], &p);
        let (start, chunk) = live.take(&p).expect("the rest, ended by the pause");
        assert_eq!(
            (start, chunk.len()),
            (
                RATE * 26 / 10 + RATE * 9 + RATE / 20,
                RATE * 13 - RATE * 9 - RATE / 20 + RATE * 3
            )
        );
        // A stretch that stays quiet throughout is skipped, and the next one starts after it.
        live.append(&vec![0.005; RATE * 2], &p);
        assert_eq!(
            live.take(&p),
            None,
            "quiet noise under quietPeak is skipped too"
        );
        live.append(&vec![0.2; RATE * 2], &p);
        live.append(&vec![0.0; RATE], &p);
        let (start, chunk) = live.take(&p).expect("speech after the quiet");
        assert_eq!(start, RATE * 26 / 10 + RATE * 13 + RATE * 3 + RATE * 2);
        assert_eq!(chunk.len(), RATE * 3);
    }

    // spec: recording R34
    #[test]
    fn the_live_buffer_keeps_at_most_keep_seconds() {
        let p = params();
        let mut live = LiveBuffer::default();
        for _ in 0..60 {
            live.append(&vec![0.2; RATE], &p);
        }
        assert!(live.len() <= p.keep, "{} samples held", live.len());
        // What was dropped before it was taken is gone; the newest stretch starts where the buffer does.
        let (start, chunk) = live.take(&p).expect("the newest stretch, at the limit");
        assert_eq!(start, RATE * 30);
        assert!(chunk.len() <= p.max && chunk.len() > p.max - p.cut_search);
        // A rewind after a failed write drops what the WAV no longer holds.
        live.rewind(RATE * 50);
        assert_eq!(live.end(), RATE * 50);
        // A gap longer than `keep` holds only its newest `keep` of silence, which is skipped.
        live.append_silence(RATE * 100, &p);
        assert_eq!((live.len(), live.end()), (p.keep, RATE * 150));
        assert_eq!(live.take(&p), None);
    }
}
