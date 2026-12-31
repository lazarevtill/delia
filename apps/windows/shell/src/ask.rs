// Spec: docs/specs/ask.md
//! Ask anything (R1 to R4): a question across the saved calls, sent only on a click and only to the engine the user
//! chose for summaries, with the calls that fit, those the question names first (R7), named on the page before the
//! click and asked to be cited by their numbers (R8); and the brief before a calendar meeting (R5), a question about the
//! earlier calls with its people.

use crate::credentials;
use crate::notes::NotesState;
use crate::strings::s;
use crate::summary::{self, Engine};
use delia_core::ask::{
    AskLabels, Asked, BriefLabels, Call, Dates, Offer, Ranking, ask_one, begin, brief_question,
    shares_people,
};
use delia_core::log::log;
use delia_core::markdown::minutes;
use delia_core::note::{Note, NoteStatus};
use delia_core::summary::Line;
use delia_store::meeting_file::MeetingFile;
use delia_store::notes::Peeked;
use serde::{Deserialize, Serialize};
use std::sync::LazyLock;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;
use tauri::{AppHandle, State};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    system: String,
    /// R8: the system text of a question across calls.
    sources_system: String,
    share: f64,
    max_question_chars: usize,
    labels: LabelsJson,
    dates: DatesJson,
}

#[derive(Deserialize)]
struct DatesJson {
    today: Vec<String>,
    yesterday: Vec<String>,
    months: Vec<Vec<String>>,
    joiners: Vec<String>,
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

/// R3: what the page names before the click: the calls that go and how many that had something to say stay out.
#[derive(Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct AskPlan {
    taken: usize,
    left: usize,
    without_transcript: bool,
    /// The calls the request would carry, in its order, whose ids a click sends back so nothing else goes (R3).
    calls: Vec<CallRef>,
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

/// R2: the ready calls, by id, newest first.
fn ready_ids(state: &NotesState) -> Vec<String> {
    state
        .notes
        .list()
        .0
        .into_iter()
        .filter(|h| h.status == NoteStatus::Ready)
        .map(|h| h.id)
        .collect()
}

/// R2: one call read whole with its summary and meeting file; none when it cannot be read now, nor its summary file,
/// as one a newer version wrote, so a call never goes with its transcript in place of a summary it has.
fn read_call(state: &NotesState, id: &str) -> Option<Saved> {
    let store = state.notes.store();
    let note = state.notes.get(id)?;
    if note.status != NoteStatus::Ready {
        return None;
    }
    // Read without setting a broken file aside, so a summary the call has but this version cannot read keeps it out.
    let summary = match store.peek_summary(id).ok()? {
        Peeked::File(file) => file.summary.map(|s| s.text),
        Peeked::Missing => None,
        Peeked::Unreadable => return None,
    };
    let meeting = store.read_meeting(id).ok().flatten().unwrap_or_default();
    Some(Saved {
        note,
        summary,
        meeting,
    })
}

/// R1: a saved call as the request takes it, its speakers by their names.
fn call_of(c: &Saved) -> Call<'_> {
    Call {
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
    }
}

fn call_ref(c: &Saved) -> CallRef {
    CallRef {
        id: c.note.id.clone(),
        title: c.note.title.clone(),
        start: c.note.start_local.clone(),
    }
}

