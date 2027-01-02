// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/speech/audio.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
// Ported from Coucou windows/src-tauri/src/speech/source.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! An open device: its stream on its own thread, 16 kHz mono handed to a sink from the audio thread, the problems
//! it reports as warnings (R17), and the levels of what it hears.

use crate::device::{device_id, device_name};
use crate::{Resampler, Source, config, lock};
#[cfg(windows)]
use cpal::SampleFormat;
#[cfg(windows)]
use cpal::traits::{DeviceTrait, StreamTrait};
#[cfg(any(windows, test))]
use cpal::{FromSample, SizedSample};
use delia_core::clock::Instant;
use delia_core::note::CaptureWarning;
#[cfg(windows)]
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, mpsc};
use std::thread::JoinHandle;
use std::time::Duration;

/// A source's warnings, shared by its captures, its queue and its writer.
pub(crate) type Warnings = Arc<Mutex<Vec<CaptureWarning>>>;

/// R17: a warning is kept once, and at most `max` per source.
pub(crate) fn warn(warnings: &mut Vec<CaptureWarning>, warning: CaptureWarning, max: usize) {
    if !warnings.contains(&warning) && warnings.len() < max {
        warnings.push(warning);
    }
}

/// R17: a WASAPI discontinuity (cpal's `Xrun`) is `interrupted`, and the stream keeps delivering. Before the
/// stream's first packet it is nothing, and on the computer's sound after `loopbackIdleMs` with no packet the
/// loopback was idle — WASAPI loopback delivers no packet while nothing plays — so nothing is missing either.
/// Any other stream error is `disconnected` and ends the stream, which R16 then reopens.
/// `quiet` is how long before the error the stream's last packet came, or `None` before the first packet.
#[cfg(any(windows, test))]
fn stream_problem(error: &cpal::Error, source: Source, quiet: Option<Duration>) -> Problem {
    if error.kind() == cpal::ErrorKind::Xrun {
        let idle = cfg!(windows)
            && source == Source::System
            && quiet.is_some_and(|gap| gap >= Duration::from_millis(config().loopback_idle_ms));
        if quiet.is_some() && !idle {
            Problem::Interrupted
        } else {
            Problem::Nothing
        }
    } else {
        Problem::Ended(error.to_string())
    }
}

/// What a stream error is (R17).
#[derive(Debug, PartialEq)]
#[cfg(any(windows, test))]
enum Problem {
    /// Nothing is missing.
    Nothing,
    /// `interrupted`: a discontinuity, and the stream keeps delivering.
    Interrupted,
    /// `disconnected`, with the error's words: the stream ended, and R16 reopens it.
    Ended(String),
}

/// Nanoseconds on the timeline's `origin` clock, which `Instant` shares.
#[cfg(windows)]
fn on_clock(origin: Instant) -> u64 {
    origin.elapsed().as_nanos() as u64
}

/// R17: how long before now the stream's last packet came, or `None` before the first packet.
#[cfg(windows)]
fn quiet_since(last_packet: &AtomicU64, origin: Instant) -> Option<Duration> {
    let last = last_packet.load(Ordering::Relaxed);
    (last != 0).then(|| Duration::from_nanos(on_clock(origin).saturating_sub(last)))
}

/// The RMS and the peak of some samples, each from 0 to 1.
pub(crate) fn levels(samples: &[f32]) -> (f32, f32) {
    if samples.is_empty() {
        return (0.0, 0.0);
    }
    let peak = samples.iter().fold(0.0_f32, |max, s| max.max(s.abs()));
    let rms = (samples.iter().map(|s| s * s).sum::<f32>() / samples.len() as f32).sqrt();
    (rms.clamp(0.0, 1.0), peak.clamp(0.0, 1.0))
}

/// An open input. Dropping it, or `stop`, closes the device.
pub(crate) struct Capture {
    #[cfg(windows)]
    stop: Option<mpsc::Sender<()>>,
    #[cfg(target_os = "linux")]
    stop: Option<std::os::unix::net::UnixStream>,
    #[cfg(target_os = "linux")]
    cutoff: Arc<std::sync::OnceLock<Duration>>,
    thread: Option<JoinHandle<()>>,
    /// The error that ended the stream.
    error: Arc<Mutex<Option<OpenError>>>,
    /// The endpoint id and name of the device.
    pub id: Option<String>,
    pub name: String,
}

