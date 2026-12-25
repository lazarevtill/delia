// Spec: docs/specs/recording.md
//! The queue from a source's audio thread to its WAV writer (R13, R17): `writerQueue` slots of up to
//! `writerSlotSamples` 16 kHz samples, allocated once. A push takes no lock and allocates nothing, and the samples
//! and stamps are atomics, so the ring needs no `unsafe`. A packet longer than a slot takes several, each stamped
//! where it starts on the timeline; one that finds too few free slots is dropped whole and counted (`overrun`).

use crate::SAMPLE_RATE;
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, AtomicUsize, Ordering};
use std::time::Duration;

/// What the writer takes out of a slot.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum Packet {
    /// Samples captured at this time on the timeline.
    Audio(Duration),
    /// R13, R36: the WAV ends here, at a Pause or at Stop.
    End(Duration),
    /// Nothing follows: the writer finishes the WAV.
    Finish,
}

/// The length a marker slot holds in place of a sample count.
const END: u32 = u32::MAX;
const FINISH: u32 = u32::MAX - 1;

/// How long `samples` last, exactly: a sample is 62,500 ns at 16 kHz.
pub(crate) fn nanos(samples: usize) -> u64 {
    samples as u64 * 1_000_000_000 / u64::from(SAMPLE_RATE)
}

/// Note R29: lost sound as one number, so every producer changes it in one step: where it starts and how long it is, each
/// in 32 bits of `LOSS_TICK`.
fn loss(from: u32, length: u32) -> u64 {
    u64::from(from) << 32 | u64::from(length)
}

/// A loss's start and length.
fn parts(loss: u64) -> (u32, u32) {
    ((loss >> 32) as u32, loss as u32)
}

/// 0.1 ms, which counts 119 hours in 32 bits.
const LOSS_TICK: u64 = 100_000;
/// Note R29: no sound lost.
const NONE: u64 = (u32::MAX as u64) << 32;

pub(crate) struct Ring {
    /// The samples a slot holds at most.
    slot: usize,
    /// Per slot: how many samples it holds, or `END` or `FINISH`.
    len: Box<[AtomicU32]>,
    /// Per slot: where its first sample is on the timeline, in nanoseconds.
    at: Box<[AtomicU64]>,
    /// `slot` samples per slot, as f32 bits.
    samples: Box<[AtomicU32]>,
    /// How many slots were ever written, and read. Only a producer moves `head`, only the writer `tail`.
    head: AtomicUsize,
    tail: AtomicUsize,
    /// A producer is writing. A capture left behind by a timed-out open can still deliver, and the recorder queues
    /// markers, so more than one may try at once; only one writes.
    busy: AtomicBool,
    /// Packets the audio thread dropped since the writer last asked.
    dropped: AtomicU64,
    /// R34: every discontinuity and dropped packet so far, never reset, so the quiet sees each one.
    breaks: AtomicU64,
    /// R34: the writer took a packet that has not reached the WAV and the live transcript yet.
    in_flight: AtomicBool,
    /// The stream told of a discontinuity since the writer last asked (R17).
    interrupted: AtomicBool,
    /// Note R29: the `loss` since the last packet the ring took: from the first dropped packet, the dropped packets' own
    /// length, so a loopback idle between two is not counted; after a discontinuity, from 0 and as long as can be, all
    /// since the audio before it; `NONE` when none was.
    lost: AtomicU64,
    /// Note R29, per slot: the same, right before it.
    lost_before: Box<[AtomicU64]>,
    /// Note R29: the same, of the slot the writer took last.
    taken_lost: AtomicU64,
}

impl Ring {
    pub(crate) fn new(slots: usize, slot: usize) -> Ring {
        let zeros = |n: usize| (0..n).map(|_| AtomicU32::new(0)).collect();
        Ring {
            slot,
            len: zeros(slots),
            at: (0..slots).map(|_| AtomicU64::new(0)).collect(),
            samples: zeros(slots * slot),
            head: AtomicUsize::new(0),
            tail: AtomicUsize::new(0),
            busy: AtomicBool::new(false),
            dropped: AtomicU64::new(0),
            breaks: AtomicU64::new(0),
            in_flight: AtomicBool::new(false),
            interrupted: AtomicBool::new(false),
            lost: AtomicU64::new(NONE),
            lost_before: (0..slots).map(|_| AtomicU64::new(NONE)).collect(),
            taken_lost: AtomicU64::new(NONE),
        }
    }

    /// The audio thread's push: it never waits and never allocates. A packet that finds too few free slots, or
    /// another producer writing, is dropped and counted.
    pub(crate) fn push(&self, samples: &[f32], at: Duration) {
        if !samples.is_empty() && !self.write(samples, at) {
            self.dropped.fetch_add(1, Ordering::Relaxed);
            let start = (at.as_nanos() as u64 / LOSS_TICK) as u32;
            let more = (nanos(samples.len()) / LOSS_TICK) as u32;
            let add = |lost| {
                let (from, length) = parts(lost);
                loss(from.min(start), length.saturating_add(more))
            };
            self.lost.update(Ordering::Relaxed, Ordering::Relaxed, add);
            self.breaks.fetch_add(1, Ordering::Relaxed);
        }
    }

