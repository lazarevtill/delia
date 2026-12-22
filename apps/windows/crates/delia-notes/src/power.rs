// Spec: docs/specs/recording.md R38.
//! Recording sleep inhibition and the transcription worker's priority.
#[cfg_attr(windows, path = "power/windows.rs")]
#[cfg_attr(target_os = "linux", path = "power/linux.rs")]
mod platform;
pub use platform::SystemRequired;
pub(crate) use platform::run_at_low_priority;

/// R38: keeps the PC from sleeping by idle timeout for as long as the value it returns lives. Behind a trait so the
/// recorder's paths can be counted without holding a real request.
pub trait Power: Send + Sync {
    fn keep_awake(&self) -> Box<dyn Send>;
}
