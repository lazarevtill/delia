// Spec: docs/specs/detection.md
//! Meeting detection's rules (R1 to R5): which meeting apps hold the microphone, their episodes, when one is offered
//! or starts a recording, and when a recording it started stops. The caller gives the time; the detector says what to
//! do now and when it next may have something to do, so nothing runs between.

use std::collections::BTreeMap;

/// A meeting app of `shared/config/detection.json`: the name the prompt and the note show, the executable names of
/// its processes on Windows, and whether it is a browser, which is only ever offered (R4).
#[derive(Clone, Debug, PartialEq)]
pub struct MeetingApp {
    pub name: String,
    pub windows: Vec<String>,
    pub browser: bool,
}

/// The timings and the apps, in the file's order.
#[derive(Clone, Debug, PartialEq)]
pub struct Rules {
    pub sustain_ms: u64,
    pub grace_ms: u64,
    /// R5: how long after its app let go of the microphone a recording that stops with its call still keeps.
    pub margin_ms: u64,
    /// R5: the least of a recording a cut keeps; a cut that would keep less keeps it whole.
    pub floor_ms: u64,
    /// R5: how long an app's episode must overlap a recording detection did not start before the recording is its call's.
    pub call_min_ms: u64,
    /// R2: how long both tracks of the recording running must have given no live line before the episode whose end
    /// stops it ends.
    pub quiet_ms: u64,
    pub apps: Vec<MeetingApp>,
}

/// R1: the apps holding the microphone, each once and in the rules' order, from the executable names, without
/// `.exe`, of the processes with an active capture session; a name is compared without regard to case.
pub fn holding<'a>(rules: &'a Rules, processes: &[String]) -> Vec<&'a str> {
    rules
        .apps
        .iter()
        .filter(|app| {
            processes.iter().any(|process| {
                app.windows
                    .iter()
                    .any(|name| name.eq_ignore_ascii_case(process))
            })
        })
        .map(|app| app.name.as_str())
        .collect()
}

/// What the detector asks for now.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Action {
    /// R4: the prompt for this app's episode.
    Prompt(String),
    /// R4: a recording for this app's episode, with no question.
    Start(String),
    /// R5: the recording of this note ends with its app's episode, whose call ended at `left`: the app's let-go, or the
    /// end of the computer's sound's last live line after it; `inferred` when no one started it this way, so it stops
    /// only while the user never paused it.
    Stop {
        note: String,
        left: u64,
        inferred: bool,
    },
}

/// The recording running, as the recorder last reported it.
#[derive(Clone, Copy, Debug)]
pub struct Running<'a> {
    pub note: &'a str,
    pub paused: bool,
    /// The user paused it at some moment, and so may have resumed it (recording R36).
    pub paused_once: bool,
    /// How many live lines the computer's sound gave it so far (recording R34).
    pub others_lines: u64,
    /// R2, R5: when its newest live line of either track ended, and its newest of the computer's sound, in ms on the
    /// detector's clock.
    pub heard: Option<u64>,
    pub others_heard: Option<u64>,
}

/// An app's episode (R2): when it started, when the app let go of the microphone if it does not hold it now, whether
/// it was offered (R3), and the recording it overlapped (R5).
#[derive(Clone, Debug)]
struct Episode {
    since: u64,
    left: Option<u64>,
    offered: bool,
    call: Option<Call>,
}

impl Episode {
    /// R5: whether a call corroborates the recording of `note`: this episode overlapped it for `call_min_ms`, up to its
    /// app's let-go or `now`, while the computer's sound gave the recording a live line.
    fn corroborates(&self, note: &str, now: u64, rules: &Rules) -> bool {
        self.call.as_ref().is_some_and(|call| {
            call.note == note
                && self.left.unwrap_or(now).saturating_sub(call.from) >= rules.call_min_ms
                && call.lines_held > call.lines_from
        })
    }
}

/// R5: the recording an episode overlapped: its note, the first moment a step saw both, and the computer's sound's
/// live lines of the recording then and when the app last held the microphone.
#[derive(Clone, Debug)]
struct Call {
    note: String,
    from: u64,
    lines_from: u64,
    lines_held: u64,
}

/// The recording detection started: its app, its note, and whether a step saw it run, as the recorder may report
/// it after the start that gave it.
#[derive(Clone, Debug)]
struct Owner {
    app: String,
    note: String,
    seen: bool,
}

