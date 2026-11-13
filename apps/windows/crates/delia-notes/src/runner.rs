// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/notes/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
// Ported from Coucou windows/src-tauri/src/notes/storage.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
// Ported from Coucou windows/src-tauri/src/notes/progress.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The pipeline runner: one thread, one note at a time, each effect of the state machine carried out to the end
//! (R2 to R9). The completed note is saved before its audio is released (R6), and a failed save keeps the audio
//! and the note's earlier lines.

use crate::engines::Decoder;
use crate::{EngineState, Inner};
use delia_audio::{SAMPLE_RATE, read_wav_range, wav_len};
use delia_core::language::{heard_enough, sounds_russian};
use delia_core::log::log;
use delia_core::note::{ErrorCode, Language, NoteStatus, SourceKind, VoicePrint};
use delia_core::pipeline::{Pipeline, PipelineEffect as Fx, PipelineEvent as Ev};
use delia_core::transcript::{TimedWord, Turn, build, build_room};
use delia_core::voice::{centroid, quantize_q15};
use delia_speech::{Chunk, EngineKind, plan_chunks_from, transcript_params};
use std::collections::HashMap;
use std::sync::Arc;
use std::sync::mpsc::Receiver;

/// A note to run: from `stop`, again after a failure, or again from its kept audio with another engine.
pub(crate) enum Job {
    Stop(String),
    Retry(String),
    /// R32: (id, the language whose engine the new run uses).
    Retranscribe(String, delia_core::note::Language),
}

impl Job {
    pub(crate) fn id(&self) -> &str {
        match self {
            Job::Stop(id) | Job::Retry(id) | Job::Retranscribe(id, _) => id,
        }
    }
}

/// Where a note's transcription is: which source, and how far into it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ProgressStage {
    Microphone,
    System,
    /// R33: telling the voices apart.
    Speakers,
    Saving,
}

impl ProgressStage {
    fn of(kind: SourceKind) -> ProgressStage {
        match kind {
            SourceKind::Microphone => ProgressStage::Microphone,
            SourceKind::System => ProgressStage::System,
        }
    }
}

/// What the runner reports after each chunk (R2).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Progress {
    pub id: String,
    pub stage: ProgressStage,
    pub done_ms: u64,
    pub total_ms: u64,
}

/// The audio plan of one run: each source that has a WAV, with its chunks and length. A source's position in the
/// plan is not its kind: with the microphone's WAV gone, the computer's sound is source 0. While Auto may still
/// switch to GigaAM, its chunks are planned too, in a second pass over the file.
#[derive(Default)]
struct Plan {
    kinds: Vec<SourceKind>,
    chunks: Vec<Vec<Chunk>>,
    gigaam_chunks: Vec<Vec<Chunk>>,
    totals_ms: Vec<u64>,
}

/// The slot of a source's words: the microphone's are Me's, the computer's the others'.
fn slot(kind: SourceKind) -> usize {
    match kind {
        SourceKind::Microphone => 0,
        SourceKind::System => 1,
    }
}

/// R33: whose voices the diarizer told apart, merged (voice-prints R2).
enum Voices {
    /// The computer's sound: its voices are the others, and the microphone stays Me.
    Call(Vec<Turn>),
    /// The microphone: everyone is on it.
    Room(Vec<Turn>),
}

/// What one run keeps between chunks: the decoder, loaded once, the words so far and the voices once told apart. Audio
/// is read one chunk at a time.
struct RunState {
    decoder: Option<Arc<dyn Decoder>>,
    words: [Vec<TimedWord>; 2],
    /// R29: the words Auto's detection heard, by microphone chunk, which the run takes when it stays on Parakeet
    /// instead of decoding those chunks again.
    detected: HashMap<usize, Vec<TimedWord>>,
    voices: Option<Voices>,
}

