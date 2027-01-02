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
use std::sync::{Arc, OnceLock};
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
    (stop, cutoff): (UnixStream, Arc<OnceLock<Duration>>),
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
        delay: DeviceDelay::default(),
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
                            Wake::Data(&stopped),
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
        // The socket can wake before the server sends the last pre-stop samples.
        // The writer trims the final packet at the shared cutoff.
        if ready && stream.get_state() == State::Ready {
            timeline.drain(
                &mut mainloop,
                &mut stream,
                Wake::End(cutoff.get().copied()),
                &mut packets,
                &interrupted,
            )?;
        }
        let _ = stream.disconnect();
    }
    context.disconnect();
    Ok(())
}

enum Wake<'a> {
    Data(&'a Cell<bool>),
    End(Option<Duration>),
}

struct Timeline {
    origin: Instant,
    source: Source,
    bytes_per_second: f64,
    next: Option<Duration>,
    delay: DeviceDelay,
}

#[derive(Default)]
struct DeviceDelay {
    before: Duration,
    monitor: Duration,
}

impl DeviceDelay {
    fn start(&self, received: Duration, queued: Duration) -> Duration {
        // A monitor may deliver sound before the device plays it. Apply
        // its offset even when the local queue is shorter than that delay.
        received
            .saturating_add(self.monitor)
            .saturating_sub(queued.saturating_add(self.before))
    }
}

/// PulseAudio's input latency includes samples still at the source. A sink monitor
/// sees the signal before playback, so its sink latency counts in the other direction.
/// Reject invalid component readings without capping a real queue after a long stall.
fn device_delay(
    source: Duration,
    sink: Duration,
    transport: Duration,
    limit: Duration,
) -> Option<DeviceDelay> {
    if source > limit || sink > limit || transport > limit {
        return None;
    }
    Some(DeviceDelay {
        before: source.checked_add(transport)?,
        monitor: sink,
    })
}

// spec: recording R13 R15. The source can still hold several fragments when the
// local stream and the server's byte indices show just one.
#[test]
fn snapshot_includes_source_transport_and_monitor_delay() {
    let snapshot_start = |received, queued, source, sink, transport, limit| {
        device_delay(source, sink, transport, limit).map(|d| d.start(received, queued))
    };
    let us = Duration::from_micros;
    let limit = Duration::from_millis(config().max_capture_latency_ms);
    let zero = Duration::ZERO;
    assert_eq!(
        snapshot_start(us(2_200_000), us(10_000), us(68_000), zero, us(50), limit),
        Some(us(2_121_950)),
    );
    // A sink delay on a monitor can make input latency negative.
    assert_eq!(
        snapshot_start(
            us(80_000),
            us(30_000),
            us(8_000),
            us(12_000),
            us(500),
            limit
        ),
        Some(us(53_500))
    );
    assert_eq!(
        snapshot_start(us(80_000), us(10_000), zero, us(11_000), zero, limit),
        Some(us(81_000))
    );
    assert_eq!(
        snapshot_start(us(10), us(10_000), zero, zero, zero, limit),
        Some(zero)
    );
    // An invalid device measurement is distinct from a real backlog after a long stall.
    for (source, sink, transport) in [
        (us(u64::MAX), zero, zero),
        (zero, limit + us(1), zero),
        (zero, zero, limit + us(1)),
    ] {
        assert_eq!(
            snapshot_start(us(90_000), us(10_000), source, sink, transport, limit),
            None
        );
    }
    assert_eq!(
        snapshot_start(limit * 3, limit * 2, zero, zero, zero, limit),
        Some(limit)
    );
}