/// R1, R2: the request for `question` over the calls `ids`, newest first, each read by `read` only when it is offered,
/// so no more calls are held than the request carries; and the calls it carries. R6: with `one`, the question is about
/// the one call `ids` names, which goes with its summary and its transcript when they fit.
fn build(
    question: &str,
    max_question: usize,
    ids: &[String],
    read: impl Fn(&str) -> Option<Saved>,
    max_chars: usize,
    one: bool,
) -> Result<(Asked, Vec<CallRef>), String> {
    if question.trim().is_empty() {
        return Err(s::ask_error_blank());
    }
    if question.chars().count() > max_question {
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
    if let (true, [id]) = (one, ids) {
        let read = read(id);
        let asked = match &read {
            Some(c) => ask_one(&labels, question, &call_of(c), max_chars),
            None => begin(&labels, question, max_chars).map(|building| building.finish(0)),
        };
        let Some(asked) = asked else {
            return Err(s::ask_error_too_long());
        };
        let refs = read.filter(|_| asked.taken == 1).map(|c| call_ref(&c));
        return Ok((asked, refs.into_iter().collect()));
    }
    let Some(mut building) = begin(&labels, question, max_chars) else {
        return Err(s::ask_error_too_long());
    };
    let mut refs = Vec::new();
    let mut left = 0;
    for (i, id) in ids.iter().enumerate() {
        // A call that cannot be read now is left out, as the notes list leaves it.
        let Some(c) = read(id) else {
            continue;
        };
        match building.offer(&call_of(&c)) {
            Offer::Carried => refs.push(call_ref(&c)),
            Offer::Passed => {}
            Offer::Full => {
                left = ids.len() - i;
                break;
            }
        }
    }
    Ok((building.finish(left), refs))
}

/// R7: the ready calls `ids`, newest first, in the order `question` gives them, each read by `read` and let go once
/// ranked, with its collection's name by `collection`; those that cannot be read now come last, newest first.
fn ranked(
    question: &str,
    ids: Vec<String>,
    read: impl Fn(&str) -> Option<Saved>,
    collection: impl Fn(&str) -> Option<String>,
    today: &str,
) -> Vec<String> {
    let d = &CONFIG.dates;
    let dates = Dates {
        today: &d.today,
        yesterday: &d.yesterday,
        months: &d.months,
        joiners: &d.joiners,
    };
    let mut ranking = Ranking::new(question, &dates, today);
    if !ranking.ranks() {
        return ids;
    }
    let (mut read_ids, mut unread) = (Vec::new(), Vec::new());
    for id in ids {
        match read(&id) {
            Some(c) => {
                ranking.add(&call_of(&c), collection(&id).as_deref());
                read_ids.push(id);
            }
            None => unread.push(id),
        }
    }
    let mut order: Vec<String> = ranking
        .order()
        .into_iter()
        .map(|i| read_ids[i].clone())
        .collect();
    order.extend(unread);
    order
}

/// R6: a one-call preview also says whether its transcript fits.
enum Scope {
    Across,
    One { without_transcript: bool },
}

/// R3: the request for `question`, only when it carries exactly the calls the page `named` before the click, and at
/// least one; otherwise nothing is sent, so a call that finished meanwhile never goes unnamed.
fn bound(
    question: &str,
    max_question: usize,
    ids: &[String],
    read: impl Fn(&str) -> Option<Saved>,
    max_chars: usize,
    named: &[String],
    scope: Scope,
) -> Result<(Asked, Vec<CallRef>), String> {
    let (asked, calls) = build(
        question,
        max_question,
        ids,
        read,
        max_chars,
        matches!(scope, Scope::One { .. }),
    )?;
    if calls.is_empty() {
        return Err(match scope {
            Scope::One { .. } if !named.is_empty() => s::ask_error_changed_content(),
            _ => s::ask_none(),
        });
    }
    if !calls.iter().map(|c| &c.id).eq(named.iter()) {
        return Err(s::ask_error_changed());
    }
    if let Scope::One { without_transcript } = scope
        && asked.without_transcript != without_transcript
    {
        return Err(s::ask_error_changed_content());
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

/// R3, R6, R7: the calls a question may carry: the ready calls in the order `question` gives them, or, with `only`,
/// that call while it is ready.
fn asked_ids(state: &NotesState, question: &str, only: Option<&str>) -> Vec<String> {
    // A one-call question needs no copy of the library's headers. read_call
    // checks that this very note is ready when the request is built.
    if let Some(id) = only {
        return vec![id.to_owned()];
    }
    let ready = ready_ids(state);
    // R3: `build` refuses a question this long. A huge paste costs no read of the calls.
    if question.chars().count() > CONFIG.max_question_chars {
        return ready;
    }
    let names = std::cell::LazyCell::new(|| crate::collections::names_by_note(&state.data_dir));
    let today = crate::notes::local_stamp();
    ranked(
        question,
        ready,
        |id| read_call(state, id),
        |id| names.get(id).cloned(),
        today.get(..10).unwrap_or(&today),
    )
}

/// R3, R6: what a click on Ask would send, for the question as typed; with `only`, about that call alone.
#[tauri::command(async)]
pub fn ask_plan(
    state: State<NotesState>,
    question: String,
    only: Option<String>,
) -> Result<AskPlan, String> {
    let (_, max) = chosen(&state)?;
    // A question still to type plans as one that holds a character, so the page names the calls before it is typed.
    let question = if question.trim().is_empty() {
        "?".to_string()
    } else {
        question
    };
    let ids = asked_ids(&state, &question, only.as_deref());
    let (asked, calls) = build(
        &question,
        CONFIG.max_question_chars,
        &ids,
        |id| read_call(&state, id),
        max,
        only.is_some(),
    )?;
    Ok(AskPlan {
        taken: asked.taken,
        left: asked.left,
        without_transcript: asked.without_transcript,
        calls,
    })
}

/// R3, R4, R6: sends the question and the calls that fit to the chosen engine, and gives its answer; nothing is saved.
/// The request is built here and sent on a blocking thread, as it may wait for its answer up to `requestSeconds`.
#[tauri::command]
pub async fn ask_send(
    state: State<'_, NotesState>,
    question: String,
    calls: Vec<String>,
    only: Option<String>,
    without_transcript: bool,
    endpoint: Option<String>,
) -> Result<AskAnswer, String> {
    if ASKING.swap(true, Ordering::SeqCst) {
        return Err(s::ask_error_running());
    }
    let ids = asked_ids(&state, &question, only.as_deref());
    // R8: a question across calls asks for its sources; one about one call has no other call to tell apart.
    let (system, scope) = match only {
        Some(_) => (&CONFIG.system, Scope::One { without_transcript }),
        None => (&CONFIG.sources_system, Scope::Across),
    };
    let answer = send(
        &state,
        system,
        &question,
        CONFIG.max_question_chars,
        &ids,
        &calls,
        scope,
        endpoint.as_deref(),
    )
    .await;
    ASKING.store(false, Ordering::SeqCst);
    answer
}

/// R5: the question of the brief for the calendar meeting `event`, as Home or with `page` the Meetings page's read of
/// that number shows it, and the ready calls that had someone it has, newest first; refused when the meeting is no
/// longer among that list's, or when the page shows another read, as what goes changed.
fn brief_of(
    app: &AppHandle,
    state: &NotesState,
    event: &str,
    page: Option<u64>,
) -> Result<(String, Vec<String>), String> {
    let event = crate::calendar::brief_event(app, event, page).map_err(|no| match no {
        crate::calendar::NoMeeting::Gone => s::brief_error_gone(),
        crate::calendar::NoMeeting::Changed => s::ask_error_changed(),
    })?;
    // The brief's own words in the language Delia shows (setup R24), so the engine answers in it (`system`).
    let (words, meeting, l) = (s::brief_question(), s::brief_meeting(), &CONFIG.labels);
    let labels = BriefLabels {
        brief: &words,
        meeting: &meeting,
        people: &l.people,
        agenda: &l.agenda,
    };
    let question = brief_question(&labels, &event.title, &event.attendees, &event.agenda);
    let store = state.notes.store();
    let ids = ready_ids(state)
        .into_iter()
        .filter(|id| {
            store
                .read_meeting(id)
                .ok()
                .flatten()
                .is_some_and(|m| shares_people(&event.attendees, &m.attendees))
        })
        .collect();
    Ok((question, ids))
}

/// R5: what a click on Send would carry for the brief of `event`: the earlier calls with its people that fit.
#[tauri::command(async)]
pub fn brief_plan(
    app: AppHandle,
    state: State<NotesState>,
    event: String,
    page: Option<u64>,
) -> Result<AskPlan, String> {
    let (_, max) = chosen(&state)?;
    let (question, ids) = brief_of(&app, &state, &event, page)?;
    // A brief's question is made, not typed: only the engine's size bounds it.
    let (asked, calls) = build(
        &question,
        usize::MAX,
        &ids,
        |id| read_call(&state, id),
        max,
        false,
    )?;
    Ok(AskPlan {
        taken: asked.taken,
        left: asked.left,
        without_transcript: asked.without_transcript,
        calls,
    })
}

/// R5, R4: sends the brief of `event` with the calls the page named, as a question is sent, and gives its answer.
#[tauri::command]
pub async fn brief_send(
    app: AppHandle,
    state: State<'_, NotesState>,
    event: String,
    page: Option<u64>,
    calls: Vec<String>,
    endpoint: Option<String>,
) -> Result<AskAnswer, String> {
    if ASKING.swap(true, Ordering::SeqCst) {
        return Err(s::ask_error_running());
    }
    let answer = match brief_of(&app, &state, &event, page) {
        Ok((question, ids)) => {
            send(
                &state,
                &CONFIG.system,
                &question,
                usize::MAX,
                &ids,
                &calls,
                Scope::Across,
                endpoint.as_deref(),
            )
            .await
        }
        Err(words) => Err(words),
    };
    ASKING.store(false, Ordering::SeqCst);
    answer
}

/// R3: sends only where the page said the request goes, `endpoint` as `summary_engines` gave it.
#[allow(clippy::too_many_arguments)]
async fn send(
    state: &NotesState,
    system: &'static str,
    question: &str,
    max_question: usize,
    ids: &[String],
    named: &[String],
    scope: Scope,
    endpoint: Option<&str>,
) -> Result<AskAnswer, String> {
    let (engine, max) = chosen(state)?;
    engine.shown_as(endpoint)?;
    let (asked, calls) = bound(
        question,
        max_question,
        ids,
        |id| read_call(state, id),
        max,
        named,
        scope,
    )?;
    let text = tauri::async_runtime::spawn_blocking(move || {
        let began = Instant::now();
        let key = credentials::read(&credentials::target(engine.preset_id()))
            .map_err(|e| s::summary_error_key(&e.to_string()))?;
        match summary::ask(&engine, key.as_ref(), system, &asked.user) {
            Ok(text) => {
                log("a question was answered", &[("duration", &began.elapsed())]);
                Ok(text)
            }
            Err((code, words)) => {
                log("a question failed", &[("code", &code)]);
                Err(words)
            }
        }
    })
    .await
    .map_err(|e| s::error_unexpected(&e.to_string()))??;
    Ok(AskAnswer { text, calls })
}

#[cfg(test)]
mod tests {
    use super::{CONFIG, Saved, Scope, bound, build, ranked};
    use delia_core::note::Note;
    use delia_store::meeting_file::MeetingFile;
    use delia_store::note_file::parse_note;
    use std::cell::RefCell;

    fn ready_call() -> Note {
        parse_note(include_bytes!(
            "../../../../shared/fixtures/note/valid/ready-call.json"
        ))
        .unwrap()
    }

    fn calls() -> Vec<(String, Option<Saved>)> {
        let mut empty = ready_call();
        empty.id = "empty".into();
        empty.my_notes = " ".into();
        empty.lines.clear();
        let mut older = ready_call();
        older.id = "older".into();
        vec![
            (
                "empty".into(),
                Some(Saved {
                    note: empty,
                    summary: None,
                    meeting: MeetingFile::default(),
                }),
            ),
            ("unreadable".into(), None),
            (
                "1762070400000".into(),
                Some(Saved {
                    note: ready_call(),
                    summary: Some("## Summary\nShip on Friday.".into()),
                    meeting: MeetingFile {
                        attendees: vec!["Ana Ruiz".into()],
                        ..MeetingFile::default()
                    },
                }),
            ),
            (
                "older".into(),
                Some(Saved {
                    note: older,
                    summary: None,
                    meeting: MeetingFile::default(),
                }),
            ),
        ]
    }

    // spec: ask R2 R3 R4
    #[test]
    fn the_calls_named_are_those_the_request_carries() {
        assert!(CONFIG.share > 0.0 && CONFIG.share <= 1.0);
        let held = RefCell::new(calls());
        let ids: Vec<String> = held.borrow().iter().map(|(id, _)| id.clone()).collect();
        let read = |id: &str| -> Option<Saved> {
            let mut held = held.borrow_mut();
            let at = held.iter().position(|(i, _)| i == id)?;
            held[at].1.take()
        };
        let (asked, named) = build("When do we ship?", 2000, &ids, read, 10_000, false).unwrap();
        assert_eq!(
            named.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(),
            ["1762070400000", "older"],
            "the empty call says nothing and the unreadable one is left out"
        );
        assert_eq!((asked.taken, asked.left), (2, 0));
        assert!(asked.user.contains("People: Ana Ruiz"));
        assert!(asked.user.contains("Summary:\n## Summary\nShip on Friday."));
        let first = asked.user.split("Call 2").next().unwrap();
        assert!(
            !first.contains("Transcript:"),
            "a summary instead of the transcript"
        );
        // The newer call fits and the older one does not: the request stops there, counting it as left.
        let held = RefCell::new(calls());
        let read = |id: &str| -> Option<Saved> {
            let mut held = held.borrow_mut();
            let at = held.iter().position(|(i, _)| i == id)?;
            held[at].1.take()
        };
        // Exactly the question and the first call: the second does not fit.
        let budget = asked
            .user
            .split("\n\nCall 2")
            .next()
            .unwrap()
            .chars()
            .count();
        let (short, named) = build("When do we ship?", 2000, &ids, read, budget, false).unwrap();
        assert_eq!((short.taken, short.left, named.len()), (1, 1, 1));
        assert!(
            held.borrow()
                .iter()
                .any(|(id, c)| id == "older" && c.is_none()),
            "read once offered"
        );
    }

    // spec: ask R3
    #[test]
    fn a_question_goes_only_with_the_calls_the_page_named() {
        let fresh = || {
            let held = RefCell::new(calls());
            move |id: &str| -> Option<Saved> {
                let mut held = held.borrow_mut();
                let at = held.iter().position(|(i, _)| i == id)?;
                held[at].1.take()
            }
        };
        let ids: Vec<String> = calls().into_iter().map(|(id, _)| id).collect();
        let named = vec!["1762070400000".to_string(), "older".to_string()];
        assert!(bound("When?", 2000, &ids, fresh(), 10_000, &named, Scope::Across).is_ok());
        assert!(
            bound(
                "When?",
                2000,
                &ids,
                fresh(),
                10_000,
                &named[..1],
                Scope::Across
            )
            .is_err(),
            "a call the page did not name"
        );
        assert!(
            bound(
                "When?",
                2000,
                &ids[..2],
                fresh(),
                10_000,
                &[],
                Scope::Across
            )
            .is_err(),
            "no call to send: nothing goes"
        );
        assert!(
            build("   ", 2000, &ids, fresh(), 10_000, false).is_err(),
            "a blank question"
        );
        assert!(
            build(
                &"x".repeat(CONFIG.max_question_chars + 1),
                CONFIG.max_question_chars,
                &ids,
                fresh(),
                10_000,
                false
            )
            .is_err()
        );
        assert!(
            build("When?", 2000, &ids, fresh(), 5, false).is_err(),
            "longer than the engine takes"
        );
    }

    // spec: ask R3 R7. Home plans a blank question as "?". With no word or day,
    // keep the newest-first order without opening every call to rank it.
    #[test]
    fn a_question_without_words_reads_no_calls_to_rank_them() {
        let ids = vec!["newer".into(), "older".into()];
        for question in ["?", "…", "🎤 !"] {
            assert_eq!(
                ranked(
                    question,
                    ids.clone(),
                    |_| panic!("read a call"),
                    |_| panic!("read a collection"),
                    "2026-11-26"
                ),
                ids
            );
        }
    }

    // spec: ask R7 R8
    #[test]
    fn a_question_across_calls_offers_first_the_calls_its_words_are_in() {
        assert_eq!(CONFIG.dates.months.len(), 12);
        assert!(CONFIG.sources_system.contains("[2]"));
        // The older call is named by the question; each read is a fresh one, as a read of the files is.
        let read = |id: &str| -> Option<Saved> {
            let (_, mut call) = calls().into_iter().find(|(i, _)| i == id)?;
            if let Some(c) = call.as_mut().filter(|c| c.note.id == "older") {
                c.note.title = "Budget review".into();
            }
            call
        };
        let ids: Vec<String> = calls().into_iter().map(|(id, _)| id).collect();
        let order = ranked("What about the budget?", ids, read, |_| None, "2026-11-26");
        assert_eq!(
            order,
            ["older", "1762070400000", "empty", "unreadable"],
            "the call the question names first, one that cannot be read now last"
        );
        let (asked, named) =
            build("What about the budget?", 2000, &order, read, 10_000, false).unwrap();
        assert_eq!(
            named.iter().map(|c| c.id.as_str()).collect::<Vec<_>>(),
            ["older", "1762070400000"]
        );
        assert!(
            asked.user.contains("\n\nCall 1: Budget review ("),
            "{}",
            asked.user
        );
        // A collection's name is read as the title is.
        let order = ranked(
            "budget",
            vec!["1762070400000".into(), "empty".into()],
            read,
            |id| (id == "empty").then(|| "Budget".to_string()),
            "2026-11-26",
        );
        assert_eq!(order, ["empty", "1762070400000"]);
    }

    // spec: ask R6
    #[test]
    fn a_question_about_one_call_carries_its_summary_and_its_transcript() {
        let held = RefCell::new(calls());
        let read = |id: &str| -> Option<Saved> {
            let mut held = held.borrow_mut();
            let at = held.iter().position(|(i, _)| i == id)?;
            held[at].1.take()
        };
        let one = vec!["1762070400000".to_string()];
        let (asked, named) = build("Who said Friday?", 2000, &one, read, 10_000, true).unwrap();
        assert_eq!((asked.taken, asked.left, named.len()), (1, 0, 1));
        assert!(asked.user.contains(
            "Summary:
## Summary
Ship on Friday."
        ));
        assert!(asked.user.contains("Transcript:"), "{}", asked.user);
        // A call that cannot be read now carries nothing.
        let none = build(
            "Who?",
            2000,
            &["unreadable".to_string()],
            |_| None,
            10_000,
            true,
        )
        .unwrap();
        assert_eq!((none.0.taken, none.1.len()), (0, 0));
    }

    // spec: ask R6. Saving edits can change what fits without changing the call id.
    #[test]
    fn the_transcript_must_go_exactly_when_the_preview_named_it() {
        let ids = ["1762070400000".to_string()];
        let read = |id: &str| calls().into_iter().find(|(i, _)| i == id).unwrap().1;
        let question = "Who said Friday?";
        let (full, _) = build(question, 2000, &ids, read, 10_000, true).unwrap();
        let exact = full.user.chars().count();
        for (limit, omitted) in [(exact, false), (exact - 1, true)] {
            let send = |without_transcript| {
                bound(
                    question,
                    2000,
                    &ids,
                    read,
                    limit,
                    &ids,
                    Scope::One { without_transcript },
                )
            };
            let (asked, _) = send(omitted).unwrap();
            assert_eq!(asked.without_transcript, omitted);
            assert_eq!(asked.user.contains("Transcript:"), !omitted);
            assert_eq!(
                send(!omitted).unwrap_err(),
                crate::strings::s::ask_error_changed_content()
            );
        }
    }

    // spec: ask R6. A saved edit made the only call too long, even without a fallback summary.
    #[test]
    fn a_call_that_no_longer_fits_says_what_goes_changed() {
        let ids = ["1762070400000".to_string()];
        let read = |id: &str| {
            let mut call = calls().into_iter().find(|(i, _)| i == id)?.1?;
            call.summary = None;
            Some(call)
        };
        let question = "Who said Friday?";
        let (full, _) = build(question, 2000, &ids, read, 10_000, true).unwrap();
        let limit = full.user.chars().count() - 1;
        let scope = Scope::One {
            without_transcript: false,
        };
        let refused = bound(question, 2000, &ids, read, limit, &ids, scope);
        assert_eq!(
            refused.unwrap_err(),
            crate::strings::s::ask_error_changed_content()
        );
    }

    // spec: ask R3 R5
    #[test]
    fn a_question_goes_only_where_the_page_named() {
        use crate::summary_auto::testing::{app, fake, serial};
        use crate::summary_run::Host;
        let _serial = serial();
        let (named, chosen) = (fake("-"), fake("-"));
        let (host, ids, root) = app(
            "ask-engine-changed",
            &named.url,
            &[("Release", "2026-11-25 10:01", 1)],
        );
        let state = host.notes_state();
        let shown = super::chosen(state).unwrap().0.endpoint();
        crate::summary::edit_engine(&host, "custom", &chosen.url, "model").unwrap();
        let refused = tauri::async_runtime::block_on(super::send(
            state,
            "system",
            "When?",
            2000,
            &ids,
            &ids,
            Scope::Across,
            shown.as_deref(),
        ));
        assert_eq!(
            refused.unwrap_err(),
            crate::strings::s::summary_error_engine_changed()
        );
        assert_eq!(chosen.sent.try_iter().count(), 0);
        assert_eq!(named.sent.try_iter().count(), 0);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }
}