    /// Queues `samples` captured at `at`, when they fit now; answers whether they did.
    pub(crate) fn write(&self, samples: &[f32], at: Duration) -> bool {
        self.try_write(samples, at, None)
    }

    /// Queues the end of the WAV at `at`, after everything queued so far, when a slot is free now.
    pub(crate) fn end(&self, at: Duration) -> bool {
        self.try_write(&[], at, Some(END))
    }

    /// Queues the finish, after everything queued so far, when a slot is free now.
    pub(crate) fn finish(&self) -> bool {
        self.try_write(&[], Duration::ZERO, Some(FINISH))
    }

    /// The packets dropped since the last call.
    pub(crate) fn take_dropped(&self) -> u64 {
        self.dropped.swap(0, Ordering::Relaxed)
    }

    /// The audio thread's mark of a discontinuity: it never waits.
    pub(crate) fn interrupt(&self) {
        self.interrupted.store(true, Ordering::Relaxed);
        self.lost.store(loss(0, u32::MAX), Ordering::Relaxed);
        self.breaks.fetch_add(1, Ordering::Relaxed);
    }

    /// R34: every discontinuity and dropped packet so far.
    pub(crate) fn breaks(&self) -> u64 {
        self.breaks.load(Ordering::Relaxed)
    }

    /// R34: whether captured packets wait for the writer, or one it took has not landed yet, so audio is on its way to
    /// the live transcript.
    pub(crate) fn queued(&self) -> bool {
        // A packet that moved from the ring to the writer while this looked moved the tail, which the second read sees.
        let tail = self.tail.load(Ordering::Acquire);
        let flying = self.in_flight.load(Ordering::Acquire);
        let head = self.head.load(Ordering::Acquire);
        flying || tail != head || tail != self.tail.load(Ordering::Acquire)
    }

    /// R34: the packet the writer took reached the WAV and the live transcript.
    pub(crate) fn landed(&self) {
        self.in_flight.store(false, Ordering::Release);
    }

    /// Whether a discontinuity was marked since the last call.
    pub(crate) fn take_interrupted(&self) -> bool {
        self.interrupted.swap(false, Ordering::Relaxed)
    }

    /// Note R29: from and until when on the timeline sound was lost right before what `pop` gave last; not after from
    /// when none was.
    pub(crate) fn lost_before(&self) -> [Duration; 2] {
        let (from, length) = parts(self.taken_lost.load(Ordering::Relaxed));
        [u64::from(from), u64::from(from) + u64::from(length)]
            .map(|ticks| Duration::from_nanos(ticks * LOSS_TICK))
    }

    fn try_write(&self, samples: &[f32], at: Duration, marker: Option<u32>) -> bool {
        if self.busy.swap(true, Ordering::Acquire) {
            return false;
        }
        let slots = self.len.len();
        let head = self.head.load(Ordering::Relaxed);
        let free = slots - (head - self.tail.load(Ordering::Acquire));
        let pieces = samples.len().div_ceil(self.slot).max(1);
        let fits = pieces <= free;
        if fits {
            let start = at.as_nanos() as u64;
            let lost = self.lost.swap(NONE, Ordering::Relaxed);
            for piece in 0..pieces {
                let index = (head + piece) % slots;
                let from = piece * self.slot;
                let part = &samples[from..(from + self.slot).min(samples.len())];
                for (cell, sample) in self.samples[index * self.slot..].iter().zip(part) {
                    cell.store(sample.to_bits(), Ordering::Relaxed);
                }
                // A piece starts `from` samples after the packet.
                self.at[index].store(start + nanos(from), Ordering::Relaxed);
                let lost = if piece == 0 { lost } else { NONE };
                self.lost_before[index].store(lost, Ordering::Relaxed);
                self.len[index].store(marker.unwrap_or(part.len() as u32), Ordering::Relaxed);
            }
            self.head.store(head + pieces, Ordering::Release);
        }
        self.busy.store(false, Ordering::Release);
        fits
    }

