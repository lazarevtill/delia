// Spec: docs/specs/recording.md
//! R38: the PC stays awake while a recording runs, and the run after Stop goes at low priority.

use delia_core::log::log;
use windows_sys::Win32::Foundation::{CloseHandle, HANDLE};
use windows_sys::Win32::System::Power::{
    PowerClearRequest, PowerCreateRequest, PowerRequestSystemRequired, PowerSetRequest,
};
use windows_sys::Win32::System::Threading::{
    GetCurrentThread, POWER_REQUEST_CONTEXT_SIMPLE_STRING, REASON_CONTEXT, REASON_CONTEXT_0,
    SetThreadInformation, SetThreadPriority, THREAD_POWER_THROTTLING_CURRENT_VERSION,
    THREAD_POWER_THROTTLING_EXECUTION_SPEED, THREAD_POWER_THROTTLING_STATE,
    THREAD_PRIORITY_BELOW_NORMAL, ThreadPowerThrottling,
};

/// R38: keeps the PC from sleeping by idle timeout for as long as the value it returns lives. Behind a trait so the
/// recorder's paths can be counted without holding a real request.
pub trait Power: Send + Sync {
    fn keep_awake(&self) -> Box<dyn Send>;
}

/// Windows' system-required power request, with the reason `powercfg /requests` shows. The display may still turn
/// off. Not `PowerRequestExecutionRequired`: it is for the process lifetime management of packaged apps, which Delia is
/// not, and on an S3 PC it only implies system-required.
pub struct SystemRequired {
    /// The reason, NUL-terminated UTF-16.
    reason: Vec<u16>,
}

impl SystemRequired {
    pub fn new(reason: &str) -> SystemRequired {
        SystemRequired {
            reason: reason.encode_utf16().chain([0]).collect(),
        }
    }
}

impl Power for SystemRequired {
    /// A request that fails is logged, and the recording goes on without it.
    fn keep_awake(&self) -> Box<dyn Send> {
        let context = REASON_CONTEXT {
            Version: 0, // POWER_REQUEST_CONTEXT_VERSION
            Flags: POWER_REQUEST_CONTEXT_SIMPLE_STRING,
            Reason: REASON_CONTEXT_0 {
                SimpleReasonString: self.reason.as_ptr().cast_mut(),
            },
        };
        // SAFETY: the context and its reason string outlive the call, which copies the string.
        let handle = unsafe { PowerCreateRequest(&context) };
        // INVALID_HANDLE_VALUE (-1) on failure.
        if handle as isize == -1 {
            log(
                "could not create the power request",
                &[("error", &std::io::Error::last_os_error())],
            );
            return Box::new(());
        }
        let request = Request(handle);
        // SAFETY: the handle is the power request just created.
        if unsafe { PowerSetRequest(request.0, PowerRequestSystemRequired) } == 0 {
            log(
                "could not set the power request",
                &[("error", &std::io::Error::last_os_error())],
            );
        }
        Box::new(request)
    }
}

/// An open power request; dropping it ends the request.
struct Request(HANDLE);

// SAFETY: a power request handle may be used and closed from any thread.
unsafe impl Send for Request {}

impl Drop for Request {
    fn drop(&mut self) {
        // SAFETY: the handle is this request's own, closed only here. A clear that fails still ends with the close.
        unsafe {
            PowerClearRequest(self.0, PowerRequestSystemRequired);
            CloseHandle(self.0);
        }
    }
}

/// R38: the calling thread runs at below-normal priority and with EcoQoS, which on a hybrid CPU prefers the efficiency
/// cores and lowers the clock. Not background mode: its low memory priority would page out the model the live transcript
/// shares. A setting that fails is logged, and the thread runs as it is.
pub(crate) fn run_at_low_priority() {
    let eco = THREAD_POWER_THROTTLING_STATE {
        Version: THREAD_POWER_THROTTLING_CURRENT_VERSION,
        ControlMask: THREAD_POWER_THROTTLING_EXECUTION_SPEED,
        StateMask: THREAD_POWER_THROTTLING_EXECUTION_SPEED,
    };
    // SAFETY: the pseudo-handle names the calling thread, and the state is the size the call is told.
    let set = unsafe {
        SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_BELOW_NORMAL) != 0
            && SetThreadInformation(
                GetCurrentThread(),
                ThreadPowerThrottling,
                (&raw const eco).cast(),
                size_of::<THREAD_POWER_THROTTLING_STATE>() as u32,
            ) != 0
    };
    if !set {
        log(
            "could not lower the runner's priority",
            &[("error", &std::io::Error::last_os_error())],
        );
    }
}
