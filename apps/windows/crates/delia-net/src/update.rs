// Spec: docs/specs/updates.md
//! The signed release list the update check reads (R1, R2): what it may say, whose signature it carries, and whether it
//! names a newer Delia. The file it names downloads as a model does (`download_file_until`).

use crate::{Http, ModelFile, NetError};
use ring::signature::{ED25519, UnparsedPublicKey};
use serde::Deserialize;

/// The list as the server gives it: `release`, the signed text itself, so no re-encoding can change what was signed.
#[derive(Deserialize)]
struct Signed {
    release: String,
    signature: String,
}

#[derive(Deserialize)]
struct Listed {
    version: String,
    #[serde(rename = "windows-x86_64")]
    windows: Installer,
}

#[derive(Deserialize)]
struct Installer {
    file: String,
    size: u64,
    sha256: String,
}

/// A release whose signature is Delia's.
#[derive(Clone, Debug, PartialEq)]
pub struct Release {
    pub version: String,
    pub file: String,
    pub size: u64,
    pub sha256: String,
}

impl Release {
    /// R2: the release a signed list names; none for a signature that is not `public_key`'s, both in hex, a version that
    /// is not three numbers, or a file name that is not a plain one.
    pub fn read(list: &[u8], public_key: &str) -> Option<Release> {
        let signed: Signed = serde_json::from_slice(list).ok()?;
        UnparsedPublicKey::new(&ED25519, bytes(public_key)?)
            .verify(signed.release.as_bytes(), &bytes(&signed.signature)?)
            .ok()?;
        let Listed { version, windows } = serde_json::from_str(&signed.release).ok()?;
        number(&version)?;
        let plain = |c: char| c.is_ascii_alphanumeric() || "._-".contains(c);
        (windows.file.ends_with(".exe") && windows.file.chars().all(plain)).then_some(Release {
            version,
            file: windows.file,
            size: windows.size,
            sha256: windows.sha256,
        })
    }

    /// R1: whether this release is newer than the `running` version; an older or the same one is never installed.
    pub fn newer_than(&self, running: &str) -> bool {
        number(&self.version) > number(running)
    }

    /// The installer as the download takes it, from `base`, with no redirect allowed.
    pub fn installer(&self, base: &str) -> ModelFile {
        ModelFile {
            name: self.file.clone(),
            url: format!("{base}/files/{}", self.file),
            sha256: self.sha256.clone(),
            size: self.size,
            license: String::new(),
            origin: String::new(),
            allowed_redirect_hosts: Vec::new(),
        }
    }
}

/// R1: the list at `base`, at most `max_bytes` of it.
pub fn fetch_list(http: &Http, base: &str, max_bytes: u64) -> Result<Vec<u8>, NetError> {
    match http.get(&format!("{base}/latest.json"), &[], max_bytes) {
        Ok((200, body)) => Ok(body),
        Ok((status, _)) => Err(NetError::Status(status)),
        Err(e) => Err(NetError::Network(e.to_string())),
    }
}

/// `1.2.3` as numbers, so 0.10.0 is newer than 0.9.0.
fn number(version: &str) -> Option<[u64; 3]> {
    let parts: Option<Vec<u64>> = version.split('.').map(|part| part.parse().ok()).collect();
    parts?.try_into().ok()
}

fn bytes(hex: &str) -> Option<Vec<u8>> {
    let digits: Option<Vec<u8>> = hex
        .chars()
        .map(|c| c.to_digit(16).map(|d| d as u8))
        .collect();
    let digits = digits.filter(|d| d.len() % 2 == 0)?;
    Some(
        digits
            .chunks(2)
            .map(|pair| pair[0] << 4 | pair[1])
            .collect(),
    )
}

#[cfg(test)]
mod tests {
    use super::{Release, bytes};
    use serde::Deserialize;

    #[derive(Deserialize)]
    struct Fixture {
        #[serde(rename = "publicKey")]
        public_key: String,
        lists: Vec<List>,
        versions: Vec<Versions>,
    }

    #[derive(Deserialize)]
    struct List {
        name: String,
        list: serde_json::Value,
        version: Option<String>,
    }

    #[derive(Deserialize)]
    struct Versions {
        release: String,
        running: String,
        newer: bool,
    }

    fn fixture() -> Fixture {
        serde_json::from_str(include_str!(
            "../../../../../shared/fixtures/updates/lists.json"
        ))
        .unwrap()
    }

    // spec: updates R2
    #[test]
    fn only_a_list_signed_with_delias_key_names_a_release() {
        let fixture = fixture();
        for case in &fixture.lists {
            let read = Release::read(case.list.to_string().as_bytes(), &fixture.public_key);
            assert_eq!(read.map(|r| r.version), case.version, "{}", case.name);
        }
        let good = fixture.lists[0].list.to_string();
        assert_eq!(
            Release::read(good.as_bytes(), ""),
            None,
            "a build with no key"
        );
        assert_eq!(Release::read(b"<html>", &fixture.public_key), None);
    }

    // spec: updates R1
    #[test]
    fn only_a_higher_version_is_newer() {
        for case in fixture().versions {
            let release = Release {
                version: case.release.clone(),
                file: "a.exe".into(),
                size: 1,
                sha256: String::new(),
            };
            assert_eq!(
                release.newer_than(&case.running),
                case.newer,
                "{} over {}",
                case.release,
                case.running
            );
        }
    }

    // spec: updates R2
    #[test]
    fn the_shared_key_is_an_ed25519_key_or_not_made_yet() {
        let config: serde_json::Value =
            serde_json::from_str(include_str!("../../../../../shared/config/updates.json"))
                .unwrap();
        let key = bytes(config["publicKey"].as_str().unwrap()).unwrap();
        assert!(key.is_empty() || key.len() == 32);
    }
}
