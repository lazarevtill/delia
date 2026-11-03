// Spec: docs/specs/setup.md
// Ported from Coucou windows/src-tauri/src/speech/monitor.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! Setup's short device check (setup R16): open a source, note whether audio arrives and how loud, keep no sample,
//! close it.

use crate::capture::{Capture, levels};
use crate::{Source, default_device, lock};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub struct Probe {
    pub device: String,
    /// Whether any audio arrived. A loopback with nothing playing sends none.
    pub received: bool,
    pub peak: f32,
}

/// Opens `source`'s device for `seconds`. The error is the cause: no device, or the one the device or Windows gave.
pub fn probe(source: Source, seconds: f64) -> Result<Probe, String> {
    let device = default_device(source)
        .ok_or_else(|| cpal::Error::from(cpal::ErrorKind::DeviceNotAvailable).to_string())?;
    let heard = Arc::new(Mutex::new((false, 0.0f32)));
    let sink = Arc::clone(&heard);
    let mut capture = Capture::start(
        source,
        device,
        Instant::now(),
        Arc::default(),
        move |samples, _| {
            let mut heard = lock(&sink);
            heard.0 = true;
            heard.1 = heard.1.max(levels(samples).1);
        },
    )?;
    std::thread::sleep(Duration::from_secs_f64(seconds));
    capture.stop();
    if let Some(error) = capture.error() {
        return Err(error);
    }
    let (received, peak) = *lock(&heard);
    Ok(Probe {
        device: capture.name.clone(),
        received,
        peak,
    })
}
