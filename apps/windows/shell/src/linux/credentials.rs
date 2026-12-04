// Spec: docs/specs/summary.md R9 R12; docs/specs/calendar.md R9 R13.
//! Secrets and their destination live together in the desktop's Secret Service.
use keyring_core::api::CredentialStoreApi;
use serde::{Deserialize, Serialize};
use std::io;

pub(crate) fn target(preset: &str) -> String {
    named(&format!("summary-{preset}"))
}
pub(crate) fn named(name: &str) -> String {
    format!("{name}.{}", crate::login::value_name())
}

// Deliberately no Debug: neither an error nor a log may format this value.
#[derive(Deserialize, Serialize)]
pub(crate) struct Saved {
    pub(crate) key: String,
    pub(crate) host: String,
}

fn entry(target: &str) -> io::Result<keyring_core::Entry> {
    // An unavailable/locked store stays an error. Never select a file or memory fallback.
    let store = zbus_secret_service_keyring_store::Store::new().map_err(refused)?;
    store
        .build(&crate::login::value_name(), target, None)
        .map_err(refused)
}

fn refused(_: keyring_core::Error) -> io::Error {
    io::Error::new(
        io::ErrorKind::PermissionDenied,
        "credential store unavailable",
    )
}

pub(crate) fn save(target: &str, key: &str, host: &str) -> io::Result<()> {
    let key = key.trim();
    if key.is_empty() {
        return delete(target);
    }
    let secret = serde_json::to_string(&Saved {
        key: key.to_owned(),
        host: host.to_owned(),
    })
    .map_err(|_| io::Error::from(io::ErrorKind::InvalidData))?;
    entry(target)?.set_password(&secret).map_err(refused)
}

pub(crate) fn read(target: &str) -> io::Result<Option<Saved>> {
    match entry(target)?.get_password() {
        Ok(secret) => serde_json::from_str(&secret)
            .map(Some)
            .map_err(|_| io::Error::from(io::ErrorKind::InvalidData)),
        Err(keyring_core::Error::NoEntry) => Ok(None),
        Err(error) => Err(refused(error)),
    }
}

pub(crate) fn delete(target: &str) -> io::Result<()> {
    match entry(target)?.delete_credential() {
        Ok(()) | Err(keyring_core::Error::NoEntry) => Ok(()),
        Err(error) => Err(refused(error)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    // spec: summary R9 R12; calendar R9. A private, disposable OS store only.
    #[test]
    #[ignore = "integration: isolated D-Bus and Secret Service; DELIA_PRIVATE_DBUS=1 required"]
    fn private_secret_service_keeps_destination_and_secret_together() {
        assert_eq!(std::env::var("DELIA_PRIVATE_DBUS").as_deref(), Ok("1"));
        let target = named(&format!("test-{}", std::process::id()));
        let random = crate::calendar::random::<32>().unwrap();
        let key = random
            .iter()
            .map(|byte| format!("{byte:02x}"))
            .collect::<String>();
        assert!(read(&target).unwrap().is_none());
        save(&target, &key, "localhost").unwrap();
        let saved = read(&target).unwrap().unwrap();
        assert!(saved.key == key && saved.host == "localhost");
        save(&target, &key, "127.0.0.1").unwrap();
        assert!(read(&target).unwrap().unwrap().host == "127.0.0.1");
        delete(&target).unwrap();
        assert!(read(&target).unwrap().is_none());
        delete(&target).unwrap();
    }
}
