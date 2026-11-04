// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/notes/track.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
// Ported from Coucou windows/src-tauri/src/notes/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
// Ported from Coucou windows/src-tauri/src/speech/source.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
// Ported from Coucou windows/src-tauri/src/speech/audio.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! One recording source: its device, reopened when it fails or changes (R16), and its WAV on the recording's
//! timeline (R13), written by a thread of its own. The audio callback only queues samples for that thread.

use crate::capture::{Capture, Warnings, levels, warn};
use crate::device::{default_device, device_id};
use crate::live::{LiveBuffer, LiveParams};
use crate::{SAMPLE_RATE, Source, WavWriter, config, lock};
use delia_core::note::{CaptureWarning, SourceInfo, SourceKind};
use std::io;
use std::path::Path;
use std::sync::mpsc::{self, Receiver, SyncSender, TrySendError};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

/// Samples and the time they were captured, for the writer; `None` tells it to finish.
type Queue = SyncSender<Option<(Duration, Vec<f32>)>>;

#[derive(Clone, Debug)]
pub struct TrackStatus {
    pub kind: SourceKind,
    pub connected: bool,
    /// The device recording now, or last.
    pub device: String,
    /// Every device this source recorded, in order.
    pub devices: Vec<String>,
    /// The RMS of the latest samples, from 0 to 1; 0 when nothing arrived within `monitorIntervalMs`.
    pub level: f32,
    /// Whether any audio arrived. Packets do not prove speech.
    pub received: bool,
    /// The loudest sample since the start, from 0 to 1.
    pub peak_seen: f32,
    pub warnings: Vec<CaptureWarning>,
}

impl TrackStatus {
    /// What the note keeps of this source.
    pub fn info(&self) -> SourceInfo {
        SourceInfo {
            kind: self.kind,
            devices: self.devices.clone(),
            received: self.received,
            peak_permille: (self.peak_seen * 1000.0).round().min(1000.0) as u16,
            warnings: self.warnings.clone(),
        }
    }
}

/// What the writer measures as samples come in.
#[derive(Default)]
struct Meter {
    level: f32,
    peak_seen: f32,
    received: bool,
    last: Option<Instant>,
}

/// A WAV on the recording's timeline (R13), and the live buffer that holds its newest stretch (R34).
struct Channel {
    writer: Option<WavWriter>,
    /// The samples written so far.
    total: usize,
    /// A write failed and the WAV has not been brought back yet (R17).
    broken: bool,
    live: Arc<Mutex<LiveBuffer>>,
}

/// The sample at `at` on the recording's timeline.
fn position(at: Duration) -> usize {
    (at.as_secs_f64() * SAMPLE_RATE as f64).round() as usize
}

/// R34: `live` of `shared/config/recording.json`, in samples.
fn live_params() -> LiveParams {
    let live = &config().live;
    let samples = |seconds: f64| (seconds * f64::from(SAMPLE_RATE)) as usize;
    LiveParams {
        min: samples(live.min_seconds),
        quiet_tail: samples(live.quiet_tail_seconds),
        quiet_peak: live.quiet_peak,
        max: samples(live.max_seconds),
        keep: samples(live.keep_seconds),
        cut_window: samples(live.cut_window_seconds),
        cut_search: samples(live.cut_search_seconds),
    }
}

impl Channel {
    fn new(path: &Path) -> io::Result<Channel> {
        Ok(Channel {
            writer: Some(WavWriter::create(path)?),
            total: 0,
            broken: false,
            live: Arc::default(),
        })
    }

    /// R13: writes `samples` where `at` puts them on the timeline. A gap, from a late start, a reconnection or a
    /// loopback with nothing playing, becomes digital silence; callback jitter within `alignToleranceMs` is ignored;
    /// audio more than that early, over audio already written, is dropped.
    /// After a failed write, each packet first tries to bring the WAV back (`WavWriter::recover`); the audio lost
    /// meanwhile becomes silence, as a gap does.
    fn push_at(&mut self, samples: &[f32], at: Duration) -> io::Result<()> {
        let result = self.write_at(samples, at);
        self.broken = result.is_err();
        result
    }

    /// R13, the stop: the WAV ends exactly at `at`, padded with silence to it or cut back to it, so audio captured
    /// while the devices close, after the click, is not kept.
    fn end_at(&mut self, at: Duration) -> io::Result<()> {
        self.push_at(&[], at)?;
        let target = position(at);
        if let Some(writer) = self.writer.as_mut()
            && self.total > target
        {
            let result = writer.truncate(target);
            self.broken = result.is_err();
            result?;
            self.total = target;
            lock(&self.live).rewind(target);
        }
        Ok(())
    }

