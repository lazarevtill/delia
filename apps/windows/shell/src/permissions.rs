// Spec: docs/specs/setup.md
//! The microphone's permission (setup R20): Windows' consent store, which Delia reads and never writes, checked
//! again each time Delia becomes active, never on a timer.

use crate::setup::Setup;
use crate::system::read;
use delia_core::log::log;
use std::io;
use std::sync::atomic::{AtomicBool, Ordering};
use tauri::{AppHandle, Manager};
use windows_sys::Win32::System::Registry::{HKEY, HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, REG_SZ};

/// The microphone's consent key, under both `HKEY_LOCAL_MACHINE` and `HKEY_CURRENT_USER`.
const STORE: &str =
    r"Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone";

/// A consent key and its `NonPackaged` subkey, which holds the switch for desktop apps.
/// shortcut: the per-program subkeys under `NonPackaged` are not read, as Windows has no switch for one desktop app;
/// read Delia's own once a Windows build has one.
fn in_key(root: HKEY, key: &str) -> Vec<(HKEY, String)> {
    vec![
        (root, key.to_string()),
        (root, format!(r"{key}\NonPackaged")),
    ]
}

/// Where the switches are: the device's and the user's.
fn places() -> Vec<(HKEY, String)> {
    // A debug build's run check points the reads at a throwaway key that stands for the consent key, so it can show a
    // denial without changing the owner's privacy settings; a release build never reads the variable.
    #[cfg(debug_assertions)]
    if let Some(key) = std::env::var_os("DELIA_TEST_CONSENT_KEY") {
        return in_key(HKEY_CURRENT_USER, &key.to_string_lossy());
    }
    [HKEY_LOCAL_MACHINE, HKEY_CURRENT_USER]
        .into_iter()
        .flat_map(|root| in_key(root, STORE))
        .collect()
}

/// Each place's `Value` string; `None` where the key or the value is missing, or is not a string.
fn read_values(places: &[(HKEY, String)]) -> io::Result<Vec<Option<String>>> {
    places
        .iter()
        .map(|(root, key)| {
            Ok(read(*root, key, "Value")?.and_then(|(kind, bytes)| {
                (kind == REG_SZ).then(|| {
                    let units: Vec<u16> = bytes
                        .as_chunks::<2>()
                        .0
                        .iter()
                        .map(|pair| u16::from_le_bytes(*pair))
                        .take_while(|&unit| unit != 0)
                        .collect();
                    String::from_utf16_lossy(&units)
                })
            }))
        })
        .collect()
}

/// R20: access is off when any value reads `Deny`, in any case; a missing value or any other text is not a denial.
fn denied(values: &[Option<String>]) -> bool {
    values
        .iter()
        .flatten()
        .any(|value| value.eq_ignore_ascii_case("Deny"))
}

/// One check: whether access is off now, and whether it is back on after the check before found it off. A store
/// that cannot be read counts as not denied, so an open that Windows refuses still fails in its own words (R16).
fn check_with(
    read: impl FnOnce() -> io::Result<Vec<Option<String>>>,
    last: &AtomicBool,
) -> (bool, bool) {
    let now = match read() {
        Ok(values) => denied(&values),
        Err(e) => {
            log(
                "could not read the microphone's consent store",
                &[("error", &e)],
            );
            false
        }
    };
    let was = last.swap(now, Ordering::SeqCst);
    (now, was && !now)
}

/// What the last check found, so the next one can tell that access came back on.
static LAST: AtomicBool = AtomicBool::new(false);

/// R20: whether microphone access is off now, which setup's microphone test asks before it opens the device.
pub(crate) fn microphone_denied() -> bool {
    check_with(|| read_values(&places()), &LAST).0
}

/// R20: checks again, as the window does when it starts and each time it gets the focus. When access is back on
/// after the check before found it off, a failed microphone test runs again by itself.
#[tauri::command(async)]
pub fn permissions_check(app: AppHandle) -> bool {
    let (denied, back) = check_with(|| read_values(&places()), &LAST);
    if back && let Some(setup) = app.try_state::<Setup>() {
        setup.retry_failed(&app, "mic-test");
    }
    denied
}

/// R20: Settings > Privacy & security > Microphone, from `shared/config/setup.json`.
fn microphone_settings_uri() -> String {
    let setup: serde_json::Value =
        serde_json::from_str(include_str!("../../../../shared/config/setup.json"))
            .expect("shared/config/setup.json is valid; a test reads it");
    setup["microphoneSettingsUri"]
        .as_str()
        .expect("shared/config/setup.json holds microphoneSettingsUri")
        .into()
}

/// R20: the card's button. On the main thread, whose COM the shell call may need.
#[tauri::command]
pub fn permissions_open_settings() -> Result<(), String> {
    crate::system::open_uri(&microphone_settings_uri())
}

#[cfg(test)]
mod tests {
    use super::{STORE, check_with, denied, in_key, microphone_settings_uri, read_values};
    use crate::system::wide;
    use std::io;
    use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
    use windows_sys::Win32::System::Registry::{
        HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE, REG_DWORD, REG_SZ, RegDeleteKeyW, RegDeleteTreeW,
        RegSetKeyValueW,
    };

    /// A test's own key under `HKCU\Software`, standing in for the consent key; deleted when dropped, also after a
    /// failed assert. The tests never read or write the real consent store.
    struct TestKey(String);

