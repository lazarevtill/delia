// Spec: docs/specs/summary.md
//! Summary R9: a summary engine's key in Windows' Credential Manager, a generic credential named after the engine and
//! the app's identifier, kept on this computer. Nothing else holds it: not the settings, the log, an error or the page.

use crate::system::wide;
use std::io;
use windows_sys::Win32::Foundation::ERROR_NOT_FOUND;
use windows_sys::Win32::Security::Credentials::{
    CRED_PERSIST_LOCAL_MACHINE, CRED_TYPE_GENERIC, CREDENTIALW, CredDeleteW, CredFree, CredReadW,
    CredWriteW,
};

/// R9: the credential that holds the key of the engine `preset`: `summary-<preset>.<identifier>`.
pub(crate) fn target(preset: &str) -> String {
    format!("summary-{preset}.{}", crate::login::value_name())
}

/// R9: saves the key, trimmed; an empty one removes the credential.
pub(crate) fn save(target: &str, key: &str) -> io::Result<()> {
    let key = key.trim();
    if key.is_empty() {
        return delete(target);
    }
    let mut name = wide(target);
    let mut blob = key.as_bytes().to_vec();
    let credential = CREDENTIALW {
        Type: CRED_TYPE_GENERIC,
        TargetName: name.as_mut_ptr(),
        CredentialBlobSize: u32::try_from(blob.len()).map_err(|_| io::ErrorKind::InvalidInput)?,
        CredentialBlob: blob.as_mut_ptr(),
        Persist: CRED_PERSIST_LOCAL_MACHINE,
        ..CREDENTIALW::default()
    };
    // SAFETY: the name is NUL-terminated and both buffers outlive the call, which copies them.
    if unsafe { CredWriteW(&credential, 0) } == 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(())
}

/// R9: the saved key, read when a request is sent; `None` when there is none.
pub(crate) fn read(target: &str) -> io::Result<Option<String>> {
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
    // SAFETY: CredReadW succeeded, so `found` and its blob of `CredentialBlobSize` bytes are valid until CredFree.
    let bytes = unsafe {
        let credential = &*found;
        let blob = match credential.CredentialBlob.is_null() {
            true => Vec::new(),
            false => std::slice::from_raw_parts(
                credential.CredentialBlob,
                credential.CredentialBlobSize as usize,
            )
            .to_vec(),
        };
        CredFree(found.cast());
        blob
    };
    String::from_utf8(bytes)
        .map(Some)
        .map_err(|_| io::ErrorKind::InvalidData.into())
}

/// R9: removes the credential; one that is not there is removed already.
pub(crate) fn delete(target: &str) -> io::Result<()> {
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
        assert_eq!(read(&target).unwrap(), None);
        save(&target, "  sk-test-1 \r\n").unwrap();
        assert_eq!(read(&target).unwrap().as_deref(), Some("sk-test-1"));
        save(&target, "sk-test-2").unwrap();
        assert_eq!(read(&target).unwrap().as_deref(), Some("sk-test-2"));
        // An empty key removes it, and removing it twice is no error.
        save(&target, " \n").unwrap();
        assert_eq!(read(&target).unwrap(), None);
        delete(&target).unwrap();
        assert_eq!(read(&target).unwrap(), None);
    }

    // spec: summary R9
    #[test]
    fn a_key_with_any_text_comes_back_as_it_was_saved() {
        let target = throwaway("unicode");
        save(&target, "ключ-🔑-key").unwrap();
        assert_eq!(read(&target).unwrap().as_deref(), Some("ключ-🔑-key"));
        delete(&target).unwrap();
    }
}
