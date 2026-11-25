// Spec: docs/specs/summary.md
//! A ready note's summary and title written without a click (R24 to R27): each note saved ready in this process waits in
//! memory, one run at a time and none while a recording runs; the engine writes by itself as its host's switch says
//! (R25); a failure that would fail again for every call pauses it (R26); and a saved summary names a note that still
//! has the title Delia gave it (R27).

use crate::credentials::Saved;
use crate::notes::NotesState;
use crate::strings::s;
use crate::summary::{self, Engine};
use crate::summary_run::{self, Ended, Host};
use delia_core::log::log;
use delia_core::note::Language;
use delia_core::summary::{clean_title, own_title};
use delia_net::summary::{auto_on, base_url};
use delia_store::settings::Settings;
use delia_store::summary_file::Loaded;
use serde::Deserialize;
use std::collections::{BTreeMap, VecDeque};
use std::sync::{LazyLock, Mutex};
use tauri::{AppHandle, Manager};

/// `title` of `shared/config/summary.json` (R27).
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct TitleConfig {
    system: String,
    languages: BTreeMap<String, String>,
    labels: Vec<String>,
    max_chars: usize,
}

#[derive(Deserialize)]
struct Config {
    title: TitleConfig,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/summary.json"))
        .expect("shared/config/summary.json is valid; a test parses it")
});

/// R24: the notes waiting for their automatic run, in the order they were saved ready, and the one whose run goes on.
#[derive(Default)]
struct Queue {
    waiting: VecDeque<String>,
    running: Option<String>,
}

impl Queue {
    /// R24: a note saved ready waits, once; whether it is the note whose run goes on, which is then to stop.
    fn ready(&mut self, id: &str) -> bool {
        if !self.waiting.iter().any(|waiting| waiting == id) {
            self.waiting.push_back(id.to_string());
        }
        self.running.as_deref() == Some(id)
    }

    /// R24: the next note to try, while no run goes on and no recording runs.
    fn next(&mut self, recording: bool) -> Option<String> {
        if self.running.is_some() || recording {
            return None;
        }
        self.waiting.pop_front()
    }

    /// R24: the run of `id` ended.
    fn ended(&mut self, id: &str) {
        if self.running.as_deref() == Some(id) {
            self.running = None;
        }
    }
}

static QUEUE: Mutex<Queue> = Mutex::new(Queue {
    waiting: VecDeque::new(),
    running: None,
});
/// R24: the notes saved ready while the launch still opens the notes, queued once they are open; none after.
static PARKED: Mutex<Option<Vec<String>>> = Mutex::new(Some(Vec::new()));
/// R26: why automatic summaries are paused, in the words of the failure, until the engine, its address or its key
/// changes or a check passes; memory only.
static PAUSED: Mutex<Option<String>> = Mutex::new(None);

/// R25, R26: whether the engine writes a ready note's summary by itself now: as its switch says for its host, and only
/// while nothing paused it.
pub(crate) fn writes(settings: &Settings, engine: &Engine) -> bool {
    let chosen = settings
        .summary_auto
        .get(engine.preset_id())
        .map(|c| (c.host.as_str(), c.on));
    auto_on(engine.base(), chosen) && PAUSED.lock().unwrap().is_none()
}

/// R26: why automatic summaries are paused, if they are.
pub(crate) fn paused() -> Option<String> {
    PAUSED.lock().unwrap().clone()
}

/// R26: the engine, its address or key changed, or a check passed: automatic summaries go on.
pub(crate) fn resume() {
    *PAUSED.lock().unwrap() = None;
}

/// R26: whether a failure of an engine whose base URL is `base` would fail again for every call: a key refused or
/// missing or saved for another host, an address or AI the engine does not know, or an address R7 refuses.
fn pauses(code: &str, base: &str) -> bool {
    matches!(
        code,
        "unauthorized" | "notFound" | "keyHost" | "noKey" | "insecure"
    ) || base_url(base).is_err()
}

/// R24: a note saved ready in this process; one saved before the notes are open waits for them, as collections R3's
/// sorting does, which runs first.
pub(crate) fn became_ready(app: &AppHandle, id: &str) {
    {
        let mut parked = PARKED.lock().unwrap();
        if app.try_state::<NotesState>().is_none() {
            if let Some(list) = parked.as_mut() {
                list.push(id.to_string());
            }
            return;
        }
    }
    queue(app, id);
}