    impl TestKey {
        fn new() -> TestKey {
            static NEXT: AtomicU32 = AtomicU32::new(0);
            let nanos = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos();
            TestKey(format!(
                r"Software\{}-tests-consent-{}-{nanos}-{}",
                crate::login::value_name(),
                std::process::id(),
                NEXT.fetch_add(1, Ordering::SeqCst)
            ))
        }

        /// Sets `Value` under `subkey` of this key, as Settings would.
        fn set(&self, subkey: &str, kind: u32, data: &[u8]) {
            let key = wide(&format!(r"{}{subkey}", self.0));
            let name = wide("Value");
            // SAFETY: both names are NUL-terminated, and `data` is valid for its length.
            let status = unsafe {
                RegSetKeyValueW(
                    HKEY_CURRENT_USER,
                    key.as_ptr(),
                    name.as_ptr(),
                    kind,
                    data.as_ptr().cast(),
                    data.len() as u32,
                )
            };
            assert_eq!(status, 0);
        }

        fn set_text(&self, subkey: &str, text: &str) {
            let bytes: Vec<u8> = wide(text)
                .iter()
                .flat_map(|unit| unit.to_le_bytes())
                .collect();
            self.set(subkey, REG_SZ, &bytes);
        }
    }

    impl Drop for TestKey {
        fn drop(&mut self) {
            let root = wide(&self.0);
            // SAFETY: the NUL-terminated name of this test's own key.
            unsafe {
                RegDeleteTreeW(HKEY_CURRENT_USER, root.as_ptr());
                RegDeleteKeyW(HKEY_CURRENT_USER, root.as_ptr());
            }
        }
    }

    fn text(value: &str) -> Option<String> {
        Some(value.to_string())
    }

    // spec: setup R20
    #[test]
    fn any_switch_that_reads_deny_turns_access_off() {
        assert!(!denied(&[None, None, None, None]), "no store at all");
        assert!(!denied(&[
            text("Allow"),
            text("Allow"),
            text("Allow"),
            None
        ]));
        assert!(
            denied(&[text("Allow"), None, text("Allow"), text("Deny")]),
            "desktop apps off"
        );
        assert!(
            denied(&[text("Deny"), None, text("Allow"), text("Allow")]),
            "the device off"
        );
        assert!(denied(&[None, None, text("deny"), None]), "in any case");
        assert!(
            !denied(&[text(""), text("Prompt"), text("Denied"), None]),
            "any other text"
        );
    }

    // spec: setup R20
    #[test]
    fn the_device_and_the_user_each_have_the_key_and_its_desktop_apps_subkey() {
        let places = in_key(HKEY_LOCAL_MACHINE, STORE);
        assert_eq!(places.len(), 2);
        assert_eq!(places[0].0, HKEY_LOCAL_MACHINE);
        assert_eq!(places[0].1, STORE);
        assert_eq!(places[1].1, format!(r"{STORE}\NonPackaged"));
        assert!(STORE.ends_with(r"CapabilityAccessManager\ConsentStore\microphone"));
    }

    // spec: setup R20
    #[test]
    fn the_values_are_read_from_the_registry_and_a_missing_one_is_none() {
        let key = TestKey::new();
        let places = in_key(HKEY_CURRENT_USER, &key.0);
        assert_eq!(read_values(&places).unwrap(), [None, None], "no key yet");
        key.set_text("", "Allow");
        assert_eq!(read_values(&places).unwrap(), [text("Allow"), None]);
        key.set_text(r"\NonPackaged", "Deny");
        let values = read_values(&places).unwrap();
        assert_eq!(values, [text("Allow"), text("Deny")]);
        assert!(denied(&values));
        // A value that is not a string is no switch.
        key.set(r"\NonPackaged", REG_DWORD, &1u32.to_le_bytes());
        assert_eq!(read_values(&places).unwrap(), [text("Allow"), None]);
    }

    // spec: setup R20
    #[test]
    fn a_check_tells_when_access_came_back_on() {
        let last = AtomicBool::new(false);
        let values = |value: &'static str| move || Ok(vec![text(value)]);
        assert_eq!(check_with(values("Allow"), &last), (false, false));
        assert_eq!(
            check_with(values("Deny"), &last),
            (true, false),
            "turned off"
        );
        assert_eq!(
            check_with(values("Deny"), &last),
            (true, false),
            "still off"
        );
        assert_eq!(
            check_with(values("Allow"), &last),
            (false, true),
            "back on: the failed test runs again"
        );
        assert_eq!(check_with(values("Allow"), &last), (false, false), "once");
        // A store that cannot be read is not a denial.
        let unreadable = || Err(io::Error::from(io::ErrorKind::PermissionDenied));
        assert_eq!(check_with(unreadable, &last), (false, false));
        assert_eq!(check_with(values("Deny"), &last), (true, false));
        assert_eq!(check_with(unreadable, &last), (false, true));
    }

    // spec: setup R20
    #[test]
    fn the_cards_button_opens_the_page_named_in_shared_config() {
        let setup: serde_json::Value =
            serde_json::from_str(include_str!("../../../../shared/config/setup.json")).unwrap();
        let uri = setup["microphoneSettingsUri"].as_str().unwrap();
        assert_eq!(uri, "ms-settings:privacy-microphone");
        assert_eq!(microphone_settings_uri(), uri);
    }
}
