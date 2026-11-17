// Spec: docs/specs/ask.md
//! Ask anything (R1 to R4): a question across the saved calls, sent only on a click and only to the engine the user
//! chose for summaries, with the newest calls that fit, named on the page before the click.

use crate::credentials;
use crate::notes::NotesState;
use crate::strings::s;
use crate::summary::{self, Engine};
use delia_core::ask::{AskLabels, Asked, Call, ask, has_something};
use delia_core::log::log;
use delia_core::markdown::minutes;
use delia_core::note::{Note, NoteStatus};
use delia_core::summary::Line;
use delia_store::meeting_file::MeetingFile;
use serde::{Deserialize, Serialize};
use std::sync::LazyLock;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;
use tauri::State;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    system: String,
    share: f64,
    max_question_chars: usize,
    labels: LabelsJson,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct LabelsJson {
    question: String,
    call: String,
    minutes: String,
    people: String,
    agenda: String,
    my_notes: String,
    summary: String,
    transcript: String,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/ask.json"))
        .expect("shared/config/ask.json is valid; a test reads it")
});

/// R3: one question at a time.
static ASKING: AtomicBool = AtomicBool::new(false);

/// R3: what the page names before the click: how many calls go and how many that had something to say stay out.
#[derive(Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct AskPlan {
    taken: usize,
    left: usize,
    /// The calls the request would carry, by id, which a click sends back so nothing else goes (R3).
    calls: Vec<String>,
}

/// One call an answer was asked with, for the page to name.
#[derive(Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct CallRef {
    id: String,
    title: String,
    start: String,
}

/// R3: the engine's answer and the calls it was asked with.
#[derive(Serialize, Debug)]
#[serde(rename_all = "camelCase")]
pub struct AskAnswer {
    text: String,
    calls: Vec<CallRef>,
}

/// A saved call as the request reads it: the note, its summary's text and its meeting file.
struct Saved {
    note: Note,
    summary: Option<String>,
    meeting: MeetingFile,
}

/// R2: the ready calls, newest first, each read whole with its summary and meeting file; one that cannot be read now is
/// left out, as the notes list leaves it.
fn saved_calls(state: &NotesState) -> Vec<Saved> {
    let store = state.notes.store();
    state
        .notes
        .list()
        .0
        .into_iter()
        .filter(|h| h.status == NoteStatus::Ready)
        .filter_map(|h| {
            let note = state.notes.get(&h.id)?;
            let summary = store
                .read_summary(&h.id)
                .ok()
                .flatten()
                .and_then(|f| f.summary)
                .map(|s| s.text);
            let meeting = store.read_meeting(&h.id).ok().flatten().unwrap_or_default();
            Some(Saved {
                note,
                summary,
                meeting,
            })
        })
        .collect()
}

/// R1, R2: the request for `question` over `saved` within `max_chars`, and the calls it carries.
fn build(
    question: &str,
    saved: &[Saved],
    max_chars: usize,
) -> Result<(Asked, Vec<CallRef>), String> {
    if question.trim().is_empty() {
        return Err(s::ask_error_blank());
    }
    if question.chars().count() > CONFIG.max_question_chars {
        return Err(s::ask_error_too_long());
    }
    let l = &CONFIG.labels;
    let labels = AskLabels {
        question: &l.question,
        call: &l.call,
        minutes: &l.minutes,
        people: &l.people,
        agenda: &l.agenda,
        my_notes: &l.my_notes,
        summary: &l.summary,
        transcript: &l.transcript,
    };
    let calls: Vec<Call> = saved
        .iter()
        .map(|c| Call {
            title: &c.note.title,
            start: &c.note.start_local,
            minutes: minutes(c.note.start_ms, c.note.end_ms),
            people: &c.meeting.attendees,
            agenda: c.meeting.agenda.as_deref(),
            my_notes: &c.note.my_notes,
            summary: c.summary.as_deref(),
            lines: c
                .note
                .lines
                .iter()
                .map(|line| Line {
                    speaker: c
                        .note
                        .speakers
                        .iter()
                        .find(|s| s.id == line.speaker)
                        .map_or(line.speaker.as_str(), |s| s.name.as_str()),
                    start_ms: line.start_ms,
                    text: &line.text,
                })
                .collect(),
        })
        .collect();
    let Some(asked) = ask(&labels, question, &calls, max_chars) else {
        return Err(s::ask_error_too_long());
    };
    let refs = saved
        .iter()
        .zip(&calls)
        .filter(|(_, call)| has_something(call))
        .take(asked.taken)
        .map(|(c, _)| CallRef {
            id: c.note.id.clone(),
            title: c.note.title.clone(),
            start: c.note.start_local.clone(),
        })
        .collect();
    Ok((asked, refs))
}