/// R24: the notes are open: the notes saved ready meanwhile are queued now.
pub(crate) fn notes_opened(app: &AppHandle) {
    let parked = PARKED.lock().unwrap().take().unwrap_or_default();
    for id in parked {
        queue(app, &id);
    }
}

/// R24: a recording stopped: the notes that waited for it run now.
pub(crate) fn recording_stopped(app: &AppHandle) {
    if app.try_state::<NotesState>().is_some() {
        pump(app);
    }
}

/// R24: the note waits for its run; a Ready of the note whose automatic run goes on, as after Re-transcribe, stops that
/// run, and the note runs again once it ended.
fn queue<H: Host>(host: &H, id: &str) {
    if QUEUE.lock().unwrap().ready(id) {
        summary_run::cancel_auto(id);
    }
    pump(host);
}

/// R24: starts the next note's run while none goes on and no recording runs; a note that may not run now, as one with a
/// summary or with the switch off, is dropped from the queue.
fn pump<H: Host>(host: &H) {
    let notes = &host.notes_state().notes;
    let recording = notes.starting() || notes.status().recording.is_some();
    let mut queue = QUEUE.lock().unwrap();
    while let Some(id) = queue.next(recording) {
        if summary_run::start_auto(host, &id).is_ok() {
            queue.running = Some(id);
            return;
        }
    }
}

/// R24, R26, R27: an automatic run ended: a failure that would fail again pauses the next ones, a saved summary names
/// the note; then the next note runs.
pub(crate) fn ended<H: Host>(
    host: &H,
    id: &str,
    engine: &Engine,
    key: Option<&Saved>,
    ended: Ended,
) {
    match ended {
        Ended::Failed(code, words) if pauses(code, engine.base()) => {
            log("automatic summaries are paused", &[("code", &code)]);
            *PAUSED.lock().unwrap() = Some(words);
        }
        Ended::Saved(summary) => title(host, id, engine, key, &summary),
        Ended::Failed(..) | Ended::Cancelled => {}
    }
    QUEUE.lock().unwrap().ended(id);
    pump(host);
}

/// R27: whether `title` is one Delia gave a note of `start_local`: the catalog's default title or a meeting app's, in
/// each language, with the apps detection knows.
fn own(title: &str, start_local: &str) -> bool {
    let defaults = s::each(|| s::notes_title_default("{0}"));
    let app_defaults = s::each(|| s::notes_title_app("{0}", "{1}"));
    own_title(
        title,
        start_local,
        &defaults.each_ref().map(String::as_str),
        &app_defaults.each_ref().map(String::as_str),
        &crate::detection::app_names(),
    )
}

/// R27: a short request with the saved summary only, whose cleaned answer becomes the note's title while the note still
/// has the title Delia gave it and no calendar event; a failure changes nothing and pauses nothing.
fn title<H: Host>(host: &H, id: &str, engine: &Engine, key: Option<&Saved>, summary: &str) {
    let state = host.notes_state();
    let Some(note) = state.notes.get(id) else {
        return;
    };
    if !own(&note.title, &note.start_local) {
        return;
    }
    match state.notes.store().load_meeting(id) {
        Ok(Loaded::None) => {}
        Ok(Loaded::File(meeting)) if meeting.event.is_none() => {}
        _ => return,
    }
    let config = &CONFIG.title;
    let language = match note.language {
        Language::Russian => "ru".to_string(),
        Language::Auto => s::app_language(),
    };
    let name = config
        .languages
        .get(&language)
        .or_else(|| config.languages.get("en"))
        .map_or("English", String::as_str);
    let system = config.system.replace("{0}", name);
    let labels: Vec<&str> = config.labels.iter().map(String::as_str).collect();
    let titled = summary::ask(engine, key, &system, summary)
        .map_err(|(code, _)| code)
        .and_then(|answer| clean_title(&answer, &labels, config.max_chars).ok_or("noTitle"));
    match titled.map(|title| state.notes.rename_if(id, &note.title, title)) {
        Ok(Ok(_)) => {}
        Ok(Err(_)) => log("an automatic title could not be saved", &[]),
        Err(code) => log("an automatic title was not written", &[("code", &code)]),
    }
}

