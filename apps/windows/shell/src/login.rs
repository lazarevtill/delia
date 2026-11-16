// Spec: docs/specs/setup.md
//! Launch at login (setup R18): Delia's value under the user's `Run` key, Explorer's record of whether the user
//! turned it off, which Delia reads and never writes, and the uninstaller's mark that it removed the value.

use crate::notes::NotesState;
use crate::strings::s;
use crate::system::{read, result, wide};
use delia_core::log::log;
use delia_store::DataDir;
use delia_store::settings::{Settings, save_settings};
use std::io;
use std::os::windows::ffi::OsStrExt;
use std::path::Path;
use tauri::{AppHandle, Emitter, Manager};
use windows_sys::Win32::Foundation::ERROR_FILE_NOT_FOUND;
use windows_sys::Win32::System::Registry::{
    HKEY_CURRENT_USER, REG_BINARY, REG_SZ, RegDeleteKeyValueW, RegSetKeyValueW,
};

/// The argument that marks a launch at login: it starts in the tray with no window (setup R18).
pub(crate) const LOGIN_ARG: &str = "--login";

/// The file the uninstaller leaves in the data folder when it removed Delia's value (`shell/installer-hooks.nsh`), so
/// a Delia installed again registers again (R18).
pub(crate) const REMOVED_MARK: &str = "launch-at-login.removed";

/// The event the window hears when setup wrote Delia's value or the switch changed it, so the Settings switch reads it
/// again (R19).
const LOGIN_CHANGED: &str = "login-changed";

/// Two keys under `HKEY_CURRENT_USER`: the programs Windows starts at login, and Explorer's record of which of them
/// the user turned off. Tests point both at a throwaway key.
pub(crate) struct Keys {
    run: String,
    approved: String,
}

impl Keys {
    pub(crate) fn windows() -> Keys {
        Keys {
            run: r"Software\Microsoft\Windows\CurrentVersion\Run".into(),
            approved: r"Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run"
                .into(),
        }
    }
}

/// The name of Delia's value: the identifier from shared config, which no other program's value has.
pub(crate) fn value_name() -> String {
    let app: serde_json::Value =
        serde_json::from_str(include_str!("../../../../shared/config/app.json"))
            .expect("shared/config/app.json is valid; a test reads it");
    app["identifier"]
        .as_str()
        .expect("shared/config/app.json holds identifier")
        .into()
}

/// `"<exe>" --login`: the path quoted, since it may hold spaces; a Windows path never holds a quote.
pub(crate) fn command(exe: &Path) -> Vec<u16> {
    "\"".encode_utf16()
        .chain(exe.as_os_str().encode_wide())
        .chain(format!("\" {LOGIN_ARG}").encode_utf16())
        .collect()
}

/// Whether this launch was started at login.
pub(crate) fn is_login_launch(args: &[String]) -> bool {
    args.iter().any(|arg| arg == LOGIN_ARG)
}

/// Launch at login as Windows will do it, which the Settings switch shows (R19).
#[derive(Debug, PartialEq)]
enum Status {
    /// Delia's value is there and the user has not turned it off.
    On,
    /// Delia has no value.
    Off,
    /// Delia's value is there, but the user turned it off in Task Manager or Settings > Apps > Startup.
    WindowsOff,
}

impl Status {
    /// The name the window reads.
    fn as_str(&self) -> &'static str {
        match self {
            Status::On => "on",
            Status::Off => "off",
            Status::WindowsOff => "windowsOff",
        }
    }
}

fn status(keys: &Keys, name: &str) -> io::Result<Status> {
    Ok(match read_both(keys, name)? {
        (None, _) => Status::Off,
        (Some(_), true) => Status::WindowsOff,
        (Some(_), false) => Status::On,
    })
}

/// R19: the switch. The choice is recorded first (R18), so one that cannot be saved changes nothing; then on writes
/// the value with the running exe and off removes it. Explorer's record stays as it is either way. `ended` runs once
/// the change is over, also when it failed after a write, so a Settings page opened meanwhile reads Windows again.
fn switch(
    keys: &Keys,
    name: &str,
    command: &[u16],
    on: bool,
    settings: &mut Settings,
    dir: &DataDir,
    ended: &mut dyn FnMut(),
) -> io::Result<Status> {
    let result = (|| {
        if !settings.launch_at_login_registered {
            let mut changed = settings.clone();
            changed.launch_at_login_registered = true;
            save_settings(dir, &changed)?;
            *settings = changed;
        }
        // The user's own choice: the uninstaller's mark may no longer register Delia again once setup completes.
        match std::fs::remove_file(dir.root().join(REMOVED_MARK)) {
            Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e),
            _ => {}
        }
        if on {
            write(keys, name, command)?;
        } else {
            remove(keys, name)?;
        }
        status(keys, name)
    })();
    ended();
    result
}

