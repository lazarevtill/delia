// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/speech/audio.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! Which device each source records (R15): Windows' communications default first, as call apps use it.

use crate::Source;
use cpal::traits::{DeviceTrait, HostTrait};
use windows::Win32::Media::Audio::{
    EDataFlow, IMMDeviceEnumerator, MMDeviceEnumerator, eCapture, eCommunications, eRender,
};
use windows::Win32::System::Com::{
    CLSCTX_ALL, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx, CoTaskMemFree,
    CoUninitialize,
};

/// R15: the microphone is the default communications capture device, else the default capture device. The
/// computer's sound is the default communications playback device, else the default playback device; a WASAPI
/// playback device opened as an input is its loopback.
pub fn default_device(source: Source) -> Option<cpal::Device> {
    let host = cpal::default_host();
    match source {
        Source::Microphone => {
            communication_device(&host, eCapture).or_else(|| host.default_input_device())
        }
        Source::System => {
            communication_device(&host, eRender).or_else(|| host.default_output_device())
        }
    }
}

pub(crate) fn device_name(device: &cpal::Device) -> String {
    device
        .description()
        .map(|d| d.name().to_string())
        .unwrap_or_default()
}

/// The endpoint id; for cpal's default device, the endpoint that is the default now.
pub(crate) fn device_id(device: &cpal::Device) -> Option<String> {
    device.id().ok().map(|id| id.to_string())
}

fn communication_device(host: &cpal::Host, flow: EDataFlow) -> Option<cpal::Device> {
    /// Uninitializes COM on drop when this call initialized it.
    struct Com(bool);
    impl Drop for Com {
        fn drop(&mut self) {
            if self.0 {
                // SAFETY: pairs the successful CoInitializeEx below, on the same thread.
                unsafe { CoUninitialize() }
            }
        }
    }
    // SAFETY: COM is initialized for this thread first (a thread already in another apartment keeps it, and the
    // calls work there too); the enumerator and endpoint are COM objects released on drop, and the id string is
    // copied before CoTaskMemFree releases it.
    unsafe {
        let _com = Com(CoInitializeEx(None, COINIT_MULTITHREADED).is_ok());
        let enumerator: IMMDeviceEnumerator =
            CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL).ok()?;
        let endpoint = enumerator
            .GetDefaultAudioEndpoint(flow, eCommunications)
            .ok()?;
        let raw = endpoint.GetId().ok()?;
        let id = raw.to_string();
        CoTaskMemFree(Some(raw.0.cast()));
        host.device_by_id(&cpal::DeviceId::new(cpal::HostId::Wasapi, id.ok()?))
    }
}