/// One pipeline run over a note's audio, from Stop or Retry to Done or Failed.
pub(crate) fn run(inner: &Inner, id: &str, job: Job) {
    let Some(note) = inner.note(id) else {
        return;
    };
    // R32: the click checked the note; by its turn a sweep may have taken the audio. A ready note stays ready.
    if matches!(job, Job::Retranscribe(..))
        && (note.status != NoteStatus::Ready || !inner.audio_kept(id))
    {
        (inner.emit)(crate::NotesEvent::Changed(id.to_string()));
        return;
    }
    // R29, R32: the run uses the chosen language, and the note takes it, so a Retry after a failure uses it too.
    if let Job::Retranscribe(_, language) = &job {
        inner.update(id, |note| {
            let changed = note.language != *language;
            note.language = *language;
            changed
        });
    }
    let mut kind = match &job {
        Job::Retranscribe(_, language) => EngineKind::for_language(*language),
        _ => EngineKind::for_language(note.language),
    };
    let mut pipeline = Pipeline::new(match &job {
        Job::Retranscribe(..) => NoteStatus::Recording,
        _ => note.status,
    });
    let mut event = match &job {
        Job::Retry(_) => Ev::Retry,
        Job::Stop(_) | Job::Retranscribe(..) => Ev::Stop,
    };
    let mut plan = Plan::default();
    let mut state = RunState {
        decoder: None,
        words: [Vec::new(), Vec::new()],
        detected: HashMap::new(),
        voices: None,
    };
    loop {
        let effects = pipeline.handle(event);
        if effects.is_empty() {
            return; // Done or Failed: nothing more to carry out
        }
        let mut next: Option<Ev> = None;
        for fx in effects {
            next = match fx {
                Fx::MarkProcessing => {
                    inner.set_status(id, NoteStatus::Processing, None);
                    None
                }
                Fx::MarkFailed { code, detail } => {
                    inner.set_failed(id, code, &detail);
                    None
                }
                Fx::PrepareAudio => prepare(inner, id, &mut kind, &mut plan, &mut state),
                Fx::Decode { source, chunk } => {
                    let step = decode(inner, id, kind, source, chunk, &plan, &mut state);
                    let done_ms = plan
                        .chunks
                        .get(source)
                        .and_then(|list| list.get(chunk))
                        .map(|part| (part.offset + part.len) as u64 * 1000 / u64::from(SAMPLE_RATE))
                        .unwrap_or(0);
                    let total_ms = plan.totals_ms.get(source).copied().unwrap_or(0);
                    if let Some(kind) = plan.kinds.get(source) {
                        inner.progress(id, ProgressStage::of(*kind), done_ms, total_ms);
                    }
                    step
                }
                Fx::Diarize => diarize(inner, id, &plan, &mut state),
                Fx::SaveReady => {
                    let total_ms = plan.totals_ms.first().copied().unwrap_or(0);
                    inner.progress(id, ProgressStage::Saving, total_ms, total_ms);
                    save_ready(inner, id, &state)
                }
                Fx::DeleteAudio => match keep_or_sweep(inner) {
                    Ok(()) => Some(Ev::AudioDeleted),
                    Err(e) => {
                        // R8: the note is saved; a failed delete keeps the audio and changes nothing.
                        log(
                            "could not sweep kept audio after saving a note",
                            &[("error", &e)],
                        );
                        Some(Ev::StepFailed {
                            code: ErrorCode::DeleteFailed,
                            detail: e.to_string(),
                        })
                    }
                },
            };
        }
        let Some(next_event) = next else {
            return; // a MarkFailed batch, or a wait for the engine (R30), ends the run
        };
        event = next_event;
    }
}