impl Capture {
    /// Opens `device` for `source` and calls `sink` from the audio thread with 16 kHz mono samples and the time of
    /// their capture since `origin`, and `interrupted` there at a discontinuity (R17). The stream lives on its own
    /// thread, so a driver that never answers costs only that thread: after `deviceAnswerMs` the open fails and the
    /// thread is left behind.
    pub fn start(
        source: Source,
        device: cpal::Device,
        origin: Instant,
        warnings: Warnings,
        sink: impl FnMut(&[f32], Duration) + Send + 'static,
        interrupted: impl Fn() + Send + 'static,
    ) -> Result<Capture, OpenError> {
        let (id, name) = (device_id(&device), device_name(&device));
        let error = Arc::new(Mutex::new(None));
        let stream_error = error.clone();
        let (ready_tx, ready_rx) = mpsc::channel::<Result<(), OpenError>>();
        #[cfg(windows)]
        let (stop_tx, stop_rx) = mpsc::channel::<()>();
        #[cfg(target_os = "linux")]
        let (stop_tx, stop_rx) =
            std::os::unix::net::UnixStream::pair().map_err(|e| OpenError::Device(e.to_string()))?;
        #[cfg(target_os = "linux")]
        let cutoff = Arc::new(std::sync::OnceLock::new());
        #[cfg(target_os = "linux")]
        let end = cutoff.clone();
        let thread = std::thread::Builder::new()
            .name("delia-audio".into())
            .spawn(move || {
                #[cfg(target_os = "linux")]
                {
                    let mut opening = Some(ready_tx);
                    let opened = || opening.take().is_some_and(|tx| tx.send(Ok(())).is_ok());
                    if let Err(e) = crate::linux::record::run(
                        source,
                        device,
                        origin,
                        (stop_rx, end),
                        opened,
                        sink,
                        interrupted,
                    ) {
                        if let Some(tx) = opening {
                            let _ = tx.send(Err(e));
                        } else {
                            warn(
                                &mut lock(&warnings),
                                CaptureWarning::Disconnected,
                                config().max_warnings_per_source,
                            );
                            *lock(&stream_error) = Some(e);
                        }
                    }
                }
                #[cfg(windows)]
                {
                    let stream = match build_stream(
                        source,
                        &device,
                        origin,
                        warnings,
                        stream_error,
                        sink,
                        interrupted,
                    ) {
                        Ok(stream) => stream,
                        Err(e) => {
                            let _ = ready_tx.send(Err(e));
                            return;
                        }
                    };
                    if let Err(e) = stream.play() {
                        let _ = ready_tx.send(Err(OpenError::Device(e.to_string())));
                        return;
                    }
                    let _ = ready_tx.send(Ok(()));
                    let _ = stop_rx.recv();
                    drop(stream);
                }
            })
            .map_err(|e| OpenError::Device(e.to_string()))?;
        let answer = config().device_answer_ms;
        match ready_rx.recv_timeout(Duration::from_millis(answer)) {
            Ok(Ok(())) => Ok(Capture {
                stop: Some(stop_tx),
                #[cfg(target_os = "linux")]
                cutoff,
                thread: Some(thread),
                error,
                id,
                name,
            }),
            Ok(Err(e)) => Err(e),
            Err(_) => Err(OpenError::NoAnswer(answer)),
        }
    }

    pub fn error(&self) -> Option<OpenError> {
        lock(&self.error).clone()
    }

    /// A capture recording on the device of endpoint `id`, with no stream or thread behind it, for a test.
    #[cfg(test)]
    pub(crate) fn recording(id: &str) -> Capture {
        Capture {
            stop: None,
            #[cfg(target_os = "linux")]
            cutoff: Arc::default(),
            thread: None,
            error: Arc::default(),
            id: Some(id.into()),
            name: id.into(),
        }
    }

    /// A pause or stop has a shared cutoff taken before either track closes.
    /// A device change or a probe ending has no such cutoff.
    #[cfg(target_os = "linux")]
    pub fn set_cutoff(&self, at: Duration) {
        let _ = self.cutoff.set(at);
    }

