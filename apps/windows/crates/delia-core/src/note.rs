// Spec: docs/specs/recording.md
//! A note's saved status and the pipeline's error codes, spelled as in the note file and the fixtures.

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum NoteStatus {
    Recording,
    Processing,
    Ready,
    Failed,
}

impl NoteStatus {
    const ALL: [NoteStatus; 4] = [Self::Recording, Self::Processing, Self::Ready, Self::Failed];

    pub fn as_str(self) -> &'static str {
        match self {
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

#[cfg(test)]
mod tests {
    use super::{ErrorCode, NoteStatus};

    #[test]
    fn spellings_round_trip() {
        for status in NoteStatus::ALL {
            assert_eq!(NoteStatus::parse(status.as_str()), Some(status));
        }
        for code in ErrorCode::ALL {
            assert_eq!(ErrorCode::parse(code.as_str()), Some(code));
        }
        assert_eq!(NoteStatus::parse("Ready"), None);
        assert_eq!(NoteStatus::parse("done"), None);
        assert_eq!(ErrorCode::parse("decode_failed"), None);
    }
}
