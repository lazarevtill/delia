// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/speech/audio.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
// Ported from Coucou windows/src-tauri/src/speech/source.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! An open device: its stream on its own thread, 16 kHz mono handed to a sink from the audio thread, the problems
//! it reports as warnings (R17), and the levels of what it hears.

use crate::device::{device_id, device_name};
use crate::{Resampler, Source, config, lock};
use cpal::traits::{DeviceTrait, StreamTrait};
use cpal::{FromSample, SampleFormat, SizedSample};
use delia_core::note::CaptureWarning;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, mpsc};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

/// A source's warnings, shared by its captures, its queue and its writer.
pub(crate) type Warnings = Arc<Mutex<Vec<CaptureWarning>>>;

/// R17: a warning is kept once, and at most `max` per source.
pub(crate) fn warn(warnings: &mut Vec<CaptureWarning>, warning: CaptureWarning, max: usize) {
    if !warnings.contains(&warning) && warnings.len() < max {
        warnings.push(warning);
    }
}

/// R17: a WASAPI discontinuity (cpal's `Xrun`) is `interrupted`, and the stream keeps delivering. Any other stream
/// error is `disconnected` and ends the stream, which R16 then reopens; the error is returned. `delivered` says
/// whether the stream has handed over a packet yet.
fn stream_problem(
    warnings: &mut Vec<CaptureWarning>,
    error: &cpal::Error,
    delivered: bool,
    max: usize,
) -> Option<String> {
    if error.kind() == cpal::ErrorKind::Xrun {
        // WASAPI flags the first packet after a start, which cpal reports before handing it over: nothing came
        // before it, so nothing is missing. Later, WASAPI goes on after a discontinuity, and reopening would only
        // make another gap.
        if delivered {
            warn(warnings, CaptureWarning::Interrupted, max);
        }
        None
    } else {
        warn(warnings, CaptureWarning::Disconnected, max);
        Some(error.to_string())
    }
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
    stop: Option<mpsc::Sender<()>>,
    thread: Option<JoinHandle<()>>,
    /// The error that ended the stream.
    error: Arc<Mutex<Option<String>>>,
    /// The endpoint id and name of the device.
    pub id: Option<String>,
    pub name: String,
}

impl Capture {
    /// Opens `device` for `source` and calls `sink` from the audio thread with 16 kHz mono samples and the time of
    /// their capture since `origin`. The stream lives on its own thread, so a driver that never answers costs only
    /// that thread: after `deviceAnswerMs` the open fails and the thread is left behind.
    pub fn start(
        source: Source,
        device: cpal::Device,
        origin: Instant,
        warnings: Warnings,
        sink: impl FnMut(&[f32], Duration) + Send + 'static,
    ) -> Result<Capture, String> {
        let (id, name) = (device_id(&device), device_name(&device));
        let error = Arc::new(Mutex::new(None));
        let stream_error = error.clone();
        let (ready_tx, ready_rx) = mpsc::channel::<Result<(), String>>();
        let (stop_tx, stop_rx) = mpsc::channel::<()>();
        let thread = std::thread::Builder::new()
            .name("delia-audio".into())
            .spawn(move || {
                let stream =
                    match build_stream(source, &device, origin, warnings, stream_error, sink) {
                        Ok(stream) => stream,
                        Err(e) => {
                            let _ = ready_tx.send(Err(e));
                            return;
                        }
                    };
                if let Err(e) = stream.play() {
                    let _ = ready_tx.send(Err(e.to_string()));
                    return;
                }
                let _ = ready_tx.send(Ok(()));
                let _ = stop_rx.recv();
                drop(stream);
            })
            .map_err(|e| e.to_string())?;
        let answer = config().device_answer_ms;
        match ready_rx.recv_timeout(Duration::from_millis(answer)) {
            Ok(Ok(())) => Ok(Capture {
                stop: Some(stop_tx),
                thread: Some(thread),
                error,
                id,
                name,
            }),
            Ok(Err(e)) => Err(e),
            Err(_) => Err(format!("the audio device did not answer in {answer} ms")),
        }
    }

    pub fn error(&self) -> Option<String> {
        lock(&self.error).clone()
    }

