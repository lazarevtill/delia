// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/notes/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The recorder: both sources started on one click (R25, R26) onto one timeline, and what opening each one gave.
//! `Track::start`, `refresh` and `stop` can block on a driver, so nothing here runs on the UI thread.

use delia_audio::{Device, DeviceWatch, Source, Track, TrackStatus, default_device};
use delia_core::note::SourceKind;
use delia_store::notes::NoteStore;
use std::time::Instant;

/// One recording in progress: the two tracks, started on one `origin` so their WAVs share a timeline (R13).
pub(crate) struct Recorder {
    pub id: String,
    /// `Instant` is QueryPerformanceCounter, which counts the time the PC sleeps (R39), measured on a Modern Standby PC.
    pub(crate) origin: Instant,
    /// The microphone, then the computer's sound.
    tracks: [Track; 2],
    /// R16: Windows' device notifications for the tracks, from before they open until Stop.
    watch: Option<DeviceWatch>,
    /// R36: the user paused it at some moment (detection R5).
    paused_once: bool,
}

impl Recorder {
    /// Opens both sources on their default devices into the note's folder, watching Windows' device notifications
    /// (R16). Only a WAV that can't be created is an `Io` error: the tracks that opened are stopped and the folder is
    /// left for the caller to delete.
    pub(crate) fn start(store: &NoteStore, id: &str) -> std::io::Result<Recorder> {
        // Registered before the devices open, so a change while they open is looked at too.
        let watch = DeviceWatch::start();
        let mut recorder = Recorder::start_with(store, id, default_device)?;
        if let Some(watch) = &watch {
            for track in &mut recorder.tracks {
                track.follow(watch);
            }
        }
        recorder.watch = watch;
        Ok(recorder)
    }

    /// `start` on the devices `pick` gives each source; a test gives none.
    pub(crate) fn start_with(
        store: &NoteStore,
        id: &str,
        pick: impl Fn(Source) -> Option<Device>,
    ) -> std::io::Result<Recorder> {
        let origin = Instant::now();
        let mic = Track::start_on(
            Source::Microphone,
            origin,
            &store.audio_path(id, SourceKind::Microphone),
            pick(Source::Microphone),
        )?;
        // On an error here the microphone track drops, closing its WAV.
        let system = Track::start_on(
            Source::System,
            origin,
            &store.audio_path(id, SourceKind::System),
            pick(Source::System),
        )?;
        Ok(Recorder {
            id: id.to_string(),
            origin,
            tracks: [mic, system],
            watch: None,
            paused_once: false,
        })
    }

    /// What each source is now: its device, level and warnings.
    pub(crate) fn statuses(&self) -> Vec<TrackStatus> {
        self.tracks.iter().map(Track::status).collect()
    }

    /// R16: reopens a source whose device failed, disappeared or changed.
    pub(crate) fn refresh(&mut self) {
        for track in &mut self.tracks {
            track.refresh();
        }
    }

    /// R13: stops both tracks at one stop time, `asked`, read before either device closes (closing one can take half a
    /// second), cutting back or padding each WAV to it, and returns their final states.
    pub(crate) fn stop_tracks(&mut self, asked: Instant) -> Vec<TrackStatus> {
        // R16: the recording ends here, and Windows' notifications with it.
        self.watch = None;
        let at = asked.saturating_duration_since(self.origin);
        self.tracks
            .iter_mut()
            .map(|track| track.stop_at(at))
            .collect()
    }

    /// R36: closes both devices at one instant on the timeline, read before either closes, as Stop reads its own (R13).
    /// Pause while paused changes nothing.
    pub(crate) fn pause(&mut self) {
        self.paused_once = true;
        let at = self.origin.elapsed();
        for track in &mut self.tracks {
            track.pause_at(at);
        }
    }

    /// R36: reopens each source on its current device, on the same timeline.
    pub(crate) fn resume(&mut self) {
        for track in &mut self.tracks {
            track.resume();
        }
    }

    pub(crate) fn paused(&self) -> bool {
        self.tracks.iter().all(Track::paused)
    }

    pub(crate) fn paused_once(&self) -> bool {
        self.paused_once
    }

    /// R34: the newest stretch of a source (0 the microphone, 1 the computer's sound) for the live transcript.
    pub(crate) fn take_live_chunk(&self, source: usize) -> Option<(f64, Vec<f32>)> {
        self.tracks[source].take_live_chunk()
    }

    pub(crate) fn elapsed_ms(&self) -> u64 {
        self.origin.elapsed().as_millis() as u64
    }
}