/// Removes Delia's value, if it is there. Explorer's record is left as it is.
fn remove(keys: &Keys, name: &str) -> io::Result<()> {
    let (subkey, name) = (wide(&keys.run), wide(name));
    // SAFETY: both names are NUL-terminated.
    match unsafe { RegDeleteKeyValueW(HKEY_CURRENT_USER, subkey.as_ptr(), name.as_ptr()) } {
        ERROR_FILE_NOT_FOUND => Ok(()),
        status => result(status),
    }
}

/// The Settings page where Windows keeps the user's own switch: Settings > Apps > Startup.
fn startup_apps_uri() -> String {
    let setup: serde_json::Value =
        serde_json::from_str(include_str!("../../../../shared/config/setup.json"))
            .expect("shared/config/setup.json is valid; a test reads it");
    setup["startupAppsUri"]
        .as_str()
        .expect("shared/config/setup.json holds startupAppsUri")
        .into()
}

/// R19: the switch's state, read from Windows each time.
#[tauri::command(async)]
pub fn login_get() -> Result<&'static str, String> {
    status(&Keys::windows(), &value_name())
        .map(|status| status.as_str())
        .map_err(|e| s::error_unexpected(&e.to_string()))
}

/// R19: turns launch at login on or off; returns the state Windows now has, and tells every page it changed.
#[tauri::command(async)]
pub fn login_set(
    app: AppHandle,
    notes: tauri::State<NotesState>,
    on: bool,
) -> Result<&'static str, String> {
    let exe = std::env::current_exe().map_err(|e| s::settings_error_save(&e.to_string()))?;
    let mut settings = notes.settings.lock().unwrap();
    switch(
        &Keys::windows(),
        &value_name(),
        &command(&exe),
        on,
        &mut settings,
        &notes.data_dir,
        &mut || {
            let _ = app.emit(LOGIN_CHANGED, ());
        },
    )
    .map(|status| status.as_str())
    .map_err(|e| s::settings_error_save(&e.to_string()))
}

/// R19: opens Windows' own switch. On the main thread, whose COM the shell call may need.
#[tauri::command]
pub fn login_open_startup_apps() -> Result<(), String> {
    crate::system::open_uri(&startup_apps_uri())
}

/// Delia's value's command, and whether Explorer records that the user turned it off. Explorer keeps 12 bytes: a
/// first byte of 02 or 06 is on, 03 or 07 off, so an odd one is off; then when it was turned off. No record is on.
fn read_both(keys: &Keys, name: &str) -> io::Result<(Option<Vec<u16>>, bool)> {
    let run = read(HKEY_CURRENT_USER, &keys.run, name)?.map(|(_, bytes)| {
        let mut units: Vec<u16> = bytes
            .as_chunks::<2>()
            .0
            .iter()
            .map(|pair| u16::from_le_bytes(*pair))
            .collect();
        while units.last() == Some(&0) {
            units.pop();
        }
        units
    });
    let turned_off = read(HKEY_CURRENT_USER, &keys.approved, name)?.is_some_and(|(kind, bytes)| {
        kind == REG_BINARY && bytes.first().is_some_and(|first| first & 1 == 1)
    });
    Ok((run, turned_off))
}

/// Writes Delia's value with `command`, as a string.
fn write(keys: &Keys, name: &str, command: &[u16]) -> io::Result<()> {
    let (subkey, name) = (wide(&keys.run), wide(name));
    let data: Vec<u16> = command.iter().copied().chain([0]).collect();
    // SAFETY: both names are NUL-terminated, and `data` is valid for the byte length given.
    let status = unsafe {
        RegSetKeyValueW(
            HKEY_CURRENT_USER,
            subkey.as_ptr(),
            name.as_ptr(),
            REG_SZ,
            data.as_ptr().cast(),
            (data.len() * 2) as u32,
        )
    };
    result(status)
}

