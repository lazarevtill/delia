// spec: recording R27
// The end-to-end proof of the phase: the English reference, played aloud through the default playback device
// while Delia records, comes back through capture, the pipeline and the saved note. No person and no desktop
// input; the test plays audio only.

use delia_audio::{SAMPLE_RATE, Source, default_device, read_wav};
use delia_core::text::{normalized_words, word_distance};
use delia_notes::{Labels, Notes, NotesEvent, SpeechEngines, SystemRequired};
use delia_speech::{EngineKind, Recognizer, transcribe};
use delia_store::notes::NoteStore;
use std::path::{Path, PathBuf};
use std::sync::mpsc;
use std::time::{Duration, Instant};

/// Plays `samples` (16 kHz mono) on the default playback device, at the device's own rate with linear
/// interpolation, and blocks until the last sample has played. The volume is not touched.
fn play(reference: &[f32]) -> Result<(), String> {
    use cpal::traits::{DeviceTrait, StreamTrait};
    // The stream's callbacks must own what they play.
    let samples: std::sync::Arc<Vec<f32>> = std::sync::Arc::new(reference.to_vec());
    let device = default_device(Source::System).ok_or("no default playback device")?;
    let config = device
        .default_output_config()
        .map_err(|e| format!("the playback device did not answer: {e}"))?;
    let rate = f64::from(config.sample_rate());
    let channels = config.channels().max(1) as usize;
    let step = f64::from(SAMPLE_RATE) / rate;
    let mut played = 0usize; // output frames written
    let frames = (samples.len() as f64 / step).ceil() as usize + 1;
    let seconds = samples.len() / SAMPLE_RATE as usize;
    let (done, finished) = mpsc::channel::<()>();
    let mut give = move |buffer: &mut [f32], _info: &cpal::OutputCallbackInfo| {
        for frame in buffer.chunks_mut(channels) {
            let at = played as f64 * step;
            let i = at.floor() as usize;
            let mix = if i + 1 < samples.len() {
                let frac = ((at - i as f64) as f32).clamp(0.0, 1.0);
                samples[i] * (1.0 - frac) + samples[i + 1] * frac
            } else {
                *samples.last().unwrap_or(&0.0)
            };
            for channel in frame {
                *channel = mix;
            }
            played += 1;
        }
        if played >= frames {
            let _ = done.send(());
        }
    };
    let stream = match config.sample_format() {
        cpal::SampleFormat::F32 => device
            .build_output_stream(
                config.into(),
                move |buffer: &mut [f32], info| give(buffer, info),
                |e| panic!("the playback stream failed: {e}"),
                None,
            )
            .map_err(|e| e.to_string())?,
        cpal::SampleFormat::I16 => {
            let mut sink = give;
            device
                .build_output_stream(
                    config.into(),
                    move |buffer: &mut [i16], info| {
                        let mut as_floats = vec![0.0; buffer.len()];
                        sink(&mut as_floats, info);
                        for (slot, sample) in buffer.iter_mut().zip(as_floats) {
                            *slot = (sample * 32767.0).round().clamp(-32768.0, 32767.0) as i16;
                        }
                    },
                    |e| panic!("the playback stream failed: {e}"),
                    None,
                )
                .map_err(|e| e.to_string())?
        }
        other => return Err(format!("unsupported playback format {other}")),
    };
    stream.play().map_err(|e| e.to_string())?;
    let timeout = Duration::from_secs(seconds as u64 + 10);
    finished
        .recv_timeout(timeout)
        .map_err(|_| "the playback did not finish in time".to_string())?;
    drop(stream);
    Ok(())
}

