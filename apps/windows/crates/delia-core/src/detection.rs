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
    /// R2, R5: how long the computer's sound must also have been quiet before a let-go ends an episode that overlapped a
    /// recording with live lines of it, so a muted call is not ended; 0 ends it at its grace as before.
    pub call_end_quiet_ms: u64,
    pub apps: Vec<MeetingApp>,
}

/// R1: whether a listed executable name is a process's, without regard to case, in any script.
pub fn same_name(listed: &str, process: &str) -> bool {
    listed
        .chars()
        .flat_map(char::to_lowercase)
        .eq(process.chars().flat_map(char::to_lowercase))
}

/// R1: the apps holding the microphone, each once and in the rules' order, from the executable names, without
/// `.exe`, of the processes with an active capture session; a name is compared without regard to case, in any script.
pub fn holding<'a>(rules: &'a Rules, processes: &[String]) -> Vec<&'a str> {
    rules
        .apps
        .iter()
        .filter(|app| {
            processes
                .iter()
                .any(|process| app.windows.iter().any(|name| same_name(name, process)))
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
    /// R5: the recording of this note ends with its app's episode, which let go of the microphone at `left`; `inferred`
    /// when no one started it this way, so it stops only while the user never paused it. `next` names the app whose
    /// call began during the recording and goes on, which a new note records at once (R5's continuation).
    Stop {
        note: String,
        left: u64,
        inferred: bool,
        next: Option<String>,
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
    /// R2, R5: the computer's sound's quiet as the live transcript vouches for it, or `None` while it cannot.
    pub others_quiet: Option<OthersQuiet>,
}

/// R2, R5: in the detector's ms, where the computer's sound's quiet began, at the end of its newest speech or of the
/// latest moment the live transcript could not vouch for it, and how far the live transcript examined the recording.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct OthersQuiet {
    pub since: u64,
    pub examined: u64,
}

/// R2, R5: whether the episode of `app`, which let go at `left`, waits past its grace for the computer's sound to be
/// quiet, while the recording it overlapped has live lines of that sound: always once `app` holds the microphone again,
/// as the call went on; never while another listed app holds it; else until that sound was quiet for
/// `call_end_quiet_ms` after the later of the let-go and its newest speech, as the live transcript vouches for it.
fn waits_for_quiet(
    rules: &Rules,
    app: &str,
    left: u64,
    holding: &[&str],
    recording: Option<Running<'_>>,
) -> bool {
    let Some(running) = recording else {
        return false;
    };
    if rules.call_end_quiet_ms == 0 || running.others_lines == 0 {
        return false;
    }
    if holding.contains(&app) {
        return true;
    }
    if !holding.is_empty() {
        return false;
    }
    running.others_quiet.is_none_or(|quiet| {
        quiet.examined.saturating_sub(quiet.since.max(left)) < rules.call_end_quiet_ms
    })
}

/// R5: where a stop at a call's end cuts from: the app's let-go, or, once the episode waited for the computer's sound to
/// be quiet, the later of it and that sound's newest speech.
fn cut_from(rules: &Rules, left: u64, recording: Running<'_>) -> u64 {
    match recording.others_quiet {
        Some(quiet) if rules.call_end_quiet_ms > 0 && recording.others_lines > 0 => {
            left.max(quiet.since)
        }
        _ => left,
    }
}

/// An app's episode (R2): when it started, when the app let go of the microphone if it does not hold it now, whether
/// it was offered (R3), the recording it overlapped (R5), whether it held the microphone for `sustain_ms`, which
/// makes it a call (recording R45), and whether, past its grace, it waits for the computer's sound to be quiet.
#[derive(Clone, Debug)]
struct Episode {
    since: u64,
    left: Option<u64>,
    offered: bool,
    call: Option<Call>,
    sustained: bool,
    waiting: bool,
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

/// The episodes open now, the recording detection started, and a stop under way.
#[derive(Default)]
pub struct Detector {
    episodes: BTreeMap<String, Episode>,
    owner: Option<Owner>,
    stopping: Option<Stopping>,
}

/// R3, R5: a stop asked for and not yet reported done: its recording's note, and whether it was inferred, as a Pause
/// refuses an inferred stop once made and an owned one only while it lasts; and the episode it ended and the
/// recording's owner then, given back when the computer's sound refuses the stop (R2).
#[derive(Clone, Debug)]
struct Stopping {
    note: String,
    inferred: bool,
    ended: Option<(String, Episode)>,
    owner: Option<Owner>,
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
        // R2: let go for `grace_ms`, the episode is over, also when the moment passed unseen and the app holds the
        // microphone again now, which is then a new episode; but one that overlapped a recording with live lines of
        // the computer's sound waits, while no listed app holds the microphone, until that sound was quiet too, so
        // a muted call goes on, and its app holding the microphone again is the same episode.
        for (app, episode) in &mut self.episodes {
            episode.waiting = episode.left.is_some_and(|left| {
                now >= left + rules.grace_ms
                    && episode.call.as_ref().is_some_and(|call| {
                        recording.is_some_and(|running| running.note == call.note)
                    })
                    && waits_for_quiet(rules, app, left, holding, recording)
            });
        }
        let (ended, open): (BTreeMap<String, Episode>, _) = std::mem::take(&mut self.episodes)
            .into_iter()
            .partition(|(_, episode)| {
                !episode.waiting
                    && episode
                        .left
                        .is_some_and(|left| now >= left + rules.grace_ms)
            });
        self.episodes = open;
        for &app in holding {
            let episode = self.episodes.entry(app.to_string()).or_insert(Episode {
                since: now,
                left: None,
                offered: false,
                call: None,
                sustained: false,
                waiting: false,
            });
            episode.left = None;
            episode.waiting = false;
        }
        // Recording R45: held now, at its sustain moment or after it, as an offer waits for (R3).
        for (app, episode) in &mut self.episodes {
            if holding.contains(&app.as_str()) && now >= episode.since + rules.sustain_ms {
                episode.sustained = true;
            }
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
                    if let Some(episode) = ended.get(&owner.app)
                        && let Some(left) = episode.left
                    {
                        let since = episode.since;
                        let owner = self.owner.take()?;
                        if !running.paused {
                            let next =
                                next_call(rules, &self.episodes, holding, since, &owner.note);
                            if free(&owner.app) || next.is_some() {
                                self.stopping = Some(Stopping {
                                    note: owner.note.clone(),
                                    inferred: false,
                                    ended: Some((owner.app.clone(), episode.clone())),
                                    owner: Some(owner.clone()),
                                });
                                return Some(Action::Stop {
                                    note: owner.note,
                                    left: cut_from(rules, left, running),
                                    inferred: false,
                                    next,
                                });
                            }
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
        let corroborated = |episode: &Episode| {
            episode.call.as_ref().is_some_and(|call| {
                call.note == running.note
                    && episode.left.unwrap_or(now).saturating_sub(call.from) >= rules.call_min_ms
                    && call.lines_held > call.lines_from
            })
        };
        // The call's app, its let-go when its episode ended now, `None` while it is open, and its episode's start.
        let (app, left, since) = rules.apps.iter().find_map(|app| {
            match (ended.get(&app.name), self.episodes.get(&app.name)) {
                (Some(episode), _) if corroborated(episode) => {
                    Some((&app.name, episode.left, episode.since))
                }
                (_, Some(episode)) if corroborated(episode) => {
                    Some((&app.name, None, episode.since))
                }
                _ => None,
            }
        })?;
        let left = cut_from(rules, left?, running);
        let next = next_call(rules, &self.episodes, holding, since, running.note);
        if !free(app) && next.is_none() {
            return None;
        }
        self.stopping = Some(Stopping {
            note: running.note.to_string(),
            inferred: true,
            ended: ended.get(app).map(|episode| (app.clone(), episode.clone())),
            owner: None,
        });
        Some(Action::Stop {
            note: running.note.to_string(),
            left,
            inferred: true,
            next,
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

    /// R2, R5: the stop of `note` was refused as the computer's sound was no longer quiet when it took the recording: the
    /// call goes on, so the episode it ended is back, waiting for that quiet again, with the recording's owner then; its
    /// app holding the microphone since continues it.
    pub fn sounding(&mut self, note: &str) {
        let Some(stopping) = self.stopping.take_if(|stopping| stopping.note == note) else {
            return;
        };
        if let Some((app, episode)) = stopping.ended {
            let left = self
                .episodes
                .get(&app)
                .map_or(episode.left, |again| again.left);
            self.episodes.insert(
                app,
                Episode {
                    left,
                    waiting: left.is_some(),
                    ..episode
                },
            );
        }
        if self.owner.is_none() {
            self.owner = stopping.owner;
        }
    }

    /// R2, R3, recording R45: whether an app's episode that held the microphone for `sustain_ms` is open at the last
    /// step, which is a call: a shorter grab, as a device probe, is none; a let-go shorter than `grace_ms` keeps it.
    pub fn in_call(&self) -> bool {
        self.episodes.values().any(|episode| episode.sustained)
    }

    /// Recording R45: the moment an episode holding the microphone becomes a call, for the runner to wake at as it
    /// does at `next`, which waits for no such moment once the episode's offer counts as made; `None` while none waits.
    pub fn call_next(&self, rules: &Rules) -> Option<u64> {
        self.episodes
            .values()
            .filter(|episode| episode.left.is_none() && !episode.sustained)
            .map(|episode| episode.since + rules.sustain_ms)
            .min()
    }

    /// R2, R7: whether an episode past its grace waits for the computer's sound to be quiet, which the recorder's
    /// reports, not a moment of the detector's, tell.
    pub fn waiting_for_quiet(&self) -> bool {
        self.episodes.values().any(|episode| episode.waiting)
    }

    /// R5, R7: whether a step with `recording` may end an episode that waited for the computer's sound to be quiet, as
    /// that sound was quiet long enough or the recording ended, so the runner reads the microphone's apps afresh first.
    pub fn quiet_may_end(&self, rules: &Rules, recording: Option<Running<'_>>) -> bool {
        self.episodes.iter().any(|(app, episode)| {
            episode.waiting
                && episode
                    .left
                    .is_some_and(|left| !waits_for_quiet(rules, app, left, &[], recording))
        })
    }

    /// R7: the next moment at which a step may act with nothing else changed: an episode's offer, or its end. `None`
    /// while no episode waits for either. While a stop is under way an offer waits for the recorder's report instead,
    /// and an episode waiting for the computer's sound to be quiet waits for the recorder's reports too.
    pub fn next(&self, rules: &Rules) -> Option<u64> {
        self.episodes
            .values()
            .filter_map(|episode| match episode.left {
                Some(_) if episode.waiting => None,
                Some(left) => Some(left + rules.grace_ms),
                None if !episode.offered && self.stopping.is_none() => {
                    Some(episode.since + rules.sustain_ms)
                }
                None => None,
            })
            .min()
    }
}

/// R5's continuation: the first app in the file's order whose episode holds the microphone now, began after the call's
/// episode began at `after` and while the recording of `note` ran, as its first step with that recording was its own
/// first, so it is another call that started during the recording, and held it for `sustain_ms`.
fn next_call(
    rules: &Rules,
    episodes: &BTreeMap<String, Episode>,
    holding: &[&str],
    after: u64,
    note: &str,
) -> Option<String> {
    rules
        .apps
        .iter()
        .find(|app| {
            holding.contains(&app.name.as_str())
                && episodes.get(&app.name).is_some_and(|episode| {
                    episode.sustained
                        && episode.since > after
                        && episode
                            .call
                            .as_ref()
                            .is_some_and(|call| call.note == note && call.from <= episode.since)
                })
        })
        .map(|app| app.name.clone())
}

/// R5: where a stop at a call's end cuts its recording, in ms from the recording's origin: `left` the app's let-go,
/// negative when it was before the recording began, and `now` the stop. `None` keeps the recording whole: a let-go
/// before it, a cut that would keep less than `floor_ms` of it, or one not before the stop.
pub fn cut_at(left: i64, now: u64, rules: &Rules) -> Option<u64> {
    let at = u64::try_from(left).ok()? + rules.margin_ms;
    (at >= rules.floor_ms && at < now).then_some(at)
}

#[cfg(test)]
mod tests {
    use super::{MeetingApp, Rules, holding, same_name};

    // spec: detection R1
    #[test]
    fn a_name_in_another_script_matches_without_regard_to_case() {
        let rules = Rules {
            sustain_ms: 5_000,
            grace_ms: 20_000,
            margin_ms: 5_000,
            floor_ms: 30_000,
            call_min_ms: 120_000,
            call_end_quiet_ms: 60_000,
            apps: vec![MeetingApp {
                name: "MTS Link".into(),
                windows: vec!["мтс линк".into()],
                browser: false,
            }],
        };
        assert_eq!(holding(&rules, &["МТС Линк".into()]), ["MTS Link"]);
        assert!(holding(&rules, &["мтс".into()]).is_empty());
        // Calendar R2 finds the app's windows by the same comparison.
        assert!(same_name("мтс линк", "МТС Линк") && same_name("ms-teams", "MS-Teams"));
        assert!(!same_name("мтс линк", "мтс"));
    }
}
