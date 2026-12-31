// Spec: docs/specs/recording.md
//! The Windows `audio` module (design 6.2, 7.1): the microphone and the computer's sound through WASAPI (cpal),
//! turned into 16 kHz mono and written to one WAV per source on the recording's timeline, with device recovery and
//! capture warnings; and the short device checks of setup (docs/specs/setup.md R16).

mod capture;
mod device;
#[cfg_attr(target_os = "linux", path = "linux/import.rs")]
mod import;
#[cfg(target_os = "linux")]
mod linux;
mod live;
#[cfg_attr(target_os = "linux", path = "linux/m4a.rs")]
pub mod m4a;
pub mod mix;
mod probe;
mod resample;
mod ring;
#[cfg_attr(target_os = "linux", path = "linux/sessions.rs")]
mod sessions;
mod track;
#[cfg_attr(target_os = "linux", path = "linux/watch.rs")]
mod watch;
mod wav;

use delia_core::note::SourceKind;
use serde::Deserialize;
use std::sync::{LazyLock, Mutex, MutexGuard, PoisonError};

pub use capture::OpenError;
pub use cpal::Device;
pub use device::{
    Microphone, automatic_microphone, call_sound, choose_microphone, current_device,
    headphones_tip_due, microphones, record_call_sound,
};
pub use import::{ImportError, import_file};
pub use probe::{Probe, probe};
pub use resample::Resampler;
pub use sessions::{SessionWatch, Waker, process_name};
pub use track::{Track, TrackStatus};
pub use watch::DeviceWatch;
pub use wav::{WavWriter, own_wav_len, read_wav, read_wav_range, wav_len};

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
    pub writer_slot_samples: usize,
    pub writer_poll_ms: u64,
    pub align_tolerance_ms: u64,
    #[cfg(target_os = "linux")]
    pub linux_fragment_ms: u64,
    pub max_capture_latency_ms: u64,
    pub loopback_idle_ms: u64,
    /// R16: how long an open microphone may send nothing before it is reopened.
    pub microphone_stall_ms: u64,
    /// Detection R1: how long a capture device Windows cannot be asked about keeps the names it was last read with.
    pub sessions_unread_seconds: u64,
    pub max_warnings_per_source: usize,
    /// Note R29: how far apart two stretches of lost sound are two places, and the least a place names.
    pub loss_join_ms: u64,
    pub loss_min_ms: u64,
    pub probe_seconds: f64,
    /// R31: the most kept audio of finished notes on the computer.
    pub audio_retention_bytes: u64,
    pub live: LiveConfig,
    /// R47: each recorded call's copy in the folder the user chose.
    pub copy: CopyConfig,
}

/// `copy` of the same file: the AAC of each call's copy, and how long another install's unfinished copy stays
/// unchanged in the folder before a copy there removes it as left behind (R47).
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CopyConfig {
    pub sample_rate: u32,
    pub aac_bytes_per_second: u32,
    pub leftover_hours: u64,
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
    /// R34: how long the live transcript finds no speech on either track before the recording stops by itself.
    pub quiet_stop_minutes: u64,
    /// R34: how long a live line may wait to be saved.
    pub save_seconds: u64,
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

/// The test binary's allocator: the system's, counting the allocations of each thread, so a test can tell what one
/// piece of code allocates while other tests run on their own threads.
#[cfg(test)]
pub(crate) mod counting {
    use std::alloc::{GlobalAlloc, Layout, System};
    use std::cell::Cell;

    struct Counting;

    thread_local! {
        // Const-initialized and without a destructor, so counting never allocates itself.
        static ALLOCATIONS: Cell<usize> = const { Cell::new(0) };
    }

    fn count() {
        let _ = ALLOCATIONS.try_with(|n| n.set(n.get() + 1));
    }

    // SAFETY: every call goes to the system allocator unchanged; only the count is added.
    unsafe impl GlobalAlloc for Counting {
        unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
            count();
            unsafe { System.alloc(layout) }
        }

        unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
            count();
            unsafe { System.alloc_zeroed(layout) }
        }

        unsafe fn dealloc(&self, block: *mut u8, layout: Layout) {
            unsafe { System.dealloc(block, layout) };
        }

        unsafe fn realloc(&self, block: *mut u8, layout: Layout, size: usize) -> *mut u8 {
            count();
            unsafe { System.realloc(block, layout, size) }
        }
    }

    #[global_allocator]
    static COUNTING: Counting = Counting;

    /// How many allocations `run` made on this thread.
    pub(crate) fn allocations_during(run: impl FnOnce()) -> usize {
        let before = ALLOCATIONS.with(Cell::get);
        run();
        ALLOCATIONS.with(Cell::get) - before
    }
}

#[cfg(test)]
mod tests {
    use super::{Source, config};
    use delia_core::note::SourceKind;

    #[test]
    fn the_recording_config_parses_and_sources_name_their_kind() {
        assert!(config().writer_queue > 0 && config().writer_slot_samples > 0);
        assert!(config().writer_poll_ms > 0 && config().max_warnings_per_source > 0);
        assert_eq!(Source::Microphone.kind(), SourceKind::Microphone);
        assert_eq!(Source::System.kind(), SourceKind::System);
    }
}