    fn write_at(&mut self, samples: &[f32], at: Duration) -> io::Result<()> {
        let Some(writer) = self.writer.as_mut() else {
            return Ok(());
        };
        if self.broken {
            writer.recover()?;
            self.total = writer.written();
            lock(&self.live).rewind(self.total);
        }
        let live_params = live_params();
        let target = position(at);
        let tolerance = (config().align_tolerance_ms * u64::from(SAMPLE_RATE) / 1000) as usize;
        if self.total == 0 || target > self.total + tolerance {
            let silence = [0.0_f32; 4096];
            while target > self.total {
                let n = (target - self.total).min(silence.len());
                writer.write(&silence[..n])?;
                self.total += n;
                lock(&self.live).append_silence(n, &live_params);
            }
        }
        let overlap = if self.total > target + tolerance {
            (self.total - target).min(samples.len())
        } else {
            0
        };
        writer.write(&samples[overlap..])?;
        self.total += samples.len() - overlap;
        lock(&self.live).append(&samples[overlap..], &live_params);
        Ok(())
    }

    fn close(&mut self) -> io::Result<()> {
        let Some(mut writer) = self.writer.take() else {
            return Ok(());
        };
        if self.broken {
            writer.recover()?;
        }
        writer.finish()
    }
}

pub struct Track {
    source: Source,
    origin: Instant,
    capture: Option<Capture>,
    /// The endpoint id of the device `capture` records.
    opened: Option<String>,
    connected: bool,
    device: String,
    devices: Vec<String>,
    warnings: Warnings,
    meter: Arc<Mutex<Meter>>,
    queue: Queue,
    writer: Option<JoinHandle<()>>,
    last_attempt: Instant,
    /// R34: the newest audio of the WAV, for the live transcript.
    live: Arc<Mutex<LiveBuffer>>,
}

impl Track {
    /// Starts writing `wav` and opens the source's current device. Only a WAV that can't be created is an error; a
    /// device that won't open leaves the track disconnected with `unavailable` (R25), and `refresh` tries again.
    pub fn start(source: Source, origin: Instant, wav: &Path) -> io::Result<Track> {
        Track::start_on(source, origin, wav, default_device(source))
    }

    fn start_on(
        source: Source,
        origin: Instant,
        wav: &Path,
        device: Option<cpal::Device>,
    ) -> io::Result<Track> {
        let mut track = Track::new(source, origin, wav)?;
        track.open(device);
        if !track.connected {
            // The track owns the warning, so every status read from it, at each tick and at stop, keeps it (R23).
            warn(
                &mut lock(&track.warnings),
                CaptureWarning::Unavailable,
                config().max_warnings_per_source,
            );
        }
        Ok(track)
    }

    /// The track with its writer running and no device.
    fn new(source: Source, origin: Instant, wav: &Path) -> io::Result<Track> {
        let channel = Channel::new(wav)?;
        let live = Arc::clone(&channel.live);
        let (queue, samples) = mpsc::sync_channel(config().writer_queue);
        let (warnings, meter) = (Warnings::default(), Arc::default());
        let writer = spawn_writer(channel, samples, Arc::clone(&meter), Arc::clone(&warnings))?;
        Ok(Track {
            source,
            origin,
            capture: None,
            opened: None,
            connected: false,
            device: String::new(),
            devices: Vec::new(),
            warnings,
            meter,
            queue,
            writer: Some(writer),
            last_attempt: Instant::now(),
            live,
        })
    }

    /// R34: the source's newest stretch for the live transcript, as (its start in seconds on the recording's timeline,
    /// its samples), once it ends on a pause or reaches `maxSeconds`.
    pub fn take_live_chunk(&self) -> Option<(f64, Vec<f32>)> {
        lock(&self.live)
            .take(&live_params())
            .map(|(at, samples)| (at as f64 / f64::from(SAMPLE_RATE), samples))
    }

