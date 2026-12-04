// Spec: docs/specs/setup.md
// Ported from Coucou windows/src-tauri/src/speech/monitor.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! Setup's short device check (setup R16): open a source, note whether audio arrives and how loud, keep no sample,
//! close it.

use crate::capture::{Capture, OpenError, levels};
use crate::{Source, current_device};
use delia_core::clock::Instant;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::time::Duration;

pub struct Probe {
    pub device: String,
    /// Whether any audio arrived. A loopback with nothing playing sends none.
    pub received: bool,
    pub peak: f32,
}

/// Opens `source`'s device for `seconds`. The error is the cause: no device, or the one the device or Windows gave.
pub fn probe(source: Source, seconds: f64) -> Result<Probe, OpenError> {
    let device = current_device(source).ok_or(OpenError::NoDevice)?;
    // The audio thread takes no lock: whether audio came, and the peak as f32 bits, which order as the values do for
    // numbers of zero or more.
    let heard = Arc::new((AtomicBool::new(false), AtomicU32::new(0)));
    let sink = Arc::clone(&heard);
    let mut capture = Capture::start(
        source,
        device,
        Instant::now(),
        Arc::default(),
        move |samples, _| {
            sink.0.store(true, Ordering::Relaxed);
            sink.1
                .fetch_max(levels(samples).1.to_bits(), Ordering::Relaxed);
        },
        // A probe keeps no warnings.
        || {},
    )?;
    std::thread::sleep(Duration::from_secs_f64(seconds));
    capture.stop();
    if let Some(error) = capture.error() {
        return Err(OpenError::Device(error));
    }
    let received = heard.0.load(Ordering::Relaxed);
    let peak = f32::from_bits(heard.1.load(Ordering::Relaxed));
    Ok(Probe {
        device: capture.name.clone(),
        received,
        peak,
    })
}
