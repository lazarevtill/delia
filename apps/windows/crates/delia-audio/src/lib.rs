// Spec: docs/specs/recording.md
//! The Windows `audio` module (design 6.2, 7.1): the microphone and the computer's sound through WASAPI (cpal),
//! turned into 16 kHz mono and written to one WAV per source on the recording's timeline, with device recovery and
//! capture warnings; and the short device checks of setup (docs/specs/setup.md R16).

mod capture;
mod device;
mod live;
mod probe;
mod resample;
mod track;
mod wav;

use delia_core::note::SourceKind;
use serde::Deserialize;
use std::sync::{LazyLock, Mutex, MutexGuard, PoisonError};

pub use capture::OpenError;
pub use cpal::Device;
pub use device::default_device;
pub use probe::{Probe, probe};
pub use resample::Resampler;
pub use track::{Track, TrackStatus};
pub use wav::{WavWriter, read_wav, read_wav_range, wav_len};

/// The rate of every sample this crate hands out or writes.
pub const SAMPLE_RATE: u32 = 16_000;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Source {
    Microphone,
    /// What the computer plays: the loopback of the playback device.
    System,
}

impl Source {
    pub fn kind(self) -> SourceKind {
        match self {
            Source::Microphone => SourceKind::Microphone,
            Source::System => SourceKind::System,
        }
    }
}

/// `shared/config/recording.json`, described in docs/specs/recording.md.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Config {
    pub monitor_interval_ms: u64,
    pub reopen_after_ms: u64,
    pub device_answer_ms: u64,
    pub writer_queue: usize,
    pub align_tolerance_ms: u64,
    pub max_capture_latency_ms: u64,
    pub loopback_idle_ms: u64,
    pub max_warnings_per_source: usize,
    pub probe_seconds: f64,
    /// R31: the most kept audio of finished notes on the computer.
    pub audio_retention_bytes: u64,
    pub live: LiveConfig,
}

/// `live` of the same file: the live transcript while recording (R34).
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LiveConfig {
    pub interval_ms: u64,
    pub min_seconds: f64,
    pub quiet_tail_seconds: f64,
    pub quiet_peak: f32,
    pub max_seconds: f64,
    pub keep_seconds: f64,
    pub cut_window_seconds: f64,
    pub cut_search_seconds: f64,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../../shared/config/recording.json"
    )))
    .expect("shared/config/recording.json is valid; a test parses it")
});

pub fn config() -> &'static Config {
    &CONFIG
}

/// The audio retention budget of `shared/config/recording.json` (recording R31).
pub fn audio_retention_bytes() -> u64 {
    config().audio_retention_bytes
}

/// Every value behind these locks is changed in single steps that cannot stop halfway, so a poisoned lock still
/// holds a consistent value; recording goes on instead of panicking on another thread's panic.
pub(crate) fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}

#[cfg(test)]
mod tests {
    use super::{Source, config};
    use delia_core::note::SourceKind;

    #[test]
    fn the_recording_config_parses_and_sources_name_their_kind() {
        assert!(config().writer_queue > 0 && config().max_warnings_per_source > 0);
        assert_eq!(Source::Microphone.kind(), SourceKind::Microphone);
        assert_eq!(Source::System.kind(), SourceKind::System);
    }
}
