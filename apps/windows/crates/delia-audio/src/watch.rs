// Spec: docs/specs/recording.md
//! R16: Windows' device notifications while a recording runs. A notification only marks the sources it may concern;
//! a marked source's next refresh asks which device is its default, instead of every refresh asking.

use crate::Source;
use delia_core::log::log;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use windows::Win32::Foundation::PROPERTYKEY;
use windows::Win32::Media::Audio::{
    DEVICE_STATE, EDataFlow, ERole, IMMDeviceEnumerator, IMMNotificationClient,
    IMMNotificationClient_Impl, MMDeviceEnumerator, eCapture, eRender,
};
use windows::Win32::System::Com::{
    CLSCTX_ALL, CO_MTA_USAGE_COOKIE, CoCreateInstance, CoDecrementMTAUsage, CoIncrementMTAUsage,
};
use windows::core::{PCWSTR, Result, implement};

/// Registered for Windows' endpoint notifications from `start` until it drops.
pub struct DeviceWatch {
    enumerator: IMMDeviceEnumerator,
    client: IMMNotificationClient,
    marks: Marks,
    /// Last, so it drops after the enumerator and the client.
    _mta: Mta,
}

// SAFETY: MMDevAPI's enumerator is free-threaded (cpal calls its own from every thread) and the client is agile; the
// watch only unregisters and releases them, from whichever thread holds the recording.
unsafe impl Send for DeviceWatch {}

impl DeviceWatch {
    /// Registers with Windows. `None`, logged, when it can't: a source that follows no watch asks at every refresh.
    pub fn start() -> Option<DeviceWatch> {
        DeviceWatch::register()
            .inspect_err(|e| {
                log(
                    "could not watch the audio devices",
                    &[("hresult", &(e.code().0 as u32))],
                );
            })
            .ok()
    }

    fn register() -> Result<DeviceWatch> {
        // SAFETY: the apartment is kept from here until the watch drops, so a thread with no apartment of its own makes
        // and calls the enumerator in it; the watch holds the client for as long as it is registered.
        unsafe {
            let mta = Mta(CoIncrementMTAUsage()?);
            let enumerator: IMMDeviceEnumerator =
                CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL)?;
            let marks = Marks::default();
            let client: IMMNotificationClient = Notifications {
                marks: marks.clone(),
            }
            .into();
            enumerator.RegisterEndpointNotificationCallback(&client)?;
            Ok(DeviceWatch {
                enumerator,
                client,
                marks,
                _mta: mta,
            })
        }
    }

    /// The mark Windows sets when a change may concern `source`.
    pub(crate) fn mark(&self, source: Source) -> Arc<AtomicBool> {
        Arc::clone(self.marks.of(source))
    }
}

impl Drop for DeviceWatch {
    fn drop(&mut self) {
        // SAFETY: as in `register`. Windows waits for a notification in progress before it answers.
        if let Err(e) = unsafe {
            self.enumerator
                .UnregisterEndpointNotificationCallback(&self.client)
        } {
            log(
                "could not stop watching the audio devices",
                &[("hresult", &(e.code().0 as u32))],
            );
            // Windows holds no reference of its own, so a client it may still call must never be freed.
            std::mem::forget(self.client.clone());
        }
    }
}

/// Keeps the process's multithreaded apartment, where the enumerator lives, for as long as the watch: a recording
/// starts and stops on threads that can end before it does.
struct Mta(CO_MTA_USAGE_COOKIE);

impl Drop for Mta {
    fn drop(&mut self) {
        // SAFETY: the cookie came from `CoIncrementMTAUsage` and is given back once.
        let _ = unsafe { CoDecrementMTAUsage(self.0) };
    }
}

/// Whether each source's device may have changed since its last look.
#[derive(Clone, Default)]
struct Marks {
    microphone: Arc<AtomicBool>,
    system: Arc<AtomicBool>,
}

impl Marks {
    fn of(&self, source: Source) -> &Arc<AtomicBool> {
        match source {
            Source::Microphone => &self.microphone,
            Source::System => &self.system,
        }
    }

    fn set(&self, source: Source) {
        self.of(source).store(true, Ordering::Relaxed);
    }

    /// A device's flow takes a COM call to learn, which a notification does not make: both sources look.
    fn set_both(&self) {
        self.set(Source::Microphone);
        self.set(Source::System);
    }
}

#[implement(IMMNotificationClient)]
struct Notifications {
    marks: Marks,
}

// Windows calls these on a thread of its own: they only set marks, with no lock, allocation or log.
impl IMMNotificationClient_Impl for Notifications_Impl {
    /// Any role: R15 reads the communications and the console defaults, and a look for another costs one look.
    fn OnDefaultDeviceChanged(&self, flow: EDataFlow, _: ERole, _: &PCWSTR) -> Result<()> {
        if flow == eCapture {
            self.marks.set(Source::Microphone);
        } else if flow == eRender {
            self.marks.set(Source::System);
        }
        Ok(())
    }

    fn OnDeviceStateChanged(&self, _: &PCWSTR, _: DEVICE_STATE) -> Result<()> {
        self.marks.set_both();
        Ok(())
    }

    fn OnDeviceAdded(&self, _: &PCWSTR) -> Result<()> {
        self.marks.set_both();
        Ok(())
    }

    fn OnDeviceRemoved(&self, _: &PCWSTR) -> Result<()> {
        self.marks.set_both();
        Ok(())
    }