    pub fn stop(&mut self) {
        // Closing the write side wakes a sleeping PulseAudio loop, including during setup.
        #[cfg(target_os = "linux")]
        drop(self.stop.take());
        #[cfg(windows)]
        if let Some(stop) = self.stop.take() {
            let _ = stop.send(());
        }
        if let Some(thread) = self.thread.take() {
            let _ = thread.join();
        }
    }
}

impl Drop for Capture {
    fn drop(&mut self) {
        self.stop();
    }
}

/// Why a device did not open. The app words it in the user's language; the log holds its code.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum OpenError {
    #[cfg(target_os = "linux")]
    AccessDenied,
    #[cfg(target_os = "linux")]
    Server,
    /// No device of the kind is connected.
    NoDevice,
    /// The driver did not answer within `deviceAnswerMs`, in milliseconds.
    NoAnswer(u64),
    /// The device's sample format is not one Delia reads.
    Format(String),
    /// What the device or Windows said, as it said it.
    Device(String),
}

impl OpenError {
    /// What the log holds of it: a code, never the device's or Windows' own words.
    pub fn code(&self) -> &'static str {
        match self {
            OpenError::NoDevice => "no-device",
            #[cfg(target_os = "linux")]
            OpenError::AccessDenied => "access-denied",
            #[cfg(target_os = "linux")]
            OpenError::Server => "audio-server",
            OpenError::NoAnswer(_) => "no-answer",
            OpenError::Format(_) => "format",
            OpenError::Device(_) => "device",
        }
    }
}

impl std::fmt::Display for OpenError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            OpenError::NoDevice => f.write_str("no device is connected"),
            #[cfg(target_os = "linux")]
            OpenError::AccessDenied => f.write_str("access denied"),
            #[cfg(target_os = "linux")]
            OpenError::Server => f.write_str("audio server unavailable"),
            OpenError::NoAnswer(ms) => write!(f, "the audio device did not answer in {ms} ms"),
            OpenError::Format(format) => write!(f, "unsupported sample format {format}"),
            OpenError::Device(text) => f.write_str(text),
        }
    }
}

#[cfg(windows)]
fn build_stream(
    source: Source,
    device: &cpal::Device,
    origin: Instant,
    warnings: Warnings,
    error: Arc<Mutex<Option<OpenError>>>,
    sink: impl FnMut(&[f32], Duration) + Send + 'static,
    interrupted: impl Fn() + Send + 'static,
) -> Result<cpal::Stream, OpenError> {
    let supported = match source {
        Source::Microphone => device.default_input_config(),
        // A playback device opened as an input is its loopback, in the playback format.
        Source::System => device.default_output_config(),
    }
    .map_err(|e| OpenError::Device(e.to_string()))?;
    let format = supported.sample_format();
    let packets = Packets::new(supported.channels(), supported.sample_rate(), sink);
    let config: cpal::StreamConfig = supported.into();
    let max = crate::config().max_warnings_per_source;
    let max_latency = Duration::from_millis(crate::config().max_capture_latency_ms);
    // Nanoseconds on the `origin` clock of the last packet the stream handed over; 0 before the first.
    let last_packet = Arc::new(AtomicU64::new(0));
    let packet_time = Arc::clone(&last_packet);
    // No file I/O on the audio thread: problems become warnings, and samples only go to the sink. cpal tells of a
    // discontinuity on the audio thread itself, which takes no lock: `interrupted` marks it for the writer (R17).
    let on_error =
        move |e: cpal::Error| match stream_problem(&e, source, quiet_since(&last_packet, origin)) {
            Problem::Nothing => {}
            Problem::Interrupted => interrupted(),
            Problem::Ended(message) => {
                warn(&mut lock(&warnings), CaptureWarning::Disconnected, max);
                lock(&error).get_or_insert(OpenError::Device(message));
            }
        };
    let stamp = move |info: &cpal::InputCallbackInfo| {
        packet_time.store(on_clock(origin), Ordering::Relaxed);
        let stamp = info.timestamp();
        packet_at(
            origin.elapsed(),
            stamp.callback.duration_since(stamp.capture),
            max_latency,
        )
    };
    match format {
        SampleFormat::F32 => stream::<f32, _>(device, config, packets, stamp, on_error),
        SampleFormat::I16 => stream::<i16, _>(device, config, packets, stamp, on_error),
        SampleFormat::I24 => stream::<cpal::I24, _>(device, config, packets, stamp, on_error),
        SampleFormat::I32 => stream::<i32, _>(device, config, packets, stamp, on_error),
        SampleFormat::U16 => stream::<u16, _>(device, config, packets, stamp, on_error),
        other => return Err(OpenError::Format(other.to_string())),
    }
    .map_err(|e| OpenError::Device(e.to_string()))
}