/// The episodes open now, the recording detection started, a stop under way, and the recording running at the last
/// step with the moment it will have given no live line for `quiet_ms` (R2).
#[derive(Default)]
pub struct Detector {
    episodes: BTreeMap<String, Episode>,
    owner: Option<Owner>,
    stopping: Option<Stopping>,
    quiet: Option<(String, u64)>,
}

/// R3, R5: a stop asked for and not yet reported done: its recording's note, and whether it was inferred, as a Pause
/// refuses an inferred stop once made and an owned one only while it lasts.
#[derive(Clone, Debug)]
struct Stopping {
    note: String,
    inferred: bool,
}

impl Detector {
    /// The detector at `now` in ms: the apps holding the microphone, the recording running, and whether
    /// `recordMeetings` is on.
    pub fn step(
        &mut self,
        rules: &Rules,
        now: u64,
        holding: &[&str],
        recording: Option<Running<'_>>,
        automatic: bool,
    ) -> Option<Action> {
        // R2: let go for `grace_ms`, and the recording quiet for `quiet_ms`, the episode is over, also when the moment
        // passed unseen and the app holds the microphone again now, which is then a new episode.
        self.quiet = recording
            .and_then(|running| Some((running.note.to_string(), running.heard? + rules.quiet_ms)));
        let (ended, open): (BTreeMap<String, Episode>, _) = std::mem::take(&mut self.episodes)
            .into_iter()
            .partition(|(app, episode)| {
                self.end(rules, app, episode).is_some_and(|end| now >= end)
            });
        self.episodes = open;
        for &app in holding {
            self.episodes
                .entry(app.to_string())
                .or_insert(Episode {
                    since: now,
                    left: None,
                    offered: false,
                    call: None,
                })
                .left = None;
        }
        // R5: what each episode saw of the recording running, the live lines until its app lets go included.
        if let Some(running) = recording {
            for episode in self.episodes.values_mut() {
                let call = match &mut episode.call {
                    Some(call) if call.note == running.note => call,
                    other => other.insert(Call {
                        note: running.note.to_string(),
                        from: now,
                        lines_from: running.others_lines,
                        lines_held: running.others_lines,
                    }),
                };
                if episode.left.is_none() {
                    call.lines_held = running.others_lines;
                }
            }
        }
        for (app, episode) in &mut self.episodes {
            if episode.left.is_none() && !holding.contains(&app.as_str()) {
                episode.left = Some(now);
            }
        }
        // R3, R5: a stop under way lasts until the recorder reports its recording ended; one a Pause overtook is over.
        if let Some(stopping) = &self.stopping {
            let under_way = recording.is_some_and(|running| {
                running.note == stopping.note
                    && !running.paused
                    && !(stopping.inferred && running.paused_once)
            });
            if !under_way {
                self.stopping = None;
            }
        }
        if self.stopping.is_some() {
            return None;
        }
        let stop = self.stop(rules, now, holding, recording, &ended);
        if let Some(Action::Stop { note, inferred, .. }) = &stop {
            self.stopping = Some(Stopping {
                note: note.clone(),
                inferred: *inferred,
            });
        }
        // R3: an episode that sees a recording counts as offered, but for one that starts while a stop at a call's end
        // is under way, as the next call's after the last one ended.
        if recording.is_some() && stop.is_none() {
            for episode in self.episodes.values_mut() {
                episode.offered = true;
            }
        }
        if stop.is_some() || recording.is_some() {
            return stop;
        }
        let due = |episode: &Episode| {
            episode.left.is_none() && !episode.offered && now >= episode.since + rules.sustain_ms
        };
        let first = rules
            .apps
            .iter()
            .find(|app| self.episodes.get(&app.name).is_some_and(due))?;
        // The others due now are covered by this offer.
        for episode in self.episodes.values_mut() {
            if due(episode) {
                episode.offered = true;
            }
        }
        Some(if automatic && !first.browser {
            Action::Start(first.name.clone())
        } else {
            Action::Prompt(first.name.clone())
        })
    }