    /// The writer's take: the oldest slot, its samples in `out` for audio, or `None` when the ring is empty.
    pub(crate) fn pop(&self, out: &mut Vec<f32>) -> Option<Packet> {
        let tail = self.tail.load(Ordering::Relaxed);
        if tail == self.head.load(Ordering::Acquire) {
            return None;
        }
        // Marked before the slot is let go, so a look at `queued` never misses the packet on its way (R34).
        self.in_flight.store(true, Ordering::Release);
        let index = tail % self.len.len();
        let at = Duration::from_nanos(self.at[index].load(Ordering::Relaxed));
        let lost = self.lost_before[index].load(Ordering::Relaxed);
        self.taken_lost.store(lost, Ordering::Relaxed);
        out.clear();
        let packet = match self.len[index].load(Ordering::Relaxed) {
            END => Packet::End(at),
            FINISH => Packet::Finish,
            len => {
                let from = index * self.slot;
                out.extend(
                    self.samples[from..from + len as usize]
                        .iter()
                        .map(|cell| f32::from_bits(cell.load(Ordering::Relaxed))),
                );
                Packet::Audio(at)
            }
        };
        // Released only once the slot is read, so a producer never writes over what the writer still reads.
        self.tail.store(tail + 1, Ordering::Release);
        Some(packet)
    }
}

#[cfg(test)]
mod tests {
    use super::{Packet, Ring};
    use std::sync::atomic::Ordering;
    use std::time::Duration;

    // spec: recording R13
    #[test]
    fn a_long_packet_takes_several_slots_each_stamped_where_it_starts() {
        let ring = Ring::new(4, 160);
        let packet: Vec<f32> = (0..400).map(|i| i as f32).collect();
        ring.push(&packet, Duration::from_millis(1000));
        let mut out = Vec::new();
        let mut taken = Vec::new();
        while let Some(Packet::Audio(at)) = ring.pop(&mut out) {
            taken.push((at, out.clone()));
        }
        // 160 samples are exactly 10 ms at 16 kHz.
        let at: Vec<Duration> = taken.iter().map(|(at, _)| *at).collect();
        assert_eq!(at, [1000, 1010, 1020].map(Duration::from_millis));
        let samples: Vec<f32> = taken.into_iter().flat_map(|(_, s)| s).collect();
        assert_eq!(samples, packet, "every sample, in order");
        assert_eq!(ring.take_dropped(), 0);
    }

    // spec: note R29. A capture left behind by a timed-out open may drop packets beside its replacement.
    #[test]
    fn two_producers_dropping_at_once_lose_what_they_dropped() {
        let ring = Ring::new(1, 160);
        ring.push(&[0.1; 160], Duration::ZERO);
        std::thread::scope(|scope| {
            for _ in 0..2 {
                scope.spawn(|| {
                    for _ in 0..10_000 {
                        ring.push(&[0.1; 160], Duration::from_secs(1));
                    }
                });
            }
        });
        let mut out = Vec::new();
        ring.pop(&mut out);
        assert!(ring.end(Duration::from_secs(900)));
        ring.pop(&mut out);
        // 20,000 packets of 10 ms.
        assert_eq!(ring.lost_before(), [1, 201].map(Duration::from_secs));
    }

    // spec: recording R13 R17 R36
    #[test]
    fn markers_follow_the_audio_and_a_full_ring_drops_whole_packets() {
        let ring = Ring::new(3, 160);
        ring.push(&[0.5; 160], Duration::ZERO);
        assert!(ring.end(Duration::from_millis(10)));
        // Two slots for one packet, one free: the packet is dropped whole, never cut.
        ring.push(&[0.5; 161], Duration::from_millis(20));
        assert_eq!(ring.take_dropped(), 1);
        assert_eq!(ring.take_dropped(), 0, "counted once");
        assert!(ring.finish());
        assert!(
            !ring.end(Duration::from_secs(1)),
            "full: the recorder waits for the writer"
        );
        ring.push(&[0.5; 160], Duration::from_millis(30));
        assert_eq!(ring.take_dropped(), 1);
        let mut out = Vec::new();
        assert_eq!(ring.pop(&mut out), Some(Packet::Audio(Duration::ZERO)));
        assert_eq!(out.len(), 160);
        assert_eq!(
            ring.pop(&mut out),
            Some(Packet::End(Duration::from_millis(10)))
        );
        assert_eq!(ring.pop(&mut out), Some(Packet::Finish));
        assert_eq!(ring.pop(&mut out), None);
        // Room again, around the end of the slots.
        ring.push(&[0.25; 320], Duration::from_secs(2));
        assert_eq!(
            ring.pop(&mut out),
            Some(Packet::Audio(Duration::from_secs(2)))
        );
        assert_eq!(out, [0.25; 160]);
    }

    // spec: recording R17
    #[test]
    fn a_second_producer_never_waits_and_its_packet_is_counted() {
        let ring = Ring::new(4, 160);
        // Another producer is in the middle of writing.
        ring.busy.store(true, Ordering::Relaxed);
        ring.push(&[0.5; 160], Duration::ZERO);
        assert!(!ring.write(&[0.5; 160], Duration::ZERO));
        assert_eq!(ring.take_dropped(), 1);
        ring.busy.store(false, Ordering::Relaxed);
        ring.push(&[0.5; 160], Duration::ZERO);
        assert_eq!(ring.take_dropped(), 0);
        assert_eq!(
            ring.pop(&mut Vec::new()),
            Some(Packet::Audio(Duration::ZERO))
        );
    }
}
