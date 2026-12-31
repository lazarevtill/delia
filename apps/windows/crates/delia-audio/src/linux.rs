//! Linux sound-server devices and the event-driven PulseAudio control connection.
// Spec: docs/specs/recording.md R15 R16; docs/specs/detection.md R1 R7.
pub(crate) mod media;
pub(crate) mod record;
pub(crate) mod server;
use cpal::traits::{DeviceTrait, HostTrait};
use cpal::{Device, Host};
use libpulse_binding::context::subscribe::InterestMaskSet;
use std::sync::Arc;

pub(crate) fn devices() -> Option<server::AudioState> {
    server::Server::start(InterestMaskSet::NULL, Arc::new(|_| {}))
        .ok()?
        .state()
        .ok()
}

/// Use the monitor the server reports for its actual default sink; names are not guessed.
pub(crate) fn monitor(host: &Host) -> Option<Device> {
    let output = host.default_output_device()?.id().ok()?;
    let state = devices()?;
    let name = state.monitors.get(output.id())?;
    host.device_by_id(&cpal::DeviceId::new(
        cpal::HostId::PulseAudio,
        name.as_str(),
    ))
}

pub(crate) fn physical(device: &Device) -> bool {
    device
        .id()
        .ok()
        .zip(devices())
        .is_some_and(|(id, state)| state.microphones.contains(id.id()))
}