/// Whether Delia writes its command now, given its value's command and whether Explorer records it as turned off.
/// The first time, Delia registers unless the user turned it off; after that it never adds the value again, and only
/// keeps a value that is on pointing at the running exe.
fn write_needed(
    run: Option<&[u16]>,
    turned_off: bool,
    registered_once: bool,
    command: &[u16],
) -> bool {
    match run {
        _ if turned_off => false,
        None => !registered_once,
        Some(current) => !registered_once || current != command,
    }
}

/// Each time setup is complete: registers the first time, then keeps the value on the running exe while it is on.
/// The record that it registered is saved after the value, so a failed write is tried again at the next launch. A
/// value the uninstaller removed, as its mark in the data folder says, is registered again as the first time, unless
/// the user turned it off; the mark goes once the value is written or not needed. Answers whether Delia's value was
/// written, so the Settings switch can read it again (R19).
fn settle(
    keys: &Keys,
    name: &str,
    command: &[u16],
    settings: &mut Settings,
    dir: &DataDir,
) -> io::Result<bool> {
    // Recording R28: whether Delia registered once is in a file this launch could not read, so the value stays as it is.
    if settings.unreadable {
        return Ok(false);
    }
    let (run, turned_off) = read_both(keys, name)?;
    let mark = dir.root().join(REMOVED_MARK);
    let removed_by_uninstall = mark.exists();
    let written = write_needed(
        run.as_deref(),
        turned_off,
        settings.launch_at_login_registered && !removed_by_uninstall,
        command,
    );
    if written {
        write(keys, name, command)?;
    }
    if removed_by_uninstall && let Err(e) = std::fs::remove_file(&mark) {
        log(
            "could not remove the uninstaller's launch at login mark",
            &[("error", &e)],
        );
    }
    if !settings.launch_at_login_registered {
        let mut changed = settings.clone();
        changed.launch_at_login_registered = true;
        // Memory takes the record only once it is saved, so the switch still saves a choice first (R19); the next
        // launch, reading the old file, registers again.
        match save_settings(dir, &changed) {
            Ok(()) => *settings = changed,
            Err(e) => log(
                "could not save that launch at login was registered",
                &[("error", &e)],
            ),
        }
    }
    Ok(written)
}

/// R18 for the running app, each time setup is complete: at launch, and when the last step finishes.
pub(crate) fn setup_complete(app: &AppHandle) {
    let Some(notes) = app.try_state::<NotesState>() else {
        return;
    };
    let exe = match std::env::current_exe() {
        Ok(exe) => exe,
        Err(e) => {
            log(
                "could not find delia.exe for launch at login",
                &[("error", &e)],
            );
            return;
        }
    };
    // The settings lock also keeps two steps finishing at once from registering twice.
    let mut settings = notes.settings.lock().unwrap();
    match settle(
        &Keys::windows(),
        &value_name(),
        &command(&exe),
        &mut settings,
        &notes.data_dir,
    ) {
        // R19: an open Settings page reads the switch again.
        Ok(true) => {
            let _ = app.emit(LOGIN_CHANGED, ());
        }
        Ok(false) => {}
        Err(e) => log("could not register launch at login", &[("error", &e)]),
    }
}

#[cfg(test)]
mod tests {
    use super::{
        Keys, LOGIN_ARG, REMOVED_MARK, Status, command, is_login_launch, read_both, settle,
        startup_apps_uri, status, switch, value_name, write, write_needed,
    };
    use delia_store::DataDir;
    use delia_store::settings::{Settings, load_settings};
    use std::path::Path;
    use std::sync::atomic::{AtomicU32, Ordering};
    use windows_sys::Win32::Foundation::ERROR_FILE_NOT_FOUND;
    use windows_sys::Win32::System::Registry::{
        HKEY, HKEY_CURRENT_USER, KEY_READ, REG_BINARY, REG_DWORD, RegCloseKey, RegDeleteKeyValueW,
        RegDeleteKeyW, RegDeleteTreeW, RegOpenKeyExW, RegSetKeyValueW,
    };

    fn wide(text: &str) -> Vec<u16> {
        text.encode_utf16().chain([0]).collect()
    }

    fn units(text: &str) -> Vec<u16> {
        text.encode_utf16().collect()
    }