// spec: recording R13 R15. The device's own latency applies even when a
// fragment arrives on time. The clock at the end of a timeout is not its arrival.
#[test]
fn snapshot_survives_a_partial_drain_and_the_next_fragment() {
    let ms = Duration::from_millis;
    let mut time = Timeline {
        origin: Instant::now(),
        source: Source::Microphone,
        bytes_per_second: 1000.0,
        next: None,
        delay: DeviceDelay::default(),
    };
    for (source, sink) in [(0, 0), (68, 0), (150, 0), (68, 46), (4, 8)] {
        time.next = None;
        let received = ms(2000 + source - sink);
        assert!(time.needs_snapshot(received, ms(10)));
        time.delay = device_delay(ms(source), ms(sink), Duration::ZERO, ms(1000)).unwrap();
        // A reply valid for 10 bytes, only 5 delivered when the timer fires.
        let first = time.delay.start(received, ms(10));
        let partial = ready_at_stop((10, first), 5, true);
        assert!(ready_at_stop((10, first), 5, false).is_none());
        assert_eq!(
            time.batch_start(partial, received + ms(100), ms(5)),
            ms(1990)
        );
        time.next = Some(ms(2000));
        let wake = received + ms(10);
        assert!(!time.needs_snapshot(wake, ms(10)));
        assert_eq!(time.batch_start(None, wake, ms(10)), ms(2000));
        assert!(time.needs_snapshot(wake + ms(200), ms(10)));
        assert!(time.needs_snapshot(wake - ms(150), ms(10)));
    }
}

// spec: recording R13 R15. A late source can catch up in small deliveries.
// Re-anchoring to every wake loses several fragments without any single jump.
#[test]
fn snapshot_followed_by_a_burst_keeps_the_sample_clock() {
    let ms = Duration::from_millis;
    let mut time = Timeline {
        origin: Instant::now(),
        source: Source::Microphone,
        bytes_per_second: 1000.0,
        next: Some(ms(735)),
        delay: device_delay(ms(48), ms(0), ms(0), ms(1000)).unwrap(),
    };
    let mut probes = 0;
    for (i, now) in [787, 788, 789, 792, 793].into_iter().enumerate() {
        let expected = ms(735 + 10 * i as u64);
        let snapshot = if time.needs_snapshot(ms(now), ms(10)) {
            probes += 1;
            time.delay = device_delay(ms(now) - expected - ms(10), ms(0), ms(0), ms(1000)).unwrap();
            Some(expected)
        } else {
            None
        };
        let start = time.batch_start(snapshot, ms(now), ms(10));
        time.next = Some(start + ms(10));
    }
    assert_eq!(time.next, Some(ms(785)));
    assert!(probes > 0 && probes < 5);
    // A real input interruption still advances the timeline.
    assert_eq!(time.batch_start(Some(ms(950)), ms(960), ms(10)), ms(950));
}

// spec: recording R13 R15. A monitor can deliver samples ahead of playback.
// They must remain contiguous when the queue grows beyond the sink latency.
#[test]
fn snapshot_survives_a_queue_longer_than_the_output_delay() {
    let ms = Duration::from_millis;
    let delay = device_delay(ms(0), ms(100), ms(0), ms(1000)).unwrap();
    let end = delay.start(ms(2000), ms(10)) + ms(10);
    assert_eq!(delay.start(ms(2200), ms(200)), end);
    assert_eq!(delay.start(ms(2210), ms(10)), end + ms(200));
}

// spec: recording R13. Without a valid reply the small part of a delayed
// batch already on the socket cannot tell us how much is still behind it.
#[test]
fn snapshot_timeout_cannot_move_the_last_samples_past_stop() {
    let ms = Duration::from_millis;
    let mut time = Timeline {
        origin: Instant::now(),
        source: Source::Microphone,
        bytes_per_second: 1000.0,
        next: Some(ms(735)),
        delay: DeviceDelay::default(),
    };
    assert_eq!(time.batch_start(None, ms(1000), ms(10)), ms(735));
    assert_eq!(time.batch_start(None, ms(1000), ms(0)), ms(735));
    time.next = None;
    assert_eq!(time.batch_start(None, ms(1000), ms(10)), ms(990));
}

