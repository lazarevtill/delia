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
    /// R5: the recording of this note ends with its app's episode, cut back to `at`, the app's let-go plus `margin_ms`.
    Stop { note: String, at: u64 },
}

/// The recording running, as the recorder last reported it.
#[derive(Clone, Copy, Debug)]
pub struct Running<'a> {
    pub note: &'a str,
    pub paused: bool,
}

/// An app's episode (R2): when it started, when the app let go of the microphone if it does not hold it now, and
/// whether it was offered (R3).
#[derive(Clone, Copy, Debug)]
struct Episode {
    since: u64,
    left: Option<u64>,
    offered: bool,
}

/// The recording detection started: its app, its note, and whether a step saw it run, as the recorder may report
/// it after the start that gave it.
#[derive(Clone, Debug)]
struct Owner {
    app: String,
    note: String,
    seen: bool,
}

/// The episodes open now, and the recording detection started.
#[derive(Default)]
pub struct Detector {
    episodes: BTreeMap<String, Episode>,
    owner: Option<Owner>,
}

impl Detector {
    /// The detector at `now` in ms: the apps holding the microphone, the recording running (its note and whether it is
    /// paused), and whether `recordMeetings` is on.
    pub fn step(
        &mut self,
        rules: &Rules,
        now: u64,
        holding: &[&str],
        recording: Option<Running<'_>>,
        automatic: bool,
    ) -> Option<Action> {
        let recording = recording.map(|running| (running.note, running.paused));
        // R2: let go for `grace_ms`, the episode is over, also when the moment passed unseen and the app holds the
        // microphone again now, which is then a new episode.
        let (ended, open): (BTreeMap<String, Episode>, _) = std::mem::take(&mut self.episodes)
            .into_iter()
            .partition(|(_, episode)| {
                episode
                    .left
                    .is_some_and(|left| now >= left + rules.grace_ms)
            });
        self.episodes = open;
        for &app in holding {
            self.episodes
                .entry(app.to_string())
                .or_insert(Episode {
                    since: now,
                    left: None,
                    offered: false,
                })
                .left = None;
        }
        for (app, episode) in &mut self.episodes {
            if episode.left.is_none() && !holding.contains(&app.as_str()) {
                episode.left = Some(now);
            }
        }
        // R3: an episode that sees a recording counts as offered, also one that starts in the step that stops it.
        if recording.is_some() {
            for episode in self.episodes.values_mut() {
                episode.offered = true;
            }
        }
        // R5: the owned recording stops with its app's episode, unless paused, cut back to the app's let-go plus the
        // margin; one that ended, or another running, is no one's.
        if let Some(owner) = &mut self.owner {
            match recording {
                Some((running, paused)) if running == owner.note => {
                    owner.seen = true;
                    if let Some(left) = ended.get(&owner.app).and_then(|episode| episode.left) {
                        let note = owner.note.clone();
                        self.owner = None;
                        if !paused {
                            let at = (left + rules.margin_ms).min(now);
                            return Some(Action::Stop { note, at });
                        }
                    }
                }
                None if !owner.seen => {}
                _ => self.owner = None,
            }
        }
        if recording.is_some() {
            return None;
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

    /// R5: the recording of `note` belongs to `app`, as the prompt's Record or the automatic start gave it.
    pub fn own(&mut self, app: &str, note: &str) {
        self.owner = Some(Owner {
            app: app.to_string(),
            note: note.to_string(),
            seen: false,
        });
    }

    /// R7: the next moment at which a step may act with nothing else changed: an episode's offer, or its end. `None`
    /// while no episode waits for either.
    pub fn next(&self, rules: &Rules) -> Option<u64> {
        self.episodes
            .values()
            .filter_map(|episode| match episode.left {
                Some(left) => Some(left + rules.grace_ms),
                None if !episode.offered => Some(episode.since + rules.sustain_ms),
                None => None,
            })
            .min()
    }
}