    /// The tests' own keys under `HKCU\Software\<identifier>-tests\<random>`, deleted when dropped, also after a
    /// failed assert. The tests never read or write the real Run keys.
    /// A test's own key under `HKCU\Software`, holding its Run and Explorer keys. Each test has its own top key, so
    /// one test's cleanup never deletes a key another test is writing under.
    struct TestKeys {
        keys: Keys,
        root: String,
    }

    impl TestKeys {
        fn new() -> TestKeys {
            static NEXT: AtomicU32 = AtomicU32::new(0);
            let nanos = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos();
            let root = format!(
                r"Software\{}-tests-{}-{nanos}-{}",
                value_name(),
                std::process::id(),
                NEXT.fetch_add(1, Ordering::SeqCst)
            );
            TestKeys {
                keys: Keys {
                    run: format!(r"{root}\Run"),
                    approved: format!(r"{root}\StartupApproved\Run"),
                },
                root,
            }
        }

        /// Sets Explorer's record for `name`, as Task Manager would.
        fn approve(&self, name: &str, kind: u32, bytes: &[u8]) {
            let (subkey, name) = (wide(&self.keys.approved), wide(name));
            // SAFETY: both names are NUL-terminated, and `bytes` is valid for its length.
            let status = unsafe {
                RegSetKeyValueW(
                    HKEY_CURRENT_USER,
                    subkey.as_ptr(),
                    name.as_ptr(),
                    kind,
                    bytes.as_ptr().cast(),
                    bytes.len() as u32,
                )
            };
            assert_eq!(status, 0);
        }

        /// Deletes the Run value `name`, as a user would in the Registry Editor.
        fn delete_by_hand(&self, name: &str) {
            let (subkey, name) = (wide(&self.keys.run), wide(name));
            // SAFETY: both names are NUL-terminated.
            let status =
                unsafe { RegDeleteKeyValueW(HKEY_CURRENT_USER, subkey.as_ptr(), name.as_ptr()) };
            assert_eq!(status, 0);
        }
    }

    impl Drop for TestKeys {
        fn drop(&mut self) {
            let root = wide(&self.root);
            // SAFETY: the NUL-terminated name of this test's own key.
            unsafe {
                RegDeleteTreeW(HKEY_CURRENT_USER, root.as_ptr());
                RegDeleteKeyW(HKEY_CURRENT_USER, root.as_ptr());
            }
        }
    }

    fn key_exists(subkey: &str) -> bool {
        let subkey = wide(subkey);
        let mut key: HKEY = std::ptr::null_mut();
        // SAFETY: a NUL-terminated name and a valid out pointer; the key is closed when it opened.
        let status =
            unsafe { RegOpenKeyExW(HKEY_CURRENT_USER, subkey.as_ptr(), 0, KEY_READ, &mut key) };
        if status == 0 {
            unsafe { RegCloseKey(key) };
        }
        assert!(status == 0 || status == ERROR_FILE_NOT_FOUND);
        status == 0
    }

