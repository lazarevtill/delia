// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/notes/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The recorder: both sources started on one click (R25, R26) onto one timeline, and what opening each one gave.
//! `Track::start`, `refresh` and `stop` can block on a driver, so nothing here runs on the UI thread.

use crate::StartError;
use delia_audio::{Source, Track, TrackStatus};
use delia_core::note::{CaptureWarning, SourceKind};
use delia_store::notes::NoteStore;
use std::time::Instant;

/// R25: what opening the two sources gave. A source that did not open records alone and carries `unavailable`;
/// when neither opens, nothing is recorded.
pub(crate) fn start_outcome(
    mic: bool,
    system: bool,
) -> Result<Vec<(SourceKind, Option<CaptureWarning>)>, StartError> {
    if !mic && !system {
        return Err(StartError::NoAudio);
    }
    Ok(vec![
        (
            SourceKind::Microphone,
            (!mic).then_some(CaptureWarning::Unavailable),
        ),
        (
            SourceKind::System,
            (!system).then_some(CaptureWarning::Unavailable),
        ),
    ])
}

/// One recording in progress: the two tracks, started on one `origin` so their WAVs share a timeline (R13).
pub(crate) struct Recorder {
    pub id: String,
    origin: Instant,
    mic: Option<Track>,
    system: Option<Track>,
}

impl Recorder {
    /// Opens both sources into the note's folder. Only a WAV that can't be created is an `Io` error: the tracks
    /// that opened are stopped and the folder is left for the caller to delete.
    pub(crate) fn start(store: &NoteStore, id: &str) -> std::io::Result<Recorder> {
        let origin = Instant::now();
        let opened = match Track::start(
            Source::Microphone,
            origin,
            &store.audio_path(id, SourceKind::Microphone),
        ) {
            Ok(mic) => match Track::start(
                Source::System,
                origin,
                &store.audio_path(id, SourceKind::System),
            ) {
                Ok(system) => Ok((Some(mic), Some(system))),
                Err(e) => Err(e), // the microphone track drops here, closing its WAV
            },
            Err(e) => Err(e),
        };
        let (mic, system) = opened?;
        Ok(Recorder {
            id: id.to_string(),
            origin,
            mic,
            system,
        })
    }

    /// What each source is now: its device, level and warnings.
    pub(crate) fn statuses(&self) -> Vec<TrackStatus> {
        [self.mic.as_ref(), self.system.as_ref()]
            .into_iter()
            .flatten()
            .map(Track::status)
            .collect()
    }

    /// R16: reopens a source whose device failed, disappeared or changed.
    pub(crate) fn refresh(&mut self) {
        if let Some(track) = self.mic.as_mut() {
            track.refresh();
        }
        if let Some(track) = self.system.as_mut() {
            track.refresh();
        }
    }

    /// Stops both tracks (padding each WAV to the stop) and returns their final states.
    pub(crate) fn stop_tracks(&mut self) -> Vec<TrackStatus> {
        let mut statuses = Vec::with_capacity(2);
        if let Some(track) = self.mic.as_mut() {
            statuses.push(track.stop());
        }
        if let Some(track) = self.system.as_mut() {
            statuses.push(track.stop());
        }
        statuses
    }

    pub(crate) fn elapsed_ms(&self) -> u64 {
        self.origin.elapsed().as_millis() as u64
    }
}

#[cfg(test)]
mod tests {
    use super::{StartError, start_outcome};
    use delia_core::note::{CaptureWarning, SourceKind};

    // spec: recording R25
    #[test]
    fn start_outcome_records_what_opened_and_warns() {
        let both = start_outcome(true, true).unwrap();
        assert_eq!(
            both,
            vec![(SourceKind::Microphone, None), (SourceKind::System, None)]
        );
        assert_eq!(
            start_outcome(true, false).unwrap(),
            vec![
                (SourceKind::Microphone, None),
                (SourceKind::System, Some(CaptureWarning::Unavailable))
            ]
        );
        assert_eq!(
            start_outcome(false, true).unwrap(),
            vec![
                (SourceKind::Microphone, Some(CaptureWarning::Unavailable)),
                (SourceKind::System, None)
            ]
        );
        assert_eq!(start_outcome(false, false), Err(StartError::NoAudio));
    }
}
