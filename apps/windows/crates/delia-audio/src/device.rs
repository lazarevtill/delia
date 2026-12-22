// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/speech/audio.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! Which device each source records: the microphone the user chose while Windows lists it (R41), else Windows'
//! communications default first, as call apps use it (R15).

use crate::{Source, lock};
use cpal::DeviceType;
use cpal::traits::{DeviceTrait, HostTrait};
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
#[cfg(windows)]
use windows::Win32::Media::Audio::{
    EDataFlow, IMMDeviceEnumerator, MMDeviceEnumerator, eCapture, eCommunications, eRender,
};
#[cfg(windows)]
use windows::Win32::System::Com::{
    CLSCTX_ALL, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx, CoTaskMemFree,
    CoUninitialize,
};

/// R41: the microphone the user chose, by the endpoint id `device_id` gives and its name; none is Automatic.
static CHOSEN: Mutex<Option<Microphone>> = Mutex::new(None);
/// R41: counts the choices, so a recording's microphone looks again after each one.
static CHOICES: AtomicU64 = AtomicU64::new(0);

/// R41: from now on the microphone is `chosen` while Windows lists it, else the default (R15); none is Automatic. A
/// recording takes it at its next check, a paused one at Resume.
pub fn choose_microphone(chosen: Option<Microphone>) {
    *lock(&CHOSEN) = chosen;
    CHOICES.fetch_add(1, Ordering::SeqCst);
}

/// R41: the chosen microphone.
pub(crate) fn chosen_microphone() -> Option<Microphone> {
    lock(&CHOSEN).clone()
}

/// R41: whether the computer's sound is recorded, "Also record the call's sound"; on until the user turns it off.
static CALL_SOUND: AtomicBool = AtomicBool::new(true);

/// R41: from now on the computer's sound is recorded, or not; a recording takes it at its next check.
pub fn record_call_sound(on: bool) {
    CALL_SOUND.store(on, Ordering::SeqCst);
}

/// R41: whether the computer's sound is recorded.
pub fn call_sound() -> bool {
    CALL_SOUND.load(Ordering::SeqCst)
}

/// R41: how many choices were made since launch.
pub(crate) fn choices() -> u64 {
    CHOICES.load(Ordering::SeqCst)
}

/// A microphone a person may choose: an active capture endpoint, by its id and Windows' name for it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Microphone {
    pub uid: String,
    pub name: String,
}

/// R41: the active capture endpoints, by name; none when Windows lists none or cannot list them.
pub fn microphones() -> Vec<Microphone> {
    #[cfg(target_os = "linux")]
    let allowed = crate::linux::devices().unwrap_or_default().microphones;
    let mut list: Vec<Microphone> = host()
        .and_then(|host| host.input_devices().ok())
        .map(|devices| devices.filter_map(|device| microphone(&device)).collect())
        .unwrap_or_default();
    #[cfg(target_os = "linux")]
    list.retain(|mic| {
        mic.uid
            .parse::<cpal::DeviceId>()
            .is_ok_and(|id| allowed.contains(id.id()))
    });
    list.sort_by(|a, b| a.name.cmp(&b.name).then_with(|| a.uid.cmp(&b.uid)));
    list
}

/// R41: what Automatic records now, the default of R15.
pub fn automatic_microphone() -> Option<Microphone> {
    default_device(Source::Microphone).and_then(|device| microphone(&device))
}

fn microphone(device: &cpal::Device) -> Option<Microphone> {
    Some(Microphone {
        uid: device_id(device)?,
        name: device_name(device),
    })
}

/// R41: whether headphones would give a cleaner transcript: the computer's sound plays from speakers, which the
/// microphone hears, and the microphone is not a headset's, a handset's or headphones'.
pub fn headphones_tip_due() -> bool {
    let kind = |source| {
        current_device(source)
            .and_then(|device| device.description().ok())
            .map(|description| description.device_type())
    };
    tip_due(kind(Source::System), kind(Source::Microphone))
}

/// `headphones_tip_due` from what Windows says each device is.
fn tip_due(output: Option<DeviceType>, microphone: Option<DeviceType>) -> bool {
    output == Some(DeviceType::Speaker)
        && !matches!(
            microphone,
            None | Some(DeviceType::Headset | DeviceType::Handset | DeviceType::Headphones)
        )
}

/// The device `source` records now: for the microphone, the chosen one while Windows lists it as active (R41), else
/// the default of R15.
pub fn current_device(source: Source) -> Option<cpal::Device> {
    if source == Source::Microphone
        && let Some(id) =
            chosen_microphone().and_then(|chosen| chosen.uid.parse::<cpal::DeviceId>().ok())
        && let Some(device) = host()
            .and_then(|host| host.device_by_id(&id))
            .filter(usable_microphone)
    {
        return Some(device);
    }
    default_device(source)
}

/// R15: the microphone is the default communications capture device, else the default capture device. The
/// computer's sound is the default communications playback device, else the default playback device; a WASAPI
/// playback device opened as an input is its loopback.
#[cfg(windows)]
fn default_device(source: Source) -> Option<cpal::Device> {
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

#[cfg(windows)]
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

/// Linux deliberately selects the sound server, never an ALSA playback device as loopback.
fn host() -> Option<cpal::Host> {
    #[cfg(windows)]
    {
        Some(cpal::default_host())
    }
    #[cfg(target_os = "linux")]
    {
        cpal::host_from_id(cpal::HostId::PulseAudio).ok()
    }
}

#[cfg(target_os = "linux")]
fn default_device(source: Source) -> Option<cpal::Device> {
    let host = host()?;
    match source {
        Source::Microphone => host.default_input_device().filter(crate::linux::physical),
        Source::System => crate::linux::monitor(&host),
    }
}

fn usable_microphone(device: &cpal::Device) -> bool {
    device.supports_input() && physical(device)
}

/// Linux: a physical capture device, never the monitor of an output.
#[cfg(target_os = "linux")]
fn physical(device: &cpal::Device) -> bool {
    crate::linux::physical(device)
}

/// Windows: every capture endpoint is one.
#[cfg(windows)]
fn physical(_device: &cpal::Device) -> bool {
    true
}

#[cfg(test)]
mod tests {
    use super::tip_due;
    use cpal::DeviceType;
    use serde::Deserialize;

    #[derive(Deserialize)]
    struct Case {
        name: String,
        output: Option<String>,
        microphone: Option<String>,
        due: bool,
    }

    #[derive(Deserialize)]
    struct Fixture {
        cases: Vec<Case>,
    }

    /// The fixture's names for Windows' endpoint form factors, as cpal gives them.
    fn kind(name: Option<&str>) -> Option<DeviceType> {
        name.map(|name| match name {
            "speaker" => DeviceType::Speaker,
            "headphones" => DeviceType::Headphones,
            "headset" => DeviceType::Headset,
            "handset" => DeviceType::Handset,
            "microphone" => DeviceType::Microphone,
            "unknown" => DeviceType::Unknown,
            other => panic!("a form the fixture should not name: {other}"),
        })
    }

    // spec: recording R41
    #[test]
    fn the_headphones_tip_is_due_only_for_speakers_and_a_microphone_that_hears_them() {
        let fixture: Fixture = serde_json::from_str(include_str!(
            "../../../../../shared/fixtures/windows-capture/tip.json"
        ))
        .unwrap();
        assert!(!fixture.cases.is_empty());
        for case in fixture.cases {
            assert_eq!(
                tip_due(
                    kind(case.output.as_deref()),
                    kind(case.microphone.as_deref())
                ),
                case.due,
                "{}",
                case.name
            );
        }
    }
}