#[test]
#[ignore = "hardware: plays the English reference aloud through the default playback device and records the microphone and the computer's sound; DELIA_HW_TESTS=1"]
fn a_played_recording_comes_back_as_a_transcript() {
    assert!(
        std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
        "a_played_recording_comes_back_as_a_transcript plays about 47 s of speech aloud: set DELIA_HW_TESTS=1 to run it"
    );
    let models: PathBuf = std::env::var_os("DELIA_MODELS_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            delia_store::DataDir::system()
                .expect("the data folder")
                .root()
                .join("models")
        });
    let kind = EngineKind::Parakeet;
    assert!(
        delia_net_probe(&models),
        "{} is not installed in {}: run Delia's setup first",
        kind.set(),
        models.display()
    );
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../shared/fixtures/speech");
    let samples = read_wav(&fixtures.join("librispeech-6930-75918.wav")).unwrap();
    let reference = normalized_words(
        &std::fs::read_to_string(fixtures.join("librispeech-6930-75918.txt")).unwrap(),
    );

    // The file itself.
    let recognizer = Recognizer::load(&models, kind).unwrap_or_else(|e| panic!("{e:?}"));
    let direct = transcribe(&recognizer, &samples, kind).expect("every chunk decodes");
    let direct_text: String = direct
        .iter()
        .map(|w| w.text.as_str())
        .collect::<Vec<_>>()
        .join(" ");
    let direct_words = normalized_words(&direct_text);
    let wer_direct = word_distance(&reference, &direct_words) as f64 / reference.len() as f64;
    assert!(wer_direct <= 0.06, "the file itself scored {wer_direct:.2}");

    // Record while the reference plays on the speakers.
    let temp = std::env::temp_dir().join(format!("delia-hw-loopback-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&temp);
    let store = NoteStore::at(temp.clone()).unwrap();
    let notes = Notes::open(
        store,
        std::sync::Arc::new(SpeechEngines {
            models_dir: models.clone(),
            downloading: Box::new(|_| false),
        }),
        std::sync::Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
        },
        delia_audio::audio_retention_bytes(),
        std::sync::Arc::new(|_| ()),
    );
    let started = Instant::now();
    let id = notes
        .start(
            "hw loopback".into(),
            "2026-11-02 00:00".into(),
            delia_core::note::Language::Auto,
            None,
        )
        .unwrap_or_else(|e| panic!("recording did not start: {e:?}"));
    std::thread::sleep(Duration::from_secs(1));
    play(&samples).expect("the reference played");
    std::thread::sleep(Duration::from_millis(1500));
    // R34: while it records, the live transcript has already put lines in the note.
    let live: Vec<String> = notes
        .get(&id)
        .expect("the note")
        .lines
        .iter()
        .filter(|line| line.id.starts_with("live-"))
        .map(|line| format!("{} {}: {}", line.id, line.speaker, line.text))
        .collect();
    println!(
        "{} live lines before Stop:
{}",
        live.len(),
        live.join(
            "
"
        )
    );
    assert!(
        live.iter().any(|line| line.contains(" others: ")),
        "the computer's sound shows live"
    );
    notes.stop().unwrap();
    assert!(
        notes.wait_idle(Duration::from_secs(180)),
        "the pipeline finished within 180 s"
    );
    let ran_for = started.elapsed();

    let note = notes.get(&id).expect("the note").clone();
    assert_eq!(note.status.as_str(), "ready", "{note:?}");
    assert!(note.error.is_none(), "{:?}", note.error);
    // R31: the audio of the finished note is kept under the budget, ready for another engine.
    assert!(temp.join(&id).join("mic.wav").exists());
    assert!(temp.join(&id).join("system.wav").exists());
    let system = note
        .sources
        .iter()
        .find(|s| s.kind.as_str() == "system")
        .expect("the system source");
    assert!(
        system.received && system.peak_permille >= 10,
        "the computer's sound came back below 1 % peak ({} permille): playback muted, or loopback on another device than playback",
        system.peak_permille
    );

    let loop_text: String = note
        .lines
        .iter()
        .filter(|line| line.speaker != "me")
        .map(|line| line.text.as_str())
        .collect::<Vec<_>>()
        .join(" ");
    let loop_words = normalized_words(&loop_text);
    let wer_loop = word_distance(&reference, &loop_words) as f64 / reference.len() as f64;
    println!("direct transcript: {direct_text}");
    println!("loop transcript:   {loop_text}");
    println!(
        "WER direct {:.2} %, loop {:.2} % of {} reference words; the run took {:.1} s",
        wer_direct * 100.0,
        wer_loop * 100.0,
        reference.len(),
        ran_for.as_secs_f64()
    );
    assert!(
        wer_loop <= wer_direct + 0.03,
        "the loop scored {wer_loop:.2} against {wer_direct:.2} on the file"
    );
    // R33: with the diarizer installed, the voices of the computer's sound are told apart and each keeps its print.
    for speaker in &note.speakers {
        println!(
            "speaker {} {:?}: print {}",
            speaker.id,
            speaker.name,
            speaker
                .voice_print
                .as_ref()
                .map_or("none".to_string(), |p| format!(
                    "{} values, model {}",
                    p.q15.len(),
                    p.model
                ))
        );
    }
    if delia_speech::diarizer_installed(&models) {
        let people: Vec<_> = note.speakers.iter().filter(|s| !s.is_me).collect();
        assert!(!people.is_empty(), "the reader is a person of the call");
        // Voice-prints R4: a voice with a centroid keeps a print; the voice shared by the others (recording R19), for
        // words far from every turn, has none.
        let prints: Vec<_> = people
            .iter()
            .filter_map(|s| s.voice_print.as_ref())
            .collect();
        assert!(!prints.is_empty(), "the reader's voice keeps a print");
        assert!(
            prints
                .iter()
                .all(|p| p.model == delia_speech::embedding_model()),
            "every print is of the embedding model"
        );
    }
    let _ = std::fs::remove_dir_all(temp);
}