// spec: recording R13 R15. Two timings taken without discarding a single
// byte must describe the same first sample, even if the queue has grown.
#[test]
fn snapshot_confirms_discontinuities_before_dropping_audio() {
    let ms = Duration::from_millis;
    let mut time = Timeline {
        origin: Instant::now(),
        source: Source::System,
        bytes_per_second: 1000.0,
        next: Some(ms(3809)),
        delay: DeviceDelay::default(),
    };
    let mut check = |first: u64, second: Option<u64>| {
        let mut samples = [Some(ms(first)), second.map(ms)].into_iter();
        let snapshot = time
            .confirmed_snapshot(|_| Ok(samples.next().unwrap()))
            .unwrap();
        (time.batch_start(snapshot, ms(3991), ms(10)), samples.len())
    };
    assert_eq!(check(3893, Some(3809)), (ms(3809), 0));
    assert_eq!(check(3725, Some(3809)), (ms(3809), 0));
    assert_eq!(check(3808, None), (ms(3809), 1));
    assert_eq!(check(3893, None), (ms(3809), 0));
    assert_eq!(check(3893, Some(3892)), (ms(3892), 0));
    assert_eq!(check(3725, Some(3724)), (ms(3724), 0));
}

// Stop waits for the bytes described by the reply. If the timer also fired,
// the first byte in the available prefix is still the first byte in that reply.
fn ready_at_stop(
    (bytes, first): (usize, Duration),
    readable: usize,
    expired: bool,
) -> Option<Duration> {
    (expired || readable >= bytes).then_some(first)
}

impl Timeline {
    fn needs_snapshot(&self, now: Duration, queued: Duration) -> bool {
        let tolerance = Duration::from_millis(config().align_tolerance_ms);
        queued > tolerance
            || self
                .next
                .is_none_or(|end| self.delay.start(now, queued).abs_diff(end) > tolerance)
    }

    fn batch_start(
        &self,
        snapshot: Option<Duration>,
        wake: Duration,
        queued: Duration,
    ) -> Duration {
        let Some(observed) = snapshot else {
            // A timeout cannot tell us about a gap. If delivery is late,
            // the local queue alone can omit most of the server's backlog.
            return self.next.unwrap_or_else(|| self.delay.start(wake, queued));
        };
        // Let the sample count carry the clock through jitter, as the writer
        // does. A series of short wakes can otherwise hide a large change in
        // source latency: each arrival differs little from the one before.
        let tolerance = Duration::from_millis(config().align_tolerance_ms);
        self.next
            .filter(|end| end.abs_diff(observed) <= tolerance)
            .unwrap_or(observed)
    }

    fn duration(&self, bytes: usize) -> Duration {
        Duration::from_secs_f64(bytes as f64 / self.bytes_per_second)
    }

    fn confirmed_snapshot(
        &mut self,
        mut sample: impl FnMut(&mut Self) -> Result<Option<Duration>, OpenError>,
    ) -> Result<Option<Duration>, OpenError> {
        let first = sample(self)?;
        let tolerance = Duration::from_millis(config().align_tolerance_ms);
        // The server can be preempted between reading its indices and
        // stamping its reply. Only a discontinuity warrants another query,
        // with the read index unchanged and the original deadline still set.
        if let (Some(at), Some(next)) = (first, self.next)
            && at.abs_diff(next) > tolerance
        {
            return Ok(sample(self)?.filter(|other| other.abs_diff(at) <= tolerance));
        }
        Ok(first)
    }

