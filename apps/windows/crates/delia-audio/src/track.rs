// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/notes/track.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
// Ported from Coucou windows/src-tauri/src/notes/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
// Ported from Coucou windows/src-tauri/src/speech/source.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
// Ported from Coucou windows/src-tauri/src/speech/audio.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! One recording source: its device, reopened when it fails or changes (R16), and its WAV on the recording's
//! timeline (R13), written by a thread of its own. The audio callback only queues samples for that thread, on a ring
//! that takes no lock and allocates nothing (`crate::ring`).

use crate::capture::{Capture, OpenError, Warnings, levels, warn};
use crate::device::{choices, chosen_microphone, current_device, device_id};
use crate::live::{LiveBuffer, LiveParams};
use crate::ring::{Packet, Ring, nanos};
use crate::{DeviceWatch, SAMPLE_RATE, Source, WavWriter, config, lock};
use delia_core::clock::Instant;
use delia_core::log::log;
use delia_core::losses::{Loss, places};
use delia_core::note::{CaptureWarning, SourceInfo, SourceKind};
use std::io;
use std::path::Path;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::Duration;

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
    /// R41: the name of the microphone the user chose, while it is not connected and the default records instead.
    pub stand_in: Option<String>,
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
    lost: Lost,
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
            lost: Lost::default(),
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

    /// R13, the stop, and R36, the pause: the WAV ends exactly at `at`, padded with silence to it or cut back to it, so
    /// audio captured while the devices close, after the click, is not kept. It is handed to the OS, so a crash while
    /// paused keeps it, and the live stretch in progress ends there (R34).
    fn end_at(&mut self, at: Duration) -> io::Result<()> {
        self.push_at(&[], at)?;
        let target = position(at);
        let Some(writer) = self.writer.as_mut() else {
            return Ok(());
        };
        if self.total > target {
            let result = writer.truncate(target);
            self.broken = result.is_err();
            result?;
            self.total = target;
            lock(&self.live).rewind(target);
        }
        let result = writer.flush();
        self.broken = result.is_err();
        result?;
        lock(&self.live).end_stretch();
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
        // An empty write is the shared stop or pause cutoff, never a jittery device packet.
        if self.total == 0 || samples.is_empty() || target > self.total + tolerance {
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

/// Note R29: the stretches of the timeline a source lost, from and to, shared by its writer and its device's recovery.
type Lost = Arc<Mutex<Vec<(Duration, Duration)>>>;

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
    /// The samples on their way from the audio thread to the writer, and the markers that end the WAV.
    ring: Arc<Ring>,
    /// R34: how often a device was opened for this track, for the interruptions the quiet sees.
    opens: u64,
    /// R36: set from Pause to Resume, while the writer parks instead of polling the ring.
    writer_parked: Arc<AtomicBool>,
    writer: Option<JoinHandle<()>>,
    last_attempt: Instant,
    /// R34: the newest audio of the WAV, for the live transcript.
    live: Arc<Mutex<LiveBuffer>>,
    /// R36: closed by Pause until Resume; recovery (R16) waits too.
    paused: bool,
    /// R16: set by the recording's device watch when Windows reports a change that may concern this source; `None`
    /// without a watch, and then every refresh asks which device is the default.
    changed: Option<Arc<AtomicBool>>,
    /// R41: the microphone choices this track has looked at; one made since makes its next refresh look at once.
    choices_seen: u64,
    /// R16: how many refreshes in a row found an open microphone that sent nothing for `microphoneStallMs`.
    overdue: u8,
    /// R16: when the audio thread last delivered a packet, in ms since `origin`, whatever the writer did with it.
    arrived: Arc<AtomicU64>,
    lost: Lost,
    /// Note R29: since when the source records nothing though it should, until a device opens again.
    away: Option<Duration>,
    /// Note R29: when the device open now opened, on the timeline.
    opened_at: Duration,
    /// Note R29: when the open device was first seen failed.
    failed_at: Option<Duration>,
    /// Note R29: the pauses so far, from and to, the one going on without an end: what a closing device drops after the
    /// click is not lost.
    pauses: Vec<(Duration, Duration)>,
}

impl Track {
    /// Starts writing `wav` and opens the source's current device. Only a WAV that can't be created is an error; a
    /// device that won't open leaves the track disconnected with `unavailable` (R25), and `refresh` tries again.
    pub fn start(source: Source, origin: Instant, wav: &Path) -> io::Result<Track> {
        Track::start_on(source, origin, wav, current_device(source))
    }

    /// `start` on `device`: `None` is a source with no device, which a test uses to record without hardware.
    pub fn start_on(
        source: Source,
        origin: Instant,
        wav: &Path,
        device: Option<cpal::Device>,
    ) -> io::Result<Track> {
        let mut track = Track::new(source, origin, wav)?;
        // Note R29: read before the open, which a driver can hold for `deviceAnswerMs` before it fails.
        let asked = origin.elapsed();
        track.open(device);
        if !track.connected {
            track.away = Some(asked);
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
        let lost = Arc::clone(&channel.lost);
        let ring = Arc::new(Ring::new(
            config().writer_queue,
            config().writer_slot_samples,
        ));
        let (warnings, meter, writer_parked) =
            (Warnings::default(), Arc::default(), Arc::default());
        let writer = spawn_writer(
            channel,
            Arc::clone(&ring),
            Arc::clone(&writer_parked),
            Arc::clone(&meter),
            Arc::clone(&warnings),
        )?;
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
            ring,
            opens: 0,
            writer_parked,
            writer: Some(writer),
            last_attempt: Instant::now(),
            live,
            paused: false,
            changed: None,
            // Looks once at its first refresh, so a choice made while the device opened is never missed.
            choices_seen: 0,
            overdue: 0,
            arrived: Arc::default(),
            lost,
            away: None,
            opened_at: Duration::ZERO,
            failed_at: None,
            pauses: Vec::new(),
        })
    }

    /// R16: from now on a refresh asks which device is the default only after `watch` reports a change that may
    /// concern this source, or when the source records nothing and may reopen.
    pub fn follow(&mut self, watch: &DeviceWatch) {
        self.changed = Some(watch.mark(self.source));
    }

    /// R34: the source's newest stretch for the live transcript, as (its start in seconds on the recording's timeline,
    /// its samples), once it ends on a pause or reaches `maxSeconds`.
    /// R34: how many seconds of this track's audio wait for the live transcript.
    pub fn live_pending(&self) -> f64 {
        lock(&self.live).pending() as f64 / f64::from(SAMPLE_RATE)
    }

    /// R34: whether this track's audio waiting for the live transcript holds any sound, as speech not decoded yet may,
    /// or captured audio still waits for the writer, which may too.
    pub fn live_pending_audible(&self) -> bool {
        self.ring.queued() || lock(&self.live).pending_audible(&live_params())
    }

    /// Detection R2, R5: a loopback that sent nothing for `loopbackIdleMs`, all it sent examined, as WASAPI loopback
    /// sends nothing while nothing plays.
    pub fn live_idle(&self) -> bool {
        let live = lock(&self.live);
        // Under the buffer's lock the writer lands nothing, so a packet captured since is still in the ring.
        self.source == Source::System
            && live.idle_for(Duration::from_millis(config().loopback_idle_ms))
            && !self.ring.queued()
    }

    /// R34: every interruption of this track so far, each discontinuity, dropped packet and open counted, never reset.
    pub fn breaks(&self) -> u64 {
        self.ring.breaks() + self.opens
    }

    /// R34: how far the live transcript examined this track's audio, and where the latest stretch it never examined
    /// ended, in seconds on the timeline.
    pub fn live_examined(&self) -> (f64, f64) {
        let (examined, lost) = lock(&self.live).examined();
        let seconds = |at: usize| at as f64 / f64::from(SAMPLE_RATE);
        (seconds(examined), seconds(lost))
    }

    pub fn take_live_chunk(&self) -> Option<(f64, Vec<f32>)> {
        let mut live = lock(&self.live);
        // R34: a loopback sends nothing while nothing plays, so its last stretch ends once nothing came for as long as
        // a stretch can last, well past the writer's polls.
        if self.source == Source::System && !self.ring.queued() {
            live.end_if_idle(Duration::from_secs_f64(config().live.max_seconds));
        }
        live.take(&live_params())
            .map(|(at, samples)| (at as f64 / f64::from(SAMPLE_RATE), samples))
    }

    fn open(&mut self, device: Option<cpal::Device>) {
        let (source, origin, warnings) = (self.source, self.origin, Arc::clone(&self.warnings));
        let marks = Arc::clone(&self.ring);
        let sink = self.sink();
        let interrupted = move || marks.interrupt();
        self.attempt(move || {
            device.map(|device| Capture::start(source, device, origin, warnings, sink, interrupted))
        });
    }

    /// What the audio thread does with each packet: notes that it came and queues it, taking no lock.
    fn sink(&self) -> impl Fn(&[f32], Duration) + Send + 'static {
        let (origin, ring) = (self.origin, Arc::clone(&self.ring));
        let arrived = Arc::clone(&self.arrived);
        move |samples, at| {
            arrived.store(origin.elapsed().as_millis() as u64, Ordering::Relaxed);
            ring.push(samples, at);
        }
    }

    /// One open attempt: `start` opens the device, `None` when the source has none. R16: the wait for the next one
    /// runs from the end of this one, so an open the driver answers only after `deviceAnswerMs`, longer than
    /// `reopenAfterMs`, is not tried again at once.
    fn attempt(&mut self, start: impl FnOnce() -> Option<Result<Capture, OpenError>>) {
        self.connected = false;
        self.overdue = 0;
        self.opens += 1;
        match start() {
            None => {}
            Some(Ok(capture)) => {
                self.opened = capture.id.clone();
                self.connected = true;
                self.device = capture.name.clone();
                if !self.devices.contains(&capture.name) {
                    self.devices.push(capture.name.clone());
                }
                self.capture = Some(capture);
            }
            Some(Err(e)) => {
                self.opened = None;
                log(
                    "could not open a device",
                    &[
                        ("source", &self.source.kind().as_str()),
                        ("cause", &e.code()),
                    ],
                );
            }
        }
        if self.connected {
            self.opened_at = self.origin.elapsed();
            self.back(self.opened_at);
        }
        self.last_attempt = Instant::now();
    }

    /// Note R29: since when the open device records nothing, once it failed or is closed for another. A microphone sends
    /// all the time: since its last packet, or since it opened when it sent none. The computer's sound sends nothing
    /// while nothing plays: since its device was seen failed, or now.
    fn last_heard(&self) -> Duration {
        let now = self.origin.elapsed();
        match self.source {
            Source::Microphone => Duration::from_millis(self.arrived.load(Ordering::Relaxed))
                .max(self.opened_at)
                .min(now),
            Source::System => self.failed_at.unwrap_or(now),
        }
    }

    /// Whether the open device failed: its stream ended, or its microphone stopped sending.
    fn failed(&self) -> bool {
        self.capture.as_ref().is_some_and(|c| c.error().is_some()) || self.stalled()
    }

    /// Note R29: closes the device at a Pause or at Stop; one that failed and was not reopened yet lost sound until then.
    fn close(&mut self, _at: Duration) {
        if self.capture.is_some() && self.failed() {
            self.away = Some(self.last_heard());
        }
        self.failed_at = None;
        #[cfg(target_os = "linux")]
        if let Some(input) = &self.capture {
            input.set_cutoff(_at);
        }
        self.capture = None;
        self.connected = false;
    }

    /// Note R29: the source records again at `at`, or its WAV ends there: what it missed since it went away is lost.
    fn back(&mut self, at: Duration) {
        if let Some(from) = self.away.take() {
            lock(&self.lost).push((from, at));
        }
    }

    /// Note R29: the places where this source lost sound, of a recording that ends at `end` on the timeline.
    pub fn losses(&self, end: Duration) -> Vec<Loss> {
        let ms = |at: Duration| at.as_millis() as u64;
        let mut lost = lock(&self.lost).clone();
        for &(paused, resumed) in &self.pauses {
            lost = lost
                .into_iter()
                .flat_map(|(from, to)| [(from, to.min(paused)), (from.max(resumed), to)])
                .filter(|(from, to)| from < to)
                .collect();
        }
        let lost: Vec<(u64, u64)> = lost.iter().map(|(from, to)| (ms(*from), ms(*to))).collect();
        let config = config();
        places(
            self.source.kind(),
            &lost,
            ms(end),
            config.loss_join_ms,
            config.loss_min_ms,
        )
    }

    /// R16: reopens the source on its current device when its stream failed, its device disappeared or the default
    /// moved, `reopenAfterMs` or more after the previous attempt ended. A changed device is `disconnected` (R17).
    ///
    /// R41: a new choice of microphone is looked at in the next refresh, and moves the source at once, with no warning:
    /// the user moved it.
    pub fn refresh(&mut self) {
        if self.paused {
            return;
        }
        let source = self.source;
        let made = choices();
        let chose = source == Source::Microphone && made != self.choices_seen;
        self.choices_seen = made;
        self.refresh_with(chose, || {
            let device = current_device(source);
            (device.as_ref().and_then(device_id), device)
        });
    }

    /// `refresh`, asking `look` for the source's device and its endpoint id, `chose` after a new choice of microphone;
    /// a test counts the asks, and gives an id with no device.
    fn refresh_with(
        &mut self,
        chose: bool,
        look: impl FnOnce() -> (Option<String>, Option<cpal::Device>),
    ) {
        if self.paused {
            return;
        }
        let was_streaming = self.streaming();
        self.watch_packets();
        if was_streaming && self.stalled() {
            log("the microphone stopped sending audio", &[]);
            warn(
                &mut lock(&self.warnings),
                CaptureWarning::Disconnected,
                config().max_warnings_per_source,
            );
        }
        // Taken before the look, so a change reported during it is looked at again at the next refresh.
        let changed = self
            .changed
            .as_ref()
            .is_none_or(|changed| changed.swap(false, Ordering::Relaxed));
        let waited = self.last_attempt.elapsed() >= Duration::from_millis(config().reopen_after_ms);
        if !look_needed(changed || chose, self.streaming(), waited) {
            return;
        }
        let (current_id, current) = look();
        let failed = self.failed();
        if failed && self.failed_at.is_none() {
            self.failed_at = Some(self.origin.elapsed());
        }
        if !chose && !failed && self.capture.is_some() && current_id != self.opened {
            warn(
                &mut lock(&self.warnings),
                CaptureWarning::Disconnected,
                config().max_warnings_per_source,
            );
        }
        self.connected = connected_after_look(
            self.connected,
            self.capture.is_some(),
            failed,
            self.opened.as_deref(),
            current_id.as_deref(),
        );
        let wait = Duration::from_millis(config().reopen_after_ms);
        if recovery_needed(
            self.capture.is_some(),
            failed,
            self.opened.as_deref(),
            current_id.as_deref(),
        ) && (chose || self.last_attempt.elapsed() >= wait)
        {
            let had = self.capture.take().is_some();
            if had {
                self.away = Some(self.last_heard());
            }
            self.failed_at = None;
            self.open(current);
            // R25: a microphone the user chose that does not open is `unavailable`, as at Record and Resume, so a gap
            // it leaves is told; R16 tries again.
            if chose && had && !self.connected {
                warn(
                    &mut lock(&self.warnings),
                    CaptureWarning::Unavailable,
                    config().max_warnings_per_source,
                );
            }
        }
    }

    /// Whether the source records now: its stream is open, has not failed or stalled and is on the device it should be.
    fn streaming(&self) -> bool {
        self.connected
            && !self.stalled()
            && self.capture.as_ref().is_some_and(|c| c.error().is_none())
    }

    /// R16, R39: an open microphone sends audio all the time, silence too, so one that sent nothing for
    /// `microphoneStallMs`, as after a sleep its driver did not come back from, records nothing though its stream reports
    /// no error. Counted at each refresh, as after a wake the first one may come before a healthy stream's next packet.
    /// Told by the packets' arrival, not by the writer, which a slow disk may hold up while the microphone records on.
    /// A loopback sends nothing while nothing plays, so its silence tells nothing.
    fn watch_packets(&mut self) {
        let arrived = self.origin + Duration::from_millis(self.arrived.load(Ordering::Relaxed));
        let since = arrived.max(self.last_attempt);
        let overdue = self.source == Source::Microphone
            && self.capture.is_some()
            && since.elapsed() >= Duration::from_millis(config().microphone_stall_ms);
        self.overdue = if overdue {
            self.overdue.saturating_add(1)
        } else {
            0
        };
    }

    fn stalled(&self) -> bool {
        self.overdue > 1
    }

    pub fn status(&self) -> TrackStatus {
        let meter = lock(&self.meter);
        let connected = self.streaming();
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
            stand_in: chosen_microphone()
                .filter(|chosen| {
                    self.source == Source::Microphone
                        && stands_in(
                            &chosen.uid,
                            self.opened.as_deref(),
                            connected,
                            self.choices_seen == choices(),
                        )
                })
                .map(|chosen| chosen.name),
        }
    }

    /// R36: closes the device. `at`, read before it closes, is where the WAV ends until Resume, cut back or padded as
    /// at Stop (R13). Answers whether it paused: a paused or stopped track changes nothing.
    pub fn pause_at(&mut self, at: Duration) -> bool {
        if self.writer.is_none() || self.paused {
            return false;
        }
        self.paused = true;
        self.pauses.push((at, Duration::MAX));
        self.close(at);
        if let Some(writer) = &self.writer {
            // Queued after everything the closed capture delivered, as Stop's marker is; then the writer parks.
            queue(&self.ring, writer, |ring| ring.end(at));
            self.writer_parked.store(true, Ordering::Release);
            writer.thread().unpark();
        }
        self.back(at);
        true
    }

    /// R36: reopens the source on its current device and timeline; the first packet fills the pause with silence
    /// (R13). A device that does not open is `unavailable`, and R16 tries again. Answers whether it was paused.
    pub fn resume(&mut self) -> bool {
        self.resume_on(current_device(self.source))
    }

    /// `resume` on `device`: `None` is a source with no device, which a test uses to record without hardware.
    pub fn resume_on(&mut self, device: Option<cpal::Device>) -> bool {
        if !self.paused {
            return false;
        }
        self.paused = false;
        self.writer_parked.store(false, Ordering::Release);
        if let Some(writer) = &self.writer {
            writer.thread().unpark();
        }
        let asked = self.origin.elapsed();
        if let Some(pause) = self.pauses.last_mut() {
            pause.1 = asked;
        }
        self.open(device);
        if !self.connected {
            self.away = Some(asked);
            warn(
                &mut lock(&self.warnings),
                CaptureWarning::Unavailable,
                config().max_warnings_per_source,
            );
        }
        true
    }

    pub fn paused(&self) -> bool {
        self.paused
    }

    /// `stop_at` now, read before the device closes.
    pub fn stop(&mut self) -> TrackStatus {
        self.stop_at(self.origin.elapsed())
    }

    /// Closes the device, waits for the queue to drain, pads the WAV to `at` on the recording's timeline and finishes
    /// it. Calling it again only reports.
    pub fn stop_at(&mut self, at: Duration) -> TrackStatus {
        self.close(at);
        self.back(at);
        if let Some(writer) = self.writer.take() {
            // R13: the end marker ends the WAV exactly at the stop time (`Channel::end_at`). Queued after everything
            // the closed capture delivered; waits only while the writer makes room.
            queue(&self.ring, &writer, |ring| ring.end(at));
            queue(&self.ring, &writer, Ring::finish);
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

/// Queues a marker after everything queued so far, waiting `writerPollMs` at a time while the writer makes room; a
/// writer that is gone takes nothing. Then wakes the writer, parked or not.
fn queue(ring: &Ring, writer: &JoinHandle<()>, write: impl Fn(&Ring) -> bool) {
    let poll = Duration::from_millis(config().writer_poll_ms);
    while !write(ring) && !writer.is_finished() {
        writer.thread().unpark();
        std::thread::sleep(poll);
    }
    writer.thread().unpark();
}

/// The writer takes the ring every `writerPollMs`, or at once when the recorder wakes it, and parks while `parked`
/// is set (R36). It ends on the finish marker, not when the ring has no other holder: a capture thread left blocked
/// in a driver after a timed-out open still holds it. Packets the audio thread dropped are `overrun`, a discontinuity
/// it marked is `interrupted`, and a failed write is `write-failed` (R17), told once per failure; the writing goes on
/// once the disk takes it again.
fn spawn_writer(
    mut channel: Channel,
    ring: Arc<Ring>,
    parked: Arc<AtomicBool>,
    meter: Arc<Mutex<Meter>>,
    warnings: Warnings,
) -> io::Result<JoinHandle<()>> {
    let max = config().max_warnings_per_source;
    let poll = Duration::from_millis(config().writer_poll_ms);
    let tolerance = Duration::from_millis(config().align_tolerance_ms);
    std::thread::Builder::new()
        .name("delia-audio-writer".into())
        .spawn(move || {
            let failed = |e: io::Error| {
                log("could not write the recording", &[("error", &e)]);
                warn(&mut lock(&warnings), CaptureWarning::WriteFailed, max);
            };
            let mut chunk = Vec::with_capacity(config().writer_slot_samples);
            let mut lost = Vec::new();
            loop {
                while let Some(packet) = ring.pop(&mut chunk) {
                    let was_broken = channel.broken;
                    // Note R29: what the ring lost of the silence about to stand before this packet.
                    if let Packet::Audio(at) | Packet::End(at) = packet {
                        ring.take_lost(&mut lost);
                        let written = Duration::from_nanos(nanos(channel.total));
                        if at > written + tolerance {
                            let gone = lost
                                .iter()
                                .map(|[from, to]| (*from.max(&written), *to.min(&at)));
                            lock(&channel.lost).extend(gone.filter(|(from, to)| from < to));
                        }
                        lost.retain(|[_, to]| *to > at);
                    }
                    let written = match packet {
                        Packet::Audio(at) => channel.push_at(&chunk, at),
                        Packet::End(at) => channel.end_at(at),
                        Packet::Finish => {
                            // Drops and marks since the last look still reach this recording's warnings.
                            if ring.take_dropped() > 0 {
                                warn(&mut lock(&warnings), CaptureWarning::Overrun, max);
                            }
                            if ring.take_interrupted() {
                                warn(&mut lock(&warnings), CaptureWarning::Interrupted, max);
                            }
                            if let Err(e) = channel.close() {
                                failed(e);
                            }
                            return;
                        }
                    };
                    if let Err(e) = written
                        && !was_broken
                    {
                        failed(e);
                    }
                    if let Packet::Audio(_) = packet {
                        let (level, peak) = levels(&chunk);
                        let mut m = lock(&meter);
                        m.level = level;
                        m.peak_seen = m.peak_seen.max(peak);
                        m.received = true;
                        m.last = Some(Instant::now());
                    }
                    ring.landed();
                }
                if ring.take_dropped() > 0 {
                    warn(&mut lock(&warnings), CaptureWarning::Overrun, max);
                }
                if ring.take_interrupted() {
                    warn(&mut lock(&warnings), CaptureWarning::Interrupted, max);
                }
                if parked.load(Ordering::Acquire) {
                    std::thread::park();
                } else {
                    std::thread::park_timeout(poll);
                }
            }
        })
}

/// R16: whether a refresh asks which device is the source's default: at once after a change Windows reported, so a
/// moved default is `disconnected` at that refresh (R17); and while the source records nothing (no stream, a failed
/// one, or one on a device no longer the default) once `reopenAfterMs` allows another open, since an open can fail
/// for reasons no notification tells.
fn look_needed(changed: bool, streaming: bool, waited: bool) -> bool {
    changed || (!streaming && waited)
}

/// R16, R17: whether a source counts as connected after a look at its default device: its stream has not failed and
/// is on the default, also when the default moved away and came back before `reopenAfterMs` allowed a reopen. With no
/// stream, a look changes nothing; an open decides.
fn connected_after_look(
    was: bool,
    open: bool,
    failed: bool,
    opened_id: Option<&str>,
    current_id: Option<&str>,
) -> bool {
    if open {
        !failed && opened_id == current_id
    } else {
        was
    }
}

/// R41: whether the microphone records on another device than the one `chosen`, as the default stands in for it: it
/// records, and has looked since the last choice, so a choice it has not taken yet does not read as a missing device.
fn stands_in(chosen: &str, opened: Option<&str>, recording: bool, looked: bool) -> bool {
    recording && looked && opened != Some(chosen)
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
    use super::{
        Channel, Track, TrackStatus, connected_after_look, look_needed, queue, recovery_needed,
        spawn_writer, stands_in,
    };
    use crate::capture::{Capture, OpenError, Packets, Warnings};
    use crate::ring::Ring;
    use crate::wav::temp_path;
    use crate::{SAMPLE_RATE, Source, config, read_wav};
    use delia_core::clock::Instant;
    use delia_core::note::{CaptureWarning, SourceInfo, SourceKind};
    use std::cell::Cell;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, mpsc};
    use std::time::Duration;

    /// Queues samples as the audio thread does, but waiting while the writer makes room, as no test drops audio.
    fn send(track: &Track, samples: &[f32], at: Duration) {
        queue(&track.ring, track.writer.as_ref().unwrap(), |ring| {
            ring.write(samples, at)
        });
    }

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
    fn stop_returns_while_an_orphaned_capture_thread_still_holds_the_ring() {
        let path = temp_path("orphan.wav");
        let mut track = Track::new(Source::Microphone, Instant::now(), &path).unwrap();
        // What a capture thread stuck in a driver call keeps after its open timed out.
        let orphan = Arc::clone(&track.ring);
        orphan.push(&[0.5; 160], Duration::ZERO);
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
    #[cfg(windows)]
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
        send(&track, &vec![0.2; 3 * SAMPLE_RATE as usize], Duration::ZERO);
        track.stop_at(Duration::from_secs(2));
        drop(track);
        assert_eq!(read_wav(&path).unwrap().len(), 2 * SAMPLE_RATE as usize);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R13
    #[test]
    fn the_cutoff_is_exact_even_inside_the_packet_jitter_tolerance() {
        let path = temp_path("short-stop.wav");
        let mut channel = Channel::new(&path).unwrap();
        channel.push_at(&[0.25; 1600], Duration::ZERO).unwrap();
        channel.end_at(Duration::from_millis(110)).unwrap();
        channel.close().unwrap();
        let samples = read_wav(&path).unwrap();
        assert_eq!(samples.len(), 1760);
        assert!(samples[..1600].iter().all(|v| (*v - 0.25).abs() < 0.001));
        assert!(samples[1600..].iter().all(|v| *v == 0.0));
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

    /// Waits up to 5 s for the writer thread to get `done`.
    fn eventually(mut done: impl FnMut() -> bool) -> bool {
        let deadline = Instant::now() + Duration::from_secs(5);
        while Instant::now() < deadline {
            if done() {
                return true;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        false
    }

    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields)]
    struct PauseFixture {
        #[serde(rename = "rules")]
        _rules: serde::de::IgnoredAny,
        cases: Vec<PauseCase>,
    }

    #[derive(serde::Deserialize)]
    #[serde(deny_unknown_fields, rename_all = "camelCase")]
    struct PauseCase {
        name: String,
        events: Vec<PauseEvent>,
        sound: Vec<(u64, u64)>,
        length_ms: u64,
    }

    #[derive(serde::Deserialize)]
    #[serde(tag = "type", rename_all = "camelCase", deny_unknown_fields)]
    enum PauseEvent {
        #[serde(rename_all = "camelCase")]
        Packet {
            at_ms: u64,
            ms: u64,
        },
        #[serde(rename_all = "camelCase")]
        Pause {
            at_ms: u64,
        },
        Resume,
        #[serde(rename_all = "camelCase")]
        Stop {
            at_ms: u64,
        },
    }

    // spec: recording R13 R36
    #[test]
    fn the_pause_fixture_keeps_one_timeline_with_exact_silence_for_each_pause() {
        replay_timeline(
            "pause.json",
            include_str!(concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/../../../../shared/fixtures/recording/pause.json"
            )),
        );
    }

    // spec: recording R13 R39
    #[test]
    fn the_sleep_fixture_counts_a_sleep_as_silence_on_the_timeline() {
        replay_timeline(
            "sleep.json",
            include_str!(concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/../../../../shared/fixtures/recording/sleep.json"
            )),
        );
    }

    /// One source's WAV through the events of a timeline fixture, `pause.json` or `sleep.json`.
    fn replay_timeline(file: &str, text: &str) {
        let fixture: PauseFixture = serde_json::from_str(text).unwrap();
        assert!(!fixture.cases.is_empty(), "{file}: no cases");
        let samples = |ms: u64| (ms * u64::from(SAMPLE_RATE) / 1000) as usize;
        for case in fixture.cases {
            let path = temp_path("timeline-fixture.wav");
            let mut track = Track::new(Source::Microphone, Instant::now(), &path).unwrap();
            for event in case.events {
                match event {
                    PauseEvent::Packet { at_ms, ms } => send(
                        &track,
                        &vec![0.5; samples(ms)],
                        Duration::from_millis(at_ms),
                    ),
                    PauseEvent::Pause { at_ms } => {
                        track.pause_at(Duration::from_millis(at_ms));
                    }
                    // No device in a test: the packets after it stand for the reopened one.
                    PauseEvent::Resume => {
                        track.resume_on(None);
                    }
                    PauseEvent::Stop { at_ms } => {
                        track.stop_at(Duration::from_millis(at_ms));
                    }
                }
            }
            drop(track);
            let wav = read_wav(&path).unwrap();
            assert_eq!(wav.len(), samples(case.length_ms), "{}: length", case.name);
            for (i, v) in wav.iter().enumerate() {
                let sound = case
                    .sound
                    .iter()
                    .any(|&(from, to)| (samples(from)..samples(to)).contains(&i));
                if sound {
                    assert!((*v - 0.5).abs() < 0.001, "{}: sample {i} is {v}", case.name);
                } else {
                    assert_eq!(*v, 0.0, "{}: sample {i} is not silence", case.name);
                }
            }
            std::fs::remove_file(path).unwrap();
        }
    }

    // spec: recording R14 R22 R36
    #[test]
    fn a_crash_while_paused_keeps_everything_before_the_pause_on_disk() {
        let path = temp_path("pause-crash.wav");
        let mut track = Track::new(Source::Microphone, Instant::now(), &path).unwrap();
        // Not a whole buffer of the writer: some of it is still in memory when the pause comes.
        let before = 2 * SAMPLE_RATE as usize + 123;
        send(&track, &vec![0.5; before], Duration::ZERO);
        track.pause_at(Duration::from_secs_f64(
            before as f64 / f64::from(SAMPLE_RATE),
        ));
        // The process dies here: what another reader finds in the file is what the next launch runs (R22).
        assert!(
            eventually(|| crate::wav_len(&path).ok() == Some(before)),
            "the file holds {:?} samples while paused, not the {before} before the pause",
            crate::wav_len(&path)
        );
        drop(track);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R34 R36
    #[test]
    fn the_live_stretch_in_progress_ends_at_the_pause_and_nothing_follows_it() {
        let path = temp_path("pause-live.wav");
        let mut track = Track::new(Source::Microphone, Instant::now(), &path).unwrap();
        // 2 s of speech with no pause at its end: the live transcript waits for more.
        send(&track, &vec![0.2; 2 * SAMPLE_RATE as usize], Duration::ZERO);
        track.pause_at(Duration::from_secs(2));
        let mut taken = None;
        assert!(
            eventually(|| {
                taken = track.take_live_chunk();
                taken.is_some()
            }),
            "the speech before the pause never went to the live transcript"
        );
        let (start, chunk) = taken.unwrap();
        assert_eq!((start, chunk.len()), (0.0, 2 * SAMPLE_RATE as usize));
        // Paused: nothing more to decode, however often the live transcript asks.
        std::thread::sleep(Duration::from_millis(50));
        for _ in 0..10 {
            assert_eq!(track.take_live_chunk(), None);
        }
        drop(track);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R34 R36
    #[test]
    fn a_long_pause_holds_no_more_live_audio_and_hands_out_no_silence() {
        let path = temp_path("pause-long.wav");
        let rate = SAMPLE_RATE as usize;
        let mut track = Track::new(Source::System, Instant::now(), &path).unwrap();
        send(&track, &vec![0.2; 2 * rate], Duration::ZERO);
        track.pause_at(Duration::from_secs(2));
        assert!(eventually(|| track.take_live_chunk().is_some()));
        // Five minutes later: Resume, then 2 s of speech and a quiet second.
        track.resume_on(None);
        for (second, level) in [(301, 0.2), (302, 0.2), (303, 0.0)] {
            send(&track, &vec![level; rate], Duration::from_secs(second));
        }
        track.stop_at(Duration::from_secs(304));
        let keep = (config().live.keep_seconds * rate as f64) as usize;
        let live = crate::lock(&track.live);
        assert!(
            live.len() <= keep && live.capacity() <= 2 * keep,
            "{} samples held, {} allocated, for at most {keep}",
            live.len(),
            live.capacity()
        );
        drop(live);
        let mut stretches = Vec::new();
        while let Some((start, chunk)) = track.take_live_chunk() {
            assert!(
                chunk.iter().any(|v| v.abs() >= config().live.quiet_peak),
                "a stretch of silence from {start} s went to the live transcript"
            );
            stretches.push((start, chunk.len()));
        }
        let end = |&(start, len): &(f64, usize)| start + len as f64 / f64::from(SAMPLE_RATE);
        assert!(
            stretches.iter().any(|s| end(s) >= 303.0),
            "the speech after Resume never went to the live transcript: {stretches:?}"
        );
        drop(track);
        assert_eq!(read_wav(&path).unwrap().len(), 304 * rate);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R16 R25 R36
    #[test]
    fn a_source_that_does_not_reopen_on_resume_is_unavailable_and_recovery_goes_on() {
        let path = temp_path("pause-reopen.wav");
        let mut track = Track::new(Source::Microphone, Instant::now(), &path).unwrap();
        assert!(track.pause_at(Duration::from_secs(1)));
        assert!(track.status().warnings.is_empty(), "Pause is not a warning");
        // The device is gone when Resume comes.
        assert!(track.resume_on(None));
        let status = track.status();
        assert!(!status.connected);
        assert_eq!(status.warnings, vec![CaptureWarning::Unavailable]);
        assert!(!track.paused, "no longer paused: R16 tries to reopen it");
        drop(track);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R36
    #[test]
    fn pause_while_paused_and_resume_while_recording_change_nothing() {
        let path = temp_path("pause-twice.wav");
        let mut track = Track::new(Source::Microphone, Instant::now(), &path).unwrap();
        assert!(!track.resume_on(None), "Resume while recording");
        assert!(track.status().warnings.is_empty(), "nothing was reopened");
        assert!(track.pause_at(Duration::from_secs(1)));
        assert!(
            !track.pause_at(Duration::from_secs(3)),
            "Pause while paused"
        );
        assert!(track.resume_on(None));
        assert!(!track.resume_on(None), "Resume twice");
        drop(track);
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
    fn the_reopen_wait_runs_from_the_end_of_the_attempt() {
        let path = temp_path("reopen-wait.wav");
        let mut track = Track::new(Source::Microphone, Instant::now(), &path).unwrap();
        // An open that the driver answers late, as one that times out after `deviceAnswerMs` does.
        let slow = Duration::from_millis(300);
        let asked = Instant::now();
        track.attempt(|| {
            std::thread::sleep(slow);
            Some(Err(OpenError::NoAnswer(300)))
        });
        assert!(
            track.last_attempt >= asked + slow,
            "the next attempt waits reopenAfterMs from the end of this one, not from its start"
        );
        assert!(!track.status().connected);
        drop(track);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R16 R17
    #[test]
    fn a_source_is_connected_again_when_its_default_comes_back_before_a_reopen() {
        for (was, open, failed, from, to, expected) in [
            // Recording on its default: stays connected.
            (true, true, false, Some("buds"), Some("buds"), true),
            // The default moved away: disconnected (R17), until `reopenAfterMs` allows a reopen (R16).
            (true, true, false, Some("buds"), Some("speakers"), false),
            (true, true, false, Some("buds"), None, false),
            // It came back to the device the stream never left, before any reopen: connected again.
            (false, true, false, Some("buds"), Some("buds"), true),
            // A failed stream is not connected, wherever the default is.
            (true, true, true, Some("buds"), Some("buds"), false),
            (false, true, true, Some("buds"), Some("buds"), false),
            // No stream: a look changes nothing, an open decides.
            (false, false, false, None, Some("buds"), false),
            (false, false, false, None, None, false),
        ] {
            assert_eq!(
                connected_after_look(was, open, failed, from, to),
                expected,
                "was {was}, open {open}, failed {failed}, {from:?} → {to:?}"
            );
        }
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

    // spec: recording R16
    #[test]
    fn a_source_looks_for_its_device_after_a_notification_or_when_it_may_reopen() {
        for (changed, streaming, waited, expected) in [
            // Recording on its device and nothing reported: no look, however long it has been.
            (false, true, false, false),
            (false, true, true, false),
            // A change reported: a look at once, so a moved default is `disconnected` at this refresh (R17).
            (true, true, false, true),
            (true, true, true, true),
            (true, false, false, true),
            (true, false, true, true),
            // Recording nothing (no stream, a failed one, or one on a device no longer the default): a look once
            // `reopenAfterMs` allows another open, notified or not, since an open can fail for reasons no
            // notification tells.
            (false, false, false, false),
            (false, false, true, true),
        ] {
            assert_eq!(
                look_needed(changed, streaming, waited),
                expected,
                "changed {changed}, streaming {streaming}, waited {waited}"
            );
        }
    }

    // spec: recording R16 R36
    #[test]
    fn a_watched_source_looks_only_after_a_notification_or_on_its_reopen_wait() {
        let path = temp_path("watched.wav");
        let mut track = Track::new(Source::Microphone, Instant::now(), &path).unwrap();
        let changed = Arc::new(AtomicBool::new(false));
        track.changed = Some(Arc::clone(&changed));
        let looks = Cell::new(0);
        let look = || {
            looks.set(looks.get() + 1);
            (None, None)
        };
        track.refresh_with(false, look);
        assert_eq!(looks.get(), 0, "nothing reported, within reopenAfterMs");
        changed.store(true, Ordering::Relaxed);
        track.refresh_with(false, look);
        assert_eq!(looks.get(), 1, "a change reported: one look");
        assert!(!changed.load(Ordering::Relaxed), "the look took the mark");
        track.refresh_with(false, look);
        assert_eq!(looks.get(), 1);
        track.last_attempt -= Duration::from_millis(config().reopen_after_ms);
        track.refresh_with(false, look);
        assert_eq!(looks.get(), 2, "no stream: the timed retry goes on");
        track.refresh_with(false, look);
        assert_eq!(
            looks.get(),
            2,
            "that retry found no device: the next one waits"
        );
        // Paused: no look, and the mark waits for the first refresh after Resume.
        assert!(track.pause_at(Duration::from_secs(1)));
        changed.store(true, Ordering::Relaxed);
        track.refresh_with(false, look);
        assert_eq!(looks.get(), 2);
        assert!(changed.load(Ordering::Relaxed));
        drop(track);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R16 R17 R39
    #[test]
    fn a_microphone_that_stops_sending_is_reopened_and_a_quiet_loopback_is_not() {
        // Just past the limit: a clock that starts at boot may not go hours back.
        let silent = crate::config().microphone_stall_ms + 1_000;
        for (source, sends, reopened) in [
            // Sent nothing since the wake.
            (Source::Microphone, false, true),
            // Sends, though the writer, held up by a slow disk, has written nothing.
            (Source::Microphone, true, false),
            // Nothing plays.
            (Source::System, false, false),
        ] {
            let path = temp_path("stalled.wav");
            let origin = Instant::now() - Duration::from_millis(silent + 1_000);
            let mut track = Track::new(source, origin, &path).unwrap();
            track.changed = Some(Arc::default());
            track.capture = Some(Capture::recording("mic"));
            track.opened = Some("mic".into());
            track.connected = true;
            track.last_attempt = origin;
            let opened = origin;
            if sends {
                track.sink()(&[0.1; 160], origin.elapsed());
                crate::lock(&track.meter).last = None;
            }
            let look = || (Some("mic".to_string()), None);
            track.refresh_with(false, look);
            assert!(track.status().connected, "a wake's first check waits");
            track.refresh_with(false, look);
            assert_eq!(track.last_attempt > opened, reopened, "{source:?} {sends}");
            assert_eq!(track.status().connected, !reopened);
            assert_eq!(
                crate::lock(&track.warnings).contains(&CaptureWarning::Disconnected),
                reopened
            );
            drop(track);
            std::fs::remove_file(path).unwrap();
        }
    }

    // spec: recording R16 R17
    #[test]
    fn a_moved_default_is_disconnected_and_reopened_once_the_wait_allows() {
        let path = temp_path("moved.wav");
        let mut track = Track::new(Source::Microphone, Instant::now(), &path).unwrap();
        let changed = Arc::new(AtomicBool::new(false));
        track.changed = Some(Arc::clone(&changed));
        track.capture = Some(Capture::recording("headset"));
        track.opened = Some("headset".into());
        track.connected = true;
        let moved = || (Some("speakers".to_string()), None);
        // Windows reports the change: the look finds another default, within reopenAfterMs of the open.
        changed.store(true, Ordering::Relaxed);
        track.refresh_with(false, moved);
        assert_eq!(
            *crate::lock(&track.warnings),
            [CaptureWarning::Disconnected]
        );
        assert!(!track.connected, "on a device no longer the default");
        assert!(track.capture.is_some(), "no reopen within reopenAfterMs");
        // Once the wait allows it, the source is opened again, on the new default.
        track.last_attempt -= Duration::from_millis(config().reopen_after_ms);
        let reopened = track.last_attempt;
        changed.store(true, Ordering::Relaxed);
        track.refresh_with(false, moved);
        assert!(track.capture.is_none(), "the old stream is closed");
        assert!(track.last_attempt > reopened, "an open was tried");
        assert_eq!(
            *crate::lock(&track.warnings),
            [CaptureWarning::Disconnected],
            "told once"
        );
        drop(track);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R41 R16
    #[test]
    fn a_new_choice_moves_the_microphone_at_once_with_no_warning() {
        let path = temp_path("chosen.wav");
        let mut track = Track::new(Source::Microphone, Instant::now(), &path).unwrap();
        let changed = Arc::new(AtomicBool::new(false));
        track.changed = Some(Arc::clone(&changed));
        track.capture = Some(Capture::recording("headset"));
        track.opened = Some("headset".into());
        track.connected = true;
        let opened = track.last_attempt;
        // Within reopenAfterMs of the open and with nothing reported by Windows: the choice alone looks and moves it.
        track.refresh_with(true, || (Some("usb".to_string()), None));
        assert!(
            track.capture.is_none(),
            "the chosen microphone is opened at once"
        );
        assert!(track.last_attempt > opened, "an open was tried");
        // The user moved it, so not `disconnected`; this one does not open, which is told.
        assert_eq!(*crate::lock(&track.warnings), [CaptureWarning::Unavailable]);
        // A choice of the microphone already recording changes nothing.
        track.capture = Some(Capture::recording("usb"));
        track.opened = Some("usb".into());
        track.connected = true;
        track.refresh_with(true, || (Some("usb".to_string()), None));
        assert!(track.capture.is_some() && track.connected);
        // Paused: the choice waits for Resume, which opens the device chosen then.
        assert!(track.pause_at(Duration::from_secs(1)));
        let looks = Cell::new(0);
        track.refresh_with(true, || {
            looks.set(looks.get() + 1);
            (None, None)
        });
        assert_eq!(looks.get(), 0);
        drop(track);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R41
    #[test]
    fn the_default_stands_in_only_for_a_chosen_microphone_it_has_looked_for() {
        assert!(stands_in("usb", Some("array"), true, true));
        assert!(
            !stands_in("usb", Some("usb"), true, true),
            "on the one chosen"
        );
        assert!(
            !stands_in("usb", Some("array"), false, true),
            "recording nothing"
        );
        assert!(
            !stands_in("usb", Some("array"), true, false),
            "a choice it has not taken yet"
        );
    }

    // spec: recording R16
    #[test]
    fn a_source_that_follows_no_watch_looks_at_every_refresh() {
        let path = temp_path("unwatched.wav");
        let mut track = Track::new(Source::System, Instant::now(), &path).unwrap();
        let looks = Cell::new(0);
        let look = || {
            looks.set(looks.get() + 1);
            (None, None)
        };
        for _ in 0..3 {
            track.refresh_with(false, look);
        }
        assert_eq!(looks.get(), 3);
        drop(track);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R13 R17
    #[test]
    fn the_audio_thread_allocates_nothing_once_warmed_up() {
        // The sink a capture gets (`Track::open`), on a ring of 8 slots that nothing drains, so the full ring's path
        // runs under the count too.
        let ring = Arc::new(Ring::new(8, config().writer_slot_samples));
        let sink = {
            let ring = Arc::clone(&ring);
            move |samples: &[f32], at| ring.push(samples, at)
        };
        let mut packets = Packets::new(2, 48_000, sink);
        // 10 ms of stereo at 48 kHz, as WASAPI hands it over.
        let packet = vec![0.25_f32; 2 * 480];
        // The warm-up: the resampler keeps up to 32 samples between packets, so its buffer reaches its size at the
        // second packet.
        packets.push(&packet, Duration::ZERO);
        packets.push(&packet, Duration::from_millis(10));
        let allocated = crate::counting::allocations_during(|| {
            for i in 2..22u64 {
                packets.push(&packet, Duration::from_millis(10 * i));
            }
        });
        assert_eq!(allocated, 0, "allocations in 20 packets after the warm-up");
        assert_eq!(
            ring.take_dropped(),
            22 - 8,
            "each packet the full ring refused is counted"
        );
    }

    // spec: recording R17
    #[test]
    fn packets_the_full_ring_dropped_are_overrun() {
        let path = temp_path("overrun.wav");
        let ring = Arc::new(Ring::new(2, 160));
        ring.push(&[0.1; 160], Duration::ZERO);
        // Two slots for one packet, one free: dropped whole.
        ring.push(&[0.1; 161], Duration::from_millis(10));
        ring.push(&[0.1; 160], Duration::from_millis(10));
        ring.push(&[0.1; 160], Duration::from_millis(20));
        let warnings = Warnings::default();
        let writer = spawn_writer(
            Channel::new(&path).unwrap(),
            Arc::clone(&ring),
            Arc::default(),
            Arc::default(),
            Arc::clone(&warnings),
        )
        .unwrap();
        assert!(
            eventually(|| *crate::lock(&warnings) == [CaptureWarning::Overrun]),
            "{:?}",
            crate::lock(&warnings)
        );
        queue(&ring, &writer, Ring::finish);
        writer.join().unwrap();
        let samples = read_wav(&path).unwrap();
        assert_eq!(samples.len(), 320, "what the ring took, in its place");
        assert!(samples.iter().all(|v| (*v - 0.1).abs() < 0.001));
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R17. The audio thread only marks a discontinuity on the ring, taking no lock; the writer turns
    // the mark into `interrupted`, once.
    #[test]
    fn a_discontinuity_the_audio_thread_marks_is_interrupted() {
        let path = temp_path("interrupted.wav");
        let ring = Arc::new(Ring::new(2, 160));
        ring.interrupt();
        ring.interrupt();
        let warnings = Warnings::default();
        let writer = spawn_writer(
            Channel::new(&path).unwrap(),
            Arc::clone(&ring),
            Arc::default(),
            Arc::default(),
            Arc::clone(&warnings),
        )
        .unwrap();
        assert!(
            eventually(|| *crate::lock(&warnings) == [CaptureWarning::Interrupted]),
            "{:?}",
            crate::lock(&warnings)
        );
        assert!(!ring.take_interrupted(), "the writer took the mark");
        queue(&ring, &writer, Ring::finish);
        writer.join().unwrap();
        assert_eq!(*crate::lock(&warnings), [CaptureWarning::Interrupted]);
        std::fs::remove_file(path).unwrap();
    }

    // spec: recording R17. Stop right after the ring dropped a packet: the finish comes before the writer looked at
    // the drops again, and the recording still says audio was lost.
    #[test]
    fn a_drop_just_before_stop_is_still_overrun() {
        let path = temp_path("overrun-stop.wav");
        let ring = Arc::new(Ring::new(2, 160));
        ring.push(&[0.1; 160], Duration::ZERO);
        ring.push(&[0.1; 161], Duration::from_millis(10)); // two slots, one free: dropped
        assert!(ring.finish(), "Stop's finish takes the last slot");
        let warnings = Warnings::default();
        let writer = spawn_writer(
            Channel::new(&path).unwrap(),
            Arc::clone(&ring),
            Arc::default(),
            Arc::default(),
            Arc::clone(&warnings),
        )
        .unwrap();
        writer.join().unwrap();
        assert_eq!(*crate::lock(&warnings), [CaptureWarning::Overrun]);
        std::fs::remove_file(path).unwrap();
    }

    // spec: note R29. Only the sound missing right after a discontinuity or a dropped packet is lost: a gap with no
    // break before it is a loopback nothing played through, and a break that left no gap lost nothing.
    #[test]
    fn the_writer_notes_where_a_break_lost_sound() {
        let path = temp_path("lost.wav");
        let mut track = Track::new(Source::System, Instant::now(), &path).unwrap();
        let ms = Duration::from_millis;
        track.ring.push(&[0.1; 1600], Duration::ZERO);
        track.ring.push(&[0.1; 1600], ms(1_000)); // idle for 0.9 s
        track.ring.interrupt();
        track.ring.push(&[0.1; 1600], ms(1_100)); // nothing missing
        track.ring.interrupt();
        track.ring.push(&[0.1; 1600], ms(1_700)); // 0.5 s missing from 1.2 s
        track.ring.push(&[0.1; 1600], ms(30_000)); // idle again
        track.ring.push(&vec![0.1; 160_000], ms(40_000)); // 10 s, more than the ring holds: dropped, after idle
        track.stop_at(ms(60_000)); // idle after it
        let got: Vec<(u64, u64)> = track
            .losses(ms(60_000))
            .iter()
            .map(|loss| (loss.start_ms, loss.length_ms))
            .collect();
        assert_eq!(got, [(1_200, 500), (40_000, 10_000)]);
        std::fs::remove_file(path).unwrap();
    }

    // spec: note R29. Each packet dropped while the writer was stuck is lost where it was, and the idle between is not.
    // A discontinuity right after a Pause's or a Stop's marker lost nothing: no audio came before it.
    #[test]
    fn sound_dropped_while_the_writer_was_stuck_is_lost_where_it_was() {
        let path = temp_path("lost-stuck.wav");
        let ms = Duration::from_millis;
        let ring = Arc::new(Ring::new(3, 160));
        ring.push(&[0.1; 160], Duration::ZERO);
        ring.push(&[0.1; 160], ms(5_000)); // idle before it
        ring.push(&[0.1; 4_800], ms(10_000)); // dropped, 300 ms
        ring.interrupt();
        ring.push(&[0.1; 4_800], ms(20_000)); // dropped, and the sound since the last one with it
        ring.push(&[0.1; 4_800], ms(30_000)); // dropped, after idle
        assert!(ring.end(ms(40_000)));
        let channel = Channel::new(&path).unwrap();
        let lost = Arc::clone(&channel.lost);
        let writer = spawn_writer(
            channel,
            Arc::clone(&ring),
            Arc::default(),
            Arc::default(),
            Arc::default(),
        )
        .unwrap();
        assert!(eventually(|| !ring.queued()));
        ring.interrupt();
        ring.push(&[0.1; 160], ms(50_000));
        ring.interrupt(); // and nothing after it
        assert!(ring.end(ms(55_000)));
        queue(&ring, &writer, Ring::finish);
        writer.join().unwrap();
        let mut lost = crate::lock(&lost).clone();
        lost.sort();
        let want = [(10_000, 20_300), (30_000, 30_300), (50_010, 55_000)];
        assert_eq!(lost, want.map(|(from, to)| (ms(from), ms(to))));
        std::fs::remove_file(path).unwrap();
    }

    // spec: note R29. What a closing device drops after the click on Pause is not lost; what drops after Resume is, even
    // when the writer has not come to the Pause yet.
    #[test]
    fn sound_dropped_in_a_pause_is_not_lost_and_after_it_is() {
        let path = temp_path("lost-pause.wav");
        let ms = Duration::from_millis;
        let origin = Instant::now() - ms(25_000);
        let mut track = Track::new(Source::System, origin, &path).unwrap();
        track.ring.push(&[0.1; 1600], Duration::ZERO);
        // 10 s, more than the ring holds: dropped.
        track.ring.push(&vec![0.1; 160_000], ms(10_100));
        track.ring.push(&vec![0.1; 160_000], ms(30_000));
        assert!(track.pause_at(ms(10_000)));
        assert!(track.resume_on(None)); // at 25 s
        track.away = None; // as if a device had opened
        track.stop_at(ms(60_000));
        let losses = track.losses(ms(60_000));
        let got: Vec<_> = losses.iter().map(|l| (l.start_ms, l.length_ms)).collect();
        assert_eq!(got, [(30_000, 10_000)]);
        std::fs::remove_file(path).unwrap();
    }

    // spec: note R29. A source whose device is gone lost sound from its last packet, the microphone, until a device
    // opens again or the recording ends; a Pause meanwhile ends the place, and is none itself.
    #[test]
    fn a_source_without_its_device_lost_sound_until_the_pause_or_the_stop() {
        let path = temp_path("away.wav");
        let ms = Duration::from_millis;
        let origin = Instant::now() - ms(20_000);
        let mut track = Track::new(Source::Microphone, origin, &path).unwrap();
        track.capture = Some(Capture::recording("headset"));
        track.opened = Some("headset".into());
        track.connected = true;
        track.last_attempt = origin;
        track.arrived.store(12_000, Ordering::Relaxed);
        track.refresh_with(false, || (Some("speakers".to_string()), None));
        assert_eq!(track.away, Some(ms(12_000)));
        assert!(track.pause_at(ms(21_000)));
        track.stop_at(ms(40_000));
        let lost = |end| -> Vec<(u64, u64)> {
            let losses = track.losses(end);
            losses.iter().map(|l| (l.start_ms, l.length_ms)).collect()
        };
        assert_eq!(lost(ms(40_000)), [(12_000, 9_000)]);
        assert_eq!(lost(ms(13_000)), [(12_000, 1_000)], "cut at the call's end");
        std::fs::remove_file(path).unwrap();
    }

    // spec: note R29. A device that failed too shortly before a Pause or a Stop to be opened again.
    #[test]
    fn a_device_that_failed_just_before_the_end_lost_sound_until_it() {
        let ms = Duration::from_millis;
        for pause in [true, false] {
            let path = temp_path("failed-end.wav");
            let origin = Instant::now() - ms(20_000);
            let mut track = Track::new(Source::Microphone, origin, &path).unwrap();
            track.capture = Some(Capture::recording("headset"));
            track.opened = Some("headset".into());
            track.connected = true;
            track.arrived.store(18_000, Ordering::Relaxed);
            track.overdue = 2;
            if pause {
                track.pause_at(ms(19_000));
            }
            track.stop_at(ms(19_000));
            let losses = track.losses(ms(19_000));
            let got: Vec<_> = losses.iter().map(|l| (l.start_ms, l.length_ms)).collect();
            assert_eq!(got, [(18_000, 1_000)], "pause {pause}");
            std::fs::remove_file(path).unwrap();
        }
    }

    // spec: note R29. A microphone opened again by a Resume that then sends nothing lost sound since the Resume, not
    // since its last packet before the Pause.
    #[test]
    fn a_microphone_silent_since_a_resume_did_not_lose_the_pause() {
        let path = temp_path("resumed.wav");
        let ms = Duration::from_millis;
        let origin = Instant::now() - ms(20_000);
        let mut track = Track::new(Source::Microphone, origin, &path).unwrap();
        track.arrived.store(2_000, Ordering::Relaxed);
        track.capture = Some(Capture::recording("headset"));
        track.opened = Some("headset".into());
        track.opened_at = ms(15_000);
        track.connected = true;
        track.last_attempt = origin;
        track.refresh_with(false, || (Some("speakers".to_string()), None));
        assert_eq!(track.away, Some(ms(15_000)));
        drop(track);
        std::fs::remove_file(path).unwrap();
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
            stand_in: None,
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
        #[cfg(windows)]
        let device = crate::current_device(Source::System).expect("a playback device");
        #[cfg(target_os = "linux")]
        let device = {
            use cpal::traits::HostTrait;
            cpal::host_from_id(cpal::HostId::PulseAudio)
                .unwrap()
                .default_output_device()
                .expect("a playback device")
        };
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