#[cfg(test)]
mod tests {
    use super::{QUEUE, Queue, own, paused, pauses, queue, resume};
    use crate::credentials::Saved;
    use crate::notes::NotesState;
    use crate::strings::s;
    use crate::summary_run::Host;
    use delia_core::note::{Language, Line, Note, NoteStatus, Speaker};
    use delia_core::transcript::Turn;
    use delia_notes::{Decoder, Engines, Labels, Notes, Power};
    use delia_store::DataDir;
    use delia_store::notes::NoteStore;
    use delia_store::settings::Settings;
    use delia_store::summary_file::{Loaded, Summary, SummaryFile};
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;
    use std::sync::{Arc, Mutex, mpsc};
    use std::time::{Duration, Instant};

    // spec: summary R24
    #[test]
    fn a_ready_note_waits_once_one_run_goes_at_a_time_and_none_while_a_recording_runs() {
        let mut queue = Queue::default();
        assert!(!queue.ready("a"));
        assert!(!queue.ready("b"));
        assert!(!queue.ready("a"), "a note waits once");
        assert_eq!(queue.next(true), None, "while a recording runs");
        assert_eq!(queue.next(false).as_deref(), Some("a"));
        queue.running = Some("a".into());
        assert_eq!(queue.next(false), None, "one run at a time");
        // A Ready of the note whose run goes on: it waits again, and that run is to stop.
        assert!(queue.ready("a"));
        queue.ended("b");
        assert_eq!(queue.running.as_deref(), Some("a"), "another note's end");
        queue.ended("a");
        assert_eq!(queue.next(false).as_deref(), Some("b"));
        assert_eq!(queue.next(false).as_deref(), Some("a"));
        assert_eq!(queue.next(false), None);
    }

    // spec: summary R27
    #[test]
    fn delias_own_titles_are_the_catalogs_in_every_language_with_the_detected_apps() {
        let fixture: serde_json::Value = serde_json::from_str(include_str!(
            "../../../../shared/fixtures/summary/title.json"
        ))
        .unwrap();
        let list = |key: &str| -> Vec<String> {
            fixture[key]
                .as_array()
                .unwrap()
                .iter()
                .map(|v| v.as_str().unwrap().to_string())
                .collect()
        };
        let each = |made: [String; 3]| made.to_vec();
        assert_eq!(
            list("defaults"),
            each(s::each(|| s::notes_title_default("{0}")))
        );
        assert_eq!(
            list("appDefaults"),
            each(s::each(|| s::notes_title_app("{0}", "{1}")))
        );
        let apps = crate::detection::app_names();
        for app in list("apps") {
            assert!(apps.contains(&app.as_str()), "{app}");
        }
        assert!(own("Zoom · 11-25 10:01", "2026-11-25 10:01"));
        assert!(own("Звонок · 11-25 10:01", "2026-11-25 10:01"));
        assert!(!own("Budget review", "2026-11-25 10:01"));
    }

    // spec: summary R26
    #[test]
    fn a_failure_that_would_fail_again_for_every_call_pauses_and_no_other_does() {
        let base = "https://api.anthropic.com";
        for code in ["unauthorized", "notFound", "keyHost", "noKey", "insecure"] {
            assert!(pauses(code, base), "{code}");
        }
        for code in [
            "rateLimited",
            "server",
            "timeout",
            "network",
            "redirect",
            "refused",
            "cut",
            "empty",
            "invalid",
            "keyInAnswer",
            "keyRead",
            "changed",
            "nothing",
            "tooLong",
        ] {
            assert!(!pauses(code, base), "{code}");
        }
        // An address R7 refuses fails every call, whatever the failure says.
        assert!(pauses("network", "http://api.anthropic.com"));
        assert!(pauses("network", "ftp://llm.example.org"));
    }

    struct NoSpeech;

    impl Engines for NoSpeech {
        fn installed(&self) -> bool {
            false
        }
        fn decoder(&self) -> Result<Arc<dyn Decoder>, String> {
            Err(String::new())
        }
        fn diarizer_installed(&self) -> bool {
            false
        }
        fn diarize(&self, _: &[f32]) -> Result<Vec<Turn>, String> {
            Err(String::new())
        }
        fn embedding_model(&self) -> String {
            String::new()
        }
    }