/// R3: the request for `question`, only when it carries exactly the calls the page `named` before the click, and at
/// least one; otherwise nothing is sent, so a call that finished meanwhile never goes unnamed.
fn bound(
    question: &str,
    saved: &[Saved],
    max_chars: usize,
    named: &[String],
) -> Result<(Asked, Vec<CallRef>), String> {
    let (asked, calls) = build(question, saved, max_chars)?;
    if calls.is_empty() {
        return Err(s::ask_none());
    }
    if !calls.iter().map(|c| &c.id).eq(named.iter()) {
        return Err(s::ask_error_changed());
    }
    Ok((asked, calls))
}

/// The engine the user chose and how many characters of the user's text it takes for a question (R2).
fn chosen(state: &NotesState) -> Result<(Engine, usize), String> {
    let settings = state.settings.lock().unwrap().clone();
    let Some(id) = settings.summary_engine.clone() else {
        return Err(s::ask_choose_engine());
    };
    let engine = summary::engine(&settings, &id)?;
    let max = (engine.max_request_chars() as f64 * CONFIG.share) as usize;
    Ok((engine, max))
}

/// R3: what a click on Ask would send, for the question as typed.
#[tauri::command(async)]
pub fn ask_plan(state: State<NotesState>, question: String) -> Result<AskPlan, String> {
    let (_, max) = chosen(&state)?;
    let saved = saved_calls(&state);
    // A question still to type plans as one that holds a character, so the page names the calls before it is typed.
    let question = if question.trim().is_empty() {
        "?".to_string()
    } else {
        question
    };
    let (asked, calls) = build(&question, &saved, max)?;
    Ok(AskPlan {
        taken: asked.taken,
        left: asked.left,
        calls: calls.into_iter().map(|c| c.id).collect(),
    })
}

/// R3, R4: sends the question and the calls that fit to the chosen engine, and gives its answer; nothing is saved.
#[tauri::command(async)]
pub fn ask_send(
    state: State<NotesState>,
    question: String,
    calls: Vec<String>,
) -> Result<AskAnswer, String> {
    if ASKING.swap(true, Ordering::SeqCst) {
        return Err(s::ask_error_running());
    }
    let answer = send(&state, &question, &calls);
    ASKING.store(false, Ordering::SeqCst);
    answer
}

fn send(state: &NotesState, question: &str, named: &[String]) -> Result<AskAnswer, String> {
    let (engine, max) = chosen(state)?;
    let saved = saved_calls(state);
    let (asked, calls) = bound(question, &saved, max, named)?;
    let began = Instant::now();
    let key = credentials::read(&credentials::target(engine.preset_id()))
        .map_err(|e| s::summary_error_key(&e.to_string()))?;
    match summary::ask(&engine, key.as_ref(), &CONFIG.system, &asked.user) {
        Ok(text) => {
            log("a question was answered", &[("duration", &began.elapsed())]);
            Ok(AskAnswer { text, calls })
        }
        Err((code, words)) => {
            log("a question failed", &[("code", &code)]);
            Err(words)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{CONFIG, Saved, bound, build};
    use delia_core::note::Note;
    use delia_store::meeting_file::MeetingFile;
    use delia_store::note_file::parse_note;

    fn ready_call() -> Note {
        parse_note(include_bytes!(
            "../../../../shared/fixtures/note/valid/ready-call.json"
        ))
        .unwrap()
    }

    // spec: ask R2 R3 R4
    #[test]
    fn the_calls_named_are_those_the_request_carries() {
        assert!(CONFIG.share > 0.0 && CONFIG.share <= 1.0);
        let mut empty = ready_call();
        empty.id = "empty".into();
        empty.my_notes = " ".into();
        empty.lines.clear();
        let saved = vec![
            Saved {
                note: empty,
                summary: None,
                meeting: MeetingFile::default(),
            },
            Saved {
                note: ready_call(),
                summary: Some("## Summary\nShip on Friday.".into()),
                meeting: MeetingFile {
                    attendees: vec!["Ana Ruiz".into()],
                    ..MeetingFile::default()
                },
            },
        ];
        let (asked, calls) = build("When do we ship?", &saved, 10_000).unwrap();
        assert_eq!(
            (asked.taken, asked.left),
            (1, 0),
            "the empty call says nothing"
        );
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].id, "1762070400000");
        assert!(asked.user.contains("People: Ana Ruiz"));
        assert!(asked.user.contains("Summary:\n## Summary\nShip on Friday."));
        assert!(
            !asked.user.contains("Transcript:"),
            "a summary instead of the transcript"
        );
        assert!(build("   ", &saved, 10_000).is_err(), "a blank question");
        assert!(build(&"x".repeat(CONFIG.max_question_chars + 1), &saved, 10_000).is_err());
        assert!(
            build("When?", &saved, 5).is_err(),
            "longer than the engine takes"
        );
        let named = vec!["1762070400000".to_string()];
        assert!(bound("When?", &saved, 10_000, &named).is_ok());
        assert!(
            bound("When?", &saved, 10_000, &[]).is_err(),
            "a call the page did not name"
        );
        assert!(
            bound("When?", &saved[..1], 10_000, &[]).is_err(),
            "no call to send: nothing goes"
        );
    }
}
