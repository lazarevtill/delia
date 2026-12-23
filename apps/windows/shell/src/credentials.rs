// Spec: docs/specs/summary.md
//! Summary R9: a summary engine's key in Windows' Credential Manager, a generic credential named after the engine and
//! the app's identifier, kept on this computer, with the host it was saved for as its user name (R12). Calendar R9
//! keeps the calendar's client secret and refresh token the same way, and calendar R13 its private link. Nothing else
//! holds them: not the settings, the log, an error or the page.

use crate::system::wide;
use std::io;
use windows_sys::Win32::Foundation::ERROR_NOT_FOUND;
use windows_sys::Win32::Security::Credentials::{
    CRED_PERSIST_LOCAL_MACHINE, CRED_TYPE_GENERIC, CREDENTIALW, CredDeleteW, CredFree, CredReadW,
    CredWriteW,
};

/// R9: the credential that holds the key of the engine `preset`: `summary-<preset>.<identifier>`.
pub(crate) fn target(preset: &str) -> String {
    named(&format!("summary-{preset}"))
}

/// The credential `<name>.<identifier>`.
pub(crate) fn named(name: &str) -> String {
    format!("{name}.{}", crate::login::value_name())
}

/// R9, R12: a saved key and the host it was saved for. It holds the key, so it is never formatted: it has no `Debug`.
pub(crate) struct Saved {
    pub(crate) key: String,
    pub(crate) host: String,
}

/// R9, R12: saves the key, trimmed, for `host`; an empty key removes the credential.
pub(crate) fn save(target: &str, key: &str, host: &str) -> io::Result<()> {
    // A test never touches a key of the person whose computer runs it.
    #[cfg(test)]
    assert!(target.starts_with("delia-test-"), "{target}");
    let key = key.trim();
    if key.is_empty() {
        return delete(target);
    }
    let mut name = wide(target);
    let mut user = wide(host);
    let mut blob = key.as_bytes().to_vec();
    let credential = CREDENTIALW {
        Type: CRED_TYPE_GENERIC,
        TargetName: name.as_mut_ptr(),
        UserName: user.as_mut_ptr(),
        CredentialBlobSize: u32::try_from(blob.len()).map_err(|_| io::ErrorKind::InvalidInput)?,
        CredentialBlob: blob.as_mut_ptr(),
        Persist: CRED_PERSIST_LOCAL_MACHINE,
        ..CREDENTIALW::default()
    };
    // SAFETY: the name and the user name are NUL-terminated and every buffer outlives the call, which copies them.
    if unsafe { CredWriteW(&credential, 0) } == 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

/// R9, R12: the saved key and its host, read when a request is sent; `None` when there is none.
pub(crate) fn read(target: &str) -> io::Result<Option<Saved>> {
    let name = wide(target);
    let mut found: *mut CREDENTIALW = std::ptr::null_mut();
    // SAFETY: the name is NUL-terminated; on success `found` points at a credential that CredFree releases.
    if unsafe { CredReadW(name.as_ptr(), CRED_TYPE_GENERIC, 0, &mut found) } == 0 {
        let error = io::Error::last_os_error();
        return match error.raw_os_error() {
            Some(code) if code == ERROR_NOT_FOUND as i32 => Ok(None),
            _ => Err(error),
        };
    }
    // SAFETY: CredReadW succeeded, so `found`, its blob of `CredentialBlobSize` bytes and its NUL-terminated user name,
    // when there is one, are valid until CredFree.
    let (bytes, host) = unsafe {
        let credential = &*found;
        let blob = match credential.CredentialBlob.is_null() {
            true => Vec::new(),
            false => std::slice::from_raw_parts(
                credential.CredentialBlob,
                credential.CredentialBlobSize as usize,
            )
            .to_vec(),
        };
        let host = match credential.UserName.is_null() {
            true => String::new(),
            false => {
                let mut length = 0;
                while *credential.UserName.add(length) != 0 {
                    length += 1;
                }
                String::from_utf16_lossy(std::slice::from_raw_parts(credential.UserName, length))
            }
        };
        CredFree(found.cast());
        (blob, host)
    };
    let key = String::from_utf8(bytes).map_err(|_| io::Error::from(io::ErrorKind::InvalidData))?;
    Ok(Some(Saved { key, host }))
}

/// R9: removes the credential; one that is not there is removed already.
pub(crate) fn delete(target: &str) -> io::Result<()> {
    // A test never touches a key of the person whose computer runs it.
    #[cfg(test)]
    assert!(target.starts_with("delia-test-"), "{target}");
    let name = wide(target);
    // SAFETY: the name is NUL-terminated.
    if unsafe { CredDeleteW(name.as_ptr(), CRED_TYPE_GENERIC, 0) } == 0 {
        let error = io::Error::last_os_error();
        if error.raw_os_error() != Some(ERROR_NOT_FOUND as i32) {
            return Err(error);
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{delete, read, save, target};

    /// A credential no engine has, removed again by the test.
    fn throwaway(name: &str) -> String {
        format!(
            "delia-test-{}-{name}.{}",
            std::process::id(),
            crate::login::value_name()
        )
    }

    // spec: summary R9
    #[test]
    fn the_key_is_named_after_the_engine_and_the_apps_identifier() {
        assert_eq!(target("anthropic"), "summary-anthropic.cloud.lazarev.delia");
    }

    // spec: summary R9
    #[test]
    fn a_key_is_saved_trimmed_read_back_replaced_and_removed() {
        let target = throwaway("roundtrip");
        let saved = |target: &str| read(target).unwrap().map(|s| (s.key, s.host));
        assert!(saved(&target).is_none());
        save(&target, "  sk-test-1 \r\n", "api.anthropic.com").unwrap();
        assert_eq!(
            saved(&target),
            Some(("sk-test-1".into(), "api.anthropic.com".into()))
        );
        save(&target, "sk-test-2", "llm.example.org").unwrap();
        assert_eq!(
            saved(&target),
            Some(("sk-test-2".into(), "llm.example.org".into()))
        );
        // An empty key removes it, and removing it twice is no error.
        save(&target, " \n", "llm.example.org").unwrap();
        assert!(saved(&target).is_none());
        delete(&target).unwrap();
        assert!(saved(&target).is_none());
    }

    // spec: summary R9
    #[test]
    fn a_key_with_any_text_comes_back_as_it_was_saved() {
        let target = throwaway("unicode");
        save(&target, "ключ-🔑-key", "localhost").unwrap();
        assert_eq!(read(&target).unwrap().unwrap().key, "ключ-🔑-key");
        delete(&target).unwrap();
    }
}