    fn data_dir(name: &str) -> DataDir {
        let root = std::env::temp_dir().join(format!("delia-login-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        DataDir::at(root).unwrap()
    }

    // spec: setup R18
    #[test]
    fn the_uninstaller_removes_the_value_named_by_the_identifier_and_marks_the_data_folder() {
        let conf: serde_json::Value =
            serde_json::from_str(include_str!("../tauri.conf.json")).unwrap();
        assert_eq!(conf["identifier"].as_str(), Some(value_name().as_str()));
        assert_eq!(
            conf["bundle"]["windows"]["nsis"]["installerHooks"].as_str(),
            Some("./installer-hooks.nsh")
        );
        let hooks = include_str!("../installer-hooks.nsh");
        assert!(hooks.contains("!macro NSIS_HOOK_POSTUNINSTALL"));
        assert!(hooks.contains(
            r#"DeleteRegValue HKCU "Software\Microsoft\Windows\CurrentVersion\Run" "${BUNDLEID}""#
        ));
        assert!(hooks.contains(&format!(r#""$LOCALAPPDATA\${{BUNDLEID}}\{REMOVED_MARK}""#)));
        assert!(
            hooks.contains("${If} $UpdateMode <> 1"),
            "an update keeps the value"
        );
    }

    // spec: setup R18
    #[test]
    fn a_value_the_uninstaller_removed_is_registered_again_unless_the_user_turned_it_off() {
        for (turned_off, registered_again) in [(false, true), (true, false)] {
            let keys = TestKeys::new();
            let dir = data_dir(&format!("uninstall-mark-{turned_off}"));
            let name = value_name();
            let exe = command(Path::new(r"C:\Users\a\AppData\Local\Delia\delia.exe"));
            if turned_off {
                keys.approve(&name, REG_BINARY, &[0x03, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
            }
            let mark = dir.root().join(REMOVED_MARK);
            std::fs::write(&mark, b"").unwrap();
            let mut settings = Settings {
                launch_at_login_registered: true,
                ..Settings::default()
            };
            assert_eq!(
                settle(&keys.keys, &name, &exe, &mut settings, &dir).unwrap(),
                registered_again,
                "turned off: {turned_off}"
            );
            assert_eq!(
                read_both(&keys.keys, &name).unwrap().0.is_some(),
                registered_again
            );
            assert!(!mark.exists(), "the mark goes");
            // Without the mark, a value that is gone is the user's choice.
            if registered_again {
                keys.delete_by_hand(&name);
                assert!(!settle(&keys.keys, &name, &exe, &mut settings, &dir).unwrap());
                assert!(read_both(&keys.keys, &name).unwrap().0.is_none());
            }
        }
    }

    // spec: setup R18 R19
    #[test]
    fn the_switch_takes_the_uninstallers_mark_away_so_setup_never_undoes_the_users_choice() {
        let keys = TestKeys::new();
        let dir = data_dir("uninstall-mark-switch");
        let name = value_name();
        let exe = command(Path::new(r"C:\Users\a\AppData\Local\Delia\delia.exe"));
        let mark = dir.root().join(REMOVED_MARK);
        std::fs::write(&mark, b"").unwrap();
        let mut settings = Settings {
            launch_at_login_registered: true,
            ..Settings::default()
        };
        // Reinstalled, setup not complete yet: the user turns it on, then off.
        for on in [true, false] {
            switch(&keys.keys, &name, &exe, on, &mut settings, &dir, &mut || {}).unwrap();
        }
        assert!(!mark.exists(), "the switch took the mark");
        assert!(!settle(&keys.keys, &name, &exe, &mut settings, &dir).unwrap());
        assert!(
            read_both(&keys.keys, &name).unwrap().0.is_none(),
            "still off"
        );
    }

    // spec: setup R18
    #[test]
    fn the_value_is_named_by_the_identifier_and_runs_the_quoted_exe_at_login() {
        let app: serde_json::Value =
            serde_json::from_str(include_str!("../../../../shared/config/app.json")).unwrap();
        assert_eq!(value_name(), app["identifier"].as_str().unwrap());
        assert_eq!(
            command(Path::new(r"C:\Program Files\Delia\delia.exe")),
            units(r#""C:\Program Files\Delia\delia.exe" --login"#)
        );
        assert!(is_login_launch(&["delia.exe".into(), LOGIN_ARG.into()]));
        assert!(!is_login_launch(&["delia.exe".into()]));
        assert!(!is_login_launch(&["delia.exe".into(), "--login-x".into()]));
    }

    // spec: setup R18
    #[test]
    fn explorers_first_byte_tells_whether_the_user_turned_it_off() {
        let test = TestKeys::new();
        let name = value_name();
        assert_eq!(
            read_both(&test.keys, &name).unwrap(),
            (None, false),
            "no keys at all"
        );
        let ours = units(r#""C:\Delia\delia.exe" --login"#);
        write(&test.keys, &name, &ours).unwrap();
        assert_eq!(
            read_both(&test.keys, &name).unwrap(),
            (Some(ours.clone()), false),
            "no record from Explorer: on"
        );
        let stamp = [0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80];
        for (first, off) in [(0x02, false), (0x06, false), (0x03, true), (0x07, true)] {
            let mut bytes = vec![first, 0, 0, 0];
            bytes.extend(stamp);
            test.approve(&name, REG_BINARY, &bytes);
            assert_eq!(
                read_both(&test.keys, &name).unwrap(),
                (Some(ours.clone()), off),
                "{first:#04x}"
            );
        }
        test.approve(&name, REG_BINARY, &[]);
        assert!(!read_both(&test.keys, &name).unwrap().1, "empty");
        test.approve(&name, REG_DWORD, &3u32.to_le_bytes());
        assert!(!read_both(&test.keys, &name).unwrap().1, "not binary");
        test.approve(&name, REG_BINARY, &[0x03, 0, 0, 0]);
        test.delete_by_hand(&name);
        assert_eq!(
            read_both(&test.keys, &name).unwrap(),
            (None, true),
            "Explorer keeps its record after the value is gone"
        );
    }

    // spec: setup R18
    #[test]
    fn writing_touches_only_delias_value() {
        let test = TestKeys::new();
        let name = value_name();
        let other = units(r#""C:\Other\other.exe""#);
        write(&test.keys, "Other", &other).unwrap();
        test.approve(
            "Other",
            REG_BINARY,
            &[0x03, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
        );
        write(&test.keys, &name, &units(r#""C:\Old\delia.exe" --login"#)).unwrap();
        write(&test.keys, &name, &units(r#""C:\New\delia.exe" --login"#)).unwrap();
        assert_eq!(read_both(&test.keys, "Other").unwrap(), (Some(other), true));
    }

    // spec: setup R18
    #[test]
    fn delia_registers_once_and_then_only_follows_its_exe_while_on() {
        let now = units(r#""C:\New\delia.exe" --login"#);
        let old = units(r#""C:\Old\delia.exe" --login"#);
        // Never registered yet: write, unless Explorer records the user turned it off, even with no value left.
        assert!(write_needed(None, false, false, &now));
        assert!(write_needed(Some(&old), false, false, &now));
        assert!(!write_needed(None, true, false, &now));
        assert!(!write_needed(Some(&old), true, false, &now));
        // Registered once: a value that is gone stays gone, and one that is on follows the exe.
        assert!(!write_needed(None, false, true, &now));
        assert!(!write_needed(Some(&old), true, true, &now));
        assert!(write_needed(Some(&old), false, true, &now));
        assert!(!write_needed(Some(&now), false, true, &now));
    }

    // spec: setup R18 recording R28
    #[test]
    fn settings_another_program_held_at_launch_leave_launch_at_login_as_it_is() {
        let test = TestKeys::new();
        let dir = data_dir("settle-unreadable");
        let name = value_name();
        let now = units(r#""C:\New\delia.exe" --login"#);
        let mut settings = Settings {
            unreadable: true,
            ..Settings::default()
        };
        assert!(!settle(&test.keys, &name, &now, &mut settings, &dir).unwrap());
        assert_eq!(read_both(&test.keys, &name).unwrap(), (None, false));
        assert!(!settings.launch_at_login_registered);
        assert!(!dir.root().join("settings.json").exists());
    }

    // spec: setup R18
    #[test]
    fn setup_complete_registers_once_records_it_and_never_adds_it_again() {
        let test = TestKeys::new();
        let dir = data_dir("settle");
        let name = value_name();
        let old = units(r#""C:\Old\delia.exe" --login"#);
        let now = units(r#""C:\New\delia.exe" --login"#);
        let mut settings = Settings::default();

        assert!(
            settle(&test.keys, &name, &old, &mut settings, &dir).unwrap(),
            "registered: the window hears of it"
        );
        assert_eq!(
            read_both(&test.keys, &name).unwrap(),
            (Some(old.clone()), false)
        );
        assert!(settings.launch_at_login_registered);
        assert!(
            !settle(&test.keys, &name, &old, &mut settings, &dir).unwrap(),
            "nothing to write the second time"
        );
        assert!(
            load_settings(&dir).launch_at_login_registered,
            "the record is saved"
        );

        // A new version in another folder: the value follows it.
        assert!(settle(&test.keys, &name, &now, &mut settings, &dir).unwrap());
        assert_eq!(
            read_both(&test.keys, &name).unwrap(),
            (Some(now.clone()), false)
        );

        // Turned off in Task Manager: the value stays on the exe it had, and Explorer's record as it is.
        let off = [0x03, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8];
        test.approve(&name, REG_BINARY, &off);
        assert!(!settle(&test.keys, &name, &old, &mut settings, &dir).unwrap());
        assert_eq!(
            read_both(&test.keys, &name).unwrap(),
            (Some(now.clone()), true)
        );

        // Turned on again in Task Manager, then deleted by hand: never added again, also at the next launch.
        test.approve(&name, REG_BINARY, &[0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
        test.delete_by_hand(&name);
        settle(&test.keys, &name, &now, &mut settings, &dir).unwrap();
        let mut next_launch = load_settings(&dir);
        settle(&test.keys, &name, &now, &mut next_launch, &dir).unwrap();
        assert_eq!(read_both(&test.keys, &name).unwrap(), (None, false));
        let _ = std::fs::remove_dir_all(dir.root());
    }

    // spec: setup R18
    #[test]
    fn a_user_who_turned_it_off_before_is_not_registered_on_a_fresh_data_folder() {
        let test = TestKeys::new();
        let dir = data_dir("fresh");
        let name = value_name();
        test.approve(&name, REG_BINARY, &[0x03, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8]);
        let mut settings = Settings::default();
        settle(
            &test.keys,
            &name,
            &units("\"x\" --login"),
            &mut settings,
            &dir,
        )
        .unwrap();
        assert_eq!(
            read_both(&test.keys, &name).unwrap(),
            (None, true),
            "nothing written"
        );
        assert!(settings.launch_at_login_registered);
        let _ = std::fs::remove_dir_all(dir.root());
    }

    // spec: setup R18 R19
    #[test]
    fn a_registration_whose_record_cannot_be_saved_still_needs_the_choice_saved() {
        let test = TestKeys::new();
        let dir = data_dir("settle-unsaved");
        let name = value_name();
        std::fs::create_dir(dir.root().join("settings.json")).unwrap();
        let ours = units("\"x\" --login");
        let mut settings = Settings::default();
        assert!(settle(&test.keys, &name, &ours, &mut settings, &dir).unwrap());
        assert_eq!(
            read_both(&test.keys, &name).unwrap(),
            (Some(ours.clone()), false)
        );
        assert!(
            !settings.launch_at_login_registered,
            "not saved, so not taken in memory either"
        );
        // Turning it off now cannot be recorded, so it changes nothing: the next launch would register again.
        assert!(
            switch(
                &test.keys,
                &name,
                &ours,
                false,
                &mut settings,
                &dir,
                &mut || {}
            )
            .is_err()
        );
        assert_eq!(read_both(&test.keys, &name).unwrap(), (Some(ours), false));
        let _ = std::fs::remove_dir_all(dir.root());
    }

    // spec: setup R19
    #[test]
    fn every_change_of_the_switch_is_announced_when_it_ends_also_one_that_failed() {
        let test = TestKeys::new();
        let dir = data_dir("announced");
        let name = value_name();
        let ours = units("\"x\" --login");
        let mut settings = Settings::default();
        let mut heard = 0;
        switch(
            &test.keys,
            &name,
            &ours,
            true,
            &mut settings,
            &dir,
            &mut || heard += 1,
        )
        .unwrap();
        assert_eq!(
            heard, 1,
            "a page opened during the change reads Windows again"
        );
        std::fs::remove_dir_all(dir.root()).unwrap();
        std::fs::create_dir_all(dir.root().join("settings.json")).unwrap();
        settings.launch_at_login_registered = false;
        assert!(
            switch(
                &test.keys,
                &name,
                &ours,
                false,
                &mut settings,
                &dir,
                &mut || heard += 1
            )
            .is_err()
        );
        assert_eq!(heard, 2, "a failed change is announced too");
        let _ = std::fs::remove_dir_all(dir.root());
    }

    // spec: setup R19
    #[test]
    fn the_switch_shows_on_off_or_turned_off_in_windows() {
        let test = TestKeys::new();
        let name = value_name();
        assert_eq!(status(&test.keys, &name).unwrap(), Status::Off);
        test.approve(&name, REG_BINARY, &[0x03, 0, 0, 0, 1, 2, 3, 4, 5, 6, 7, 8]);
        assert_eq!(
            status(&test.keys, &name).unwrap(),
            Status::Off,
            "no value to start: off, though Explorer kept a record"
        );
        write(&test.keys, &name, &units("\"x\" --login")).unwrap();
        assert_eq!(status(&test.keys, &name).unwrap(), Status::WindowsOff);
        test.approve(&name, REG_BINARY, &[0x02, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
        assert_eq!(status(&test.keys, &name).unwrap(), Status::On);
        assert_eq!(
            [Status::On, Status::Off, Status::WindowsOff].map(|s| s.as_str()),
            ["on", "off", "windowsOff"],
            "the names the window reads"
        );
    }

    // spec: setup R18 R19
    #[test]
    fn the_switch_records_the_choice_first_and_changes_only_delias_value() {
        let test = TestKeys::new();
        let dir = data_dir("switch");
        let name = value_name();
        let ours = units(r#""C:\Delia\delia.exe" --login"#);
        let other = units(r#""C:\Other\other.exe""#);
        write(&test.keys, "Other", &other).unwrap();
        let mut settings = Settings::default();

        // Off before setup is complete: recorded, so completing setup does not add it.
        let off = switch(
            &test.keys,
            &name,
            &ours,
            false,
            &mut settings,
            &dir,
            &mut || {},
        )
        .unwrap();
        assert_eq!(off, Status::Off);
        assert!(load_settings(&dir).launch_at_login_registered);
        settle(&test.keys, &name, &ours, &mut settings, &dir).unwrap();
        assert_eq!(status(&test.keys, &name).unwrap(), Status::Off);

        // On writes the running exe; off removes only Delia's value.
        let on = switch(
            &test.keys,
            &name,
            &ours,
            true,
            &mut settings,
            &dir,
            &mut || {},
        )
        .unwrap();
        assert_eq!(on, Status::On);
        assert_eq!(
            read_both(&test.keys, &name).unwrap(),
            (Some(ours.clone()), false)
        );
        switch(
            &test.keys,
            &name,
            &ours,
            false,
            &mut settings,
            &dir,
            &mut || {},
        )
        .unwrap();
        assert_eq!(read_both(&test.keys, &name).unwrap(), (None, false));
        assert_eq!(
            read_both(&test.keys, "Other").unwrap(),
            (Some(other), false)
        );

        // Turned off in Windows: on adds the value for Windows' own switch, and leaves Explorer's record as it is.
        let record = [0x03, 0, 0, 0, 9, 8, 7, 6, 5, 4, 3, 2];
        test.approve(&name, REG_BINARY, &record);
        let on = switch(
            &test.keys,
            &name,
            &ours,
            true,
            &mut settings,
            &dir,
            &mut || {},
        )
        .unwrap();
        assert_eq!(on, Status::WindowsOff);
        assert_eq!(
            super::read(HKEY_CURRENT_USER, &test.keys.approved, &name).unwrap(),
            Some((REG_BINARY, record.to_vec()))
        );
        let _ = std::fs::remove_dir_all(dir.root());
    }

    // spec: setup R19
    #[test]
    fn a_choice_that_cannot_be_recorded_changes_nothing() {
        let test = TestKeys::new();
        let dir = data_dir("unsaved");
        let name = value_name();
        std::fs::create_dir(dir.root().join("settings.json")).unwrap();
        let mut settings = Settings::default();
        let ours = units("\"x\" --login");
        assert!(
            switch(
                &test.keys,
                &name,
                &ours,
                true,
                &mut settings,
                &dir,
                &mut || {}
            )
            .is_err()
        );
        assert!(!settings.launch_at_login_registered);
        assert_eq!(read_both(&test.keys, &name).unwrap(), (None, false));
        let _ = std::fs::remove_dir_all(dir.root());
    }

    // spec: setup R19
    #[test]
    fn windows_own_switch_is_named_in_shared_config() {
        let setup: serde_json::Value =
            serde_json::from_str(include_str!("../../../../shared/config/setup.json")).unwrap();
        let uri = setup["startupAppsUri"].as_str().unwrap();
        assert!(uri.starts_with("ms-settings:"));
        assert_eq!(startup_apps_uri(), uri);
    }

    // The tests run in parallel: one test's cleanup never takes away a key another test is writing under.
    #[test]
    fn tests_making_and_removing_their_keys_at_once_never_meet() {
        let threads: Vec<_> = (0..16)
            .map(|_| {
                std::thread::spawn(|| {
                    for _ in 0..25 {
                        let test = TestKeys::new();
                        write(&test.keys, &value_name(), &units("\"x\"")).unwrap();
                    }
                })
            })
            .collect();
        for thread in threads {
            thread.join().expect("no test's write failed");
        }
    }

    #[test]
    fn the_tests_keys_are_deleted_afterwards() {
        let root = {
            let test = TestKeys::new();
            write(&test.keys, &value_name(), &units("\"x\"")).unwrap();
            assert!(key_exists(&test.keys.run));
            test.root.clone()
        };
        assert!(!key_exists(&root));
    }
}