    pub fn stop(&mut self) {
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

fn build_stream(
    source: Source,
    device: &cpal::Device,
    origin: Instant,
    warnings: Warnings,
    error: Arc<Mutex<Option<String>>>,
    mut sink: impl FnMut(&[f32], Duration) + Send + 'static,
) -> Result<cpal::Stream, String> {
    let supported = match source {
        Source::Microphone => device.default_input_config(),
        // A playback device opened as an input is its loopback, in the playback format.
        Source::System => device.default_output_config(),
    }
    .map_err(|e| e.to_string())?;
    let channels = supported.channels().max(1) as usize;
    let format = supported.sample_format();
    let mut resampler = Resampler::new(supported.sample_rate());
    let config: cpal::StreamConfig = supported.into();
    let max = crate::config().max_warnings_per_source;
    let delivered = Arc::new(AtomicBool::new(false));
    let packet = Arc::clone(&delivered);
    // No file I/O on the audio thread: problems become warnings, and samples only go to the sink.
    let on_error = move |e: cpal::Error| {
        let delivered = delivered.load(Ordering::Relaxed);
        if let Some(message) = stream_problem(&mut lock(&warnings), &e, delivered, max) {
            lock(&error).get_or_insert(message);
        }
    };
    let (mut mono, mut out) = (Vec::new(), Vec::new());
    let push = move |data: &[f32], info: &cpal::InputCallbackInfo| {
        packet.store(true, Ordering::Relaxed);
        let stamp = info.timestamp();
        let at = origin
            .elapsed()
            .saturating_sub(stamp.callback.duration_since(stamp.capture));
        mono.clear();
        mono.extend(
            data.chunks_exact(channels)
                .map(|frame| frame.iter().sum::<f32>() / channels as f32),
        );
        out.clear();
        resampler.process(&mono, &mut out);
        if !out.is_empty() {
            sink(&out, at);
        }
    };
    match format {
        SampleFormat::F32 => stream::<f32>(device, config, push, on_error),
        SampleFormat::I16 => stream::<i16>(device, config, push, on_error),
        SampleFormat::I24 => stream::<cpal::I24>(device, config, push, on_error),
        SampleFormat::I32 => stream::<i32>(device, config, push, on_error),
        SampleFormat::U16 => stream::<u16>(device, config, push, on_error),
        other => return Err(format!("unsupported sample format {other}")),
    }
    .map_err(|e| e.to_string())
}

/// An input stream that hands `push` its samples as f32, whatever the device's format.
fn stream<T>(
    device: &cpal::Device,
    config: cpal::StreamConfig,
    mut push: impl FnMut(&[f32], &cpal::InputCallbackInfo) + Send + 'static,
    on_error: impl FnMut(cpal::Error) + Send + 'static,
) -> Result<cpal::Stream, cpal::Error>
where
    T: SizedSample,
    f32: FromSample<T>,
{
    let mut converted = Vec::new();
    device.build_input_stream::<T, _, _>(
        config,
        move |data: &[T], info| {
            converted.clear();
            converted.extend(data.iter().map(|s| s.to_sample::<f32>()));
            push(&converted, info);
        },
        on_error,
        None,
    )
}

#[cfg(test)]
mod tests {
    use super::{levels, stream_problem, warn};
    use crate::config;
    use cpal::ErrorKind;
    use delia_core::note::CaptureWarning::{
        Disconnected, Interrupted, Overrun, Unavailable, WriteFailed,
    };

    // spec: recording R17
    #[test]
    fn capture_problems_become_warnings_once_and_capped() {
        let max = config().max_warnings_per_source;
        let mut warnings = Vec::new();
        let xrun = ErrorKind::Xrun.into();
        // The discontinuity WASAPI flags on a stream's first packet loses nothing.
        assert_eq!(stream_problem(&mut warnings, &xrun, false, max), None);
        assert!(warnings.is_empty());
        // A discontinuity does not end a working stream.
        assert_eq!(stream_problem(&mut warnings, &xrun, true, max), None);
        assert_eq!(stream_problem(&mut warnings, &xrun, true, max), None);
        assert_eq!(warnings, [Interrupted]);
        let gone = cpal::Error::with_message(ErrorKind::DeviceNotAvailable, "unplugged");
        assert_eq!(
            stream_problem(&mut warnings, &gone, true, max),
            Some("unplugged".to_string())
        );
        let rerouted = ErrorKind::StreamInvalidated.into();
        assert!(stream_problem(&mut warnings, &rerouted, false, max).is_some());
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

    #[test]
    fn levels_distinguish_silence_speech_and_clipping() {
        assert_eq!(levels(&[]), (0.0, 0.0));
        assert_eq!(levels(&[0.0; 16]), (0.0, 0.0));
        assert_eq!(levels(&[-0.5, 0.5]), (0.5, 0.5));
        assert_eq!(levels(&[-1.2, 1.2]), (1.0, 1.0));
    }
}