// spec: recording R11 R34
#[test]
#[ignore = "hardware: records the microphone and the computer's sound for a moment and loads Parakeet; DELIA_HW_TESTS=1"]
fn stop_while_the_live_engine_loads_ends_the_recording_at_the_click() {
    assert!(
        std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
        "stop_while_the_live_engine_loads_ends_the_recording_at_the_click opens the audio devices: set DELIA_HW_TESTS=1 to run it"
    );
    let models: PathBuf = std::env::var_os("DELIA_MODELS_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            delia_store::DataDir::system()
                .expect("the data folder")
                .root()
                .join("models")
        });
    assert!(
        delia_net_probe(&models),
        "Parakeet is not installed in {}",
        models.display()
    );
    let temp = std::env::temp_dir().join(format!("delia-hw-stop-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&temp);
    let notes = Notes::open(
        NoteStore::at(temp.clone()).unwrap(),
        std::sync::Arc::new(SpeechEngines {
            models_dir: models,
            downloading: Box::new(|_| false),
        }),
        std::sync::Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
        },
        delia_audio::audio_retention_bytes(),
        std::sync::Arc::new(|_| ()),
    );
    let id = notes
        .start(
            "hw stop".into(),
            "2026-11-04 00:00".into(),
            delia_core::note::Language::Auto,
            None,
        )
        .unwrap_or_else(|e| panic!("recording did not start: {e:?}"));
    // Stop while the live thread is still loading the engine.
    std::thread::sleep(Duration::from_millis(200));
    let clicked_ms = delia_store::now_ms();
    notes.stop().unwrap();
    let returned_ms = delia_store::now_ms();
    let end_ms = notes
        .get(&id)
        .expect("the note")
        .end_ms
        .expect("Stop pinned the end");
    println!(
        "Stop returned {} ms after the click; the recording ends {} ms after it",
        returned_ms - clicked_ms,
        end_ms - clicked_ms
    );
    assert!(
        end_ms - clicked_ms < 500,
        "the recording ends at the click, not when the engine finished loading"
    );
    // The note's start is taken before the devices open, so neither WAV can be longer than the note.
    let note_ms = end_ms - notes.get(&id).expect("the note").start_ms;
    for wav in ["mic.wav", "system.wav"] {
        let wav_ms = delia_audio::wav_len(&temp.join(&id).join(wav)).unwrap() as i64 * 1000
            / i64::from(SAMPLE_RATE);
        println!("{wav}: {wav_ms} ms of a {note_ms} ms note");
        assert!(wav_ms <= note_ms, "{wav} keeps audio from after the click");
    }
    assert!(notes.wait_idle(Duration::from_secs(120)));
    let _ = std::fs::remove_dir_all(temp);
}