/// What the audio thread does with each packet: f32, then mono, then 16 kHz, then the sink. Its buffers grow to the
/// packet size in the first callbacks and are reused after, so a packet allocates nothing and takes no lock, as long
/// as the sink does neither (R13, R17).
pub(crate) struct Packets<S> {
    channels: usize,
    resampler: Resampler,
    converted: Vec<f32>,
    mono: Vec<f32>,
    out: Vec<f32>,
    sink: S,
}

impl<S: FnMut(&[f32], Duration)> Packets<S> {
    pub(crate) fn new(channels: u16, rate: u32, sink: S) -> Packets<S> {
        Packets {
            channels: channels.max(1) as usize,
            resampler: Resampler::new(rate),
            converted: Vec::new(),
            mono: Vec::new(),
            out: Vec::new(),
            sink,
        }
    }

    /// One packet of interleaved samples, captured at `at` on the timeline.
    #[cfg(any(windows, test))]
    pub(crate) fn push<T: SizedSample>(&mut self, data: &[T], at: Duration)
    where
        f32: FromSample<T>,
    {
        self.converted.clear();
        self.converted
            .extend(data.iter().map(|s| s.to_sample::<f32>()));
        self.deliver(at);
    }

    #[cfg(target_os = "linux")]
    pub(crate) fn floats(&mut self, bytes: &[u8], at: Duration) {
        self.converted.clear();
        self.converted.extend(
            bytes
                .as_chunks::<4>()
                .0
                .iter()
                .copied()
                .map(f32::from_le_bytes),
        );
        self.deliver(at);
    }

    fn deliver(&mut self, at: Duration) {
        let channels = self.channels;
        self.mono.clear();
        self.mono.extend(
            self.converted
                .chunks_exact(channels)
                .map(|frame| frame.iter().sum::<f32>() / channels as f32),
        );
        self.out.clear();
        self.resampler.process(&self.mono, &mut self.out);
        if !self.out.is_empty() {
            (self.sink)(&self.out, at);
        }
    }
}

/// R13: where a packet lands on the timeline: now, less how long ago the device captured it. A latency beyond
/// `maxCaptureLatencyMs` is a driver's bad timestamp, not a real delay, and the packet lands now: taken at its word,
/// it would put every packet at the start of the call, where it is dropped as early.
#[cfg(any(windows, test))]
fn packet_at(elapsed: Duration, latency: Duration, max_latency: Duration) -> Duration {
    if latency > max_latency {
        elapsed
    } else {
        elapsed.saturating_sub(latency)
    }
}

/// An input stream that hands each packet, whatever the device's format, to `packets` with the time `stamp` gives it.
#[cfg(windows)]
fn stream<T, S>(
    device: &cpal::Device,
    config: cpal::StreamConfig,
    mut packets: Packets<S>,
    mut stamp: impl FnMut(&cpal::InputCallbackInfo) -> Duration + Send + 'static,
    on_error: impl FnMut(cpal::Error) + Send + 'static,
) -> Result<cpal::Stream, cpal::Error>
where
    T: SizedSample,
    f32: FromSample<T>,
    S: FnMut(&[f32], Duration) + Send + 'static,
{
    device.build_input_stream::<T, _, _>(
        config,
        move |data: &[T], info| {
            let at = stamp(info);
            packets.push(data, at);
        },
        on_error,
        None,
    )
}

#[cfg(test)]
mod tests {
    // spec: recording R15 R16. Setup uses the same localised reason if the server
    // stops answering just after opening as it does when the open itself fails.
    #[cfg(target_os = "linux")]
    #[test]
    fn a_probe_keeps_the_error_category_after_open() {
        let capture = super::Capture::recording("input");
        *super::lock(&capture.error) = Some(super::OpenError::Server);
        assert_eq!(capture.error(), Some(super::OpenError::Server));
    }

