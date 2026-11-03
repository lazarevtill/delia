// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/notes/mod.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
// Ported from Coucou windows/src-tauri/src/notes/storage.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
// Ported from Coucou windows/src-tauri/src/notes/progress.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The pipeline runner: one thread, one note at a time, each effect of the state machine carried out to the end
//! (R2 to R9). The completed note is saved before its audio is released (R6), and a failed save keeps the audio
//! and the note's earlier lines.

use crate::Inner;
use crate::engines::Decoder;
use delia_audio::{SAMPLE_RATE, read_wav};
use delia_core::note::{ErrorCode, NoteStatus, SourceKind};
use delia_core::pipeline::{Pipeline, PipelineEffect as Fx, PipelineEvent as Ev};
use delia_core::transcript::{TimedWord, build};
use delia_speech::{Chunk, EngineKind, plan_chunks, transcript_params};
use std::sync::Arc;
use std::sync::mpsc::Receiver;

/// A note to run: from `stop`, again after a failure, or again from its kept audio with another engine.
pub(crate) enum Job {
    Stop(String),
    Retry(String),
    /// R32: (id, the language whose engine the new run uses).
    Retranscribe(String, delia_core::note::Language),
}

/// Where a note's transcription is: which source, and how far into it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ProgressStage {
    Microphone,
    System,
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
/// plan is not its kind: with the microphone's WAV gone, the computer's sound is source 0.
#[derive(Default)]
struct Plan {
    kinds: Vec<SourceKind>,
    chunks: Vec<Vec<Chunk>>,
    totals_ms: Vec<u64>,
}

/// The slot of a source's words: the microphone's are Me's, the computer's the others'.
fn slot(kind: SourceKind) -> usize {
    match kind {
        SourceKind::Microphone => 0,
        SourceKind::System => 1,
    }
}

/// What one run keeps between chunks: the decoder, the samples of the source being decoded, and the words so far.
struct RunState {
    decoder: Option<Box<dyn Decoder>>,
    loaded: Option<usize>,
    samples: Vec<f32>,
    words: [Vec<TimedWord>; 2],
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
        loaded: None,
        samples: Vec::new(),
        words: [Vec::new(), Vec::new()],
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
                Fx::PrepareAudio => prepare(inner, id, &mut kind, &mut plan),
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
                Fx::Diarize => Some(Ev::StepFailed {
                    code: ErrorCode::DiarizeFailed,
                    detail: "telling the voices apart is not part of this phase".into(),
                }),
                Fx::SaveReady => {
                    let total_ms = plan.totals_ms.first().copied().unwrap_or(0);
                    inner.progress(id, ProgressStage::Saving, total_ms, total_ms);
                    save_ready(inner, id, &state.words)
                }
                Fx::DeleteAudio => match keep_or_sweep(inner) {
                    Ok(()) => Some(Ev::AudioDeleted),
                    Err(e) => {
                        // R8: the note is saved; a failed delete keeps the audio and changes nothing.
                        eprintln!("could not delete the audio of note {id}: {e}");
                        Some(Ev::StepFailed {
                            code: ErrorCode::DeleteFailed,
                            detail: e.to_string(),
                        })
                    }
                },
            };
        }
        let Some(next_event) = next else {
            return; // a MarkFailed batch ends the run
        };
        event = next_event;
    }
}

/// R2: the WAVs are read, cut into chunks and released again, and a missing end time becomes the start plus the
/// longest WAV (R22).
/// The note's language, fresh from memory.
fn note_language(inner: &Inner, id: &str) -> Option<delia_core::note::Language> {
    inner.note(id).map(|note| note.language)
}

/// R29: the engine Auto uses for this run: Parakeet's reading of the first `autoDetectSeconds` of the
/// microphone decides, and GigaAM only when it is installed.
fn auto_engine(inner: &Inner, id: &str, parakeet: EngineKind) -> EngineKind {
    let gigaam = EngineKind::GigaAm;
    if !inner.engines.installed(gigaam) {
        return parakeet;
    }
    let path = inner.store.audio_path(id, SourceKind::Microphone);
    let Ok(samples) = read_wav(&path) else {
        return parakeet;
    };
    let (detect_seconds, cyrillic_share) = delia_speech::auto_routing();
    let take = ((detect_seconds * f64::from(delia_audio::SAMPLE_RATE)) as usize).min(samples.len());
    let Ok(decoder) = inner.engines.decoder(parakeet) else {
        return parakeet;
    };
    let Some(words) = decoder.decode(&samples[..take], 0.0) else {
        return parakeet;
    };
    let text: String = words
        .iter()
        .map(|w| w.text.as_str())
        .collect::<Vec<_>>()
        .join(" ");
    let mut letters = 0usize;
    let mut cyrillic = 0usize;
    for c in text.chars().filter(|c| c.is_alphabetic()) {
        letters += 1;
        if ('\u{0400}'..='\u{04FF}').contains(&c) {
            cyrillic += 1;
        }
    }
    if letters > 0 && cyrillic as f64 / letters as f64 >= cyrillic_share {
        gigaam
    } else {
        parakeet
    }
}