    struct Awake;

    impl Power for Awake {
        fn keep_awake(&self) -> Box<dyn Send> {
            Box::new(())
        }
    }

    /// The app in a test: its notes and settings, no key saved, and the notes the window heard of.
    #[derive(Clone)]
    struct TestHost(Arc<(NotesState, Mutex<Vec<String>>)>);

    impl Host for TestHost {
        fn notes_state(&self) -> &NotesState {
            &self.0.0
        }
        fn key(&self, _: &str) -> std::io::Result<Option<Saved>> {
            Ok(None)
        }
        fn changed(&self, id: &str) {
            self.0.1.lock().unwrap().push(id.to_string());
        }
    }

    /// A fake engine on 127.0.0.1: a title request, by its system text, gets `title`, any other `summary`, both with
    /// the status `status` holds; each request's system and user text are sent back.
    fn engine(
        summary: &'static str,
        title: &'static str,
        status: Arc<Mutex<u16>>,
    ) -> (String, mpsc::Receiver<(String, String)>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut length = 0;
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    if let Some(v) = line.to_ascii_lowercase().strip_prefix("content-length:") {
                        length = v.trim().parse().unwrap();
                    }
                    if line == "\r\n" {
                        break;
                    }
                }
                let mut sent = vec![0; length];
                reader.read_exact(&mut sent).unwrap();
                let body: serde_json::Value = serde_json::from_slice(&sent).unwrap();
                let system = body["messages"][0]["content"].as_str().unwrap().to_string();
                let user = body["messages"][1]["content"].as_str().unwrap().to_string();
                let answer = if system.starts_with("You name meetings") {
                    title
                } else {
                    summary
                };
                let _ = tx.send((system, user));
                let status = *status.lock().unwrap();
                let reply = match status {
                    200 => serde_json::json!({"choices": [{"message": {"content": answer}, "finish_reason": "stop"}]}),
                    _ => serde_json::json!({"error": {"message": "invalid key"}}),
                }
                .to_string();
                let head = format!(
                    "HTTP/1.1 {status} X\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    reply.len()
                );
                let _ = stream.write_all((head + &reply).as_bytes());
            }
        });
        (url, rx)
    }

    fn ready_note(id: &str, title: &str, start_local: &str) -> Note {
        Note {
            id: id.into(),
            title: title.into(),
            start_ms: 1_764_064_860_000,
            end_ms: Some(1_764_064_920_000),
            start_local: start_local.into(),
            status: NoteStatus::Ready,
            language: Language::Auto,
            error: None,
            my_notes: String::new(),
            edited: false,
            sources: Vec::new(),
            speakers: vec![Speaker {
                id: "me".into(),
                name: "Me".into(),
                color: 0,
                is_me: true,
                voice_print: None,
            }],
            lines: vec![Line {
                id: "l1".into(),
                speaker: "me".into(),
                start_ms: 1000,
                end_ms: 2000,
                text: "Let's ship on Friday.".into(),
            }],
        }
    }

    /// Waits until no note waits for an automatic run and none goes on.
    fn idle() {
        let deadline = Instant::now() + Duration::from_secs(30);
        loop {
            {
                let queue = QUEUE.lock().unwrap();
                if queue.running.is_none() && queue.waiting.is_empty() {
                    return;
                }
            }
            assert!(Instant::now() < deadline, "the automatic runs never ended");
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    // spec: summary R24 R25 R26 R27
    #[test]
    fn a_note_saved_ready_gets_a_summary_then_a_title_with_no_click_and_a_typed_title_stays() {
        let root = std::env::temp_dir().join(format!("delia-auto-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        let store = NoteStore::at(root.join("notes")).unwrap();
        // Delia's own title, a title the user typed, one with a summary already, and three for the pause.
        let notes: Vec<(String, &str)> = [
            ("Call · 11-25 10:01", "2026-11-25 10:01"),
            ("Budget review", "2026-11-25 11:00"),
            ("Call · 11-25 12:00", "2026-11-25 12:00"),
            ("Call · 11-25 13:00", "2026-11-25 13:00"),
            ("Call · 11-25 14:00", "2026-11-25 14:00"),
            ("Llamada · 11-25 15:00", "2026-11-25 15:00"),
        ]
        .into_iter()
        .enumerate()
        .map(|(i, (title, start))| {
            let id = store.create(1_764_064_860_000 + i as i64).unwrap();
            store.save(&ready_note(&id, title, start)).unwrap();
            (id, title)
        })
        .collect();
        let written = SummaryFile {
            summary: Some(Summary {
                text: "Written by hand.".into(),
                template: "general".into(),
                preset: "custom".into(),
                model: "local".into(),
                created_ms: 1,
            }),
            ..SummaryFile::default()
        };
        store.save_summary(&notes[2].0, &written).unwrap();

        let status = Arc::new(Mutex::new(200));
        let (url, sent) = engine(
            "## Summary\nShip on Friday (0:01).",
            "Title: «Release planning».",
            Arc::clone(&status),
        );
        let (mut settings, _) = crate::summary::edited(
            &Settings::default(),
            "custom",
            &format!("{url}/v1"),
            "local",
        )
        .unwrap();
        settings.summary_engine = Some("custom".into());
        let state = NotesState {
            notes: Arc::new(Notes::open(
                store,
                Arc::new(NoSpeech),
                Arc::new(Awake),
                Labels {
                    me: "Me".into(),
                    person: "Person {0}".into(),
                    others: "Others".into(),
                    call: "Call · {0}".into(),
                },
                u64::MAX,
                Arc::new(|_| {}),
            )),
            settings: Mutex::new(settings),
            data_dir: DataDir::at(root.clone()).unwrap(),
        };
        let host = TestHost(Arc::new((state, Mutex::default())));
        let saved = |id: &str| match host.notes_state().notes.store().load_summary(id).unwrap() {
            Loaded::File(file) => file.summary.map(|s| (s.text, s.template)),
            _ => None,
        };
        let title = |id: &str| host.notes_state().notes.get(id).unwrap().title;

        for (id, _) in &notes[..3] {
            queue(&host, id);
        }
        idle();
        let summary = "## Summary\nShip on Friday (0:01).".to_string();
        assert_eq!(
            saved(&notes[0].0),
            Some((summary.clone(), "general".into()))
        );
        assert_eq!(title(&notes[0].0), "Release planning", "Delia's own title");
        assert_eq!(
            saved(&notes[1].0),
            Some((summary.clone(), "general".into()))
        );
        assert_eq!(title(&notes[1].0), "Budget review", "a typed title stays");
        assert_eq!(
            saved(&notes[2].0),
            Some(("Written by hand.".into(), "general".into())),
            "a summary is never replaced"
        );
        assert_eq!(title(&notes[2].0), "Call · 11-25 12:00");
        let requests: Vec<(String, String)> = sent.try_iter().collect();
        assert_eq!(
            requests.len(),
            3,
            "two summaries and one title: {requests:?}"
        );
        assert!(requests[0].1.contains("Me (0:01): Let's ship on Friday."));
        assert!(requests[1].0.starts_with("You name meetings"));
        assert_eq!(
            requests[1].1, summary,
            "the title request carries the saved summary only"
        );
        assert!(requests[2].1.starts_with("Title: Budget review"));

        // R26: a key the engine refuses pauses automatic summaries; a note saved ready meanwhile sends nothing.
        *status.lock().unwrap() = 401;
        queue(&host, &notes[3].0);
        idle();
        assert_eq!(sent.try_iter().count(), 1);
        assert!(paused().is_some());
        assert_eq!(saved(&notes[3].0), None);
        queue(&host, &notes[4].0);
        idle();
        assert_eq!(sent.try_iter().count(), 0, "paused");
        // Until the key, the address or the engine changes, or a check passes.
        *status.lock().unwrap() = 200;
        resume();
        assert_eq!(paused(), None);
        queue(&host, &notes[5].0);
        idle();
        assert_eq!(saved(&notes[5].0), Some((summary, "general".into())));
        assert_eq!(
            title(&notes[5].0),
            "Release planning",
            "Spanish is Delia's own too"
        );
        assert_eq!(sent.try_iter().count(), 2);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }
}