    fn open(&mut self, device: Option<cpal::Device>) {
        self.last_attempt = Instant::now();
        self.connected = false;
        let Some(device) = device else {
            return;
        };
        let sink = queue_sink(self.queue.clone(), Arc::clone(&self.warnings));
        match Capture::start(
            self.source,
            device,
            self.origin,
            Arc::clone(&self.warnings),
            sink,
        ) {
            Ok(capture) => {
                self.opened = capture.id.clone();
                self.connected = true;
                self.device = capture.name.clone();
                if !self.devices.contains(&capture.name) {
                    self.devices.push(capture.name.clone());
                }
                self.capture = Some(capture);
            }
            Err(e) => {
                self.opened = None;
                eprintln!(
                    "could not open the {} device: {e}",
                    self.source.kind().as_str()
                );
            }
        }
    }

    /// R16: reopens the source on its current device when its stream failed, its device disappeared or the default
    /// moved, at most once per `reopenAfterMs`. A changed device is `disconnected` (R17).
    pub fn refresh(&mut self) {
        let current = default_device(self.source);
        let current_id = current.as_ref().and_then(device_id);
        let failed = self.capture.as_ref().is_some_and(|c| c.error().is_some());
        if failed || (self.capture.is_some() && current_id != self.opened) {
            self.connected = false;
            if !failed {
                warn(
                    &mut lock(&self.warnings),
                    CaptureWarning::Disconnected,
                    config().max_warnings_per_source,
                );
            }
        }
        let wait = Duration::from_millis(config().reopen_after_ms);
        if recovery_needed(
            self.capture.is_some(),
            failed,
            self.opened.as_deref(),
            current_id.as_deref(),
        ) && self.last_attempt.elapsed() >= wait
        {
            self.capture = None;
            self.open(current);
        }
    }

    pub fn status(&self) -> TrackStatus {
        let meter = lock(&self.meter);
        let connected =
            self.connected && self.capture.as_ref().is_some_and(|c| c.error().is_none());
        let fresh = Duration::from_millis(config().monitor_interval_ms);
        TrackStatus {
            kind: self.source.kind(),
            connected,
            device: self.device.clone(),
            devices: self.devices.clone(),
            level: match meter.last {
                Some(at) if connected && at.elapsed() <= fresh => meter.level,
                _ => 0.0,
            },
            received: meter.received,
            peak_seen: meter.peak_seen,
            warnings: lock(&self.warnings).clone(),
        }
    }

    /// `stop_at` now, read before the device closes.
    pub fn stop(&mut self) -> TrackStatus {
        self.stop_at(self.origin.elapsed())
    }

    /// Closes the device, waits for the queue to drain, pads the WAV to `at` on the recording's timeline and finishes
    /// it. Calling it again only reports.
    pub fn stop_at(&mut self, at: Duration) -> TrackStatus {
        self.capture = None;
        self.connected = false;
        if let Some(writer) = self.writer.take() {
            // R13: an empty packet at the stop ends the WAV exactly at the stop time (`Channel::end_at`). Queued
            // after everything the closed capture delivered; blocks only while the queue drains.
            let _ = self.queue.send(Some((at, Vec::new())));
            let _ = self.queue.send(None);
            let _ = writer.join();
        }
        self.status()
    }
}

impl Drop for Track {
    fn drop(&mut self) {
        self.stop();
    }
}

/// The capture's sink: it only queues, and a full queue is `overrun` (R17).
fn queue_sink(queue: Queue, warnings: Warnings) -> impl FnMut(&[f32], Duration) + Send + 'static {
    let max = config().max_warnings_per_source;
    move |samples, at| {
        if let Err(TrySendError::Full(_)) = queue.try_send(Some((at, samples.to_vec()))) {
            warn(&mut lock(&warnings), CaptureWarning::Overrun, max);
        }
    }
}

/// The writer ends on `None`, not when every sender is gone: a capture thread left blocked in a driver after a
/// timed-out open still holds one. A failed write is `write-failed` (R17), told once per failure, and the writing
/// goes on once the disk takes it again.
fn spawn_writer(
    mut channel: Channel,
    samples: Receiver<Option<(Duration, Vec<f32>)>>,
    meter: Arc<Mutex<Meter>>,
    warnings: Warnings,
) -> io::Result<JoinHandle<()>> {
    let max = config().max_warnings_per_source;
    std::thread::Builder::new()
        .name("delia-audio-writer".into())
        .spawn(move || {
            let failed = |e: io::Error| {
                eprintln!("could not write the recording: {e}");
                warn(&mut lock(&warnings), CaptureWarning::WriteFailed, max);
            };
            while let Ok(Some((at, chunk))) = samples.recv() {
                let was_broken = channel.broken;
                // An empty packet is the stop marker of `stop_at`, not audio.
                let written = if chunk.is_empty() {
                    channel.end_at(at)
                } else {
                    channel.push_at(&chunk, at)
                };
                if let Err(e) = written
                    && !was_broken
                {
                    failed(e);
                }
                if chunk.is_empty() {
                    continue;
                }
                let (level, peak) = levels(&chunk);
                let mut m = lock(&meter);
                m.level = level;
                m.peak_seen = m.peak_seen.max(peak);
                m.received = true;
                m.last = Some(Instant::now());
            }
            if let Err(e) = channel.close() {
                failed(e);
            }
        })
}

