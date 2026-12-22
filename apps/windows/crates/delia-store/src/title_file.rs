// Spec: docs/specs/summary.md R27
//! The title Delia last wrote for a note from its summary, `notes/<id>/title.json` (R27), beside the note file, whose
//! schema it leaves as it is: the note's title is Delia's while it is still this one.

use crate::notes::Side;
use serde::{Deserialize, Serialize};

/// The version this app writes and reads (R27).
pub const TITLE_VERSION: i64 = 1;

/// R27: the title Delia wrote.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TitleFile {
    pub title: String,
}

/// The file as it is on disk: the version first, then the title.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct OnDisk {
    version: i64,
    title: String,
}

impl Side for TitleFile {
    const FILE: &'static str = "title.json";
    const VERSION: i64 = TITLE_VERSION;

    /// R27: the file as this version reads it; `None` when it is not valid, as with a blank title.
    fn parse(bytes: &[u8]) -> Option<TitleFile> {
        let on_disk: OnDisk = serde_json::from_slice(bytes).ok()?;
        (on_disk.version == TITLE_VERSION && !on_disk.title.trim().is_empty()).then_some(
            TitleFile {
                title: on_disk.title,
            },
        )
    }

    /// R27: indented JSON with a final newline.
    fn write(&self) -> Vec<u8> {
        let mut text = serde_json::to_string_pretty(&OnDisk {
            version: TITLE_VERSION,
            title: self.title.clone(),
        })
        .expect("a title file always serializes");
        text.push('\n');
        text.into_bytes()
    }
}

#[cfg(test)]
mod tests {
    use super::TitleFile;
    use crate::notes::Side;

    // spec: summary R27
    #[test]
    fn a_title_file_holds_one_title_and_reads_back() {
        let file = TitleFile {
            title: "Еженедельная встреча".into(),
        };
        let bytes = file.write();
        assert_eq!(
            String::from_utf8(bytes.clone()).unwrap(),
            "{\n  \"version\": 1,\n  \"title\": \"Еженедельная встреча\"\n}\n"
        );
        assert_eq!(TitleFile::parse(&bytes), Some(file));
        for bad in [
            r#"{"version": 2, "title": "A"}"#,
            r#"{"version": 1, "title": "  "}"#,
            r#"{"version": 1}"#,
            r#"{"version": 1, "title": "A", "by": "summary"}"#,
            r#"{"version": 1, "title": 7}"#,
            "[]",
        ] {
            assert_eq!(TitleFile::parse(bad.as_bytes()), None, "{bad}");
        }
    }
}
