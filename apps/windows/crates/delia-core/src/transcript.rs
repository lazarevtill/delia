// Spec: docs/specs/speech.md
//! The words of a transcript with their times (R5).

/// A word on the recording's timeline, in seconds.
#[derive(Clone, Debug, PartialEq)]
pub struct TimedWord {
    pub text: String,
    pub start: f64,
    pub end: f64,
}
