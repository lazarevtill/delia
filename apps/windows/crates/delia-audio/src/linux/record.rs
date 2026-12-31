//! Native PulseAudio recording. A device thread sleeps until the server or the stop socket wakes it.
// Spec: docs/specs/recording.md R13 R15 R16 R17 R41

use crate::capture::{OpenError, Packets};
use crate::{Source, config};
use cpal::traits::DeviceTrait;
use delia_core::clock::Instant;
use libpulse_binding as pulse;
use pulse::context::{Context, FlagSet as ContextFlags, State as ContextState};
use pulse::def::BufferAttr;
use pulse::mainloop::api::Mainloop as _;
use pulse::mainloop::events::io::FlagSet as IoFlags;
use pulse::mainloop::standard::{IterateResult, Mainloop};
use pulse::operation::State as OperationState;
use pulse::sample::{Format, Spec};
use pulse::stream::{FlagSet, PeekResult, State, Stream};
use pulse::time::MonotonicTs;
use std::cell::Cell;
use std::os::fd::AsRawFd;
use std::os::unix::net::UnixStream;
use std::rc::Rc;
use std::time::Duration;

fn cause(error: pulse::error::PAErr) -> OpenError {
    use pulse::error::Code;
    // Context::errno carries a positive code. The binding's Code conversion is negative.
    match error.0.unsigned_abs() {
        n if n == Code::Access as u32 || n == Code::AuthKey as u32 => OpenError::AccessDenied,
        n if n == Code::NoEntity as u32 => OpenError::NoDevice,
        _ => OpenError::Server,
    }
}

// spec: recording R15 R16. A permission failure is different from a source that went away.
#[test]
fn opening_reports_the_category_without_server_or_device_details() {
    use pulse::error::Code;
    assert_eq!(cause(Code::Access.into()).code(), "access-denied");
    assert_eq!(cause(Code::NoEntity.into()).code(), "no-device");
    assert_eq!(cause(Code::ConnectionRefused.into()).code(), "audio-server");
}

/// The microphone or monitor chosen at open. A default change is handled by the track,
/// never by moving this stream to an endpoint the track did not choose.
pub(crate) fn run(
    source: Source,
    device: cpal::Device,
    origin: Instant,
    stop: UnixStream,
    mut opened: impl FnMut() -> bool,
    sink: impl FnMut(&[f32], Duration),
    interrupted: impl Fn(),
) -> Result<(), OpenError> {
    let id = device.id().map_err(|_| OpenError::NoDevice)?;
    let native = device
        .default_input_config()
        .map_err(|_| OpenError::Server)?;
    let spec = Spec {
        format: Format::F32le,
        channels: native
            .channels()
            .try_into()
            .map_err(|_| OpenError::Server)?,
        rate: native.sample_rate(),
    };
    if !spec.is_valid() {
        return Err(OpenError::Server);
    }
    let mut packets = Packets::new(native.channels(), spec.rate, sink);
    drop(device);
    let app = super::server::display_name().map_err(|_| OpenError::Server)?;
    let mut mainloop = Mainloop::new().ok_or(OpenError::Server)?;
    let stopped = Rc::new(Cell::new(false));
    let stopping = Rc::clone(&stopped);
    let wake = mainloop
        .new_io_event(
            stop.as_raw_fd(),
            IoFlags::HANGUP | IoFlags::INPUT | IoFlags::ERROR,
            Box::new(move |_, _, _| stopping.set(true)),
        )
        .ok_or(OpenError::Server)?;
    let mut context = Context::new(&mainloop, &app).ok_or(OpenError::Server)?;
    context
        .connect(None, ContextFlags::NOAUTOSPAWN, None)
        .map_err(|_| cause(context.errno()))?;
    let mut stream: Option<Stream> = None;
    let mut ready = false;
    let mut timeline = Timeline {
        origin,
        source,
        bytes_per_second: spec.bytes_per_second() as f64,
        next: None,
    };
    while !stopped.get() {
        match context.get_state() {
            ContextState::Failed | ContextState::Terminated => return Err(cause(context.errno())),
            ContextState::Ready if stream.is_none() => {
                // The default map covers only a few layouts. Keep all native channels by index,
                // including surround monitors, before the shared mono conversion.
                let mut map = pulse::channelmap::Map::default();
                map.init_extend(spec.channels, Default::default());
                let mut input = Stream::new(&mut context, &app, &spec, Some(&map))
                    .ok_or_else(|| cause(context.errno()))?;
                // Ask for small deliveries without shrinking the queue to a single fragment.
                let frames = u64::from(spec.rate) * config().linux_fragment_ms / 1000;
                let attr = BufferAttr {
                    maxlength: u32::MAX,
                    fragsize: frames.max(1) as u32 * spec.frame_size() as u32,
                    ..Default::default()
                };
                let flags =
                    FlagSet::DONT_MOVE | FlagSet::ADJUST_LATENCY | FlagSet::NO_REMAP_CHANNELS;
                input
                    .connect_record(Some(id.id()), Some(&attr), flags)
                    .map_err(|_| cause(context.errno()))?;
                stream = Some(input);
            }
            _ => {}
        }
        if let Some(input) = &mut stream {
            match input.get_state() {
                State::Failed | State::Terminated => return Err(cause(context.errno())),
                State::Ready => {
                    if !ready {
                        if !opened() {
                            break;
                        }
                        ready = true;
                    }
                    if input.readable_size().ok_or(OpenError::Server)? > 0 {
                        timeline.drain(
                            &mut mainloop,
                            input,
                            Some(&stopped),
                            &mut packets,
                            &interrupted,
                        )?;
                        if stopped.get() {
                            break;
                        }
                    }
                }
                _ => {}
            }
        }
        if !matches!(mainloop.iterate(true), IterateResult::Success(_)) {
            return Err(OpenError::Server);
        }
    }
    drop(wake);
    if let Some(mut stream) = stream {
        // The stop socket and the server may have woken us together. Drain the unread
        // samples once. The writer trims everything beyond the caller's earlier cutoff.
        if ready && stream.get_state() == State::Ready {
            timeline.drain(&mut mainloop, &mut stream, None, &mut packets, &interrupted)?;
        }
        let _ = stream.disconnect();
    }
    context.disconnect();
    Ok(())
}

