// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/notes/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The recorder: both sources started on one click (R25, R26) onto one timeline, and what opening each one gave.
//! `Track::start`, `refresh` and `stop` can block on a driver, so nothing here runs on the UI thread.

use delia_audio::{Device, DeviceWatch, Source, Track, TrackStatus, call_sound, current_device};
use delia_core::note::SourceKind;
use delia_store::notes::NoteStore;
use std::path::PathBuf;
use std::time::Instant;

/// One recording in progress: the two tracks, started on one `origin` so their WAVs share a timeline (R13).
pub(crate) struct Recorder {
    pub id: String,
    /// `Instant` is QueryPerformanceCounter, which counts the time the PC sleeps (R39), measured on a Modern Standby PC.
    pub(crate) origin: Instant,
    microphone: Track,
    /// R41: the computer's sound, none while the user turned it off since Record, so it has no WAV.
    system: Option<Track>,
    /// R41: whether the computer's sound is recorded now: off, its track is closed, as a pause closes it, and its line
    /// goes from the controls; its WAV goes on as silence to the stop, as through a pause.
    call_sound: bool,
    /// The computer's sound's WAV, which a track turned on during the recording opens on the same timeline.
    system_wav: PathBuf,
    /// The device each source opens, at Resume and when the computer's sound is turned on; a test gives none.
    pick: fn(Source) -> Option<Device>,
    /// R16: Windows' device notifications for the tracks, from before they open until Stop.
    watch: Option<DeviceWatch>,
    /// R36: the user paused it at some moment (detection R5).
    pub(crate) paused_once: bool,
}

impl Recorder {
    /// Opens both sources on their current devices (R15, R41) into the note's folder, watching Windows' device
    /// notifications (R16). Only a WAV that can't be created is an `Io` error: the tracks that opened are stopped and
    /// the folder is left for the caller to delete.
    pub(crate) fn start(store: &NoteStore, id: &str) -> std::io::Result<Recorder> {
        // Registered before the devices open, so a change while they open is looked at too.
        let watch = DeviceWatch::start();
        let mut recorder = Recorder::start_on(store, id, current_device, call_sound())?;
        if let Some(watch) = &watch {
            for track in recorder.tracks_mut() {
                track.follow(watch);
            }
        }
        recorder.watch = watch;
        Ok(recorder)
    }

    /// `start` on the devices `pick` gives each source, recording the computer's sound; a test gives none.
    #[cfg(test)]
    pub(crate) fn start_with(
        store: &NoteStore,
        id: &str,
        pick: fn(Source) -> Option<Device>,
    ) -> std::io::Result<Recorder> {
        Recorder::start_on(store, id, pick, true)
    }

    /// `start` on the devices `pick` gives each source, with the computer's sound only when `call_sound` (R41).
    pub(crate) fn start_on(
        store: &NoteStore,
        id: &str,
        pick: fn(Source) -> Option<Device>,
        call_sound: bool,
    ) -> std::io::Result<Recorder> {
        let origin = Instant::now();
        let microphone = Track::start_on(
            Source::Microphone,
            origin,
            &store.audio_path(id, SourceKind::Microphone),
            pick(Source::Microphone),
        )?;
        let system_wav = store.audio_path(id, SourceKind::System);
        // On an error here the microphone track drops, closing its WAV.
        let system = if call_sound {
            Some(Track::start_on(
                Source::System,
                origin,
                &system_wav,
                pick(Source::System),
            )?)
        } else {
            None
        };
        Ok(Recorder {
            id: id.to_string(),
            origin,
            microphone,
            system,
            call_sound,
            system_wav,
            pick,
            watch: None,
            paused_once: false,
        })
    }

    fn tracks(&self) -> impl Iterator<Item = &Track> {
        std::iter::once(&self.microphone).chain(self.system.as_ref())
    }

    fn tracks_mut(&mut self) -> impl Iterator<Item = &mut Track> {
        std::iter::once(&mut self.microphone).chain(self.system.as_mut())
    }

    /// What each source the note keeps is now: its device, level and warnings; the computer's sound turned off during
    /// the recording too, as its WAV holds what it recorded.
    pub(crate) fn statuses(&self) -> Vec<TrackStatus> {
        self.tracks().map(Track::status).collect()
    }

    /// The sources the controls show: the computer's sound only while it is recorded (R41).
    pub(crate) fn shown_statuses(&self) -> Vec<TrackStatus> {
        let system = self.system.as_ref().filter(|_| self.call_sound);
        std::iter::once(&self.microphone)
            .chain(system)
            .map(Track::status)
            .collect()
    }

    /// R16: reopens a source whose device failed, disappeared or changed; R41: first takes the call sound switch as it
    /// is now.
    pub(crate) fn refresh(&mut self) {
        self.set_call_sound(call_sound());
        for track in self.tracks_mut() {
            track.refresh();
        }
    }

    /// R41: the computer's sound turned off closes its track, as a pause does; turned on, it opens again, or for the
    /// first time, on the recording's timeline, when it was off since Record, its WAV silent up to there (R13). While
    /// the recording is paused, Resume opens it.
    pub(crate) fn set_call_sound(&mut self, on: bool) {
        if on == self.call_sound {
            return;
        }
        self.call_sound = on;
        if self.microphone.paused() {
            return;
        }
        match &mut self.system {
            Some(system) if on => {
                system.resume_on((self.pick)(Source::System));
            }
            Some(system) => {
                system.pause_at(self.origin.elapsed());
            }
            None if on => self.open_system(),
            None => {}
        }
    }