// spec: recording R25 R30 setup R17
#[test]
#[ignore = "hardware: records the microphone and the computer's sound for a moment, with no speech model; DELIA_HW_TESTS=1"]
fn record_with_no_model_installed_keeps_the_audio_and_waits_for_the_engine() {
    assert!(
        std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
        "record_with_no_model_installed_keeps_the_audio_and_waits_for_the_engine opens the audio devices: set DELIA_HW_TESTS=1 to run it"
    );
    let temp = std::env::temp_dir().join(format!("delia-hw-no-model-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&temp);
    let needs = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
    let heard = std::sync::Arc::clone(&needs);
    let notes = Notes::open(
        NoteStore::at(temp.join("notes")).unwrap(),
        std::sync::Arc::new(SpeechEngines {
            models_dir: temp.join("models"), // empty: no engine is installed
            downloading: Box::new(|_| true),
        }),
        std::sync::Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
        },
        delia_audio::audio_retention_bytes(),
        std::sync::Arc::new(move |event| {
            if let NotesEvent::NeedsEngine(kind) = event {
                heard.lock().unwrap().push(kind);
            }
        }),
    );
    let id = notes
        .start(
            "hw no model".into(),
            "2026-11-06 00:00".into(),
            delia_core::note::Language::Auto,
            None,
        )
        .unwrap_or_else(|e| panic!("Record waited for a model: {e:?}"));
    assert_eq!(
        needs.lock().unwrap().first(),
        Some(&EngineKind::Parakeet),
        "Record asks for its engine's download first"
    );
    std::thread::sleep(Duration::from_secs(1));
    notes.stop().unwrap();
    assert!(notes.wait_idle(Duration::from_secs(30)));
    let note = notes.get(&id).expect("the note");
    assert_eq!(
        note.status,
        delia_core::note::NoteStatus::Processing,
        "{note:?}"
    );
    assert_eq!(note.error, None);
    assert_eq!(notes.waiting(&id), Some(EngineKind::Parakeet));
    let kept: Vec<&str> = ["mic.wav", "system.wav"]
        .into_iter()
        .filter(|wav| temp.join("notes").join(&id).join(wav).exists())
        .collect();
    println!("kept {kept:?} for note {id}, waiting for Parakeet");
    assert!(!kept.is_empty(), "the recording kept its audio");
    let _ = std::fs::remove_dir_all(temp);
}

// spec: recording R13 R16 R36
#[test]
#[ignore = "hardware: records the microphone and the computer's sound for about 7 s with two pauses, with no speech model; plays nothing; DELIA_HW_TESTS=1"]
fn pause_resume_and_stop_while_paused_keep_one_timeline() {
    assert!(
        std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
        "pause_resume_and_stop_while_paused_keep_one_timeline opens the audio devices: set DELIA_HW_TESTS=1 to run it"
    );
    let temp = std::env::temp_dir().join(format!("delia-hw-pause-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&temp);
    let notes = Notes::open(
        NoteStore::at(temp.join("notes")).unwrap(),
        std::sync::Arc::new(SpeechEngines {
            models_dir: temp.join("models"), // empty: nothing loads and nothing is decoded
            downloading: Box::new(|_| false),
        }),
        std::sync::Arc::new(SystemRequired::new("Delia test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
        },
        delia_audio::audio_retention_bytes(),
        std::sync::Arc::new(|_| ()),
    );
    let id = notes
        .start(
            "hw pause".into(),
            "2026-11-06 00:00".into(),
            delia_core::note::Language::Auto,
            None,
        )
        .unwrap_or_else(|e| panic!("recording did not start: {e:?}"));
    std::thread::sleep(Duration::from_secs(1));

    notes.pause().unwrap();
    let paused = notes.status();
    assert!(paused.paused, "the recording says it is paused");
    assert!(
        paused.sources.iter().all(|s| !s.connected),
        "Pause closes both devices: {:?}",
        paused.sources
    );
    assert_eq!(notes.pause(), Ok(()), "Pause while paused changes nothing");
    // Longer than reopenAfterMs and a watch tick: recovery (R16) must not reopen a paused source.
    let config = delia_audio::config();
    std::thread::sleep(Duration::from_millis(
        config.reopen_after_ms + config.monitor_interval_ms + 500,
    ));
    let still = notes.status();
    assert!(
        still.paused && still.sources.iter().all(|s| !s.connected),
        "a paused source was reopened: {:?}",
        still.sources
    );
    assert!(
        still.elapsed_ms >= paused.elapsed_ms + config.reopen_after_ms,
        "the clock counts the pause"
    );

    notes.resume().unwrap();
    let resumed = notes.status();
    assert!(!resumed.paused);
    assert!(
        resumed.sources.iter().any(|s| s.connected),
        "Resume reopened no source: {:?}",
        resumed.sources
    );
    assert_eq!(
        notes.resume(),
        Ok(()),
        "Resume while recording changes nothing"
    );
    std::thread::sleep(Duration::from_secs(1));

    notes.pause().unwrap();
    let second = notes.status();
    std::thread::sleep(Duration::from_secs(1));
    let before_stop = notes.status();
    let clicked_ms = delia_store::now_ms();
    notes.stop().unwrap();
    let note = notes.get(&id).expect("the note");
    let end_ms = note.end_ms.expect("Stop pinned the end");
    println!(
        "Stop while paused: the recording ends {} ms after the click",
        end_ms - clicked_ms
    );
    assert!(end_ms - clicked_ms < 500, "the recording ends at the click");
    assert_eq!(note.status, delia_core::note::NoteStatus::Processing);
    for (stage, sources) in [
        ("paused", &paused.sources),
        ("resumed", &resumed.sources),
        ("paused again", &second.sources),
    ] {
        let warnings: Vec<_> = sources.iter().map(|s| &s.warnings).collect();
        println!("warnings {stage}: {warnings:?}");
    }
    let kept_warnings: Vec<_> = note.sources.iter().map(|s| &s.warnings).collect();
    println!("warnings the note keeps: {kept_warnings:?}");

    // Exact digital silence from each Pause (read after it returned) to its Resume or Stop (read before the call).
    let tolerance_ms = config.align_tolerance_ms;
    let at = |ms: u64| (ms * u64::from(SAMPLE_RATE) / 1000) as usize;
    let pauses = [
        (paused.elapsed_ms, still.elapsed_ms),
        (second.elapsed_ms, before_stop.elapsed_ms),
    ];
    let note_ms = (end_ms - note.start_ms) as u64;
    let mut kept = 0;
    for wav in ["mic.wav", "system.wav"] {
        let path = temp.join("notes").join(&id).join(wav);
        if !path.exists() {
            continue;
        }
        kept += 1;
        let samples = read_wav(&path).unwrap();
        let wav_ms = samples.len() as u64 * 1000 / u64::from(SAMPLE_RATE);
        let sounding = samples[..at(paused.elapsed_ms).min(samples.len())]
            .iter()
            .filter(|v| **v != 0.0)
            .count();
        println!(
            "{wav}: {wav_ms} ms of a {note_ms} ms note; {sounding} non-zero samples before the first pause"
        );
        assert!(
            wav_ms + tolerance_ms >= before_stop.elapsed_ms && wav_ms <= note_ms,
            "{wav} is not padded to the stop"
        );
        for (from, to) in pauses {
            let (from, to) = (at(from), at(to).min(samples.len()));
            assert!(
                samples[from..to].iter().all(|v| *v == 0.0),
                "{wav} holds sound between {from} and {to}, inside a pause"
            );
        }
    }
    assert!(kept > 0, "the recording kept no audio");
    assert!(notes.wait_idle(Duration::from_secs(30)));
    assert_eq!(notes.waiting(&id), Some(EngineKind::Parakeet));
    // The WAVs hold room audio: gone before the test ends.
    std::fs::remove_dir_all(&temp).unwrap();
}

/// The system's execution state, as `CallNtPowerInformation` reads it without administrator rights: its
/// `ES_SYSTEM_REQUIRED` bit is set while any program holds a system-required power request.
fn execution_state() -> u32 {
    use windows_sys::Win32::System::Power::{CallNtPowerInformation, SystemExecutionState};
    let mut state = 0u32;
    // SAFETY: this level takes no input and writes one u32 into the buffer it is given.
    let status = unsafe {
        CallNtPowerInformation(
            SystemExecutionState,
            std::ptr::null(),
            0,
            (&raw mut state).cast(),
            size_of::<u32>() as u32,
        )
    };
    assert_eq!(status, 0, "CallNtPowerInformation: NTSTATUS {status:#x}");
    state
}

// spec: recording R38
#[test]
#[ignore = "hardware: records the microphone and the computer's sound for about 2 s with a pause, with no speech model; plays nothing; DELIA_HW_TESTS=1"]
fn a_recording_keeps_the_pc_awake_until_stop() {
    use windows_sys::Win32::System::Power::{ES_DISPLAY_REQUIRED, ES_SYSTEM_REQUIRED};
    assert!(
        std::env::var("DELIA_HW_TESTS").as_deref() == Ok("1"),
        "a_recording_keeps_the_pc_awake_until_stop opens the audio devices: set DELIA_HW_TESTS=1 to run it"
    );
    let before = execution_state();
    assert_eq!(
        before & ES_SYSTEM_REQUIRED,
        0,
        "another program keeps the PC awake now (`powercfg /requests`, as an administrator, names it), so Delia's \
         request can't be told apart: run this again once it ends"
    );
    let temp = std::env::temp_dir().join(format!("delia-hw-awake-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&temp);
    let notes = Notes::open(
        NoteStore::at(temp.join("notes")).unwrap(),
        std::sync::Arc::new(SpeechEngines {
            models_dir: temp.join("models"), // empty: nothing loads and nothing is decoded
            downloading: Box::new(|_| false),
        }),
        std::sync::Arc::new(SystemRequired::new("Delia hardware test")),
        Labels {
            me: "Me".into(),
            person: "Person {0}".into(),
            others: "Others".into(),
        },
        delia_audio::audio_retention_bytes(),
        std::sync::Arc::new(|_| ()),
    );
    notes
        .start(
            "hw awake".into(),
            "2026-11-07 00:00".into(),
            delia_core::note::Language::Auto,
            None,
        )
        .unwrap_or_else(|e| panic!("recording did not start: {e:?}"));
    let recording = execution_state();
    std::thread::sleep(Duration::from_secs(1));
    notes.pause().unwrap();
    // Both devices are closed: no audio stream keeps the PC awake now, only a power request.
    let paused = execution_state();
    std::thread::sleep(Duration::from_secs(1));
    notes.stop().unwrap();
    let stopped = execution_state();
    assert!(notes.wait_idle(Duration::from_secs(30)));
    // The WAVs hold room audio: gone before anything is checked.
    std::fs::remove_dir_all(&temp).unwrap();
    println!(
        "execution state before {before:#x}, recording {recording:#x}, paused {paused:#x}, stopped {stopped:#x}"
    );
    assert_ne!(
        recording & ES_SYSTEM_REQUIRED,
        0,
        "not awake while recording"
    );
    assert_ne!(paused & ES_SYSTEM_REQUIRED, 0, "not awake while paused");
    assert_eq!(
        paused & ES_DISPLAY_REQUIRED,
        before & ES_DISPLAY_REQUIRED,
        "Delia keeps the display on"
    );
    assert_eq!(stopped & ES_SYSTEM_REQUIRED, 0, "still awake after Stop");
}

/// `delia_net::set_installed`, through the only crate allowed on the network's manifest.
fn delia_net_probe(models: &Path) -> bool {
    delia_net::set_installed(models, EngineKind::Parakeet.set())
}
