// Spec: docs/specs/note.md
//! The note file `note.json`: strict reading and canonical writing (R1 to R3).

use delia_core::note::{
    CaptureWarning, ErrorCode, Language, Line, Note, NoteError, NoteStatus, SCHEMA_VERSION,
    SourceInfo, SourceKind, Speaker, VoicePrint,
};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::fmt;

/// Why a note file was rejected.
#[derive(Debug)]
pub struct NoteFormatError(pub String);

impl fmt::Display for NoteFormatError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

// The file's own shape, with every key in schema order, which is the order serde writes them in (R1). Enum values
// stay strings and go through delia-core's spellings. A nullable key must still be present (R3): with
// `deserialize_with`, serde reports a missing `Option` key instead of reading it as null. `myNotes` and `edited` are the
// plain `Option`s: `myNotes` absent in version 1 and required from version 2, `edited` absent up to version 3 and
// required from version 4 (R10), which `from_json` checks.

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct NoteJson {
    schema_version: u32,
    id: String,
    title: String,
    start_ms: i64,
    #[serde(deserialize_with = "Option::deserialize")]
    end_ms: Option<i64>,
    start_local: String,
    status: String,
    language: String,
    #[serde(deserialize_with = "Option::deserialize")]
    error: Option<ErrorJson>,
    my_notes: Option<String>,
    edited: Option<bool>,
    sources: Vec<SourceJson>,
    speakers: Vec<SpeakerJson>,
    lines: Vec<LineJson>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct ErrorJson {
    code: String,
    detail: String,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct SourceJson {
    kind: String,
    devices: Vec<String>,
    received: bool,
    peak_permille: u16,
    warnings: Vec<String>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct SpeakerJson {
    id: String,
    name: String,
    color: u32,
    is_me: bool,
    #[serde(deserialize_with = "Option::deserialize")]
    voice_print: Option<VoicePrintJson>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct VoicePrintJson {
    model: String,
    q15: Vec<i16>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct LineJson {
    id: String,
    speaker: String,
    start_ms: u64,
    end_ms: u64,
    text: String,
}

/// The version alone, whatever else the file holds: the other keys are skipped, not copied into a `Value`, so a
/// transcript is built once, not twice.
#[derive(Deserialize)]
struct Version {
    #[serde(rename = "schemaVersion")]
    schema_version: Option<Value>,
}

/// Reads a note file, rejecting anything R3 rejects.
pub fn parse_note(bytes: &[u8]) -> Result<Note, NoteFormatError> {
    let version: Version =
        serde_json::from_slice(bytes).map_err(|e| NoteFormatError(e.to_string()))?;
    // The version comes first: a newer file may have any shape.
    match version.schema_version.as_ref().and_then(Value::as_u64) {
        Some(v) if (1..=u64::from(SCHEMA_VERSION)).contains(&v) => {}
        Some(v) if v > u64::from(SCHEMA_VERSION) => {
            return Err(NoteFormatError(format!(
                "schemaVersion {v}: made by a newer Delia"
            )));
        }
        _ => {
            return Err(NoteFormatError(format!(
                "schemaVersion must be 1 to {SCHEMA_VERSION}"
            )));
        }
    }
    // Read again whole, now that the version says which shape to expect; serde rejects a repeated key.
    let file: NoteJson =
        serde_json::from_slice(bytes).map_err(|e| NoteFormatError(e.to_string()))?;
    from_json(file)
}

/// The canonical bytes of a note file (R1), ending in a newline.
pub fn write_note(note: &Note) -> Vec<u8> {
    let mut bytes =
        serde_json::to_vec_pretty(&to_json(note)).expect("a note always serializes to JSON");
    bytes.push(b'\n');
    bytes
}

/// `[0-9a-z-]{1,64}`, the pattern of a note id and so of its folder name.
pub(crate) fn valid_id(id: &str) -> bool {
    (1..=64).contains(&id.len())
        && id
            .bytes()
            .all(|b| b.is_ascii_digit() || b.is_ascii_lowercase() || b == b'-')
}

fn spelled<T>(s: &str, parse: fn(&str) -> Option<T>, what: &str) -> Result<T, NoteFormatError> {
    parse(s).ok_or_else(|| NoteFormatError(format!("unknown {what} {s:?}")))
}

fn from_json(file: NoteJson) -> Result<Note, NoteFormatError> {
    if !valid_id(&file.id) {
        return Err(NoteFormatError(format!(
            "id {:?} is not [0-9a-z-]{{1,64}}",
            file.id
        )));
    }
    // R10: version 1 predates My notes, which it reads as empty; later versions always have them.
    let my_notes = match (file.schema_version, file.my_notes) {
        (1, None) => String::new(),
        (1, Some(_)) => {
            return Err(NoteFormatError(
                "a version 1 note has no myNotes".to_string(),
            ));
        }
        (_, Some(text)) => text,
        (_, None) => {
            return Err(NoteFormatError(format!(
                "a version {} note needs myNotes, a string",
                file.schema_version
            )));
        }
    };
    // R10: version 4 added `edited`; older versions have no changes of the user's in their transcript.
    let edited = match (file.schema_version, file.edited) {
        (1..=3, None) => false,
        (1..=3, Some(_)) => {
            return Err(NoteFormatError(format!(
                "a version {} note has no edited",
                file.schema_version
            )));
        }
        (_, Some(edited)) => edited,
        (_, None) => {
            return Err(NoteFormatError(format!(
                "a version {} note needs edited, a boolean",
                file.schema_version
            )));
        }
    };
    let error = match file.error {
        None => None,
        Some(e) => match spelled(&e.code, ErrorCode::parse, "error code")? {
            // Recording R8: a failed audio delete leaves the note ready, so no note stores this code.
            ErrorCode::DeleteFailed => {
                return Err(NoteFormatError(
                    "error code \"delete-failed\" is never stored in a note".to_string(),
                ));
            }
            code => Some(NoteError {
                code,
                detail: e.detail,
            }),
        },
    };
    let mut sources = Vec::new();
    for s in file.sources {
        if s.peak_permille > 1000 {
            return Err(NoteFormatError(format!(
                "peakPermille {} is above 1000",
                s.peak_permille
            )));
        }
        sources.push(SourceInfo {
            kind: spelled(&s.kind, SourceKind::parse, "source kind")?,
            devices: s.devices,
            received: s.received,
            peak_permille: s.peak_permille,
            warnings: s
                .warnings
                .iter()
                .map(|w| spelled(w, CaptureWarning::parse, "warning"))
                .collect::<Result<_, _>>()?,
        });
    }
    let mut speakers = Vec::new();
    for s in file.speakers {
        let voice_print = match s.voice_print {
            None => None,
            // -32768 is the one i16 outside the q15 range -32767..=32767.
            Some(v) if v.q15.contains(&i16::MIN) => {
                return Err(NoteFormatError(format!(
                    "speaker {}: a q15 value is -32768",
                    s.id
                )));
            }
            Some(v) => Some(VoicePrint {
                model: v.model,
                q15: v.q15,
            }),
        };
        speakers.push(Speaker {
            id: s.id,
            name: s.name,
            color: s.color,
            is_me: s.is_me,
            voice_print,
        });
    }
    let mut lines = Vec::new();
    for l in file.lines {
        if !speakers.iter().any(|s| s.id == l.speaker) {
            return Err(NoteFormatError(format!(
                "line {} is spoken by {:?}, who is not a speaker",
                l.id, l.speaker
            )));
        }
        if l.end_ms < l.start_ms {
            return Err(NoteFormatError(format!(
                "line {} ends before it starts",
                l.id
            )));
        }
        lines.push(Line {
            id: l.id,
            speaker: l.speaker,
            start_ms: l.start_ms,
            end_ms: l.end_ms,
            text: l.text,
        });
    }
    Ok(Note {
        id: file.id,
        title: file.title,
        start_ms: file.start_ms,
        end_ms: file.end_ms,
        start_local: file.start_local,
        status: match spelled(&file.status, NoteStatus::parse, "status")? {
            // R10: drafts came with version 3.
            NoteStatus::Draft if file.schema_version < 3 => {
                return Err(NoteFormatError(format!(
                    "a version {} note has no status \"draft\"",
                    file.schema_version
                )));
            }
            status => status,
        },
        language: spelled(&file.language, Language::parse, "language")?,
        error,
        my_notes,
        edited,
        sources,
        speakers,
        lines,
    })
}

fn to_json(note: &Note) -> NoteJson {
    NoteJson {
        schema_version: SCHEMA_VERSION,
        id: note.id.clone(),
        title: note.title.clone(),
        start_ms: note.start_ms,
        end_ms: note.end_ms,
        start_local: note.start_local.clone(),
        status: note.status.as_str().to_string(),
        language: note.language.as_str().to_string(),
        error: note.error.as_ref().map(|e| ErrorJson {
            code: e.code.as_str().to_string(),
            detail: e.detail.clone(),
        }),
        my_notes: Some(note.my_notes.clone()),
        edited: Some(note.edited),
        sources: note
            .sources
            .iter()
            .map(|s| SourceJson {
                kind: s.kind.as_str().to_string(),
                devices: s.devices.clone(),
                received: s.received,
                peak_permille: s.peak_permille,
                warnings: s.warnings.iter().map(|w| w.as_str().to_string()).collect(),
            })
            .collect(),
        speakers: note
            .speakers
            .iter()
            .map(|s| SpeakerJson {
                id: s.id.clone(),
                name: s.name.clone(),
                color: s.color,
                is_me: s.is_me,
                voice_print: s.voice_print.as_ref().map(|v| VoicePrintJson {
                    model: v.model.clone(),
                    q15: v.q15.clone(),
                }),
            })
            .collect(),
        lines: note
            .lines
            .iter()
            .map(|l| LineJson {
                id: l.id.clone(),
                speaker: l.speaker.clone(),
                start_ms: l.start_ms,
                end_ms: l.end_ms,
                text: l.text.clone(),
            })
            .collect(),
    }
}

#[cfg(test)]
mod tests {
    use super::{parse_note, write_note};
    use delia_core::note::{Language, Note, NoteStatus, Speaker, VoicePrint};

    fn with_print(q15: Vec<i16>) -> Note {
        Note {
            id: "1".to_string(),
            title: String::new(),
            start_ms: 0,
            end_ms: None,
            start_local: "2025-11-03 10:00".to_string(),
            status: NoteStatus::Recording,
            language: Language::Auto,
            error: None,
            my_notes: String::new(),
            edited: false,
            sources: vec![],
            speakers: vec![Speaker {
                id: "p2".to_string(),
                name: "Person 2".to_string(),
                color: 1,
                is_me: false,
                voice_print: Some(VoicePrint {
                    model: "m".to_string(),
                    q15,
                }),
            }],
            lines: vec![],
        }
    }

    // spec: note R3
    #[test]
    fn q15_range_is_symmetric() {
        let edge = with_print(vec![-32767, 32767]);
        assert_eq!(parse_note(&write_note(&edge)).unwrap(), edge);
        assert!(parse_note(&write_note(&with_print(vec![i16::MIN]))).is_err());
    }

    // spec: note R3 R10
    #[test]
    fn schema_version_must_be_the_integer_one_to_four() {
        let text = String::from_utf8(write_note(&with_print(vec![]))).unwrap();
        assert!(text.contains("\"schemaVersion\": 4,"), "{text}");
        let v2 = text
            .replace("\"schemaVersion\": 4,", "\"schemaVersion\": 2,")
            .replace("  \"edited\": false,\n", "");
        assert_eq!(parse_note(v2.as_bytes()).unwrap(), with_print(vec![]));
        for version in ["\"4\"", "4.0", "0", "-1", "null"] {
            let changed = text.replace(
                "\"schemaVersion\": 4,",
                &format!("\"schemaVersion\": {version},"),
            );
            let e = parse_note(changed.as_bytes()).unwrap_err().to_string();
            assert!(!e.contains("newer"), "{version}: {e}");
        }
        let newer = text.replace("\"schemaVersion\": 4,", "\"schemaVersion\": 5,");
        let e = parse_note(newer.as_bytes()).unwrap_err().to_string();
        assert!(e.contains("made by a newer Delia"), "{e}");
        let missing = text.replace("\"schemaVersion\": 4,", "");
        assert!(parse_note(missing.as_bytes()).is_err());
        assert!(parse_note(b"[]").is_err());
    }

    // spec: note R10
    #[test]
    fn a_version_1_note_is_read_with_empty_my_notes() {
        let text = String::from_utf8(write_note(&with_print(vec![1]))).unwrap();
        let v1 = text
            .replace("\"schemaVersion\": 4,", "\"schemaVersion\": 1,")
            .replace("  \"myNotes\": \"\",\n", "")
            .replace("  \"edited\": false,\n", "");
        assert!(!v1.contains("myNotes"), "{v1}");
        assert_eq!(parse_note(v1.as_bytes()).unwrap(), with_print(vec![1]));
    }

    // spec: note R10 R13
    #[test]
    fn a_draft_is_read_only_from_version_3() {
        let mut draft = with_print(vec![]);
        draft.status = NoteStatus::Draft;
        let text = String::from_utf8(write_note(&draft)).unwrap();
        assert!(text.contains("\"status\": \"draft\","), "{text}");
        assert_eq!(parse_note(text.as_bytes()).unwrap(), draft);
        let v2 = text
            .replace("\"schemaVersion\": 4,", "\"schemaVersion\": 2,")
            .replace("  \"edited\": false,\n", "");
        let e = parse_note(v2.as_bytes()).unwrap_err().to_string();
        assert!(e.contains("draft"), "{e}");
    }

    // spec: note R3 R10
    #[test]
    fn edited_is_read_only_from_version_4_where_it_is_required() {
        let mut changed = with_print(vec![]);
        changed.edited = true;
        let text = String::from_utf8(write_note(&changed)).unwrap();
        assert!(
            text.contains("  \"myNotes\": \"\",\n  \"edited\": true,\n"),
            "{text}"
        );
        assert_eq!(parse_note(text.as_bytes()).unwrap(), changed);
        let v3 = text.replace("\"schemaVersion\": 4,", "\"schemaVersion\": 3,");
        let e = parse_note(v3.as_bytes()).unwrap_err().to_string();
        assert!(e.contains("edited"), "{e}");
        let v3_unchanged = v3.replace("  \"edited\": true,\n", "");
        assert_eq!(
            parse_note(v3_unchanged.as_bytes()).unwrap(),
            with_print(vec![]),
            "a version 3 note holds no change of the user's"
        );
        let missing = text.replace("  \"edited\": true,\n", "");
        let e = parse_note(missing.as_bytes()).unwrap_err().to_string();
        assert!(e.contains("edited"), "{e}");
        let not_boolean = text.replace("\"edited\": true,", "\"edited\": 1,");
        assert!(parse_note(not_boolean.as_bytes()).is_err());
    }

    // spec: note R1 R2
    #[test]
    fn my_notes_keep_any_text_as_typed() {
        let mut note = with_print(vec![]);
        for text in [
            "",
            " \n\t\n",
            "Привет, 世界 😀\r\nline\u{0}\u{1f}\"quoted\" \\ end",
        ] {
            note.my_notes = text.to_string();
            assert_eq!(parse_note(&write_note(&note)).unwrap(), note, "{text:?}");
        }
        let file = String::from_utf8(write_note(&note)).unwrap();
        assert!(
            file.contains(r#""Привет, 世界 😀\r\nline\u0000\u001f\"quoted\" \\ end""#),
            "{file}"
        );

        // A long call's notes: about 5 MB in 100,000 lines.
        note.my_notes = "Долгая заметка 😀 and some ASCII text.\n".repeat(100_000);
        assert!(note.my_notes.len() > 4_000_000);
        assert_eq!(parse_note(&write_note(&note)).unwrap(), note);
    }

    // spec: note R3
    #[test]
    fn a_repeated_key_is_rejected_at_any_level() {
        let text = String::from_utf8(write_note(&with_print(vec![1]))).unwrap();
        let nested = text.replace("\"model\": \"m\",", "\"model\": \"m\", \"model\": \"n\",");
        let e = parse_note(nested.as_bytes()).unwrap_err().to_string();
        assert!(e.contains("duplicate field `model`"), "{e}");
    }
}