/// R2: the WAVs are planned into chunks, one chunk's worth read at a time, and a missing end time becomes the start plus the
/// longest WAV (R22). R29: Auto on Parakeet, with GigaAM installed or downloading, reads the microphone's first speech
/// and switches the run to GigaAM when it is mostly Cyrillic, waiting for GigaAM while it downloads. R30: with the
/// engine missing, the note waits for it and the run ends.
fn prepare(
    inner: &Inner,
    id: &str,
    kind: &mut EngineKind,
    plan: &mut Plan,
    state: &mut RunState,
) -> Option<Ev> {
    if inner.engine_or_wait(id, *kind, false) != EngineState::Installed {
        return None;
    }
    let note = inner.note(id)?;
    let detect = note.language == Language::Auto
        && *kind == EngineKind::Parakeet
        && (inner.engines.installed(EngineKind::GigaAm)
            || inner.engines.downloading(EngineKind::GigaAm));
    let mut longest_ms = 0;
    *plan = Plan::default();
    for source_kind in [SourceKind::Microphone, SourceKind::System] {
        let path = inner.store.audio_path(id, source_kind);
        if !path.exists() {
            continue; // the source never opened: no WAV, no list
        }
        // Planned one chunk's worth at a time, as decoding reads it: a long call is never held whole.
        let read = |offset, len| read_wav_range(&path, offset, len);
        let planned = wav_len(&path).and_then(|total| {
            let chunks = plan_chunks_from(total, *kind, read)?;
            let gigaam = match detect {
                true => plan_chunks_from(total, EngineKind::GigaAm, read)?,
                false => Vec::new(),
            };
            Ok((total, chunks, gigaam))
        });
        let (total, chunks, gigaam) = match planned {
            Ok(planned) => planned,
            Err(e) => {
                return Some(Ev::StepFailed {
                    code: ErrorCode::AudioUnreadable,
                    detail: crate::os_detail("could not plan a WAV", &e),
                });
            }
        };
        let ms = total as u64 * 1000 / u64::from(SAMPLE_RATE);
        longest_ms = longest_ms.max(ms);
        plan.kinds.push(source_kind);
        plan.totals_ms.push(ms);
        plan.chunks.push(chunks);
        if detect {
            plan.gigaam_chunks.push(gigaam);
        }
    }
    let russian = match detect {
        true => match first_speech_is_russian(inner, id, plan, state) {
            Ok(russian) => russian,
            Err(failed) => return Some(failed),
        },
        false => false,
    };
    if russian {
        match inner.engine_or_wait(id, EngineKind::GigaAm, true) {
            EngineState::Installed => {
                *kind = EngineKind::GigaAm;
                state.decoder = None;
                state.detected.clear();
                plan.chunks = std::mem::take(&mut plan.gigaam_chunks);
            }
            // Detection runs again when GigaAM lands, or stops downloading.
            EngineState::Waiting => return None,
            EngineState::Missing => {}
        }
    }
    plan.gigaam_chunks.clear();
    if note.end_ms.is_none() {
        inner.set_end(id, note.start_ms + longest_ms as i64);
    }
    let silent = plan
        .chunks
        .iter()
        .map(|list| list.iter().map(|chunk| chunk.silent).collect())
        .collect();
    Some(Ev::AudioPrepared {
        silent,
        diarize: inner.engines.diarizer_installed(),
    })
}

/// R29: Parakeet reads the microphone's chunks in order until the words it hears span `detectSeconds`, and the
/// letters of the words within that span decide. Its decoder and the words of each chunk it read stay in the run,
/// for the run itself when it stays on Parakeet, and each chunk reports progress (R2). A decoder that does not load,
/// or a chunk that can't be read or decoded, fails the run as it would in the run itself (R6, R7), so the words read
/// before it never decide the engine.
fn first_speech_is_russian(
    inner: &Inner,
    id: &str,
    plan: &Plan,
    state: &mut RunState,
) -> Result<bool, Ev> {
    let Some(mic) = plan.kinds.iter().position(|k| *k == SourceKind::Microphone) else {
        return Ok(false);
    };
    // A detail is only what the OS said: the window words the error from its code, in the user's language.
    let decode_failed = || Ev::StepFailed {
        code: ErrorCode::DecodeFailed,
        detail: String::new(),
    };
    if state.decoder.is_none() {
        match inner.shared_decoder(EngineKind::Parakeet) {
            Ok(found) => state.decoder = Some(found),
            // The reason can name the model's files: the log holds none of it.
            Err(_) => {
                log("could not create the decoder", &[]);
                return Err(decode_failed());
            }
        }
    }
    let decoder = state.decoder.as_ref().expect("just built");
    let (detect_seconds, cyrillic_share) = delia_speech::auto_routing();
    let path = inner.store.audio_path(id, SourceKind::Microphone);
    let mut words: Vec<TimedWord> = Vec::new();
    for (index, chunk) in plan.chunks[mic].iter().enumerate() {
        if chunk.silent {
            continue;
        }
        let audio = match read_wav_range(&path, chunk.offset, chunk.len) {
            Ok(audio) if audio.len() == chunk.len => audio,
            Ok(_) => {
                log(
                    "a chunk of the microphone is past the end of its WAV",
                    &[("chunk", &index)],
                );
                return Err(Ev::StepFailed {
                    code: ErrorCode::AudioUnreadable,
                    detail: String::new(),
                });
            }
            Err(e) => {
                return Err(Ev::StepFailed {
                    code: ErrorCode::AudioUnreadable,
                    detail: crate::os_detail("could not read a chunk of the microphone", &e),
                });
            }
        };
        let Some(found) = decoder.decode(&audio, chunk.offset as f64 / f64::from(SAMPLE_RATE))
        else {
            return Err(decode_failed());
        };
        words.extend(found.iter().cloned());
        state.detected.insert(index, found);
        let done_ms = (chunk.offset + chunk.len) as u64 * 1000 / u64::from(SAMPLE_RATE);
        inner.progress(id, ProgressStage::Microphone, done_ms, plan.totals_ms[mic]);
        if heard_enough(&words, detect_seconds) {
            break;
        }
    }
    Ok(sounds_russian(&words, detect_seconds, cyrillic_share))
}

