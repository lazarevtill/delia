// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/notes/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The recorder: both sources started on one click (R25, R26) onto one timeline, and what opening each one gave.
//! `Track::start`, `refresh` and `stop` can block on a driver, so nothing here runs on the UI thread.

use delia_audio::{Device, DeviceWatch, Source, Track, TrackStatus, call_sound, current_device};
use delia_core::clock::Instant;
use delia_core::losses::Loss;
use delia_core::note::{CaptureWarning, SourceKind};
use delia_store::notes::NoteStore;
use std::path::PathBuf;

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
    /// R41: reads the call sound switch as it is now, at each check and at Resume; a test gives its own.
    switch: fn() -> bool,
    /// R41: the computer's sound is on but its track could not start, as when its WAV cannot be made: each check tries
    /// again, and the controls show it as not recording.
    system_failed: bool,
    /// R16: Windows' device notifications for the tracks, from before they open until Stop.
    watch: Option<DeviceWatch>,
    /// R36: the user paused it at some moment (detection R5).
    pub(crate) paused_once: bool,
    /// R36: how often it was paused, so a Pause and Resume during a continuation's start stops it (detection R5).
    pub(crate) pauses: u32,
}

/// R34: `Recorder::live_quiet`.
pub(crate) struct LiveQuiet {
    pub(crate) examined: u64,
    pub(crate) lost: u64,
    pub(crate) others_pending: u64,
    /// A source's audio waiting for the live transcript holds sound, as speech not decoded yet may.
    pub(crate) audible: bool,
    pub(crate) interruptions: u64,
}

/// Detection R2, R5: `Recorder::others_view`, in ms on the timeline.
#[derive(Clone, Copy)]
pub(crate) struct OthersView {
    pub(crate) examined: u64,
    pub(crate) lost: u64,
    pub(crate) pending: u64,
    /// The sound waiting for the live transcript holds some, as speech not decoded yet may.
    pub(crate) audible: bool,
    /// How often its source was interrupted or opened; `None` while it is gone, turned off or not connected, however
    /// often its reopening fails.
    pub(crate) breaks: Option<u64>,
}

impl Recorder {
    /// Opens both sources on their current devices (R15, R41) into the note's folder, watching Windows' device
    /// notifications (R16). Only a WAV that can't be created is an `Io` error: the tracks that opened are stopped and
    /// the folder is left for the caller to delete.
    pub(crate) fn start(store: &NoteStore, id: &str) -> std::io::Result<Recorder> {
        // Registered before the devices open, so a change while they open is looked at too.
        let watch = DeviceWatch::start();
        let mut recorder = Recorder::start_on(store, id, current_device, call_sound)?;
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
        Recorder::start_on(store, id, pick, || true)
    }

    /// `start` on the devices `pick` gives each source, with the computer's sound only while `switch` reads on (R41).
    /// Off at Record, a computer's sound WAV an earlier failed start of the same draft left is deleted first, so none of
    /// its audio joins this recording.
    pub(crate) fn start_on(
        store: &NoteStore,
        id: &str,
        pick: fn(Source) -> Option<Device>,
        switch: fn() -> bool,
    ) -> std::io::Result<Recorder> {
        let call_sound = switch();
        let system_wav = store.audio_path(id, SourceKind::System);
        if !call_sound {
            match std::fs::remove_file(&system_wav) {
                Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e),
                _ => {}
            }
        }
        let origin = Instant::now();
        let microphone = Track::start_on(
            Source::Microphone,
            origin,
            &store.audio_path(id, SourceKind::Microphone),
            pick(Source::Microphone),
        )?;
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
            switch,
            system_failed: false,
            watch: None,
            paused_once: false,
            pauses: 0,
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

    /// The sources the controls show: the computer's sound only while it is recorded (R41), and while its track could
    /// not start, as not recording with its WAV not written.
    pub(crate) fn shown_statuses(&self) -> Vec<TrackStatus> {
        let mut shown = vec![self.microphone.status()];
        if self.call_sound {
            match &self.system {
                Some(system) => shown.push(system.status()),
                None if self.system_failed => shown.push(TrackStatus {
                    kind: SourceKind::System,
                    connected: false,
                    device: String::new(),
                    devices: Vec::new(),
                    level: 0.0,
                    received: false,
                    peak_seen: 0.0,
                    warnings: vec![CaptureWarning::WriteFailed],
                    stand_in: None,
                }),
                None => {}
            }
        }
        shown
    }

