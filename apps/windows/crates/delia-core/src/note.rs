// Spec: docs/specs/note.md
// Spec: docs/specs/recording.md
//! A note as the note file holds it, with its statuses, error codes and other values spelled as in the file and the
//! fixtures. Reading and writing the file is `delia-store`'s job.

/// The `schemaVersion` this app writes. It also reads version 1, which has no `myNotes`, version 2, which has no
/// `draft` status, and version 3, which has no `edited` (R10).
pub const SCHEMA_VERSION: u32 = 4;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NoteStatus {
    /// No recording yet: the user's My notes and nothing else (R13).
    Draft,
    Recording,
    Processing,
    Ready,
    Failed,
}

impl NoteStatus {
    const ALL: [NoteStatus; 5] = [
        Self::Draft,
        Self::Recording,
        Self::Processing,
        Self::Ready,
        Self::Failed,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Draft => "draft",
            Self::Recording => "recording",
            Self::Processing => "processing",
            Self::Ready => "ready",
            Self::Failed => "failed",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.as_str() == s)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ErrorCode {
    AudioMissing,
    AudioUnreadable,
    ModelMissing,
    DecodeFailed,
    DiarizeFailed,
    SaveFailed,
    DeleteFailed,
}

impl ErrorCode {
    const ALL: [ErrorCode; 7] = [
        Self::AudioMissing,
        Self::AudioUnreadable,
        Self::ModelMissing,
        Self::DecodeFailed,
        Self::DiarizeFailed,
        Self::SaveFailed,
        Self::DeleteFailed,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::AudioMissing => "audio-missing",
            Self::AudioUnreadable => "audio-unreadable",
            Self::ModelMissing => "model-missing",
            Self::DecodeFailed => "decode-failed",
            Self::DiarizeFailed => "diarize-failed",
            Self::SaveFailed => "save-failed",
            Self::DeleteFailed => "delete-failed",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.as_str() == s)
    }
}

/// The meeting language of a note.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Language {
    Auto,
    Russian,
}

impl Language {
    const ALL: [Language; 2] = [Self::Auto, Self::Russian];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Auto => "auto",
            Self::Russian => "ru",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.as_str() == s)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SourceKind {
    Microphone,
    System,
}

impl SourceKind {
    const ALL: [SourceKind; 2] = [Self::Microphone, Self::System];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Microphone => "microphone",
            Self::System => "system",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.as_str() == s)
    }
}

/// Something that went wrong while a source was recording; it stays in the note.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CaptureWarning {
    Interrupted,
    Disconnected,
    Unavailable,
    Overrun,
    WriteFailed,
}

impl CaptureWarning {
    const ALL: [CaptureWarning; 5] = [
        Self::Interrupted,
        Self::Disconnected,
        Self::Unavailable,
        Self::Overrun,
        Self::WriteFailed,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Interrupted => "interrupted",
            Self::Disconnected => "disconnected",
            Self::Unavailable => "unavailable",
            Self::Overrun => "overrun",
            Self::WriteFailed => "write-failed",
        }
    }

    pub fn parse(s: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|v| v.as_str() == s)
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct NoteError {
    pub code: ErrorCode,
    pub detail: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct SourceInfo {
    pub kind: SourceKind,
    pub devices: Vec<String>,
    pub received: bool,
    pub peak_permille: u16,
    pub warnings: Vec<CaptureWarning>,
}

/// A unit-length voice print × 32767, rounded, from the embedding model with sha256 `model`.
#[derive(Clone, Debug, PartialEq)]
pub struct VoicePrint {
    pub model: String,
    pub q15: Vec<i16>,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Speaker {
    pub id: String,
    pub name: String,
    pub color: u32,
    pub is_me: bool,
    pub voice_print: Option<VoicePrint>,
}

/// One transcript line; times are ms from the start of the recording, `speaker` is a speaker id.
#[derive(Clone, Debug, PartialEq)]
pub struct Line {
    pub id: String,
    pub speaker: String,
    pub start_ms: u64,
    pub end_ms: u64,
    pub text: String,
}

/// The fields of the note file in schema order, without `schemaVersion`.
#[derive(Clone, Debug, PartialEq)]
pub struct Note {
    pub id: String,
    pub title: String,
    pub start_ms: i64,
    pub end_ms: Option<i64>,
    pub start_local: String,
    pub status: NoteStatus,
    pub language: Language,
    pub error: Option<NoteError>,
    /// The user's own plain text, as typed (R11).
    pub my_notes: String,
    /// Whether the user renamed a speaker or changed a line's words since the last transcript (R19, R20).
    pub edited: bool,
    pub sources: Vec<SourceInfo>,
    pub speakers: Vec<Speaker>,
    pub lines: Vec<Line>,
}

/// What the list keeps of a note (R15): never its sources, speakers, voice prints, lines or My notes.
#[derive(Clone, Debug, PartialEq)]
pub struct NoteHeader {
    pub id: String,
    pub title: String,
    pub start_ms: i64,
    pub end_ms: Option<i64>,
    pub start_local: String,
    pub status: NoteStatus,
    pub language: Language,
    pub error: Option<ErrorCode>,
}

impl Note {
    pub fn header(&self) -> NoteHeader {
        NoteHeader {
            id: self.id.clone(),
            title: self.title.clone(),
            start_ms: self.start_ms,
            end_ms: self.end_ms,
            start_local: self.start_local.clone(),
            status: self.status,
            language: self.language,
            error: self.error.as_ref().map(|e| e.code),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{CaptureWarning, ErrorCode, Language, NoteStatus, SourceKind};

    #[test]
    fn spellings_round_trip() {
        for status in NoteStatus::ALL {
            assert_eq!(NoteStatus::parse(status.as_str()), Some(status));
        }
        for code in ErrorCode::ALL {
            assert_eq!(ErrorCode::parse(code.as_str()), Some(code));
        }
        for language in Language::ALL {
            assert_eq!(Language::parse(language.as_str()), Some(language));
        }
        for kind in SourceKind::ALL {
            assert_eq!(SourceKind::parse(kind.as_str()), Some(kind));
        }
        for warning in CaptureWarning::ALL {
            assert_eq!(CaptureWarning::parse(warning.as_str()), Some(warning));
        }
        assert_eq!(Language::parse("russian"), None);
        assert_eq!(CaptureWarning::parse("write_failed"), None);
        assert_eq!(NoteStatus::parse("Ready"), None);
        assert_eq!(NoteStatus::parse("done"), None);
        assert_eq!(ErrorCode::parse("decode_failed"), None);
    }
}