/// R3, R4, R7: one chunk read and decoded, and its words kept.
fn decode(
    inner: &Inner,
    id: &str,
    kind: EngineKind,
    source: usize,
    chunk: usize,
    plan: &Plan,
    state: &mut RunState,
) -> Option<Ev> {
    // A detail is only what the OS said: the window words the error from its code, in the user's language.
    let missing = || {
        log(
            "a chunk is not in the plan",
            &[("chunk", &chunk), ("source", &source)],
        );
        Ev::StepFailed {
            code: ErrorCode::DecodeFailed,
            detail: String::new(),
        }
    };
    let (Some(list), Some(&source_kind)) = (plan.chunks.get(source), plan.kinds.get(source)) else {
        return Some(missing());
    };
    let Some(part) = list.get(chunk) else {
        return Some(missing());
    };
    debug_assert!(!part.silent, "the pipeline never decodes a silent chunk");
    if source_kind == SourceKind::Microphone
        && let Some(found) = state.detected.remove(&chunk)
    {
        // R29: Auto's detection already decoded this chunk with the engine the run stayed on.
        state.words[slot(source_kind)].extend(found);
        return Some(Ev::ChunkDone { source, chunk });
    }
    let audio = match read_wav_range(
        &inner.store.audio_path(id, source_kind),
        part.offset,
        part.len,
    ) {
        Ok(audio) if audio.len() == part.len => audio,
        Ok(_) => {
            log(
                "a chunk is past the end of its WAV",
                &[("chunk", &chunk), ("source", &source)],
            );
            return Some(Ev::StepFailed {
                code: ErrorCode::AudioUnreadable,
                detail: String::new(),
            });
        }
        Err(e) => {
            return Some(Ev::StepFailed {
                code: ErrorCode::AudioUnreadable,
                detail: crate::os_detail("could not read a chunk", &e),
            });
        }
    };
    if state.decoder.is_none() {
        match inner.shared_decoder(kind) {
            Ok(found) => state.decoder = Some(found),
            // The reason can name the model's files: the log holds none of it.
            Err(_) => {
                log("could not create the decoder", &[]);
                return Some(Ev::StepFailed {
                    code: ErrorCode::DecodeFailed,
                    detail: String::new(),
                });
            }
        }
    }
    let offset_seconds = part.offset as f64 / f64::from(SAMPLE_RATE);
    match state
        .decoder
        .as_ref()
        .expect("just built")
        .decode(&audio, offset_seconds)
    {
        Some(found) => {
            state.words[slot(source_kind)].extend(found);
            Some(Ev::ChunkDone { source, chunk })
        }
        None => Some(Ev::StepFailed {
            code: ErrorCode::DecodeFailed,
            detail: String::new(),
        }),
    }
}

/// R31: the finished notes' audio stays while the total is under the budget; the oldest is swept until it is, and
/// the app hears of each, which loses Re-transcribe (R32). A failed sweep keeps the audio and changes nothing (R8).
fn keep_or_sweep(inner: &Inner) -> std::io::Result<()> {
    let notes = inner.headers();
    crate::sweep_audio(&inner.store, &notes, inner.retention_bytes, |id| {
        (inner.emit)(crate::NotesEvent::Changed(id.to_string()))
    })
}