    /// R16: reopens a source whose device failed, disappeared or changed; R41: first takes the call sound switch as it
    /// is now, and tries again a computer's sound whose track could not start.
    pub(crate) fn refresh(&mut self) {
        self.take_switch();
        self.retry_system();
        for track in self.tracks_mut() {
            track.refresh();
        }
    }

    /// R41: the call sound switch as it is now.
    fn take_switch(&mut self) {
        let on = (self.switch)();
        self.set_call_sound(on);
    }

    /// R41: the computer's sound is on and recording, but has no track yet: a start that failed is tried again.
    fn retry_system(&mut self) {
        if self.call_sound && self.system.is_none() && !self.microphone.paused() {
            self.open_system();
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

    /// R41: the computer's sound's first track, opened during the recording on its timeline. A start that fails is told
    /// once, until one works.
    fn open_system(&mut self) {
        let device = (self.pick)(Source::System);
        match Track::start_on(Source::System, self.origin, &self.system_wav, device) {
            Ok(mut system) => {
                if let Some(watch) = &self.watch {
                    system.follow(watch);
                }
                self.system = Some(system);
                self.system_failed = false;
            }
            Err(e) => {
                if !self.system_failed {
                    delia_core::log::log(
                        "could not start recording the computer's sound",
                        &[("error", &e)],
                    );
                }
                self.system_failed = true;
            }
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

    /// Note R29: where the stopped recording lost sound, the microphone's places first, up to its stop time.
    pub(crate) fn losses(&self, asked: Instant) -> Vec<Loss> {
        let end = asked.saturating_duration_since(self.origin);
        self.tracks().flat_map(|track| track.losses(end)).collect()
    }

    /// R36: closes both devices at one instant on the timeline, read before either closes, as Stop reads its own (R13).
    /// Pause while paused changes nothing.
    pub(crate) fn pause(&mut self) {
        self.paused_once = true;
        self.pauses += 1;
        let at = self.origin.elapsed();
        for track in self.tracks_mut() {
            track.pause_at(at);
        }
    }

    /// R36: reopens each source on its current device, on the same timeline; the computer's sound only while it is
    /// recorded (R41).
    pub(crate) fn resume(&mut self) {
        if !self.microphone.paused() {
            return;
        }
        // The switch as it is now, read while still paused, so a change saved since the last check is what reopens.
        self.take_switch();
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
    /// R34: what the quiet is judged by: how far the live transcript examined the microphone, which sends audio
    /// whenever it records, and where the latest stretch of it never examined ended, in ms; the most audio the computer's
    /// sound has waiting for it while it is recorded; and how often any source was interrupted or changed device, so
    /// an interruption a reopen already mended still starts the quiet again. None while the live transcript cannot
    /// vouch for the quiet: during a Pause, or while a source recorded is missing or not connected.
    pub(crate) fn live_quiet(&self) -> Option<LiveQuiet> {
        let system = match (&self.system, self.call_sound) {
            (_, false) => None,
            (Some(system), true) => Some(system),
            (None, true) => return None,
        };
        let tracks = || std::iter::once(&self.microphone).chain(system);
        if self.paused() || !tracks().all(|track| track.status().connected) {
            return None;
        }
        let ms = |s: f64| (s * 1000.0).round() as u64;
        let (examined, lost) = self.microphone.live_examined();
        // The computer's sound never examined, as words dropped before the live transcript reached them or a gap,
        // starts the quiet again too.
        let others_lost = system.map_or(0.0, |system| system.live_examined().1);
        Some(LiveQuiet {
            examined: ms(examined),
            lost: ms(lost.max(others_lost)),
            others_pending: system.map_or(0, |system| ms(system.live_pending())),
            audible: tracks().any(Track::live_pending_audible),
            interruptions: tracks().map(Track::breaks).sum(),
        })
    }

    /// Detection R2, R5: what the quiet of the computer's sound is judged by, whatever the microphone does: how far it
    /// is known, where the latest stretch of it never examined ended, and what waits for the live transcript. A loopback
    /// idle with all it sent examined played nothing up to now, and a source gone, turned off or not connected, sends
    /// nothing more, so neither holds a call's end for ever. None during a Pause and while it has no track.
    pub(crate) fn others_view(&self) -> Option<OthersView> {
        let system = self.system.as_ref().filter(|_| !self.paused())?;
        let ms = |s: f64| (s * 1000.0).round() as u64;
        let here = self.call_sound && system.status().connected;
        let (examined, lost) = system.live_examined();
        let pending = ms(system.live_pending());
        Some(OthersView {
            examined: if system.live_idle() || (!here && pending == 0) {
                self.elapsed_ms()
            } else {
                ms(examined)
            },
            lost: ms(lost),
            pending,
            audible: system.live_pending_audible(),
            breaks: here.then(|| system.breaks()),
        })
    }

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
    use delia_core::clock::Instant;
    use delia_core::note::{CaptureWarning, SourceKind};
    use delia_store::notes::NoteStore;
    use std::sync::atomic::{AtomicBool, Ordering};

    /// The call sound switch these tests set; only the one test below reads it.
    static SOUND: AtomicBool = AtomicBool::new(false);

    fn sound() -> bool {
        SOUND.load(Ordering::SeqCst)
    }

    fn kinds(statuses: Vec<delia_audio::TrackStatus>) -> Vec<SourceKind> {
        statuses.iter().map(|status| status.kind).collect()
    }

    // spec: recording R41 R36 R13
    #[test]
    fn the_call_sound_turned_off_has_no_track_and_turned_on_opens_one_on_the_timeline() {
        let root =
            std::env::temp_dir().join(format!("delia-recorder-sound-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let store = NoteStore::at(root.clone()).unwrap();
        let id = "1762070400000";
        std::fs::create_dir_all(root.join(id)).unwrap();
        let system_wav = store.audio_path(id, SourceKind::System);
        // A computer's sound WAV an earlier failed start of the same draft left.
        std::fs::write(&system_wav, b"an earlier attempt").unwrap();

        // Off at Record: the computer's sound has no track, and the old WAV is gone, so none of it joins this one.
        SOUND.store(false, Ordering::SeqCst);
        let mut recorder = Recorder::start_on(&store, id, |_| None, sound).unwrap();
        assert_eq!(kinds(recorder.statuses()), [SourceKind::Microphone]);
        assert!(!system_wav.exists());
        assert!(recorder.take_live_chunk(SourceKind::System).is_none());

        // Turned on while paused, saved before the next check: Resume reads it and opens it, with the microphone.
        recorder.pause();
        SOUND.store(true, Ordering::SeqCst);
        recorder.resume();
        assert_eq!(
            kinds(recorder.shown_statuses()),
            [SourceKind::Microphone, SourceKind::System]
        );
        assert!(system_wav.exists());

        // Turned off: its line goes from the controls, the note keeps it, and Resume leaves it closed.
        SOUND.store(false, Ordering::SeqCst);
        recorder.take_switch();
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

    // spec: recording R41 R17
    #[test]
    fn a_computers_sound_that_cannot_start_is_shown_and_tried_again() {
        let root =
            std::env::temp_dir().join(format!("delia-recorder-retry-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let store = NoteStore::at(root.clone()).unwrap();
        let id = "1762070400000";
        std::fs::create_dir_all(root.join(id)).unwrap();
        let system_wav = store.audio_path(id, SourceKind::System);
        let mut recorder = Recorder::start_on(&store, id, |_| None, || false).unwrap();
        // Its WAV cannot be made: a folder stands where it goes.
        std::fs::create_dir(&system_wav).unwrap();
        recorder.set_call_sound(true);
        let shown = recorder.shown_statuses();
        assert_eq!(
            kinds(shown.clone()),
            [SourceKind::Microphone, SourceKind::System]
        );
        assert!(!shown[1].connected);
        assert_eq!(shown[1].warnings, [CaptureWarning::WriteFailed]);
        assert_eq!(
            kinds(recorder.statuses()),
            [SourceKind::Microphone],
            "no WAV, so the note does not list it"
        );
        // Once the WAV can be made, the next check starts it.
        std::fs::remove_dir(&system_wav).unwrap();
        recorder.retry_system();
        assert_eq!(
            kinds(recorder.statuses()),
            [SourceKind::Microphone, SourceKind::System]
        );
        assert!(system_wav.is_file());
        assert!(
            !recorder.shown_statuses()[1]
                .warnings
                .contains(&CaptureWarning::WriteFailed)
        );
        recorder.stop_tracks(Instant::now());
        drop(recorder);
        let _ = std::fs::remove_dir_all(&root);
    }
}