struct Timeline {
    origin: Instant,
    source: Source,
    bytes_per_second: f64,
    next: Option<Duration>,
}

impl Timeline {
    fn duration(&self, bytes: usize) -> Duration {
        Duration::from_secs_f64(bytes as f64 / self.bytes_per_second)
    }

    /// Most deliveries fit in a fragment. After a stall the server can still hold
    /// several batches behind the socket. The difference between its write index and
    /// our read index counts all of them, unlike the bytes currently readable here.
    fn backlog(
        &self,
        mainloop: &mut Mainloop,
        input: &mut Stream,
        stop: Option<&Cell<bool>>,
    ) -> Result<Option<Duration>, OpenError> {
        let expired = Rc::new(Cell::new(false));
        let alarm = expired.clone();
        let limit = Duration::from_millis(config().max_capture_latency_ms);
        let _timer = mainloop
            .new_timer_event_rt(
                MonotonicTs::now() + limit,
                Box::new(move |_| alarm.set(true)),
            )
            .ok_or(OpenError::Server)?;
        let start = self.origin.elapsed();
        let mut op = input.update_timing_info(None);
        let mut pending = None;
        loop {
            if expired.get() || stop.is_some_and(Cell::get) {
                if op.get_state() == OperationState::Running {
                    op.cancel();
                }
                return Ok(None);
            }
            if op.get_state() != OperationState::Running && pending.is_none() {
                let Some(info) = input.get_timing_info().filter(|i| {
                    op.get_state() == OperationState::Done
                        && i.write_index_corrupt == 0
                        && i.read_index_corrupt == 0
                }) else {
                    return Ok(None);
                };
                let Some(bytes) = info
                    .write_index
                    .checked_sub(info.read_index)
                    .and_then(|n| usize::try_from(n).ok())
                else {
                    return Ok(None);
                };
                if self.duration(bytes) > start + limit {
                    return Ok(None);
                }
                pending = Some(bytes);
            }
            // During normal capture the next wake delivers the rest. At stop no more
            // wakes will be handled, so wait for this snapshot, bounded by the same timer.
            if let Some(bytes) = pending
                && (stop.is_some() || input.readable_size().ok_or(OpenError::Server)? >= bytes)
            {
                return Ok(Some(start.saturating_sub(self.duration(bytes))));
            }
            if !matches!(mainloop.iterate(true), IterateResult::Success(_))
                || input.get_state() != State::Ready
            {
                return Err(OpenError::Server);
            }
        }
    }