    /// Most deliveries fit in a fragment. After a stall the server can still hold
    /// several batches behind the socket. The difference between its write index and
    /// our read index counts all of them, unlike the bytes currently readable here.
    fn backlog(
        &mut self,
        mainloop: &mut Mainloop,
        input: &mut Stream,
        stop: Option<&Cell<bool>>,
        expired: &Cell<bool>,
    ) -> Result<Option<Duration>, OpenError> {
        let limit = Duration::from_millis(config().max_capture_latency_ms);
        let start = self.origin.elapsed();
        // Timestamp inside the callback. The main loop can be preempted between
        // processing the reply and returning control to the device thread.
        let received = Rc::new(Cell::new(None));
        let stamp = received.clone();
        let origin = self.origin;
        let mut op = input.update_timing_info(Some(Box::new(move |valid| {
            if valid {
                stamp.set(Some(origin.elapsed()));
            }
        })));
        let mut pending = None;
        loop {
            if stop.is_some_and(Cell::get)
                || (expired.get() && op.get_state() == OperationState::Running)
            {
                if op.get_state() == OperationState::Running {
                    op.cancel();
                }
                return Ok(None);
            }
            if op.get_state() != OperationState::Running && pending.is_none() {
                let Some(at) = received.get() else {
                    return Ok(None);
                };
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
                let queued = self.duration(bytes);
                // The timing reply describes this snapshot. Do not charge the time spent
                // waiting for local delivery of the rest of the snapshot at Stop.
                if let Some(delay) = device_delay(
                    Duration::from_micros(info.source_usec.0),
                    Duration::from_micros(info.sink_usec.0),
                    Duration::from_micros(info.transport_usec.0),
                    limit,
                ) {
                    self.delay = delay;
                }
                let first = self.delay.start(at, queued);
                pending = Some((bytes, first));
            }
            if let Some(batch) = pending {
                // During capture the next wake will deliver the rest.
                if stop.is_some() {
                    return Ok(Some(batch.1));
                }
                if let Some(first) = ready_at_stop(
                    batch,
                    input.readable_size().ok_or(OpenError::Server)?,
                    expired.get(),
                ) {
                    return Ok(Some(first));
                }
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
        wake: Wake<'_>,
        packets: &mut Packets<impl FnMut(&[f32], Duration)>,
        interrupted: &impl Fn(),
    ) -> Result<(), OpenError> {
        let queued = self.duration(input.readable_size().ok_or(OpenError::Server)?);
        let now = self.origin.elapsed();
        let (stop, cutoff) = match wake {
            Wake::Data(flag) => (Some(flag), None),
            Wake::End(at) => (None, at.map(|end| end.min(now))),
        };
        // One timer covers the timing request, its pending bytes, and any
        // samples still at the source. Ordinary fragments need no timer.
        let mut timer = None;
        let mut snapshot = None;
        if stop.is_none() || self.needs_snapshot(now, queued) {
            let expired = Rc::new(Cell::new(false));
            let alarm = expired.clone();
            let limit = Duration::from_millis(config().max_capture_latency_ms);
            let event = mainloop
                .new_timer_event_rt(
                    MonotonicTs::now() + limit,
                    Box::new(move |_| alarm.set(true)),
                )
                .ok_or(OpenError::Server)?;
            snapshot = self.confirmed_snapshot(|this| {
                if expired.get() || stop.is_some_and(Cell::get) {
                    return Ok(None);
                }
                this.backlog(mainloop, input, stop, &expired)
            })?;
            timer = Some((event, expired));
        }
        if stop.is_some_and(Cell::get) {
            return Ok(());
        }
        let size = input.readable_size().ok_or(OpenError::Server)?;
        // Stop can be the first wake. Never charge the timing wait to a
        // batch that was already readable when the request started.
        let start = self.batch_start(
            snapshot,
            now,
            if queued.is_zero() {
                self.duration(size)
            } else {
                queued
            },
        );
        if size != 0 {
            self.consume(input, size, start, packets, interrupted)?;
        }
        if let (Some(cutoff), Some((_timer, expired))) = (cutoff, timer) {
            // A source with high latency can have a partial fragment that
            // its write index has not counted yet. Sleep until it arrives,
            // never waiting past the same deadline or on a suspended device.
            while self.next.unwrap_or(start) < cutoff
                && !expired.get()
                && !input.is_suspended().map_err(|_| OpenError::Server)?
            {
                if !matches!(mainloop.iterate(true), IterateResult::Success(_))
                    || input.get_state() != State::Ready
                {
                    return Err(OpenError::Server);
                }
                let size = input.readable_size().ok_or(OpenError::Server)?;
                if size > 0 {
                    self.consume(
                        input,
                        size,
                        self.next.unwrap_or(start),
                        packets,
                        interrupted,
                    )?;
                }
            }
        }
        Ok(())
    }

    fn consume(
        &mut self,
        input: &mut Stream,
        size: usize,
        start: Duration,
        packets: &mut Packets<impl FnMut(&[f32], Duration)>,
        interrupted: &impl Fn(),
    ) -> Result<(), OpenError> {
        let tolerance = Duration::from_millis(config().align_tolerance_ms);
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