fn prepare(inner: &Inner, id: &str, kind: &mut EngineKind, plan: &mut Plan) -> Option<Ev> {
    if !inner.engines.installed(*kind) {
        return Some(Ev::StepFailed {
            code: ErrorCode::ModelMissing,
            detail: kind.set().to_string(),
        });
    }
    // R29: Auto starts on Parakeet; mostly-Cyrillic first speech and GigaAM installed switches the run to it.
    if note_language(inner, id) == Some(delia_core::note::Language::Auto) {
        *kind = auto_engine(inner, id, *kind);
    }
    let note = inner.note(id)?;
    let mut longest_ms = 0;
    plan.kinds.clear();
    plan.chunks.clear();
    plan.totals_ms.clear();
    for source_kind in [SourceKind::Microphone, SourceKind::System] {
        let path = inner.store.audio_path(id, source_kind);
        if !path.exists() {
            continue; // the source never opened: no WAV, no list
        }
        let samples = match read_wav(&path) {
            Ok(samples) => samples,
            Err(e) => {
                return Some(Ev::StepFailed {
                    code: ErrorCode::AudioUnreadable,
                    detail: e.to_string(),
                });
            }
        };
        let ms = samples.len() as u64 * 1000 / u64::from(SAMPLE_RATE);
        longest_ms = longest_ms.max(ms);
        plan.kinds.push(source_kind);
        plan.totals_ms.push(ms);
        plan.chunks.push(plan_chunks(&samples, *kind));
        // The samples are read again, one source at a time, while decoding; nothing is held here.
        drop(samples);
    }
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
        diarize: false,
    })
}

/// R3, R4, R7: one chunk decoded and its words kept. The current source's samples are the only ones in memory.
fn decode(
    inner: &Inner,
    id: &str,
    kind: EngineKind,
    source: usize,
    chunk: usize,
    plan: &Plan,
    state: &mut RunState,
) -> Option<Ev> {
    let missing = || Ev::StepFailed {
        code: ErrorCode::DecodeFailed,
        detail: format!("chunk {chunk} of source {source} is not in the plan"),
    };
    let (Some(list), Some(&source_kind)) = (plan.chunks.get(source), plan.kinds.get(source)) else {
        return Some(missing());
    };
    let Some(part) = list.get(chunk) else {
        return Some(missing());
    };
    debug_assert!(!part.silent, "the pipeline never decodes a silent chunk");
    if state.loaded != Some(source) {
        state.loaded = None;
        state.samples = match read_wav(&inner.store.audio_path(id, source_kind)) {
            Ok(samples) => samples,
            Err(e) => {
                return Some(Ev::StepFailed {
                    code: ErrorCode::AudioUnreadable,
                    detail: e.to_string(),
                });
            }
        };
        state.loaded = Some(source);
    }
    let Some(audio) = state.samples.get(part.offset..part.offset + part.len) else {
        // The WAV changed between prepare and decode.
        return Some(Ev::StepFailed {
            code: ErrorCode::AudioUnreadable,
            detail: format!("chunk {chunk} of source {source} is past the end of its WAV"),
        });
    };
    if state.decoder.is_none() {
        match inner.engines.decoder(kind) {
            Ok(found) => state.decoder = Some(found),
            Err(reason) => {
                eprintln!("could not create the decoder: {reason}");
                return Some(Ev::StepFailed {
                    code: ErrorCode::DecodeFailed,
                    detail: reason,
                });
            }
        }
    }
    let offset_seconds = part.offset as f64 / f64::from(SAMPLE_RATE);
    match state
        .decoder
        .as_ref()
        .expect("just built")
        .decode(audio, offset_seconds)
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

/// R31: the finished notes' audio stays while the total is under the budget; the oldest is swept until it is.
/// A failed sweep keeps the audio and changes nothing (R8).
fn keep_or_sweep(inner: &Inner) -> std::io::Result<()> {
    let notes = inner.notes.lock().unwrap().clone();
    crate::sweep_audio(&inner.store, &notes, delia_audio::audio_retention_bytes())
}

/// R5, R6: the completed note is saved before its audio is released; memory takes the ready note only after the
/// save succeeds, so a failed save keeps the audio and the earlier lines.
fn save_ready(inner: &Inner, id: &str, words: &[Vec<TimedWord>; 2]) -> Option<Ev> {
    let labels = &inner.labels;
    let params = transcript_params();
    let person = |n: usize| labels.person.replace("{0}", &n.to_string());
    let transcript = build(&words[0], &words[1], &[], &params, &labels.me, &person);
    let saved = inner.update_saved(id, |note| {
        note.status = NoteStatus::Ready;
        note.error = None;
        note.speakers = transcript.speakers;
        note.lines = transcript.lines;
    });
    match saved {
        Ok(()) => Some(Ev::Saved),
        Err(detail) => Some(Ev::StepFailed {
            code: ErrorCode::SaveFailed,
            detail,
        }),
    }
}

/// The runner thread: one job at a time, in the order they were queued.
pub(crate) fn serve(inner: Arc<Inner>, jobs: Receiver<Job>) {
    while let Ok(job) = jobs.recv() {
        let id = match &job {
            Job::Stop(id) | Job::Retry(id) | Job::Retranscribe(id, _) => id.clone(),
        };
        run(&inner, &id, job);
        inner.job_done();
    }
}