    /// A property, such as a device's name, moves no device.
    fn OnPropertyValueChanged(&self, _: &PCWSTR, _: &PROPERTYKEY) -> Result<()> {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::{DeviceWatch, Marks, Mta, Notifications};
    use crate::Source;
    use std::sync::atomic::Ordering;
    use windows::Win32::Foundation::PROPERTYKEY;
    use windows::Win32::Media::Audio::{
        DEVICE_STATE_ACTIVE, DEVICE_STATE_UNPLUGGED, IMMNotificationClient, eCapture,
        eCommunications, eConsole, eMultimedia, eRender,
    };
    use windows::Win32::System::Com::CoIncrementMTAUsage;
    use windows::core::PCWSTR;

    /// The marks a notification set, taken as a refresh takes them: (the microphone's, the computer's sound's).
    fn taken(marks: &Marks) -> (bool, bool) {
        let take = |source| marks.of(source).swap(false, Ordering::Relaxed);
        (take(Source::Microphone), take(Source::System))
    }

    fn client(marks: &Marks) -> IMMNotificationClient {
        Notifications {
            marks: marks.clone(),
        }
        .into()
    }

    // spec: recording R16
    #[test]
    fn a_notification_marks_only_the_sources_it_may_concern() {
        let marks = Marks::default();
        let client = client(&marks);
        let id = PCWSTR::null();
        // SAFETY: the client is this test's own object; the device id is never read.
        unsafe {
            for role in [eCommunications, eConsole, eMultimedia] {
                client.OnDefaultDeviceChanged(eCapture, role, id).unwrap();
                assert_eq!(taken(&marks), (true, false), "a capture default");
                client.OnDefaultDeviceChanged(eRender, role, id).unwrap();
                assert_eq!(taken(&marks), (false, true), "a playback default");
            }
            // A device's flow takes a COM call to learn, which these callbacks do not make.
            client
                .OnDeviceStateChanged(id, DEVICE_STATE_UNPLUGGED)
                .unwrap();
            assert_eq!(taken(&marks), (true, true), "a state change");
            client
                .OnDeviceStateChanged(id, DEVICE_STATE_ACTIVE)
                .unwrap();
            assert_eq!(taken(&marks), (true, true), "a state change");
            client.OnDeviceAdded(id).unwrap();
            assert_eq!(taken(&marks), (true, true), "a device added");
            client.OnDeviceRemoved(id).unwrap();
            assert_eq!(taken(&marks), (true, true), "a device removed");
            client
                .OnPropertyValueChanged(id, PROPERTYKEY::default())
                .unwrap();
            assert_eq!(
                taken(&marks),
                (false, false),
                "a property, such as a name, moves no device"
            );
        }
    }

    // spec: recording R16
    #[test]
    fn notifications_allocate_nothing() {
        let marks = Marks::default();
        let client = client(&marks);
        let id = PCWSTR::null();
        let allocated = crate::counting::allocations_during(|| {
            // SAFETY: as above.
            unsafe {
                client
                    .OnDefaultDeviceChanged(eCapture, eConsole, id)
                    .unwrap();
                client
                    .OnDefaultDeviceChanged(eRender, eConsole, id)
                    .unwrap();
                client
                    .OnDeviceStateChanged(id, DEVICE_STATE_UNPLUGGED)
                    .unwrap();
                client.OnDeviceAdded(id).unwrap();
                client.OnDeviceRemoved(id).unwrap();
                client
                    .OnPropertyValueChanged(id, PROPERTYKEY::default())
                    .unwrap();
            }
        });
        assert_eq!(allocated, 0);
        assert_eq!(taken(&marks), (true, true));
    }

    /// Registers on Windows' real enumerator and unregisters; no notification can be made to come here.
    #[test]
    #[ignore = "hardware: registers for Windows' audio device notifications and unregisters; opens no device, plays and records nothing and changes no setting; DELIA_HW_TESTS=1"]
    fn the_watch_registers_with_windows_and_unregisters_when_it_drops() {
        assert!(
            std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
            "the_watch_registers_with_windows_and_unregisters_when_it_drops uses the audio service: set DELIA_HW_TESTS=1 to run it"
        );
        // COM stays up past the watch, as the app's window thread keeps it, for the objects kept below.
        // SAFETY: given back by `Mta`'s drop at the end of the test.
        let _mta = Mta(unsafe { CoIncrementMTAUsage() }.unwrap());
        let watch = DeviceWatch::start().expect("Windows took the registration");
        let (enumerator, watched) = (watch.enumerator.clone(), watch.client.clone());
        let control = client(&Marks::default());
        // SAFETY: both clients are alive until the end of the test, past every call that names them.
        unsafe {
            // Windows tells a client it holds from one it no longer holds.
            enumerator
                .RegisterEndpointNotificationCallback(&control)
                .unwrap();
            enumerator
                .UnregisterEndpointNotificationCallback(&control)
                .unwrap();
            assert!(
                enumerator
                    .UnregisterEndpointNotificationCallback(&control)
                    .is_err()
            );
            drop(watch);
            assert!(
                enumerator
                    .UnregisterEndpointNotificationCallback(&watched)
                    .is_err(),
                "Windows still held the watch's client after the watch dropped"
            );
        }
        println!("registered and unregistered on Windows' enumerator");
    }
}