    /// R41: the computer's sound's first track, opened during the recording on its timeline.
    fn open_system(&mut self) {
        let device = (self.pick)(Source::System);
        match Track::start_on(Source::System, self.origin, &self.system_wav, device) {
            Ok(mut system) => {
                if let Some(watch) = &self.watch {
                    system.follow(watch);
                }
                self.system = Some(system);
            }
            Err(e) => delia_core::log::log(
                "could not start recording the computer's sound",
                &[("error", &e)],
            ),
        }
    }

    /// R13: stops both tracks at one stop time, `asked`, read before either device closes (closing one can take half a
    /// second), cutting back or padding each WAV to it, and returns their final states.
    pub(crate) fn stop_tracks(&mut self, asked: Instant) -> Vec<TrackStatus> {
        // R16: the recording ends here, and Windows' notifications with it.
        self.watch = None;
        let at = asked.saturating_duration_since(self.origin);
        self.tracks_mut().map(|track| track.stop_at(at)).collect()
    }

    /// R36: closes both devices at one instant on the timeline, read before either closes, as Stop reads its own (R13).
    /// Pause while paused changes nothing.
    pub(crate) fn pause(&mut self) {
        self.paused_once = true;
        let at = self.origin.elapsed();
        for track in self.tracks_mut() {
            track.pause_at(at);
        }
    }

    /// R36: reopens each source on its current device, on the same timeline; the computer's sound only while it is
    /// recorded (R41).
    pub(crate) fn resume(&mut self) {
        if !self.microphone.resume_on((self.pick)(Source::Microphone)) || !self.call_sound {
            return;
        }
        match &mut self.system {
            Some(system) => {
                system.resume_on((self.pick)(Source::System));
            }
            None => self.open_system(),
        }
    }

    /// R36: the microphone pauses and resumes only with the recording; the computer's sound also closes while off.
    pub(crate) fn paused(&self) -> bool {
        self.microphone.paused()
    }

    /// R34: the newest stretch of a source for the live transcript; none for the computer's sound while it has no
    /// track.
    pub(crate) fn take_live_chunk(&self, source: SourceKind) -> Option<(f64, Vec<f32>)> {
        match source {
            SourceKind::Microphone => self.microphone.take_live_chunk(),
            SourceKind::System => self.system.as_ref()?.take_live_chunk(),
        }
    }

    pub(crate) fn elapsed_ms(&self) -> u64 {
        self.origin.elapsed().as_millis() as u64
    }
}

#[cfg(test)]
mod tests {
    use super::Recorder;
    use delia_core::note::SourceKind;
    use delia_store::notes::NoteStore;
    use std::time::Instant;

    // spec: recording R41 R36
    #[test]
    fn the_call_sound_turned_off_has_no_track_and_turned_on_opens_one_on_the_timeline() {
        let root =
            std::env::temp_dir().join(format!("delia-recorder-sound-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let store = NoteStore::at(root.clone()).unwrap();
        let id = "1762070400000";
        std::fs::create_dir_all(root.join(id)).unwrap();
        let kinds = |statuses: Vec<delia_audio::TrackStatus>| -> Vec<SourceKind> {
            statuses.iter().map(|status| status.kind).collect()
        };

        // Off at Record: the computer's sound has no track, and so no WAV.
        let mut recorder = Recorder::start_on(&store, id, |_| None, false).unwrap();
        assert_eq!(kinds(recorder.statuses()), [SourceKind::Microphone]);
        assert!(!store.audio_path(id, SourceKind::System).exists());
        assert!(recorder.take_live_chunk(SourceKind::System).is_none());

        // Turned on while paused: Resume opens it, with the microphone.
        recorder.pause();
        recorder.set_call_sound(true);
        assert_eq!(kinds(recorder.statuses()), [SourceKind::Microphone]);
        recorder.resume();
        assert_eq!(
            kinds(recorder.shown_statuses()),
            [SourceKind::Microphone, SourceKind::System]
        );
        assert!(store.audio_path(id, SourceKind::System).exists());

        // Turned off: its line goes from the controls, the note keeps it, and Resume leaves it closed.
        recorder.set_call_sound(false);
        assert_eq!(kinds(recorder.shown_statuses()), [SourceKind::Microphone]);
        assert_eq!(
            kinds(recorder.statuses()),
            [SourceKind::Microphone, SourceKind::System]
        );
        assert!(!recorder.paused(), "the recording goes on");
        recorder.pause();
        recorder.resume();
        assert!(!recorder.paused());
        assert_eq!(kinds(recorder.shown_statuses()), [SourceKind::Microphone]);

        // Both WAVs end at the stop, within the timeline's tolerance, the computer's sound's as silence after it was
        // turned off (R13).
        let stopped = recorder.stop_tracks(Instant::now());
        assert_eq!(stopped.len(), 2);
        let len = |kind| delia_audio::wav_len(&store.audio_path(id, kind)).unwrap();
        let tolerance = delia_audio::config().align_tolerance_ms as usize
            * delia_audio::SAMPLE_RATE as usize
            / 1000;
        assert!(len(SourceKind::Microphone).abs_diff(len(SourceKind::System)) <= tolerance);
        drop(recorder);
        let _ = std::fs::remove_dir_all(&root);
    }
}
