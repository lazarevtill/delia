// Spec: docs/specs/summary.md
//! A ready note's summary and title written without a click (R24 to R27): each note saved ready in this process waits in
//! memory, one run at a time and none while a call is on (recording R45); the engine writes by itself as its host's
//! switch says (R25); a failure that would fail again for every call pauses it (R26); and a saved summary names a note
//! that still has the title Delia gave it (R27).

use crate::credentials::Saved;
use crate::notes::NotesState;
use crate::strings::s;
use crate::summary::{self, Destination, Engine};
use crate::summary_run::{self, Ended, Host, Stop};
use delia_core::log::log;
use delia_core::note::Language;
use delia_core::summary::{clean_title, own_title};
use delia_net::summary::{auto_on, base_url};
use delia_store::settings::{Settings, save_settings};
use delia_store::summary_file::Loaded;
use delia_store::title_file::TitleFile;
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, VecDeque};
use std::sync::atomic::{AtomicBool, Ordering};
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
    request_seconds: u64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    title: TitleConfig,
    /// R24: how often an automatic run dropped because the note changed runs again by itself.
    auto_retries: usize,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/summary.json"))
        .expect("shared/config/summary.json is valid; a test parses it")
});

/// R24: the notes waiting for their automatic run, in the order they were saved ready, the one whose run goes on, and
/// how often each ran again since it was last saved ready because it changed during its run.
#[derive(Default)]
struct Queue {
    waiting: VecDeque<String>,
    running: Option<String>,
    tries: BTreeMap<String, usize>,
    /// R24, R25: where each note's calls were to go as it was saved ready, or released for the file of the engine on
    /// this PC (R30): it runs only there, so an engine chosen since never gets it.
    bound: BTreeMap<String, Destination>,
    /// R24: each note's last time saved ready, numbered, so a Cancel of its run frees what it is owed only when no
    /// later Ready queued it again.
    turns: BTreeMap<String, u64>,
    turn: u64,
    /// R24: the turn of the note whose run goes on, as it was when the run took it.
    running_turn: Option<u64>,
}

impl Queue {
    /// R24: a note saved ready waits, once, with all its tries again; whether it is the note whose run goes on, which is
    /// then to stop.
    fn ready(&mut self, id: &str) -> bool {
        if !self.waiting.iter().any(|waiting| waiting == id) {
            self.waiting.push_back(id.to_string());
        }
        self.tries.remove(id);
        self.next_turn(id);
        self.running.as_deref() == Some(id)
    }

    /// R24: the note's automatic run was dropped because the note changed meanwhile: it waits again, last, while it has
    /// a try left of `retries`; whether it does.
    fn again(&mut self, id: &str, retries: usize) -> bool {
        let tries = self.tries.entry(id.to_string()).or_default();
        if *tries >= retries {
            return false;
        }
        *tries += 1;
        if !self.waiting.iter().any(|waiting| waiting == id) {
            self.waiting.push_back(id.to_string());
        }
        self.next_turn(id);
        true
    }

    /// R24: the note is queued again, a new turn, so a Cancel read before it frees nothing it is owed now.
    fn next_turn(&mut self, id: &str) {
        self.turn += 1;
        self.turns.insert(id.to_string(), self.turn);
    }

    /// R24: the next note to try, while no run goes on and no call is on (recording R45).
    /// R24: what holds the note's run back while it waits: the call on, else the notes before it.
    fn wait(&self, id: &str, call: bool) -> Option<Wait> {
        self.waiting
            .iter()
            .any(|waiting| waiting == id)
            .then_some(if call { Wait::Call } else { Wait::Queue })
    }

    fn next(&mut self, call: bool) -> Option<String> {
        if self.running.is_some() || call {
            return None;
        }
        self.waiting.pop_front()
    }

    /// R25, R30: an engine was chosen, whose calls go to `now`: the notes waiting for another get nothing; the one whose
    /// run goes on, too far on for a Cancel, stays bound to its own, so a retry after it, as when the note changed during
    /// it, never goes to the engine chosen.
    fn drop_others(&mut self, now: Option<&Destination>) {
        let bound = &self.bound;
        self.waiting
            .retain(|id| now.is_some() && bound.get(id) == now);
        let (waiting, running) = (&self.waiting, &self.running);
        self.bound
            .retain(|id, _| waiting.contains(id) || running.as_ref() == Some(id));
    }

    /// R24: the run of `id` ended. A note stays bound to its engine while it waits again, as after a call stopped its
    /// run or the note changed during it.
    fn ended(&mut self, id: &str) {
        if self.running.as_deref() == Some(id) {
            self.running = None;
        }
        if !self.waiting.iter().any(|waiting| waiting == id) {
            self.bound.remove(id);
        }
    }
}

/// R24: what a ready note's automatic run waits for, as its Summary tab says it: a call on, or the notes saved ready
/// before it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) enum Wait {
    Call,
    Queue,
}

/// R24: what the note's automatic run waits for now, or None while it waits for none, as when it runs or has none, or
/// while the engine chosen in `settings` no longer writes by itself, as after its switch was turned off during a call,
/// or another engine was chosen since, so a note never says a summary is coming that its run would skip (R25).
pub(crate) fn wait_of(id: &str, settings: &Settings) -> Option<Wait> {
    let engine = chosen(settings).filter(|engine| writes(settings, engine))?;
    let queue = QUEUE.lock().unwrap();
    if queue.bound.get(id) != Some(&engine.destination()) {
        return None;
    }
    queue.wait(id, crate::call::on())
}

/// The engine chosen in `settings`, if one is.
fn chosen(settings: &Settings) -> Option<Engine> {
    summary::engine(settings, settings.summary_engine.as_deref()?).ok()
}

static QUEUE: Mutex<Queue> = Mutex::new(Queue {
    waiting: VecDeque::new(),
    running: None,
    tries: BTreeMap::new(),
    bound: BTreeMap::new(),
    turns: BTreeMap::new(),
    turn: 0,
    running_turn: None,
});

/// R24: an automatic run of the note was dropped because the note changed while it ran: whether the note runs again by
/// itself, as it is then, which it does `autoRetries` times at most for each time it is saved ready.
pub(crate) fn again(id: &str) -> bool {
    QUEUE.lock().unwrap().again(id, CONFIG.auto_retries)
}
/// R30: the notes saved ready while the engine on this PC is to write them and its file is not in place yet, in their
/// order, once; they run when it is, while that engine is the engine then. Memory only, as the queue is.
static HELD: Mutex<Vec<String>> = Mutex::new(Vec::new());

/// R30: the note waits for the engine on this PC, once, unless that engine is the engine and its file is in place now;
/// whether it waits. Both are looked at under the lock `release` takes once the file is in place and the engine chosen,
/// so no note is held after its release, also while a first launch's default is still to be chosen.
pub(crate) fn hold<H: Host>(host: &H, id: &str) -> bool {
    let mut held = HELD.lock().unwrap();
    let chosen = host
        .notes_state()
        .settings
        .lock()
        .unwrap()
        .summary_engine
        .as_deref()
        == Some(summary::on_this_pc_id());
    if chosen && host.local_file() {
        return false;
    }
    if !held.iter().any(|h| h == id) {
        held.push(id.to_string());
    }
    true
}

/// R30: the file is in place: the notes held for it wait for their run, in their order, while the engine on this PC is
/// the engine; else they get nothing. Each runs only on it: another engine chosen before its run starts gives it
/// nothing, as the run's start reads the engine once (`summary_run::start_auto`).
pub(crate) fn release<H: Host>(host: &H) {
    let settings = host.notes_state().settings.lock().unwrap().clone();
    let here = settings.summary_engine.as_deref() == Some(summary::on_this_pc_id());
    // Still about to be chosen, as when the default could not be saved: they keep waiting for that choice.
    if !here && crate::local_download::writes_next(&settings) {
        return;
    }
    let held = std::mem::take(&mut *HELD.lock().unwrap());
    if here {
        for id in held {
            enqueue(host, &id, true);
        }
    }
}

/// R25, R30: the user chose another engine: the notes held for the engine on this PC get nothing, nor those waiting
/// for their run by an engine other than the one chosen, so choosing theirs again does not bring them back.
pub(crate) fn drop_held<H: Host>(host: &H) {
    HELD.lock().unwrap().clear();
    let now = destination(host);
    QUEUE.lock().unwrap().drop_others(now.as_ref());
    keep_none(host);
}

/// R25: where the calls of the engine chosen now go.
fn destination<H: Host>(host: &H) -> Option<Destination> {
    let settings = host.notes_state().settings.lock().unwrap().clone();
    chosen(&settings).map(|engine| engine.destination())
}

/// R24, R30: keeps whether the engine on this PC still owes `id` its summary in `settings.json`, so a quit before its
/// run leaves it for the next launch; nothing is saved while the file could not be read (setup R28).
fn keep<H: Host>(host: &H, id: &str, owed: bool) {
    let state = host.notes_state();
    let mut settings = state.settings.lock().unwrap();
    if settings.unreadable || settings.summary_auto_waiting.iter().any(|w| w == id) == owed {
        return;
    }
    let mut changed = settings.clone();
    if owed {
        changed.summary_auto_waiting.push(id.to_string());
    } else {
        changed.summary_auto_waiting.retain(|w| w != id);
    }
    match save_settings(&state.data_dir, &changed) {
        Ok(()) => *settings = changed,
        Err(e) => log(
            "could not keep the notes waiting for a summary",
            &[("error", &e)],
        ),
    }
}