    /// R5: the stop of the recording running, at the end of its app's episode, only while no other listed app holds
    /// the microphone, as a call may go on in it. The owned recording stops unless paused; it is no one's once it ended,
    /// another runs, or its app's episode ended while another app held the microphone. A recording no one owns, which
    /// the user never paused, is the call's of the first app in the file's order whose episode overlapped it for
    /// `call_min_ms` while the computer's sound gave it a live line: its stop is inferred.
    fn stop(
        &mut self,
        rules: &Rules,
        now: u64,
        holding: &[&str],
        recording: Option<Running<'_>>,
        ended: &BTreeMap<String, Episode>,
    ) -> Option<Action> {
        let free = |app: &str| holding.iter().all(|&held| held == app);
        if let Some(owner) = &mut self.owner {
            match recording {
                Some(running) if running.note == owner.note => {
                    owner.seen = true;
                    if let Some(left) = ended.get(&owner.app).and_then(|episode| episode.left) {
                        let owner = self.owner.take()?;
                        if !running.paused && free(&owner.app) {
                            return Some(Action::Stop {
                                note: owner.note,
                                left: call_end(left, running),
                                inferred: false,
                            });
                        }
                    }
                }
                None if !owner.seen => {}
                _ => self.owner = None,
            }
        }
        let running = recording?;
        if self.owner.is_some() || running.paused || running.paused_once {
            return None;
        }
        let corroborated = |episode: &Episode| episode.corroborates(running.note, now, rules);
        // The call's app and its let-go when its episode ended now, `None` while it is open.
        let (app, left) = rules.apps.iter().find_map(|app| {
            match (ended.get(&app.name), self.episodes.get(&app.name)) {
                (Some(episode), _) if corroborated(episode) => Some((&app.name, episode.left)),
                (_, Some(episode)) if corroborated(episode) => Some((&app.name, None)),
                _ => None,
            }
        })?;
        let left = left?;
        free(app).then(|| Action::Stop {
            note: running.note.to_string(),
            left: call_end(left, running),
            inferred: true,
        })
    }

    /// R2: when `app`'s episode ends, `None` while its app holds the microphone: `grace_ms` after the let-go, and, for
    /// the episode whose end would stop the recording running (R5), not before the recording gave no live line for
    /// `quiet_ms`, so a muted call whose sound goes on is not over.
    fn end(&self, rules: &Rules, app: &str, episode: &Episode) -> Option<u64> {
        let left = episode.left?;
        let stops = |note: &str| match &self.owner {
            Some(owner) => owner.app == app && owner.note == note,
            None => episode.corroborates(note, left, rules),
        };
        Some(match &self.quiet {
            Some((note, quiet)) if stops(note) => (left + rules.grace_ms).max(*quiet),
            _ => left + rules.grace_ms,
        })
    }

    /// R5: the recording of `note` belongs to `app`, as the prompt's Record or the automatic start gave it.
    pub fn own(&mut self, app: &str, note: &str) {
        self.owner = Some(Owner {
            app: app.to_string(),
            note: note.to_string(),
            seen: false,
        });
    }

    /// R5: the stop of `note` was refused, as by a Pause that came first: it is no longer under way, also when a Resume
    /// came before the next step could see the Pause.
    pub fn refused(&mut self, note: &str) {
        if self
            .stopping
            .as_ref()
            .is_some_and(|stopping| stopping.note == note)
        {
            self.stopping = None;
        }
    }

    /// R7: the next moment at which a step may act with nothing else changed: an episode's offer, or its end. `None`
    /// while no episode waits for either. While a stop is under way an offer waits for the recorder's report instead.
    pub fn next(&self, rules: &Rules) -> Option<u64> {
        self.episodes
            .iter()
            .filter_map(|(app, episode)| match self.end(rules, app, episode) {
                Some(end) => Some(end),
                None if !episode.offered && self.stopping.is_none() => {
                    Some(episode.since + rules.sustain_ms)
                }
                None => None,
            })
            .min()
    }
}

/// R5: a call's end: its app's let-go, or the end of the computer's sound's last live line after it, so a muted call's
/// last words stay; the microphone's lines alone, as the room's after the call, move it not.
fn call_end(left: u64, running: Running<'_>) -> u64 {
    left.max(running.others_heard.unwrap_or(0))
}

/// R5: where a stop at a call's end cuts its recording, in ms from the recording's origin: `left` the call's end,
/// negative when it was before the recording began, and `now` the stop. `None` keeps the recording whole: a call's end
/// before it, a cut that would keep less than `floor_ms` of it, or one not before the stop.
pub fn cut_at(left: i64, now: u64, rules: &Rules) -> Option<u64> {
    let at = u64::try_from(left).ok()? + rules.margin_ms;
    (at >= rules.floor_ms && at < now).then_some(at)
}