/// R16: whether a source needs reopening.
fn recovery_needed(
    open: bool,
    failed: bool,
    opened_id: Option<&str>,
    current_id: Option<&str>,
) -> bool {
    !open || failed || opened_id != current_id
}

#[cfg(test)]
mod tests {
    use super::{Channel, Track, TrackStatus, queue_sink, recovery_needed};
    use crate::wav::temp_path;
    use crate::{SAMPLE_RATE, Source, config, read_wav};
    use delia_core::note::{CaptureWarning, SourceInfo, SourceKind};
    use std::sync::{Arc, mpsc};
    use std::time::{Duration, Instant};

    // spec: recording R13
    #[test]
    fn delayed_sources_and_reconnections_preserve_the_call_timeline() {
        let path = temp_path("timeline.wav");
        let mut channel = Channel::new(&path).unwrap();
        channel
            .push_at(&[0.5; 1600], Duration::from_secs(2))
            .unwrap();
        channel
            .push_at(&[0.25; 1600], Duration::from_secs(4))
            .unwrap();
        channel.close().unwrap();
        let samples = read_wav(&path).unwrap();
        assert_eq!(samples.len(), 65_600);
        assert!(samples[..32_000].iter().all(|v| *v == 0.0));
        assert!(
            samples[32_000..33_600]
                .iter()
                .all(|v| (*v - 0.5).abs() < 0.001)
        );
        assert!(samples[33_600..64_000].iter().all(|v| *v == 0.0));
        assert!(samples[64_000..].iter().all(|v| (*v - 0.25).abs() < 0.001));

        let mut channel = Channel::new(&path).unwrap();
        channel.push_at(&[0.5; 1600], Duration::ZERO).unwrap();
        // 10 ms after the end of what is written, within `alignToleranceMs`: appended as it is, with no gap.
        channel
            .push_at(&[0.25; 160], Duration::from_millis(110))
            .unwrap();
        // 50 ms early, over audio already written: the part that overlaps is dropped.
        channel
            .push_at(&[1.0; 1000], Duration::from_millis(60))
            .unwrap();
        channel.close().unwrap();
        let samples = read_wav(&path).unwrap();
        assert_eq!(samples.len(), 1960);
        assert!(samples[..1600].iter().all(|v| (*v - 0.5).abs() < 0.001));
        assert!(
            samples[1600..1760]
                .iter()
                .all(|v| (*v - 0.25).abs() < 0.001)
        );
        assert!(samples[1760..].iter().all(|v| (*v - 1.0).abs() < 0.001));
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R34
    #[test]
    fn live_preview_memory_is_bounded_without_truncating_the_saved_audio() {
        let path = temp_path("live-bounded.wav");
        let mut channel = Channel::new(&path).unwrap();
        let rate = SAMPLE_RATE as usize;
        for second in 0..60u64 {
            channel
                .push_at(&vec![0.2; rate], Duration::from_secs(second))
                .unwrap();
        }
        let keep = (config().live.keep_seconds * rate as f64) as usize;
        let held = crate::lock(&channel.live).len();
        assert!(held <= keep, "{held} samples held, at most {keep}");
        assert_eq!(
            crate::lock(&channel.live).end(),
            60 * rate,
            "on the WAV's timeline"
        );
        channel.close().unwrap();
        assert_eq!(
            read_wav(&path).unwrap().len(),
            60 * rate,
            "the WAV keeps everything"
        );
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R34
    #[test]
    fn a_long_gap_keeps_the_live_buffer_within_keep_seconds() {
        let path = temp_path("live-gap.wav");
        let mut channel = Channel::new(&path).unwrap();
        let rate = SAMPLE_RATE as usize;
        channel.push_at(&vec![0.2; rate], Duration::ZERO).unwrap();
        // Nothing plays for two minutes: the WAV gets the whole gap as silence, the live buffer only its newest
        // `keepSeconds`.
        channel
            .push_at(&vec![0.2; rate], Duration::from_secs(121))
            .unwrap();
        let keep = (config().live.keep_seconds * rate as f64) as usize;
        let live = crate::lock(&channel.live);
        assert!(
            live.capacity() <= 2 * keep,
            "{} samples allocated to hold at most {keep}",
            live.capacity()
        );
        assert_eq!(live.end(), 122 * rate, "on the WAV's timeline");
        drop(live);
        channel.close().unwrap();
        assert_eq!(read_wav(&path).unwrap().len(), 122 * rate);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R13
    #[test]
    fn stop_pads_the_wav_to_the_stop_time() {
        let path = temp_path("pad-to-stop.wav");
        let mut channel = Channel::new(&path).unwrap();
        channel
            .push_at(&[0.5; 1600], Duration::from_millis(100))
            .unwrap();
        // What the stop marker does.
        channel.end_at(Duration::from_secs(2)).unwrap();
        channel.close().unwrap();
        let samples = read_wav(&path).unwrap();
        assert_eq!(
            samples.len(),
            32_000,
            "padded to the stop, not to the packet"
        );
        assert!(samples[..1600].iter().all(|v| *v == 0.0));
        assert!(samples[1600..3200].iter().all(|v| (*v - 0.5).abs() < 0.001));
        assert!(samples[3200..].iter().all(|v| *v == 0.0));
        std::fs::remove_file(path).unwrap();
    }

    #[test]
    fn stop_returns_while_an_orphaned_capture_thread_still_holds_a_sender() {
        let path = temp_path("orphan.wav");
        let mut track = Track::new(Source::Microphone, Instant::now(), &path).unwrap();
        // What a capture thread stuck in a driver call keeps after its open timed out.
        let orphan = track.queue.clone();
        orphan.send(Some((Duration::ZERO, vec![0.5; 160]))).unwrap();
        let (done, stopped) = mpsc::channel();
        std::thread::spawn(move || {
            // Stopped after the packet's 10 ms, which the WAV keeps (R13 cuts only what comes after the stop).
            let status = track.stop_at(Duration::from_millis(20));
            let _ = done.send(status);
        });
        let status = stopped
            .recv_timeout(Duration::from_secs(5))
            .expect("Track::stop waited for the orphaned sender");
        assert!(status.received && !status.connected);
        let samples = read_wav(&path).unwrap();
        assert!(samples.len() >= 160, "{}", samples.len());
        assert!(samples[..160].iter().all(|v| (*v - 0.5).abs() < 0.001));
        let bytes = std::fs::read(&path).unwrap();
        assert_eq!(
            &bytes[40..44],
            &((samples.len() * 2) as u32).to_le_bytes(),
            "the WAV was finished"
        );
        drop(orphan);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R13 R17
    #[test]
    fn a_failed_write_loses_only_its_own_audio_and_the_timeline_holds() {
        let path = temp_path("write-fails.wav");
        let mut channel = Channel::new(&path).unwrap();
        let second = SAMPLE_RATE as usize;
        channel.push_at(&vec![0.5; second], Duration::ZERO).unwrap();
        // Another handle locks the whole file, as a scanner or a backup tool can: the next writes fail.
        let other = std::fs::File::open(&path).unwrap();
        other.lock().unwrap();
        assert!(
            channel
                .push_at(&vec![0.5; second], Duration::from_secs(1))
                .is_err()
        );
        assert!(
            channel
                .push_at(&vec![0.25; second], Duration::from_secs(2))
                .is_err(),
            "still locked: still failing"
        );
        other.unlock().unwrap();
        drop(other);
        channel
            .push_at(&vec![0.75; second], Duration::from_secs(3))
            .unwrap();
        channel.close().unwrap();
        let samples = read_wav(&path).unwrap();
        assert_eq!(samples.len(), 4 * second, "the timeline holds");
        assert!(
            samples[3 * second..]
                .iter()
                .all(|v| (*v - 0.75).abs() < 0.001),
            "audio after the failure is in its place"
        );
        assert!(
            samples[..3 * second]
                .iter()
                .all(|v| *v == 0.0 || (*v - 0.5).abs() < 0.001),
            "what was lost reads as silence, never as a broken sample"
        );
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R13
    #[test]
    fn audio_captured_after_the_stop_is_not_kept() {
        let path = temp_path("cut-at-stop.wav");
        let mut track = Track::start_on(Source::System, Instant::now(), &path, None).unwrap();
        // 3 s of sound reached the writer, the last second of it while the devices were closing after the click.
        track
            .queue
            .send(Some((Duration::ZERO, vec![0.2; 3 * SAMPLE_RATE as usize])))
            .unwrap();
        track.stop_at(Duration::from_secs(2));
        drop(track);
        assert_eq!(read_wav(&path).unwrap().len(), 2 * SAMPLE_RATE as usize);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R13
    #[test]
    fn a_track_stopped_at_an_instant_is_padded_to_that_instant() {
        let path = temp_path("stop-at.wav");
        let mut track = Track::start_on(Source::Microphone, Instant::now(), &path, None).unwrap();
        // The stop click came 2 s in, though this track is stopped later, after another source closed.
        track.stop_at(Duration::from_secs(2));
        drop(track);
        assert_eq!(read_wav(&path).unwrap().len(), 2 * SAMPLE_RATE as usize);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R23 R25
    #[test]
    fn a_source_that_does_not_open_keeps_unavailable_in_its_status() {
        let path = temp_path("unavailable.wav");
        let mut track = Track::start_on(Source::Microphone, Instant::now(), &path, None).unwrap();
        let status = track.status();
        assert!(!status.connected);
        assert_eq!(status.warnings, vec![CaptureWarning::Unavailable]);
        let stopped = track.stop();
        assert_eq!(
            stopped.warnings,
            vec![CaptureWarning::Unavailable],
            "the warning is still there at stop"
        );
        drop(track);
        let _ = std::fs::remove_file(path);
    }

    // spec: recording R16
    #[test]
    fn recovery_follows_failures_and_device_changes() {
        for (open, failed, from, to, expected) in [
            (true, false, Some("laptop mic"), Some("laptop mic"), false),
            (true, false, Some("buds"), None, true),
            (false, false, None, Some("buds"), true),
            (true, false, Some("buds"), Some("speakers"), true),
            (true, true, Some("buds"), Some("buds"), true),
            (true, false, Some("usb"), Some("wired"), true),
            (false, false, None, None, true),
        ] {
            assert_eq!(
                recovery_needed(open, failed, from, to),
                expected,
                "{from:?} → {to:?}"
            );
        }
    }

    // spec: recording R17
    #[test]
    fn a_full_queue_is_overrun() {
        let (queue, _samples) = mpsc::sync_channel(1);
        let warnings = Arc::default();
        let mut sink = queue_sink(queue, Arc::clone(&warnings));
        sink(&[0.1; 160], Duration::ZERO);
        assert!(warnings.lock().unwrap().is_empty());
        sink(&[0.1; 160], Duration::from_millis(10));
        sink(&[0.1; 160], Duration::from_millis(20));
        assert_eq!(*warnings.lock().unwrap(), [CaptureWarning::Overrun]);
    }

    #[test]
    fn info_keeps_the_devices_and_the_peak_in_permille() {
        let status = |peak_seen| TrackStatus {
            kind: SourceKind::System,
            connected: true,
            device: "Speakers".into(),
            devices: vec!["Headset".into(), "Speakers".into()],
            level: 0.5,
            received: true,
            peak_seen,
            warnings: vec![CaptureWarning::Interrupted],
        };
        assert_eq!(
            status(0.1235).info(),
            SourceInfo {
                kind: SourceKind::System,
                devices: vec!["Headset".into(), "Speakers".into()],
                received: true,
                peak_permille: 124,
                warnings: vec![CaptureWarning::Interrupted],
            }
        );
        assert_eq!(status(1.0).info().peak_permille, 1000);
        assert_eq!(status(1.5).info().peak_permille, 1000);
    }

    /// Opens both default sources as a recording does and plays a −54 dBFS tone on the playback device for 2 s,
    /// without touching the volume. The WAVs go to a temporary folder and are deleted; only levels are printed.
    #[test]
    #[ignore = "hardware: records the default microphone and the computer's sound for about 3 s, and plays a -54 dBFS tone for 2 s on the default playback device; DELIA_HW_TESTS=1"]
    fn live_dual_capture() {
        use cpal::traits::{DeviceTrait, StreamTrait};
        assert!(
            std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
            "live_dual_capture opens the microphone and plays a sound: set DELIA_HW_TESTS=1 to run it"
        );
        let dir = temp_path("live");
        std::fs::create_dir(&dir).unwrap();
        let origin = Instant::now();
        let mut mic = Track::start(Source::Microphone, origin, &dir.join("mic.wav")).unwrap();
        let mut system = Track::start(Source::System, origin, &dir.join("system.wav")).unwrap();
        for track in [&mic, &system] {
            let status = track.status();
            println!(
                "{}: {:?}, connected {}",
                status.kind.as_str(),
                status.device,
                status.connected
            );
            assert!(status.connected, "{} did not open", status.kind.as_str());
        }
        // Loopback delivers nothing while nothing plays: the timeline fills this gap with silence (R13).
        std::thread::sleep(Duration::from_millis(500));
        let device = crate::default_device(Source::System).expect("a playback device");
        let supported = device.default_output_config().expect("the playback format");
        let format = supported.sample_format();
        let config: cpal::StreamConfig = supported.into();
        fn tone_stream<T: cpal::SizedSample + cpal::FromSample<f32>>(
            device: &cpal::Device,
            config: cpal::StreamConfig,
        ) -> cpal::Stream {
            let channels = config.channels as usize;
            let rate = config.sample_rate as f64;
            let mut frame = 0u64;
            device
                .build_output_stream::<T, _, _>(
                    config,
                    move |data, _| {
                        for samples in data.chunks_mut(channels) {
                            let t = frame as f64 / rate;
                            // −54 dBFS peak with soft edges; the mixer volume is never changed.
                            let envelope = (t / 0.05).min(1.0) * ((2.0 - t) / 0.05).clamp(0.0, 1.0);
                            let sample =
                                0.002 * envelope * (std::f64::consts::TAU * 440.0 * t).sin();
                            samples.fill(T::from_sample(sample as f32));
                            frame += 1;
                        }
                    },
                    |e| eprintln!("tone stream error: {e}"),
                    None,
                )
                .expect("the tone stream")
        }
        let tone = match format {
            cpal::SampleFormat::F32 => tone_stream::<f32>(&device, config),
            cpal::SampleFormat::I16 => tone_stream::<i16>(&device, config),
            cpal::SampleFormat::I32 => tone_stream::<i32>(&device, config),
            other => panic!("the test tone does not support {other}"),
        };
        let tone_start = origin.elapsed();
        tone.play().unwrap();
        std::thread::sleep(Duration::from_secs(1));
        mic.refresh();
        system.refresh();
        std::thread::sleep(Duration::from_secs(1));
        drop(tone);
        std::thread::sleep(Duration::from_millis(500));
        let statuses = [mic.stop(), system.stop()];
        let lengths: Vec<usize> = ["mic.wav", "system.wav"]
            .iter()
            .map(|name| read_wav(&dir.join(name)).unwrap().len())
            .collect();
        let system_wav = read_wav(&dir.join("system.wav")).unwrap();
        let leading_zeros = system_wav.iter().take_while(|v| **v == 0.0).count();
        std::fs::remove_dir_all(&dir).unwrap();
        for (status, samples) in statuses.iter().zip(&lengths) {
            println!(
                "{}: devices {:?}, received {}, peak {:.6}, warnings {:?}, {samples} samples ({:.2} s)",
                status.kind.as_str(),
                status.devices,
                status.received,
                status.peak_seen,
                status.warnings,
                *samples as f64 / SAMPLE_RATE as f64
            );
            assert_eq!(
                status.devices.len(),
                1,
                "{} was reopened",
                status.kind.as_str()
            );
        }
        println!(
            "system.wav: {leading_zeros} samples of silence before the tone, which started {:.3} s in",
            tone_start.as_secs_f64()
        );
        let [mic, system] = &statuses;
        assert!(
            mic.received && lengths[0] > SAMPLE_RATE as usize * 2,
            "the microphone sent no sustained audio"
        );
        assert!(
            system.received && system.peak_seen > 0.00001,
            "the loopback did not capture the tone"
        );
        assert!(
            lengths[1] as f64 >= (tone_start.as_secs_f64() + 1.9) * SAMPLE_RATE as f64,
            "system.wav ends before the tone did"
        );
        assert!(
            leading_zeros as f64 >= (tone_start.as_secs_f64() - 0.1) * SAMPLE_RATE as f64,
            "system.wav holds sound before the tone: was something else playing?"
        );
        println!("both sources recorded on one timeline; the recordings were deleted");
    }
}