/// R33: the voices come from the source `voices_source` picks, and from the microphone only when it holds more than
/// one voice; else nothing is diarized. The speech engine is released first. The diarizer takes the source one part
/// of at most `partSeconds` at a time; the parts' turns are merged (voice-prints R2) and joined into persons
/// (voice-prints R6), and kept for saving.
fn diarize(inner: &Inner, id: &str, plan: &Plan, state: &mut RunState) -> Option<Ev> {
    state.decoder = None;
    let Some(source) = delia_speech::voices_source(
        state.words[slot(SourceKind::System)].len(),
        state.words[slot(SourceKind::Microphone)].len(),
    ) else {
        return Some(Ev::Diarized);
    };
    let total_ms = plan
        .kinds
        .iter()
        .position(|kind| *kind == source)
        .and_then(|i| plan.totals_ms.get(i).copied())
        .unwrap_or(0);
    inner.progress(id, ProgressStage::Speakers, 0, total_ms);
    let path = inner.store.audio_path(id, source);
    let unreadable = |e: &std::io::Error| Ev::StepFailed {
        code: ErrorCode::AudioUnreadable,
        detail: crate::os_detail("could not read a source's audio for the speakers", e),
    };
    let total = match wav_len(&path) {
        Ok(total) => total,
        Err(e) => return Some(unreadable(&e)),
    };
    let found = delia_speech::diarize_in_parts(
        total,
        delia_speech::part_samples(),
        delia_speech::link_similarity(),
        |offset, len| read_wav_range(&path, offset, len),
        |part| inner.engines.diarize(part),
        |offset| {
            let done_ms = offset as u64 * 1000 / u64::from(SAMPLE_RATE);
            inner.progress(id, ProgressStage::Speakers, done_ms, total_ms);
        },
    );
    let turns = match found {
        Ok(turns) => turns,
        Err(delia_speech::PartsError::Read(e)) => return Some(unreadable(&e)),
        // The reason can name the model's files: the log holds none of it.
        Err(delia_speech::PartsError::Diarize(_)) => {
            log("could not tell the voices of a note apart", &[]);
            return Some(Ev::StepFailed {
                code: ErrorCode::DiarizeFailed,
                detail: String::new(),
            });
        }
    };
    state.voices = match source {
        SourceKind::System => Some(Voices::Call(turns)),
        SourceKind::Microphone => {
            let mut voices: Vec<&str> = turns.iter().map(|t| t.speaker.as_str()).collect();
            voices.sort_unstable();
            voices.dedup();
            // One voice on the microphone is the user alone: Me, as without the diarizer.
            (voices.len() > 1).then_some(Voices::Room(turns))
        }
    };
    Some(Ev::Diarized)
}

/// R5, R6: the completed note is saved before its audio is released; memory takes the ready note only after the
/// save succeeds, so a failed save keeps the audio and the earlier lines. R33, voice-prints R4: each person whose voice
/// has a centroid keeps it as a print.
fn save_ready(inner: &Inner, id: &str, state: &RunState) -> Option<Ev> {
    let labels = &inner.labels;
    let params = transcript_params();
    let person = |n: usize| labels.person.replace("{0}", &n.to_string());
    let words = &state.words;
    let (mut transcript, turns) = match &state.voices {
        Some(Voices::Call(turns)) => (
            build(&words[0], &words[1], turns, &params, &labels.me, &person),
            Some(turns),
        ),
        Some(Voices::Room(turns)) => (
            build_room(&words[0], &words[1], turns, &params, &person),
            Some(turns),
        ),
        None => (
            build(&words[0], &words[1], &[], &params, &labels.me, &person),
            None,
        ),
    };
    if let Some(turns) = turns {
        let model = inner.engines.embedding_model();
        for (voice, speaker_id) in &transcript.voices {
            let Some(centroid) = centroid(turns, voice) else {
                continue;
            };
            if let Some(speaker) = transcript.speakers.iter_mut().find(|s| &s.id == speaker_id) {
                speaker.voice_print = Some(VoicePrint {
                    model: model.clone(),
                    q15: quantize_q15(&centroid),
                });
            }
        }
    }
    let saved = inner.update_saved(id, |note| {
        note.status = NoteStatus::Ready;
        note.error = None;
        note.speakers = transcript.speakers;
        note.lines = transcript.lines;
        true
    });
    match saved {
        Ok(()) => Some(Ev::Saved),
        Err(detail) => Some(Ev::StepFailed {
            code: ErrorCode::SaveFailed,
            detail,
        }),
    }
}

/// The runner thread: one job at a time, in the order they were queued, at low priority (R38).
pub(crate) fn serve(inner: Arc<Inner>, jobs: Receiver<Job>) {
    crate::power::run_at_low_priority();
    while let Ok(job) = jobs.recv() {
        let id = job.id().to_string();
        run(&inner, &id, job);
        inner.job_done(&id);
    }
}