    fn drain(
        &mut self,
        mainloop: &mut Mainloop,
        input: &mut Stream,
        stop: Option<&Cell<bool>>,
        packets: &mut Packets<impl FnMut(&[f32], Duration)>,
        interrupted: &impl Fn(),
    ) -> Result<(), OpenError> {
        let tolerance = Duration::from_millis(config().align_tolerance_ms);
        let queued = self.duration(input.readable_size().ok_or(OpenError::Server)?);
        let now = self.origin.elapsed();
        let late = self
            .next
            .is_some_and(|end| now.saturating_sub(queued) > end + tolerance);
        let snapshot = if stop.is_none() || late || queued > tolerance {
            self.backlog(mainloop, input, stop)?
        } else {
            None
        };
        if stop.is_some_and(Cell::get) {
            return Ok(());
        }
        let size = input.readable_size().ok_or(OpenError::Server)?;
        if size == 0 {
            return Ok(());
        }
        let start =
            snapshot.unwrap_or_else(|| self.origin.elapsed().saturating_sub(self.duration(size)));
        if self.source == Source::Microphone && self.next.is_some_and(|end| start > end + tolerance)
        {
            interrupted();
        }
        let mut read = 0;
        while read < size {
            // Count a hole on the timeline too. The next packet belongs after it.
            read += match input.peek().map_err(|_| OpenError::Server)? {
                PeekResult::Empty => break,
                PeekResult::Hole(n) => {
                    interrupted();
                    n
                }
                PeekResult::Data(bytes) => {
                    packets.floats(bytes, start + self.duration(read));
                    bytes.len()
                }
            };
            input.discard().map_err(|_| OpenError::Server)?;
        }
        self.next = Some(start + self.duration(read));
        Ok(())
    }
}

// spec: recording R13. A delayed reader receives the old packets in one or more bursts.
// All of them still belong at their original place, even if Stop woke the device first.
#[test]
#[ignore = "private synthetic server: run apps/linux/scripts/check-audio.sh"]
fn a_stalled_reader_keeps_the_backlog_on_the_timeline() {
    use crate::capture::Capture;
    use std::sync::mpsc;
    assert_eq!(std::env::var("DELIA_LINUX_AUDIO_TESTS").as_deref(), Ok("1"));
    assert!(
        std::env::var("PULSE_SERVER")
            .unwrap()
            .ends_with("/delia-test-pulse/socket")
    );
    for (stall, stop_during) in [(180, false), (700, true), (1500, false)] {
        let device = crate::current_device(Source::System).unwrap();
        assert_eq!(device.id().unwrap().id(), "delia_test_output.monitor");
        let (send, receive) = mpsc::channel();
        let delay = Duration::from_millis(stall);
        let mut count = 0;
        let mut reader = Capture::start(
            Source::System,
            device,
            Instant::now(),
            Default::default(),
            move |samples, at| {
                count += 1;
                if count >= 12 {
                    let duration = Duration::from_secs_f64(
                        samples.len() as f64 / f64::from(crate::SAMPLE_RATE),
                    );
                    let _ = send.send((at, duration));
                }
                if count == 12 {
                    std::thread::sleep(delay);
                }
            },
            || {},
        )
        .unwrap();
        let wait = Duration::from_secs(6);
        let (at, len) = receive.recv_timeout(wait).unwrap();
        let mut next = at + len;
        let tolerance = Duration::from_millis(config().align_tolerance_ms);
        let cutoff = next + if stop_during { delay / 2 } else { delay };
        if stop_during {
            std::thread::sleep(delay / 2);
            reader.stop();
        }
        while next + tolerance < cutoff {
            let (start, duration) = receive.recv_timeout(wait).unwrap();
            assert!(
                next.abs_diff(start) <= tolerance,
                "stall {stall} ms, expected {next:?}, got {start:?}"
            );
            next += duration;
        }
        reader.stop();
    }
}