/// R24: what is owed and what waits change together, so a note queued again as its run ends is never dropped from
/// `settings.json` by that end. Taken before the queue, the held notes and the settings, and never while one is held.
static OWED: Mutex<()> = Mutex::new(());

/// R24: the note's last turn in the queue.
fn turn_of(id: &str) -> Option<u64> {
    QUEUE.lock().unwrap().turns.get(id).copied()
}

/// R24: the turn of the note's automatic run going on, as it was when the run took the note; none while none does.
pub(crate) fn running_turn(id: &str) -> Option<u64> {
    let queue = QUEUE.lock().unwrap();
    (queue.running.as_deref() == Some(id)).then_some(queue.running_turn)?
}

/// R24: the user cancelled the note's automatic run, queued at `turn`: it is owed nothing more, unless it was queued
/// again since, by a Ready, as Re-transcribe gives, a call or a change, or it waits, for its turn or the file.
pub(crate) fn cancelled<H: Host>(host: &H, id: &str, turn: Option<u64>) {
    let _owed = OWED.lock().unwrap();
    if turn_of(id) == turn && !owed_still(id) {
        keep(host, id, false);
    }
}

/// R24: whether the note waits for its automatic run, for its turn or for the file of the engine on this PC.
fn owed_still(id: &str) -> bool {
    QUEUE
        .lock()
        .unwrap()
        .waiting
        .iter()
        .any(|waiting| waiting == id)
        || HELD.lock().unwrap().iter().any(|held| held == id)
}

/// R24: `owed_still`, or its run going on, as one a queue's next turn started after its last run ended.
fn owed_or_running(id: &str) -> bool {
    owed_still(id) || QUEUE.lock().unwrap().running.as_deref() == Some(id)
}

/// R24, R30: no note is owed a summary any more, as once another engine is chosen.
fn keep_none<H: Host>(host: &H) {
    let state = host.notes_state();
    let mut settings = state.settings.lock().unwrap();
    if settings.unreadable || settings.summary_auto_waiting.is_empty() {
        return;
    }
    let changed = Settings {
        summary_auto_waiting: Vec::new(),
        ..settings.clone()
    };
    match save_settings(&state.data_dir, &changed) {
        Ok(()) => *settings = changed,
        Err(e) => log(
            "could not keep the notes waiting for a summary",
            &[("error", &e)],
        ),
    }
}

/// R24, R30: at launch, the notes a quit left owed a summary by the engine on this PC wait again, in their order,
/// while that engine still writes by itself; with any other engine they get nothing, as a launch never sends a call.
fn resume_owed<H: Host>(host: &H) {
    let owed = host
        .notes_state()
        .settings
        .lock()
        .unwrap()
        .summary_auto_waiting
        .clone();
    if owed.is_empty() {
        return;
    }
    if !for_this_pc(host) {
        keep_none(host);
        return;
    }
    // Bound to the engine on this PC, as a note released for its file is, so choosing another drops them (R30).
    for id in owed {
        enqueue(host, &id, true);
    }
}

/// R30: whether a note saved ready now is for the engine on this PC: it writes the note by itself, as the engine or the
/// one about to be; `hold` then tells whether it can run now.
fn for_this_pc<H: Host>(host: &H) -> bool {
    let state = host.notes_state();
    let settings = state.settings.lock().unwrap().clone();
    crate::local_download::writes_next(&settings)
        && summary::engine(&settings, summary::on_this_pc_id())
            .is_ok_and(|here| writes(&settings, &here))
}

/// R24: the notes saved ready while the launch still opens the notes, queued once they are open; none after.
static PARKED: Mutex<Option<Vec<String>>> = Mutex::new(Some(Vec::new()));
/// R26: why automatic summaries are paused, in the words of the failure, until the engine, its address or its key
/// changes or a check passes; memory only. Each of those moves the settings' generation on, so the failure of a run
/// that started before pauses nothing.
struct Pause {
    why: Option<String>,
    generation: u64,
}

static PAUSED: Mutex<Pause> = Mutex::new(Pause {
    why: None,
    generation: 0,
});

/// R25, R26: whether the engine writes a ready note's summary by itself now: as its switch says for its host, and only
/// while nothing paused it.
pub(crate) fn writes(settings: &Settings, engine: &Engine) -> bool {
    let chosen = settings
        .summary_auto
        .get(engine.preset_id())
        .map(|c| (c.host.as_str(), c.on));
    auto_on(engine.base(), chosen) && PAUSED.lock().unwrap().why.is_none()
}

/// R26: why automatic summaries are paused, if they are.
pub(crate) fn paused() -> Option<String> {
    PAUSED.lock().unwrap().why.clone()
}

/// R26: the settings' generation now, which an automatic run takes as it starts.
pub(crate) fn generation() -> u64 {
    PAUSED.lock().unwrap().generation
}

/// R26: the engine, its address or key changed, or a check passed: automatic summaries go on, and the window hears it
/// when they were paused.
pub(crate) fn resume<H: Host>(host: &H) {
    let ended = {
        let mut pause = PAUSED.lock().unwrap();
        pause.generation += 1;
        pause.why.take().is_some()
    };
    if ended {
        host.auto_changed();
    }
}

/// R26: automatic summaries pause, for why, unless the settings changed since the failed run started; the window hears
/// it.
fn pause<H: Host>(host: &H, generation: u64, why: String) {
    {
        let mut pause = PAUSED.lock().unwrap();
        if pause.generation != generation {
            return;
        }
        pause.why = Some(why);
    }
    host.auto_changed();
}