    // spec: recording R13
    #[test]
    fn a_driver_timestamp_far_in_the_past_lands_the_packet_now() {
        let max = Duration::from_millis(1000);
        let now = Duration::from_secs(60);
        assert_eq!(
            super::packet_at(now, Duration::from_millis(30), max),
            now - Duration::from_millis(30)
        );
        assert_eq!(
            super::packet_at(now, Duration::from_secs(3_600_000), max),
            now,
            "a capture time of zero on the performance counter"
        );
    }

    use super::{Problem, levels, stream_problem, warn};
    use crate::Source::{Microphone, System};
    use crate::config;
    use cpal::ErrorKind;
    use delia_core::note::CaptureWarning::{
        Disconnected, Interrupted, Overrun, Unavailable, WriteFailed,
    };
    use std::time::Duration;

    // spec: recording R17
    #[test]
    fn capture_problems_become_warnings_once_and_capped() {
        let max = config().max_warnings_per_source;
        let xrun = ErrorKind::Xrun.into();
        let flowing = Some(Duration::from_millis(10));
        // A discontinuity does not end a working stream.
        assert_eq!(
            stream_problem(&xrun, Microphone, flowing),
            Problem::Interrupted
        );
        let gone = cpal::Error::with_message(ErrorKind::DeviceNotAvailable, "unplugged");
        assert_eq!(
            stream_problem(&gone, Microphone, flowing),
            Problem::Ended("unplugged".to_string())
        );
        let rerouted = ErrorKind::StreamInvalidated.into();
        assert!(matches!(
            stream_problem(&rerouted, System, None),
            Problem::Ended(_)
        ));
        let mut warnings = Vec::new();
        warn(&mut warnings, Interrupted, max);
        warn(&mut warnings, Interrupted, max);
        warn(&mut warnings, Disconnected, max);
        assert_eq!(warnings, [Interrupted, Disconnected]);
        // 40 problems of every kind: each kind is kept once.
        let every = [Interrupted, Disconnected, Unavailable, Overrun, WriteFailed];
        for i in 0..40 {
            warn(&mut warnings, every[i % every.len()], max);
        }
        assert_eq!(warnings, every);
        // The cap holds whatever comes in; with five kinds, it bites only below five.
        let mut capped = Vec::new();
        for i in 0..40 {
            warn(&mut capped, every[i % every.len()], 2);
        }
        assert_eq!(capped, [Interrupted, Disconnected]);
    }

    // spec: recording R17
    #[cfg(windows)]
    #[test]
    fn a_discontinuity_after_no_packets_loses_nothing() {
        let idle = Duration::from_millis(config().loopback_idle_ms);
        let xrun: cpal::Error = ErrorKind::Xrun.into();
        let warned = |source, quiet| match stream_problem(&xrun, source, quiet) {
            Problem::Interrupted => true,
            Problem::Nothing => false,
            Problem::Ended(_) => panic!("a discontinuity never ends the stream"),
        };
        // Before a stream's first packet, on either source.
        assert!(!warned(Microphone, None));
        assert!(!warned(System, None));
        // A loopback that sent nothing for `loopbackIdleMs` or more was idle, not interrupted: 1.2 s of nothing
        // playing, as measured, or exactly the idle time.
        assert!(!warned(System, Some(Duration::from_millis(1200))));
        assert!(!warned(System, Some(idle)));
        // While packets flow, every 10 ms or a little late, a discontinuity is lost audio.
        assert!(warned(System, Some(Duration::from_millis(10))));
        assert!(warned(System, Some(idle - Duration::from_millis(1))));
        // A microphone never goes idle: a gap before a discontinuity is lost audio too.
        assert!(warned(Microphone, Some(Duration::from_millis(1200))));
    }

    #[test]
    fn levels_distinguish_silence_speech_and_clipping() {
        assert_eq!(levels(&[]), (0.0, 0.0));
        assert_eq!(levels(&[0.0; 16]), (0.0, 0.0));
        assert_eq!(levels(&[-0.5, 0.5]), (0.5, 0.5));
        assert_eq!(levels(&[-1.2, 1.2]), (1.0, 1.0));
    }
}