/// R26: whether a failure of an engine whose base URL is `base` would fail again for every call: a key refused or
/// missing or saved for another host, an address or AI the engine does not know, an address R7 refuses, or the program
/// on this PC missing or not starting. Its missing file pauses nothing: the notes wait for it (R30).
fn pauses(code: &str, base: &str) -> bool {
    matches!(
        code,
        "unauthorized"
            | "notFound"
            | "keyHost"
            | "noKey"
            | "insecure"
            | "localProgram"
            | "localBlocked"
            | "localStart"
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
    resume_owed(app);
    let parked = PARKED.lock().unwrap().take().unwrap_or_default();
    for id in parked {
        queue(app, &id);
    }
}

/// R28: whether the call last told was on, and whether a recording was in it.
static CALL: AtomicBool = AtomicBool::new(false);
static RECORDED: AtomicBool = AtomicBool::new(false);

/// R24: a call started or ended, or a recording in it did (recording R45).
pub(crate) fn call_changed(app: &AppHandle, on: bool, recording: bool) {
    if app.try_state::<NotesState>().is_some() {
        turned(app, on, recording);
        // What a waiting note's Summary tab says changes with the call.
        let _ = tauri::Emitter::emit(app, "summary-wait-changed", ());
    }
}

/// R24: a call that starts stops the automatic run going on, so no engine on this computer competes with the call, and
/// its note waits again, first; one that ended lets the waiting notes run.
fn turned<H: Host>(host: &H, on: bool, recording: bool) {
    if !on {
        CALL.store(false, Ordering::SeqCst);
        RECORDED.store(false, Ordering::SeqCst);
        pump(host);
        return;
    }
    // Only a run the call itself stops waits again: one the user cancelled, or a change of Settings stopped, before the
    // call started stays stopped.
    // Under `OWED`, so the run's end, which may come between the two, finds it waiting and keeps it owed.
    {
        let _owed = OWED.lock().unwrap();
        let running = QUEUE.lock().unwrap().running.clone();
        if let Some(id) = running
            && summary_run::cancel_auto(&id, Stop::Call)
        {
            wait_again(&id);
        }
    }
    // R28: then a recording that starts ends the program on this PC, so it never competes with the call, and a call only
    // detection sees ends it while no run or request the user clicked holds it; the run it stopped ends as stopped, not
    // as a failure, and waits again.
    let started = !CALL.swap(true, Ordering::SeqCst);
    let recorded = !RECORDED.swap(recording, Ordering::SeqCst) && recording;
    if recorded {
        crate::local_engine::kill();
    } else if started {
        crate::local_engine::kill_unless_clicked();
    }
}

/// R24: a call started as the note's run was admitted: it waits again, first.
pub(crate) fn wait_again(id: &str) {
    let mut queue = QUEUE.lock().unwrap();
    if !queue.waiting.iter().any(|waiting| waiting == id) {
        queue.waiting.push_front(id.to_string());
    }
    queue.next_turn(id);
}

/// R24: the note waits for its run; a Ready of the note whose automatic run goes on, as after Re-transcribe, stops that
/// run, and the note runs again once it ended.
fn queue<H: Host>(host: &H, id: &str) {
    enqueue(host, id, false);
}

/// `queue`, for a note released for the file of the engine on this PC (`here`). It is bound to that engine, any other
/// note to the engine chosen as it is saved ready: the consent it runs with (R25), whatever is chosen later.
fn enqueue<H: Host>(host: &H, id: &str, here: bool) {
    // R26: a note saved ready during a pause gets no summary later, also once the pause ends.
    if PAUSED.lock().unwrap().why.is_some() {
        return;
    }
    // R30: one the engine on this PC is to write is owed its summary until its run ends, and waits for its file.
    let this_pc = for_this_pc(host);
    let bound = if here {
        Some(Destination::on_this_pc())
    } else {
        destination(host)
    };
    let running = {
        let _owed = OWED.lock().unwrap();
        if this_pc || here {
            keep(host, id, true);
        }
        if this_pc && hold(host, id) {
            return;
        }
        let mut queue = QUEUE.lock().unwrap();
        match bound {
            Some(bound) => queue.bound.insert(id.to_string(), bound),
            None => queue.bound.remove(id),
        };
        queue.ready(id)
    };
    if running {
        summary_run::cancel_auto(id, Stop::Ready);
    }
    pump(host);
    // Its page, which may have read it before it joined, says now that it waits.
    host.changed(id);
}

/// R24: starts the next note's run while none goes on and no call is on; a note that may not run now, as one with a
/// summary or with the switch off, is dropped from the queue.
fn pump<H: Host>(host: &H) {
    loop {
        let call = host.call();
        // The note is taken as the one running before the queue is let go, so no other note starts meanwhile.
        let (id, bound) = {
            let mut queue = QUEUE.lock().unwrap();
            let Some(id) = queue.next(call) else {
                return;
            };
            queue.running = Some(id.clone());
            queue.running_turn = queue.turns.get(&id).copied();
            let bound = queue.bound.get(&id).cloned();
            (id, bound)
        };
        if summary_run::start_auto(host, &id, bound).is_ok() {
            return;
        }
        let _owed = OWED.lock().unwrap();
        let deferred = {
            let mut queue = QUEUE.lock().unwrap();
            queue.ended(&id);
            queue.waiting.iter().any(|waiting| waiting == &id)
        } || HELD.lock().unwrap().iter().any(|held| held == &id);
        // Owed no more once dropped; one its start put back to wait, as for a call or the file, stays owed.
        if !deferred {
            keep(host, &id, false);
        }
        drop(_owed);
        // Its page no longer says it waits, as when a pause or the switch turned off dropped it.
        host.changed(&id);
    }
}

/// R26, R27: an automatic run's requests ended, its note's slot still held: a failure that would fail again pauses the
/// next runs, unless the settings' generation moved on since the run started, and a saved summary names the note,
/// unless `cancel` stops it first.
pub(crate) fn ended<H: Host>(
    host: &H,
    id: &str,
    engine: &Engine,
    key: Option<&Saved>,
    ended: Ended,
    cancel: &delia_net::summary::RequestStop,
    generation: u64,
) {
    match ended {
        Ended::Failed(code, words) if pauses(code, engine.base()) => {
            log("automatic summaries are paused", &[("code", &code)]);
            pause(host, generation, words);
        }
        Ended::Saved(summary) => {
            summary_run::reopen(id);
            match name_note(host, id, engine, key, &summary, cancel, Naming::Auto) {
                Ok(()) | Err(("cancelled", _)) => {}
                Err((code, _)) => log("an automatic title was not written", &[("code", &code)]),
            }
        }
        Ended::Failed(..) | Ended::Cancelled | Ended::Again => {}
    }
}

/// R24: an automatic run ended and its note's slot is free: the next note runs.
pub(crate) fn done<H: Host>(host: &H, id: &str) {
    {
        let _owed = OWED.lock().unwrap();
        QUEUE.lock().unwrap().ended(id);
        // Owed no more once its run ended, unless it waits again, as after a call stopped it or it changed, or waits
        // for the file, or the next turn already started it again.
        if !owed_or_running(id) {
            keep(host, id, false);
        }
    }
    pump(host);
}

/// R25, R27: whether the engine a run took still writes by itself as Settings has it now: the same engine, address
/// and AI, its switch on and nothing paused.
pub(crate) fn still_writes<H: Host>(host: &H, engine: &Engine) -> bool {
    let settings = host.notes_state().settings.lock().unwrap().clone();
    settings.summary_engine.as_deref() == Some(engine.preset_id())
        && summary::engine(&settings, engine.preset_id()).is_ok_and(|now| {
            now.base() == engine.base() && now.model() == engine.model() && writes(&settings, &now)
        })
}

/// R27: whether the engine a clicked run took is still the one Settings names, at the same address and with the same
/// AI.
pub(crate) fn still_chosen<H: Host>(host: &H, engine: &Engine) -> bool {
    let settings = host.notes_state().settings.lock().unwrap().clone();
    settings.summary_engine.as_deref() == Some(engine.preset_id())
        && summary::engine(&settings, engine.preset_id())
            .is_ok_and(|now| now.base() == engine.base() && now.model() == engine.model())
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

/// R27: what asks for a title: an automatic run's summary, a summary written on a click, or Name the call.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Naming {
    Auto,
    Summary,
    Click,
}

/// R27: a short request with the saved summary only, whose cleaned answer becomes the note's title while the title is
/// still the one it had before the request; after a summary, only while that title is Delia's, one she gave the note
/// or the last one she wrote, kept in `title.json`, and no calendar event names the call, for Name the call whatever it
/// is. The title saved is kept as Delia's. A Cancel, or a change of the engine in Settings, and for an automatic run the
/// switch turned off or a call, stops it before the request or before the title is saved (`cancelled`). A failure
/// changes nothing and pauses nothing; it comes back as its code and words.
pub(crate) fn name_note<H: Host>(
    host: &H,
    id: &str,
    engine: &Engine,
    key: Option<&Saved>,
    summary: &str,
    cancel: &delia_net::summary::RequestStop,
    naming: Naming,
) -> Result<(), (&'static str, String)> {
    let state = host.notes_state();
    let Some(note) = state.notes.get(id) else {
        return Err(("gone", s::notes_error_gone()));
    };
    let store = state.notes.store();
    if naming != Naming::Click {
        let wrote = store
            .read_title(id)
            .ok()
            .flatten()
            .is_some_and(|written| written.title == note.title);
        if !wrote && !own(&note.title, &note.start_local) {
            return Ok(());
        }
        match store.load_meeting(id) {
            Ok(Loaded::None) => {}
            Ok(Loaded::File(meeting)) if meeting.event.is_none() => {}
            _ => return Ok(()),
        }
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
    // Right before it is sent: a Cancel or a change of Settings meanwhile, and for an automatic run a call that
    // started, also while the summary was being saved, when no Cancel is taken, stops it.
    let stopped = || {
        cancel.stopped()
            || match naming {
                Naming::Auto => !still_writes(host, engine) || host.call(),
                Naming::Summary | Naming::Click => !still_chosen(host, engine),
            }
    };
    if stopped() {
        return Err(("cancelled", String::new()));
    }
    let answer = summary::ask_within(engine, key, &system, summary, config.request_seconds);
    // The same once it answered, before why it failed: a Cancel ends the program on this PC, and so its request.
    if stopped() {
        return Err(("cancelled", String::new()));
    }
    let title = clean_title(&answer?, &labels, config.max_chars)
        .ok_or(("noTitle", s::summary_error_no_title()))?;
    if !summary_run::may_commit(id) {
        return Err(("cancelled", String::new()));
    }
    state
        .notes
        .rename_if(id, &note.title, title.clone())
        .map_err(|_| ("saveFailed", s::note_change_failed()))?;
    // Delia's while it is still the note's title; one the user typed meanwhile stays theirs.
    if state.notes.get(id).is_some_and(|now| now.title == title) {
        store
            .save_title(id, &TitleFile { title })
            .map_err(|_| ("saveFailed", s::note_change_failed()))?;
    }
    Ok(())
}

#[cfg(test)]
pub(crate) mod testing {
    //! What the tests of the automatic runs share: the app with its notes and a fake engine on 127.0.0.1.

    use crate::credentials::Saved;
    use crate::notes::NotesState;
    use crate::summary_run::Host;
    use delia_core::note::{Language, Line, Note, NoteStatus, Speaker};
    use delia_core::transcript::Turn;
    use delia_notes::{Decoder, Engines, Labels, Notes, Power};
    use delia_store::DataDir;
    use delia_store::notes::NoteStore;
    use delia_store::settings::Settings;
    use delia_store::summary_file::Loaded;
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::{Arc, Mutex, MutexGuard, PoisonError, mpsc};
    use std::time::{Duration, Instant};

    /// The queue, the runs and the pause are the app's own, one each: the tests that run them take turns.
    static SERIAL: Mutex<()> = Mutex::new(());

    pub(crate) fn serial() -> MutexGuard<'static, ()> {
        SERIAL.lock().unwrap_or_else(PoisonError::into_inner)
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

    /// The app in a test: its notes and settings, no key saved, whether a recording runs, and how often the window
    /// heard that automatic summaries were paused or went on.
    #[derive(Clone)]
    pub(crate) struct TestHost(Arc<Inner>);

    struct Inner {
        state: NotesState,
        recording: AtomicBool,
        /// A recording starts from this read of `recording` on, counted since `record_from_read`.
        recording_from: AtomicUsize,
        reads: AtomicUsize,
        auto_changes: AtomicUsize,
        /// R30: the file of the engine on this PC is in place, or lands from this look at it on, counted since
        /// `local_file_from_read`.
        local_file: AtomicBool,
        local_file_from: AtomicUsize,
        local_reads: AtomicUsize,
    }

    impl TestHost {
        pub(crate) fn set_local_file(&self, there: bool) {
            self.0.local_file.store(there, Ordering::SeqCst);
        }

        /// R30: the file lands at the `read`-th look at it from now, as when its download ends meanwhile.
        pub(crate) fn local_file_from_read(&self, read: usize) {
            self.0.local_reads.store(0, Ordering::SeqCst);
            self.0.local_file_from.store(read, Ordering::SeqCst);
        }

        pub(crate) fn set_recording(&self, recording: bool) {
            self.0.recording.store(recording, Ordering::SeqCst);
        }

        /// A recording that starts at the `read`-th look at the recorder from now, as one that starts while a run is
        /// admitted; `usize::MAX` for none.
        pub(crate) fn record_from_read(&self, read: usize) {
            self.0.reads.store(0, Ordering::SeqCst);
            self.0.recording_from.store(read, Ordering::SeqCst);
        }

        pub(crate) fn auto_changes(&self) -> usize {
            self.0.auto_changes.load(Ordering::SeqCst)
        }
    }

    impl Host for TestHost {
        fn notes_state(&self) -> &NotesState {
            &self.0.state
        }
        fn key(&self, _: &str) -> std::io::Result<Option<Saved>> {
            Ok(None)
        }
        fn changed(&self, _: &str) {}
        fn call(&self) -> bool {
            let read = self.0.reads.fetch_add(1, Ordering::SeqCst) + 1;
            self.0.recording.load(Ordering::SeqCst)
                || read >= self.0.recording_from.load(Ordering::SeqCst)
        }
        fn auto_changed(&self) {
            self.0.auto_changes.fetch_add(1, Ordering::SeqCst);
        }
        fn local_file(&self) -> bool {
            let read = self.0.local_reads.fetch_add(1, Ordering::SeqCst) + 1;
            self.0.local_file.load(Ordering::SeqCst)
                || read >= self.0.local_file_from.load(Ordering::SeqCst)
        }
    }

    /// A fake engine on 127.0.0.1: a title request, told by its system text, gets `title`, any other `summary`, with
    /// the status `status` holds. A request of the kind `hold` names, `summary` or `title`, waits for `release` before
    /// it answers. Each request's system and user text are sent back as it comes.
    pub(crate) struct Fake {
        pub(crate) url: String,
        pub(crate) sent: mpsc::Receiver<(String, String)>,
        pub(crate) status: Arc<Mutex<u16>>,
        pub(crate) hold: Arc<Mutex<Option<&'static str>>>,
        pub(crate) release: mpsc::Sender<()>,
    }

    pub(crate) const SUMMARY: &str = "## Summary\nShip on Friday (0:01).";

    pub(crate) fn fake(title: &'static str) -> Fake {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let (tx, sent) = mpsc::channel();
        let (release, released) = mpsc::channel::<()>();
        let status = Arc::new(Mutex::new(200));
        let hold = Arc::new(Mutex::new(None));
        let (answering, holding) = (Arc::clone(&status), Arc::clone(&hold));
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
                let mut body = vec![0; length];
                reader.read_exact(&mut body).unwrap();
                let body: serde_json::Value = serde_json::from_slice(&body).unwrap();
                let system = body["messages"][0]["content"].as_str().unwrap().to_string();
                let user = body["messages"][1]["content"].as_str().unwrap().to_string();
                let kind = if system.starts_with("You name meetings") {
                    "title"
                } else {
                    "summary"
                };
                let _ = tx.send((system, user));
                if *holding.lock().unwrap() == Some(kind) {
                    let _ = released.recv();
                }
                let status = *answering.lock().unwrap();
                let answer = if kind == "title" { title } else { SUMMARY };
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
        Fake {
            url,
            sent,
            status,
            hold,
            release,
        }
    }

    impl Fake {
        /// The next request the engine took, within ten seconds.
        pub(crate) fn next(&self) -> (String, String) {
            self.sent.recv_timeout(Duration::from_secs(10)).unwrap()
        }
    }

    /// A ready note of one speaker, with `lines` lines of transcript; many make a call read in parts (R3).
    fn ready_note(id: &str, title: &str, start_local: &str, lines: usize) -> Note {
        let text = if lines > 1 {
            "word ".repeat(19)
        } else {
            "Let's ship on Friday.".into()
        };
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
            lines: (0..lines)
                .map(|i| Line {
                    id: format!("l{i}"),
                    speaker: "me".into(),
                    start_ms: 1000 + i as u64 * 1000,
                    end_ms: 1500 + i as u64 * 1000,
                    text: text.clone(),
                })
                .collect(),
        }
    }

    /// The app over a new data folder `name`, whose notes `notes`, each a title, a start and a number of lines, are
    /// saved ready and opened as the app opens them, with the engine `custom` at `url`; their ids in that order.
    pub(crate) fn app(
        name: &str,
        url: &str,
        notes: &[(&str, &str, usize)],
    ) -> (TestHost, Vec<String>, PathBuf) {
        let root = std::env::temp_dir().join(format!("delia-auto-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        // A test that failed leaves nothing for the next one.
        *super::QUEUE.lock().unwrap_or_else(PoisonError::into_inner) = super::Queue::default();
        super::HELD
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clear();
        super::PAUSED
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .why = None;
        crate::summary_run::forget_failures();
        let store = NoteStore::at(root.join("notes")).unwrap();
        let ids = notes
            .iter()
            .enumerate()
            .map(|(i, (title, start, lines))| {
                let id = store.create(1_764_064_860_000 + i as i64).unwrap();
                store.save(&ready_note(&id, title, start, *lines)).unwrap();
                id
            })
            .collect();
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
                    call: vec!["Call · {0}".into()],
                    names: vec![],
                },
                u64::MAX,
                Arc::new(|_| {}),
            )),
            settings: std::sync::Arc::new(Mutex::new(settings)),
            data_dir: DataDir::at(root.clone()).unwrap(),
        };
        let inner = Inner {
            state,
            recording: AtomicBool::new(false),
            recording_from: AtomicUsize::new(usize::MAX),
            reads: AtomicUsize::new(0),
            auto_changes: AtomicUsize::new(0),
            local_file: AtomicBool::new(true),
            local_file_from: AtomicUsize::new(usize::MAX),
            local_reads: AtomicUsize::new(0),
        };
        (TestHost(Arc::new(inner)), ids, root)
    }

    /// The note `id` saved ready, as the runner reports it.
    pub(crate) fn ready(host: &TestHost, id: &str) {
        super::queue(host, id);
    }

    /// Waits until no note waits for an automatic run and none goes on.
    pub(crate) fn idle() {
        let deadline = Instant::now() + Duration::from_secs(30);
        loop {
            {
                let queue = super::QUEUE.lock().unwrap();
                if queue.running.is_none() && queue.waiting.is_empty() {
                    return;
                }
            }
            assert!(Instant::now() < deadline, "the automatic runs never ended");
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    /// Waits until no automatic run goes on, whatever waits.
    pub(crate) fn settled() {
        let deadline = Instant::now() + Duration::from_secs(30);
        while super::QUEUE.lock().unwrap().running.is_some() {
            assert!(Instant::now() < deadline, "the automatic run never ended");
            std::thread::sleep(Duration::from_millis(20));
        }
    }

    /// The notes waiting for an automatic run, in their order.
    pub(crate) fn waiting() -> Vec<String> {
        super::QUEUE
            .lock()
            .unwrap()
            .waiting
            .iter()
            .cloned()
            .collect()
    }

    /// The notes waiting for the file of the engine on this PC, in their order.
    pub(crate) fn held() -> Vec<String> {
        super::HELD.lock().unwrap().clone()
    }

    /// The note's saved summary and its template.
    pub(crate) fn saved(host: &TestHost, id: &str) -> Option<(String, String)> {
        match host.notes_state().notes.store().load_summary(id).unwrap() {
            Loaded::File(file) => file.summary.map(|s| (s.text, s.template)),
            _ => None,
        }
    }

    pub(crate) fn title(host: &TestHost, id: &str) -> String {
        host.notes_state().notes.get(id).unwrap().title
    }
}

#[cfg(test)]
mod tests {
    use super::testing::{
        SUMMARY, app, fake, held, idle, ready, saved, serial, settled, title, waiting,
    };
    use super::{Queue, Wait, own, paused, pauses, release, resume, turned};
    use crate::strings::s;
    use crate::summary::Destination;
    use crate::summary_run::Host;
    use delia_store::summary_file::{Summary, SummaryFile};

    // spec: summary R24 recording R45. A waiting note says what holds it: the call on, else the notes before it.
    #[test]
    fn a_waiting_note_says_whether_the_call_or_the_notes_before_it_hold_it() {
        let mut queue = Queue::default();
        queue.waiting.push_back("1".into());
        queue.waiting.push_back("2".into());
        assert_eq!(queue.wait("2", true), Some(Wait::Call));
        assert_eq!(queue.wait("2", false), Some(Wait::Queue));
        assert_eq!(queue.wait("3", false), None, "not waiting");
        assert_eq!(queue.next(false).as_deref(), Some("1"));
        queue.running = Some("1".into());
        assert_eq!(queue.wait("1", false), None, "its run goes on");
    }

    // spec: summary R24 R25. A waiting note says so only while the engine chosen writes by itself.
    #[test]
    fn a_note_says_it_waits_only_while_the_engine_chosen_writes_by_itself() {
        let _turn = serial();
        super::QUEUE.lock().unwrap().waiting.push_back("w1".into());
        let none = delia_store::settings::Settings::default();
        assert_eq!(super::wait_of("w1", &none), None, "no engine chosen");
        super::QUEUE.lock().unwrap().waiting.retain(|id| id != "w1");
    }

    // spec: summary R24 recording R45
    #[test]
    fn a_ready_note_waits_once_one_run_goes_at_a_time_and_none_while_a_call_is_on() {
        let mut queue = Queue::default();
        assert!(!queue.ready("a"));
        assert!(!queue.ready("b"));
        assert!(!queue.ready("a"), "a note waits once");
        assert_eq!(
            queue.next(true),
            None,
            "while a call is on, recorded or not"
        );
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

    // spec: summary R24 R25 R26 R27
    #[test]
    fn a_note_saved_ready_gets_a_summary_then_a_title_with_no_click_and_a_typed_title_stays() {
        let _serial = serial();
        let engine = fake("Title: «Release planning».");
        // Delia's own title, a title the user typed, one with a summary already, and three for the pause.
        let (host, ids, root) = app(
            "end-to-end",
            &engine.url,
            &[
                ("Call · 11-25 10:01", "2026-11-25 10:01", 1),
                ("Budget review", "2026-11-25 11:00", 1),
                ("Call · 11-25 12:00", "2026-11-25 12:00", 1),
                ("Call · 11-25 13:00", "2026-11-25 13:00", 1),
                ("Call · 11-25 14:00", "2026-11-25 14:00", 1),
                ("Llamada · 11-25 15:00", "2026-11-25 15:00", 1),
            ],
        );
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
        let store = host.notes_state().notes.store();
        store.save_summary(&ids[2], &written).unwrap();

        for id in &ids[..3] {
            ready(&host, id);
        }
        idle();
        let summary = Some((SUMMARY.to_string(), "general".to_string()));
        assert_eq!(saved(&host, &ids[0]), summary);
        assert_eq!(
            title(&host, &ids[0]),
            "Release planning",
            "Delia's own title"
        );
        assert_eq!(saved(&host, &ids[1]), summary);
        assert_eq!(
            title(&host, &ids[1]),
            "Budget review",
            "a typed title stays"
        );
        assert_eq!(
            saved(&host, &ids[2]),
            Some(("Written by hand.".into(), "general".into())),
            "a summary is never replaced"
        );
        assert_eq!(title(&host, &ids[2]), "Call · 11-25 12:00");
        let requests: Vec<(String, String)> = engine.sent.try_iter().collect();
        assert_eq!(
            requests.len(),
            3,
            "two summaries and one title: {requests:?}"
        );
        assert!(requests[0].1.contains("Me (0:01): Let's ship on Friday."));
        assert!(requests[1].0.starts_with("You name meetings"));
        assert_eq!(
            requests[1].1, SUMMARY,
            "the title request carries the saved summary only"
        );
        assert!(requests[2].1.starts_with("Title: Budget review"));

        // R26: a key the engine refuses pauses automatic summaries; a note saved ready meanwhile sends nothing.
        *engine.status.lock().unwrap() = 401;
        ready(&host, &ids[3]);
        idle();
        assert_eq!(engine.sent.try_iter().count(), 1);
        assert!(paused().is_some());
        assert_eq!(saved(&host, &ids[3]), None);
        // A note saved ready during the pause gets no summary later, also when a recording made it wait.
        host.set_recording(true);
        ready(&host, &ids[4]);
        assert!(waiting().is_empty(), "dropped at once");
        // Until the key, the address or the engine changes, or a check passes.
        *engine.status.lock().unwrap() = 200;
        resume(&host);
        assert_eq!(paused(), None);
        host.set_recording(false);
        turned(&host, false, false);
        idle();
        assert_eq!(saved(&host, &ids[4]), None);
        assert_eq!(engine.sent.try_iter().count(), 0, "paused");
        ready(&host, &ids[5]);
        idle();
        assert_eq!(saved(&host, &ids[5]), summary);
        assert_eq!(
            title(&host, &ids[5]),
            "Release planning",
            "Spanish is Delia's own too"
        );
        assert_eq!(engine.sent.try_iter().count(), 2);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24
    #[test]
    fn a_note_waits_while_a_recording_runs_or_starts_and_one_that_starts_stops_the_run_and_requeues_it()
     {
        let _serial = serial();
        let engine = fake("Release planning");
        let (host, ids, root) = app(
            "recording",
            &engine.url,
            &[
                ("Call · 11-25 10:01", "2026-11-25 10:01", 1),
                ("Call · 11-25 11:00", "2026-11-25 11:00", 1),
            ],
        );
        // A note saved ready while a recording runs, or starts, waits for it.
        host.set_recording(true);
        ready(&host, &ids[0]);
        assert_eq!(waiting(), [ids[0].clone()]);
        assert!(engine.sent.try_recv().is_err(), "nothing sent");
        // The recording stopped, or its start failed: the note runs now.
        host.set_recording(false);
        turned(&host, false, false);
        idle();
        assert_eq!(
            saved(&host, &ids[0]),
            Some((SUMMARY.into(), "general".into()))
        );
        assert_eq!(
            engine.sent.try_iter().count(),
            2,
            "its summary and its title"
        );

        // A recording that starts during an automatic run stops it, and its note waits again.
        *engine.hold.lock().unwrap() = Some("summary");
        ready(&host, &ids[1]);
        engine.next();
        host.set_recording(true);
        turned(&host, true, true);
        *engine.hold.lock().unwrap() = None;
        engine.release.send(()).unwrap();
        settled();
        assert_eq!(saved(&host, &ids[1]), None, "nothing saved");
        assert_eq!(waiting(), [ids[1].clone()]);
        host.set_recording(false);
        turned(&host, false, false);
        idle();
        assert_eq!(
            saved(&host, &ids[1]),
            Some((SUMMARY.into(), "general".into()))
        );
        assert_eq!(title(&host, &ids[1]), "Release planning");
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24 R28 recording R45
    #[test]
    fn a_recording_marks_a_run_on_this_pc_stopped_then_ends_the_program_and_the_note_waits_again() {
        let _one = crate::local_engine::tests::one();
        crate::local_engine::tests::use_the_fake();
        let (host, ids, root) = app(
            "on-this-pc-recording",
            "http://127.0.0.1:9",
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        host.notes_state().settings.lock().unwrap().summary_engine = Some("delia".into());
        turned(&host, false, false);
        ready(&host, &ids[0]);
        crate::local_engine::tests::wait_until_sending();
        host.set_recording(true);
        turned(&host, true, true);
        assert!(
            !crate::local_engine::tests::running(),
            "the recording ended the program"
        );
        settled();
        assert_eq!(saved(&host, &ids[0]), None, "nothing saved");
        assert_eq!(
            waiting(),
            [ids[0].clone()],
            "it waits again, as stopped by the recording"
        );
        assert_eq!(
            crate::summary_run::failure(&ids[0]),
            None,
            "no failure shown"
        );
        *super::QUEUE.lock().unwrap() = super::Queue::default();
        super::CALL.store(false, std::sync::atomic::Ordering::SeqCst);
        super::RECORDED.store(false, std::sync::atomic::Ordering::SeqCst);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R28 recording R45
    #[test]
    fn a_call_only_detection_sees_leaves_the_program_to_a_click_and_a_recording_ends_it() {
        let _one = crate::local_engine::tests::one();
        crate::local_engine::tests::use_the_fake();
        let (host, _, root) = app("detected-call", "http://127.0.0.1:9", &[]);
        turned(&host, false, false);
        // A question the user asked holds the program, as Ask's request does.
        let clicked = crate::local_engine::lease();
        clicked
            .ready(crate::local_engine::shipped().unwrap())
            .unwrap();
        host.set_recording(true);
        turned(&host, true, false);
        assert!(
            crate::local_engine::tests::running(),
            "a meeting app's call leaves it"
        );
        turned(&host, true, true);
        assert!(
            !crate::local_engine::tests::running(),
            "a recording that starts ends it"
        );
        host.set_recording(false);
        turned(&host, false, false);
        drop(clicked);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R26
    #[test]
    fn a_late_failure_of_settings_changed_since_pauses_nothing_and_the_page_hears_each_pause() {
        let _serial = serial();
        let engine = fake("Release planning");
        let (host, ids, root) = app(
            "generation",
            &engine.url,
            &[
                ("Call · 11-25 10:01", "2026-11-25 10:01", 1),
                ("Call · 11-25 11:00", "2026-11-25 11:00", 1),
            ],
        );
        *engine.status.lock().unwrap() = 401;
        *engine.hold.lock().unwrap() = Some("summary");
        ready(&host, &ids[0]);
        engine.next();
        // The key was saved again while the run waited: its failure belongs to settings gone since.
        resume(&host);
        *engine.hold.lock().unwrap() = None;
        engine.release.send(()).unwrap();
        idle();
        assert_eq!(
            paused(),
            None,
            "a failure of settings changed since pauses nothing"
        );
        assert_eq!(host.auto_changes(), 0);
        ready(&host, &ids[1]);
        idle();
        assert!(paused().is_some());
        assert_eq!(host.auto_changes(), 1, "the page hears the pause");
        resume(&host);
        assert_eq!(paused(), None);
        assert_eq!(host.auto_changes(), 2, "and its end");
        resume(&host);
        assert_eq!(host.auto_changes(), 2, "nothing paused, nothing heard");
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24
    #[test]
    fn a_recording_that_starts_as_an_automatic_run_is_admitted_stops_it_before_anything_is_sent() {
        let _serial = serial();
        let engine = fake("Release planning");
        let (host, ids, root) = app(
            "admitted",
            &engine.url,
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        // The queue's look at the recorder finds none; the run's own, once it holds the note, finds one.
        host.record_from_read(2);
        ready(&host, &ids[0]);
        settled();
        assert!(engine.sent.try_recv().is_err(), "nothing sent");
        assert_eq!(waiting(), [ids[0].clone()], "it waits again");
        host.record_from_read(usize::MAX);
        turned(&host, false, false);
        idle();
        assert_eq!(
            saved(&host, &ids[0]),
            Some((SUMMARY.into(), "general".into()))
        );
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24
    #[test]
    fn a_run_the_user_cancelled_is_not_run_again_by_a_recording_that_starts_before_it_ends() {
        let _serial = serial();
        let engine = fake("Release planning");
        let (host, ids, root) = app(
            "cancelled",
            &engine.url,
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        *engine.hold.lock().unwrap() = Some("summary");
        ready(&host, &ids[0]);
        engine.next();
        crate::summary_run::cancel_run(&ids[0]);
        // A recording starts while the engine still holds the cancelled request.
        host.set_recording(true);
        turned(&host, true, true);
        // R14: the worker lets go of the note even while the provider withholds its reply.
        settled();
        *engine.hold.lock().unwrap() = None;
        engine.release.send(()).unwrap();
        assert!(
            waiting().is_empty(),
            "a run the user cancelled waits for nothing"
        );
        host.set_recording(false);
        turned(&host, false, false);
        idle();
        assert_eq!(saved(&host, &ids[0]), None);
        assert!(engine.sent.try_recv().is_err(), "nothing sent again");
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24 R27
    #[test]
    fn a_recording_that_starts_while_the_summary_is_saved_still_stops_the_title() {
        let _serial = serial();
        let engine = fake("Release planning");
        let (host, ids, root) = app(
            "commit",
            &engine.url,
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        *engine.hold.lock().unwrap() = Some("summary");
        ready(&host, &ids[0]);
        engine.next();
        // The recorder's report came while the summary was being saved, when no Cancel is taken.
        host.set_recording(true);
        *engine.hold.lock().unwrap() = None;
        engine.release.send(()).unwrap();
        settled();
        assert_eq!(
            saved(&host, &ids[0]),
            Some((SUMMARY.into(), "general".into()))
        );
        assert_eq!(title(&host, &ids[0]), "Call · 11-25 10:01");
        assert!(
            engine.sent.try_recv().is_err(),
            "no title request during the recording"
        );
        host.set_recording(false);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24 R27
    #[test]
    fn an_automatic_run_dropped_as_the_note_changed_runs_again_by_itself_a_bounded_number_of_times()
    {
        let _serial = serial();
        let engine = fake("Release planning");
        let (host, ids, root) = app(
            "retried",
            &engine.url,
            &[
                ("Call · 11-25 10:01", "2026-11-25 10:01", 1),
                ("Call · 11-25 11:00", "2026-11-25 11:00", 1),
                ("Call · 11-25 12:00", "2026-11-25 12:00", 1),
            ],
        );
        let notes = &host.notes_state().notes;
        let summary = Some((SUMMARY.to_string(), "general".to_string()));
        // A speaker named during the run: the answer is dropped, and the note runs again as it is now, with no error.
        *engine.hold.lock().unwrap() = Some("summary");
        ready(&host, &ids[0]);
        engine.next();
        notes.rename_speaker(&ids[0], "me", "Ana".into()).unwrap();
        *engine.hold.lock().unwrap() = None;
        engine.release.send(()).unwrap();
        idle();
        assert_eq!(saved(&host, &ids[0]), summary);
        assert_eq!(crate::summary_run::failure(&ids[0]), None, "no error shown");
        let requests: Vec<(String, String)> = engine.sent.try_iter().collect();
        assert_eq!(requests.len(), 2, "the summary again, then the title");
        assert!(requests[0].1.contains("Ana (0:01)"), "{}", requests[0].1);
        assert_eq!(title(&host, &ids[0]), "Release planning");

        // A title typed during the run: run again, and the typed title stays, with no title request.
        *engine.hold.lock().unwrap() = Some("summary");
        ready(&host, &ids[1]);
        engine.next();
        notes.rename(&ids[1], "Budget review".into()).unwrap();
        *engine.hold.lock().unwrap() = None;
        engine.release.send(()).unwrap();
        idle();
        assert_eq!(saved(&host, &ids[1]), summary);
        assert_eq!(title(&host, &ids[1]), "Budget review");
        assert_eq!(engine.sent.try_iter().count(), 1, "the summary again only");

        // Changed during every run: run 1 + autoRetries times, then left as a click's run is, its error shown.
        *engine.hold.lock().unwrap() = Some("summary");
        ready(&host, &ids[2]);
        for i in 0..=super::CONFIG.auto_retries {
            engine.next();
            notes
                .edit_line(&ids[2], "l0", 1000, format!("Edited {i}."))
                .unwrap();
            engine.release.send(()).unwrap();
        }
        idle();
        *engine.hold.lock().unwrap() = None;
        assert_eq!(saved(&host, &ids[2]), None);
        assert_eq!(
            crate::summary_run::failure(&ids[2]),
            Some(s::summary_error_changed())
        );
        assert!(engine.sent.try_recv().is_err(), "no other run");
        assert!(super::CONFIG.auto_retries > 0);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24
    #[test]
    fn a_note_saved_ready_again_during_its_run_stops_it_and_runs_once_more() {
        let _serial = serial();
        let engine = fake("Release planning");
        let (host, ids, root) = app(
            "ready-again",
            &engine.url,
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        *engine.hold.lock().unwrap() = Some("summary");
        ready(&host, &ids[0]);
        engine.next();
        // Re-transcribe saved it ready again meanwhile.
        ready(&host, &ids[0]);
        *engine.hold.lock().unwrap() = None;
        engine.release.send(()).unwrap();
        idle();
        assert_eq!(
            saved(&host, &ids[0]),
            Some((SUMMARY.into(), "general".into()))
        );
        let requests: Vec<(String, String)> = engine.sent.try_iter().collect();
        assert_eq!(requests.len(), 2, "the summary once more, then the title");
        assert!(requests[1].0.starts_with("You name meetings"));
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R27
    #[test]
    fn a_note_of_a_calendar_event_keeps_its_title_and_no_title_is_asked_for() {
        use delia_store::meeting_file::{EventRef, MeetingFile};
        let _serial = serial();
        let engine = fake("Release planning");
        let (host, ids, root) = app(
            "calendar",
            &engine.url,
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        let event = MeetingFile {
            attendees: Vec::new(),
            agenda: None,
            event: Some(EventRef {
                id: "event-1".into(),
                start_ms: 1,
                end_ms: 2,
            }),
        };
        host.notes_state()
            .notes
            .store()
            .save_meeting(&ids[0], &event)
            .unwrap();
        ready(&host, &ids[0]);
        idle();
        assert_eq!(
            saved(&host, &ids[0]),
            Some((SUMMARY.into(), "general".into()))
        );
        assert_eq!(title(&host, &ids[0]), "Call · 11-25 10:01");
        assert_eq!(engine.sent.try_iter().count(), 1, "the summary only");
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R25
    #[test]
    fn turning_the_switch_off_or_changing_the_engine_stops_the_automatic_run_and_its_requests() {
        let _serial = serial();
        let engine = fake("Release planning");
        // Long calls, read in parts: the run is stopped between them.
        let long = [
            ("Call · 11-25 10:01", "2026-11-25 10:01", 300),
            ("Call · 11-25 11:00", "2026-11-25 11:00", 300),
            ("Call · 11-25 12:00", "2026-11-25 12:00", 300),
        ];
        let (host, ids, root) = app("stopped", &engine.url, &long);
        let base = format!("{}/v1", engine.url);
        let changes: [&dyn Fn() -> Result<(), String>; 3] = [
            &|| crate::summary::set_auto(&host, "custom", false, &base, "local"),
            &|| crate::summary::edit_engine(&host, "custom", &base, "another"),
            &|| crate::summary::choose_engine(&host, Some("custom".into())),
        ];
        for ((id, change), (given, _, _)) in ids.iter().zip(changes).zip(long) {
            let configured =
                crate::summary::engine(&host.notes_state().settings.lock().unwrap(), "custom")
                    .unwrap();
            crate::summary::set_auto(&host, "custom", true, &base, configured.model()).unwrap();
            *engine.hold.lock().unwrap() = Some("summary");
            ready(&host, id);
            engine.next(); // its first part, which waits
            change().unwrap();
            *engine.hold.lock().unwrap() = None;
            engine.release.send(()).unwrap();
            idle();
            assert_eq!(saved(&host, id), None, "{id}");
            assert_eq!(title(&host, id), given, "no title either");
            assert_eq!(
                engine.sent.try_iter().count(),
                0,
                "no other part and no title"
            );
        }
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24 R26 R30
    #[test]
    fn a_note_saved_ready_while_the_file_downloads_waits_for_it_then_runs_once_in_order() {
        let _one = crate::local_engine::tests::one();
        let (host, ids, root) = app(
            "held",
            "http://127.0.0.1:9",
            &[
                ("Call · 11-25 10:01", "2026-11-25 10:01", 1),
                ("Call · 11-25 11:00", "2026-11-25 11:00", 1),
            ],
        );
        host.notes_state().settings.lock().unwrap().summary_engine = Some("delia".into());
        host.set_local_file(false);
        ready(&host, &ids[0]);
        ready(&host, &ids[1]);
        ready(&host, &ids[0]);
        assert_eq!(held(), ids, "once, in order");
        assert_eq!(waiting(), Vec::<String>::new(), "no run starts");
        assert_eq!(paused(), None, "nothing pauses");
        assert_eq!(crate::summary_run::failure(&ids[0]), None, "nothing fails");
        // A run the queue starts all the same, as after Remove, waits too, and fails nothing.
        assert!(crate::summary_run::start_auto(&host, &ids[1], super::destination(&host)).is_err());
        assert_eq!(held(), ids);
        assert_eq!(crate::summary_run::failure(&ids[1]), None);
        assert!(!pauses("localFile", "http://127.0.0.1/v1"));
        assert!(!pauses("localDownloading", "http://127.0.0.1/v1"));
        // The file lands while a recording runs: the notes wait in the queue in their order, as R24 says.
        host.set_local_file(true);
        host.set_recording(true);
        release(&host);
        assert_eq!(held(), Vec::<String>::new());
        assert_eq!(waiting(), ids);
        *super::QUEUE.lock().unwrap() = Queue::default();
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24 R30
    #[test]
    fn a_first_launch_holds_its_notes_for_the_default_and_another_engine_chosen_meanwhile_gets_none()
     {
        let _one = crate::local_engine::tests::one();
        let (host, ids, root) = app(
            "held-default",
            "http://127.0.0.1:9",
            &[
                ("Call · 11-25 10:01", "2026-11-25 10:01", 1),
                ("Call · 11-25 11:00", "2026-11-25 11:00", 1),
            ],
        );
        let state = host.notes_state();
        *state.settings.lock().unwrap() = delia_store::settings::Settings {
            summary_default_pending: true,
            ..delia_store::settings::Settings::default()
        };
        host.set_local_file(false);
        ready(&host, &ids[0]);
        assert_eq!(
            held(),
            [ids[0].clone()],
            "no engine yet, but the default is on this PC"
        );
        host.set_local_file(true);
        host.set_recording(true);
        assert!(crate::summary::choose_by_default(&host));
        release(&host);
        assert_eq!(waiting(), [ids[0].clone()]);
        *super::QUEUE.lock().unwrap() = Queue::default();
        // Another engine chosen while the file downloads: the notes held for it get nothing, even once it is chosen
        // again.
        host.set_local_file(false);
        ready(&host, &ids[1]);
        assert_eq!(held(), [ids[1].clone()]);
        crate::summary::choose_engine(&host, Some("anthropic".into())).unwrap();
        assert_eq!(held(), Vec::<String>::new());
        crate::summary::choose_engine(&host, Some("delia".into())).unwrap();
        host.set_local_file(true);
        release(&host);
        assert_eq!(waiting(), Vec::<String>::new());
        // A note held while the engine on this PC writes next, released once another one is the engine: nothing.
        host.set_local_file(false);
        ready(&host, &ids[1]);
        state.settings.lock().unwrap().summary_engine = Some("anthropic".into());
        host.set_local_file(true);
        release(&host);
        assert_eq!(waiting(), Vec::<String>::new());
        assert_eq!(held(), Vec::<String>::new());
        // The file is looked at once, under the lock its release takes: there at that look, the note is not held,
        // where no release would ever come for it, and waits for its run at once.
        state.settings.lock().unwrap().summary_engine = Some("delia".into());
        host.set_local_file(false);
        host.local_file_from_read(1);
        ready(&host, &ids[1]);
        assert_eq!(held(), Vec::<String>::new());
        assert_eq!(waiting(), [ids[1].clone()]);
        *super::QUEUE.lock().unwrap() = Queue::default();
        host.local_file_from_read(usize::MAX);
        // No engine and no default: nothing waits for the file, as nothing would write the note.
        state.settings.lock().unwrap().summary_engine = None;
        state.settings.lock().unwrap().summary_default_pending = false;
        host.set_local_file(false);
        ready(&host, &ids[1]);
        assert_eq!(held(), Vec::<String>::new());
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24 R30
    #[test]
    fn notes_released_for_the_file_get_nothing_from_an_engine_chosen_before_their_run_starts() {
        let _one = crate::local_engine::tests::one();
        let (host, ids, root) = app(
            "released",
            "http://127.0.0.1:9",
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        host.notes_state().settings.lock().unwrap().summary_engine = Some("delia".into());
        host.set_local_file(false);
        ready(&host, &ids[0]);
        // The file lands while a recording runs: the note waits for its run, released.
        host.set_local_file(true);
        host.set_recording(true);
        release(&host);
        assert_eq!(waiting(), [ids[0].clone()]);
        // Another engine is chosen before its run starts: it gets nothing, and nothing fails or pauses.
        crate::summary::choose_engine(&host, Some("anthropic".into())).unwrap();
        host.set_recording(false);
        turned(&host, false, false);
        settled();
        assert_eq!(waiting(), Vec::<String>::new());
        assert_eq!(crate::summary_run::failure(&ids[0]), None);
        assert_eq!(paused(), None);
        assert_eq!(saved(&host, &ids[0]), None);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24 R30
    #[test]
    fn a_released_note_a_recording_stopped_still_runs_only_on_this_pc() {
        let _one = crate::local_engine::tests::one();
        crate::local_engine::tests::use_the_fake();
        let (host, ids, root) = app(
            "released-recording",
            "http://127.0.0.1:9",
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        host.notes_state().settings.lock().unwrap().summary_engine = Some("delia".into());
        turned(&host, false, false);
        host.set_local_file(false);
        ready(&host, &ids[0]);
        host.set_local_file(true);
        release(&host);
        crate::local_engine::tests::wait_until_sending();
        host.set_recording(true);
        turned(&host, true, true);
        settled();
        assert_eq!(
            waiting(),
            [ids[0].clone()],
            "it waits again, stopped by the recording"
        );
        // Another engine is chosen during the recording: once it stops, the note gets nothing from it.
        crate::summary::choose_engine(&host, Some("anthropic".into())).unwrap();
        host.set_recording(false);
        turned(&host, false, false);
        settled();
        assert_eq!(waiting(), Vec::<String>::new());
        assert_eq!(crate::summary_run::failure(&ids[0]), None);
        assert_eq!(paused(), None);
        assert_eq!(saved(&host, &ids[0]), None);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24 R30
    #[test]
    fn notes_released_during_a_recording_get_nothing_after_a_switch_away_and_back() {
        let _one = crate::local_engine::tests::one();
        let (host, ids, root) = app(
            "released-switched",
            "http://127.0.0.1:9",
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        host.notes_state().settings.lock().unwrap().summary_engine = Some("delia".into());
        host.set_local_file(false);
        ready(&host, &ids[0]);
        host.set_local_file(true);
        host.set_recording(true);
        release(&host);
        assert_eq!(waiting(), [ids[0].clone()]);
        // Another engine, then On this PC again, while the recording runs: the released note is gone.
        crate::summary::choose_engine(&host, Some("anthropic".into())).unwrap();
        crate::summary::choose_engine(&host, Some("delia".into())).unwrap();
        assert_eq!(waiting(), Vec::<String>::new());
        assert!(super::QUEUE.lock().unwrap().bound.is_empty());
        *super::QUEUE.lock().unwrap() = Queue::default();
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24 R30
    #[test]
    fn a_first_launch_holds_a_note_until_the_default_is_chosen_even_once_the_file_is_there() {
        let _one = crate::local_engine::tests::one();
        let (host, ids, root) = app(
            "held-until-chosen",
            "http://127.0.0.1:9",
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        *host.notes_state().settings.lock().unwrap() = delia_store::settings::Settings {
            summary_default_pending: true,
            ..delia_store::settings::Settings::default()
        };
        // The file landed, and the default is not chosen yet: the note waits for it instead of finding no engine.
        host.set_local_file(true);
        host.set_recording(true);
        ready(&host, &ids[0]);
        assert_eq!(held(), [ids[0].clone()]);
        assert_eq!(waiting(), Vec::<String>::new());
        assert!(crate::summary::choose_by_default(&host));
        release(&host);
        assert_eq!(waiting(), [ids[0].clone()]);
        *super::QUEUE.lock().unwrap() = Queue::default();
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24 R30
    #[test]
    fn another_engine_drops_the_released_notes_waiting_and_keeps_the_running_one_on_this_pc() {
        let mut queue = Queue::default();
        let here = Destination::on_this_pc();
        for id in ["a", "b"] {
            queue.bound.insert(id.into(), here.clone());
        }
        queue.waiting.push_back("b".into());
        queue.running = Some("a".into());
        queue.drop_others(None);
        assert!(queue.waiting.is_empty(), "the waiting one is gone");
        // The running one, too far on for a Cancel, stays bound to this PC: a retry after it, as when the note changed
        // during it, never goes to the engine chosen meanwhile.
        assert!(queue.bound.get("a") == Some(&here));
        assert!(queue.again("a", 2));
        queue.ended("a");
        assert!(
            queue.bound.get("a") == Some(&here),
            "it waits again, still bound"
        );
        assert_eq!(queue.next(false).as_deref(), Some("a"));
        assert!(queue.bound.get("a") == Some(&here));
    }

    // spec: summary R24 R25
    #[test]
    fn a_note_waiting_for_one_engine_never_goes_to_another_chosen_since() {
        let _serial = serial();
        let (first, second) = (fake("Release planning"), fake("Release planning"));
        let long = [
            ("Call · 11-25 10:01", "2026-11-25 10:01", 1),
            ("Call · 11-25 11:00", "2026-11-25 11:00", 1),
        ];
        let (host, ids, root) = app("bound", &first.url, &long);
        // Both saved ready during a call: one waits from the start, one waits again as the call stops its run.
        *first.hold.lock().unwrap() = Some("summary");
        ready(&host, &ids[0]);
        first.next();
        host.set_recording(true);
        turned(&host, true, true);
        ready(&host, &ids[1]);
        *first.hold.lock().unwrap() = None;
        first.release.send(()).unwrap();
        settled();
        assert_eq!(waiting(), ids);
        // The same engine at another host, chosen and consented to for the calls that come after it.
        let elsewhere = second.url.replace("127.0.0.1", "localhost");
        // As `edit_engine` saves it, but for the key of the engine's old host, which it removes from the real store.
        {
            let state = host.notes_state();
            let mut settings = state.settings.lock().unwrap();
            let (changed, _) =
                crate::summary::edited(&settings, "custom", &elsewhere, "model").unwrap();
            *settings = crate::summary::consented(changed, "custom");
        }
        super::resume(&host);
        for id in &ids {
            let settings = host.notes_state().settings.lock().unwrap().clone();
            assert_eq!(super::wait_of(id, &settings), None, "nothing is coming");
        }
        host.set_recording(false);
        turned(&host, false, false);
        idle();
        assert_eq!(second.sent.try_iter().count(), 0, "nothing goes to it");
        assert_eq!(first.sent.try_iter().count(), 0);
        for id in &ids {
            assert_eq!(saved(&host, id), None);
            assert_eq!(crate::summary_run::failure(id), None);
        }
        // A note saved ready after the choice goes to it.
        ready(&host, &ids[1]);
        idle();
        assert!(second.sent.try_iter().count() > 0);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24 R30
    #[test]
    fn notes_held_for_a_default_that_could_not_be_saved_wait_until_on_this_pc_is_chosen() {
        let _one = crate::local_engine::tests::one();
        let (host, ids, root) = app(
            "held-unsaved",
            "http://127.0.0.1:9",
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        let state = host.notes_state();
        *state.settings.lock().unwrap() = delia_store::settings::Settings {
            summary_default_pending: true,
            ..delia_store::settings::Settings::default()
        };
        host.set_local_file(false);
        ready(&host, &ids[0]);
        assert_eq!(held(), [ids[0].clone()]);
        // The file lands, and the default cannot be saved: the note keeps waiting.
        host.set_local_file(true);
        host.set_recording(true);
        state.settings.lock().unwrap().unreadable = true;
        assert!(!crate::summary::choose_by_default(&host));
        release(&host);
        assert_eq!(held(), [ids[0].clone()]);
        assert_eq!(waiting(), Vec::<String>::new());
        // On this PC chosen once the settings can be saved: it runs.
        state.settings.lock().unwrap().unreadable = false;
        crate::summary::choose_engine(&host, Some("delia".into())).unwrap();
        assert_eq!(held(), Vec::<String>::new());
        assert_eq!(waiting(), [ids[0].clone()]);
        *super::QUEUE.lock().unwrap() = Queue::default();
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24. A cancelled automatic run is owed nothing more, unless its note waits again.
    #[test]
    fn a_cancelled_automatic_run_is_owed_nothing_more_unless_it_waits_again() {
        let _turn = serial();
        let (host, ids, root) = app(
            "cancel-owed",
            "http://127.0.0.1:9",
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        let state = host.notes_state();
        let owed = || state.settings.lock().unwrap().summary_auto_waiting.clone();
        state.settings.lock().unwrap().summary_auto_waiting = vec![ids[0].clone()];
        super::QUEUE
            .lock()
            .unwrap()
            .waiting
            .push_back(ids[0].clone());
        let turn = super::turn_of(&ids[0]);
        super::cancelled(&host, &ids[0], turn);
        assert_eq!(owed(), [ids[0].clone()], "it waits again");
        *super::QUEUE.lock().unwrap() = Queue::default();
        super::HELD.lock().unwrap().push(ids[0].clone());
        super::cancelled(&host, &ids[0], turn);
        assert_eq!(owed(), [ids[0].clone()], "it waits for the file");
        super::HELD.lock().unwrap().clear();
        super::QUEUE.lock().unwrap().ready(&ids[0]);
        super::QUEUE.lock().unwrap().waiting.clear();
        super::cancelled(&host, &ids[0], turn);
        assert_eq!(
            owed(),
            [ids[0].clone()],
            "saved ready again since the Cancel"
        );
        let turn = super::turn_of(&ids[0]);
        super::cancelled(&host, &ids[0], turn);
        assert!(owed().is_empty());
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24 R30. A note the engine on this PC owes a summary is kept in the settings, so the next launch
    // queues it again, only while that engine still writes; once another is chosen it gets nothing.
    #[test]
    fn a_note_a_quit_left_owed_by_this_pc_waits_again_at_the_next_launch() {
        let _one = crate::local_engine::tests::one();
        let (host, ids, root) = app(
            "owed",
            "http://127.0.0.1:9",
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        let state = host.notes_state();
        *state.settings.lock().unwrap() = delia_store::settings::Settings {
            summary_default_pending: true,
            ..delia_store::settings::Settings::default()
        };
        host.set_local_file(false);
        ready(&host, &ids[0]);
        assert_eq!(held(), [ids[0].clone()]);
        let owed = || state.settings.lock().unwrap().summary_auto_waiting.clone();
        assert_eq!(owed(), [ids[0].clone()]);
        // A new launch: memory holds nothing, the settings keep the note.
        super::HELD.lock().unwrap().clear();
        super::resume_owed(&host);
        assert_eq!(held(), [ids[0].clone()]);
        // With the file in place and a call on, it waits bound to this PC, so another engine drops it.
        super::HELD.lock().unwrap().clear();
        host.set_local_file(true);
        host.set_recording(true);
        crate::summary::choose_engine(&host, Some("delia".into())).unwrap();
        super::resume_owed(&host);
        assert_eq!(waiting(), [ids[0].clone()]);
        assert_eq!(
            super::QUEUE.lock().unwrap().bound.get(&ids[0]),
            Some(&Destination::on_this_pc())
        );
        // Another engine chosen: the note gets nothing, and the next launch queues nothing.
        crate::summary::choose_engine(&host, Some("custom".into())).unwrap();
        assert!(owed().is_empty());
        assert!(waiting().is_empty(), "dropped from the queue too");
        super::HELD.lock().unwrap().clear();
        super::resume_owed(&host);
        assert!(held().is_empty() && waiting().is_empty());
        *super::QUEUE.lock().unwrap() = Queue::default();
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R24 R30
    #[test]
    fn a_first_launchs_held_note_runs_to_its_summary_once_the_default_is_chosen_with_no_recording()
    {
        let _one = crate::local_engine::tests::one();
        crate::local_engine::tests::use_the_fake();
        let (host, ids, root) = app(
            "held-runs",
            "http://127.0.0.1:9",
            &[("Call · 11-25 10:01", "2026-11-25 10:01", 1)],
        );
        *host.notes_state().settings.lock().unwrap() = delia_store::settings::Settings {
            summary_default_pending: true,
            ..delia_store::settings::Settings::default()
        };
        turned(&host, false, false);
        host.set_local_file(false);
        ready(&host, &ids[0]);
        assert_eq!(held(), [ids[0].clone()]);
        // The file lands and the default is chosen: the note's run starts and is not stopped by that same choice.
        host.set_local_file(true);
        assert!(crate::summary::choose_by_default(&host));
        release(&host);
        idle();
        assert_eq!(crate::summary_run::failure(&ids[0]), None);
        assert_eq!(
            saved(&host, &ids[0]).map(|(text, _)| text),
            Some("Notes from this PC.".to_string())
        );
        crate::local_engine::kill();
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }
}
