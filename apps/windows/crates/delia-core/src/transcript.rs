// Spec: docs/specs/speech.md
// Spec: docs/specs/recording.md
// Ported from Coucou windows/src-tauri/src/notes/builder.rs (77cca6f). MIT License, Copyright (c) 2026 Louis Raillé.
//! The words of a transcript with their times (speech R5), and the transcript built from the two sources: lines by
//! speaker and pause (R18), each word given to the voice that said it (R19), microphone echo dropped (R20), all in
//! time order with the speakers named as they first speak (R21).

use crate::note::{Line, Speaker};
use crate::text::normalized_words;
use std::collections::HashMap;

/// A word on the recording's timeline, in seconds.
#[derive(Clone, Debug, PartialEq)]
pub struct TimedWord {
    pub text: String,
    pub start: f64,
    pub end: f64,
}

/// A stretch of audio where one voice speaks, from the diarizer, in seconds, with its voice print when it has one
/// ([Voice prints](../../docs/specs/voice-prints.md) R1).
#[derive(Clone, Debug, PartialEq)]
pub struct Turn {
    pub speaker: String,
    pub start: f64,
    pub end: f64,
    pub print: Option<Vec<f32>>,
}

/// The transcript settings of `shared/config/speech.json`, described in [Recording and transcription]
/// (../../docs/specs/recording.md).
#[derive(Clone, Debug, PartialEq)]
pub struct BuildParams {
    pub pause_s: f64,
    pub max_line_s: f64,
    pub assign_within_s: f64,
    pub echo_margin_s: f64,
    pub echo_margin_one_word_s: f64,
    pub echo_share: f64,
}

/// The whole transcript: the speakers, their lines in time order (R21), and which diarizer voice became which
/// speaker id.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Transcript {
    pub speakers: Vec<Speaker>,
    pub lines: Vec<Line>,
    /// (diarizer voice label, speaker id), in the order the voices first speak.
    pub voices: Vec<(String, String)>,
}

/// The user's speaker id.
const ME: &str = "me";
/// The label for words of the computer's sound that no turn claims (R19).
const OTHERS: &str = "others";

/// Seconds on the recording's timeline as integer ms (R18 to R21).
fn ms(seconds: f64) -> u64 {
    (seconds * 1000.0).round() as u64
}

/// A line under construction, still in seconds.
#[derive(Clone, Debug, PartialEq)]
struct Draft {
    speaker: String,
    start: f64,
    end: f64,
    text: String,
}

/// How far `t` is from the turn: 0 inside it.
pub(crate) fn distance(t: f64, turn: &Turn) -> f64 {
    if t < turn.start {
        turn.start - t
    } else if t > turn.end {
        t - turn.end
    } else {
        0.0
    }
}

/// R19: each word of the computer's sound goes to the voice whose turn contains its midpoint, else to the nearest
/// turn within `within` seconds, else to the one voice `others`.
fn assign(words: &[TimedWord], turns: &[Turn], within: f64) -> Vec<(String, TimedWord)> {
    words
        .iter()
        .map(|w| {
            let mid = (w.start + w.end) / 2.0;
            if let Some(turn) = turns.iter().find(|t| mid >= t.start && mid <= t.end) {
                return (turn.speaker.clone(), w.clone());
            }
            let nearest = turns
                .iter()
                .min_by(|a, b| distance(mid, a).total_cmp(&distance(mid, b)));
            match nearest {
                Some(t) if distance(mid, t) < within => (t.speaker.clone(), w.clone()),
                _ => (OTHERS.to_string(), w.clone()),
            }
        })
        .collect()
}

/// R18: consecutive words of one speaker make one line while each starts less than `pause_s` after the previous one
/// ends, and the line stays under `max_line_s`.
fn lines(words: &[(String, TimedWord)], params: &BuildParams) -> Vec<Draft> {
    let mut out: Vec<Draft> = Vec::new();
    for (speaker, word) in words {
        if let Some(last) = out.last_mut().filter(|last| {
            last.speaker == *speaker
                && word.start - last.end < params.pause_s
                && word.end - last.start < params.max_line_s
        }) {
            last.text.push(' ');
            last.text.push_str(&word.text);
            last.end = word.end;
            continue;
        }
        out.push(Draft {
            speaker: speaker.clone(),
            start: word.start,
            end: word.end,
            text: word.text.clone(),
        });
    }
    out
}

/// R20: a microphone line is echo, and is dropped, when the computer's sound has the same words at the same time.
/// For a line of two words or more: at least `share` of its words appear among the computer's words that overlap it
/// within `margin`. For a single word: that word appears among the computer's words that overlap it within
/// `one_word_margin`. The computer's words count one by one, not by their line, which can run for `maxLineSeconds`.
fn removing_echo(mine: &[Draft], others: &[TimedWord], params: &BuildParams) -> Vec<Draft> {
    let near = |line: &Draft, margin: f64| -> Vec<String> {
        others
            .iter()
            .filter(|o| o.start < line.end + margin && line.start < o.end + margin)
            .flat_map(|o| normalized_words(&o.text))
            .collect()
    };
    mine.iter()
        .filter(|line| {
            let words = normalized_words(&line.text);
            if words.len() < 2 {
                let Some(first) = words.first() else {
                    return true;
                };
                return !near(line, params.echo_margin_one_word_s).contains(first);
            }
            let near = near(line, params.echo_margin_s);
            if near.is_empty() {
                return true;
            }
            let shared = words.iter().filter(|w| near.contains(w)).count();
            f64::from(shared as u32) / f64::from(words.len() as u32) < params.echo_share
        })
        .cloned()
        .collect()
}

/// R18 to R21: the whole transcript. Microphone words are the user's, Me; the computer's sound is told apart by
/// `turns` (none in phase 1: every word of the computer's sound is the one voice of the others).
pub fn build(
    mine: &[TimedWord],
    others: &[TimedWord],
    turns: &[Turn],
    params: &BuildParams,
    me_name: &str,
    person_name: &dyn Fn(usize) -> String,
) -> Transcript {
    let my_lines = lines(
        &mine
            .iter()
            .map(|w| (ME.to_string(), w.clone()))
            .collect::<Vec<_>>(),
        params,
    );
    let their_lines = lines(&assign(others, turns, params.assign_within_s), params);
    let mut all = removing_echo(&my_lines, others, params);
    // R21: Me is listed for lines that survived echo removal, not for lines that were the others heard again.
    let me_has_lines = !all.is_empty();
    all.extend(their_lines);
    all.sort_by(|a, b| a.start.total_cmp(&b.start));

    let mut speakers: Vec<Speaker> = Vec::new();
    if me_has_lines || others.is_empty() {
        speakers.push(Speaker {
            id: ME.into(),
            name: me_name.into(),
            color: 0,
            is_me: true,
            voice_print: None,
        });
    }
    let mut ids: HashMap<String, String> = HashMap::new();
    let mut voices: Vec<(String, String)> = Vec::new();
    let mut renamed = Vec::with_capacity(all.len());
    for mut line in all {
        if line.speaker != ME {
            if let Some(id) = ids.get(&line.speaker) {
                line.speaker = id.clone();
            } else {
                let number = speakers.iter().filter(|s| !s.is_me).count() + 2;
                let id = format!("p{number}");
                ids.insert(line.speaker.clone(), id.clone());
                voices.push((line.speaker.clone(), id.clone()));
                speakers.push(Speaker {
                    id: id.clone(),
                    name: person_name(number),
                    color: u32::try_from(number - 1).unwrap_or(0),
                    is_me: false,
                    voice_print: None,
                });
                line.speaker = id;
            }
        }
        renamed.push(line);
    }
    Transcript {
        speakers,
        lines: numbered(renamed),
        voices,
    }
}

/// R33: a room recording, where everyone is on the microphone: each microphone word goes to the voice whose turn
/// contains its midpoint, else to the nearest turn however far; the computer's words are one more voice, shared by
/// the others, and microphone lines that echo them are dropped (R20). The speakers are Person 1, Person 2, … in the
/// order they first speak, with no Me.
pub fn build_room(
    mic: &[TimedWord],
    system: &[TimedWord],
    turns: &[Turn],
    params: &BuildParams,
    person_name: &dyn Fn(usize) -> String,
) -> Transcript {
    let room_lines = lines(&assign(mic, turns, f64::INFINITY), params);
    let their_lines = lines(
        &system
            .iter()
            .map(|w| (OTHERS.to_string(), w.clone()))
            .collect::<Vec<_>>(),
        params,
    );
    let mut all = removing_echo(&room_lines, system, params);
    all.extend(their_lines);
    all.sort_by(|a, b| a.start.total_cmp(&b.start));
    let mut speakers: Vec<Speaker> = Vec::new();
    let mut ids: HashMap<String, String> = HashMap::new();
    let mut voices: Vec<(String, String)> = Vec::new();
    let mut renamed = Vec::new();
    for mut line in all {
        let id = match ids.get(&line.speaker) {
            Some(id) => id.clone(),
            None => {
                let number = speakers.len() + 1;
                let id = format!("p{number}");
                ids.insert(line.speaker.clone(), id.clone());
                voices.push((line.speaker.clone(), id.clone()));
                speakers.push(Speaker {
                    id: id.clone(),
                    name: person_name(number),
                    color: u32::try_from(number - 1).unwrap_or(0),
                    is_me: false,
                    voice_print: None,
                });
                id
            }
        };
        line.speaker = id;
        renamed.push(line);
    }
    Transcript {
        speakers,
        lines: numbered(renamed),
        voices,
    }
}

/// The finished lines, numbered `l1`, `l2`, … in order, with their times in ms.
fn numbered(drafts: Vec<Draft>) -> Vec<Line> {
    drafts
        .into_iter()
        .enumerate()
        .map(|(i, line)| Line {
            id: format!("l{}", i + 1),
            speaker: line.speaker,
            start_ms: ms(line.start),
            end_ms: ms(line.end),
            text: line.text,
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::{BuildParams, Draft, Turn, assign, build, build_room, lines, removing_echo};
    use crate::transcript::TimedWord;

    fn w(text: &str, start: f64, end: f64) -> TimedWord {
        TimedWord {
            text: text.into(),
            start,
            end,
        }
    }

    fn t(speaker: &str, start: f64, end: f64) -> Turn {
        Turn {
            speaker: speaker.into(),
            start,
            end,
            print: None,
        }
    }

    fn params() -> BuildParams {
        BuildParams {
            pause_s: 1.4,
            max_line_s: 40.0,
            assign_within_s: 2.0,
            echo_margin_s: 1.5,
            echo_margin_one_word_s: 0.8,
            echo_share: 0.6,
        }
    }

    fn person(n: usize) -> String {
        format!("Person {n}")
    }

    fn draft(speaker: &str, words: &[TimedWord]) -> Vec<Draft> {
        lines(
            &words
                .iter()
                .map(|word| (speaker.to_string(), word.clone()))
                .collect::<Vec<_>>(),
            &params(),
        )
    }

    // spec: recording R20 R33
    #[test]
    fn a_room_keeps_the_computers_words_and_gives_every_microphone_word_a_person() {
        let mic = [
            w("hello", 0.0, 0.5),
            w("hi", 3.0, 3.4),
            // 3 s from the nearest turn, past assignWithinSeconds: still one of the voices heard.
            w("far", 10.0, 10.4),
            // The computer's word heard again by the microphone.
            w("ding", 20.1, 20.4),
        ];
        let system = [w("ding", 20.0, 20.3)];
        let turns = [t("S0", 0.0, 2.0), t("S1", 2.5, 4.0), t("S0", 5.5, 7.0)];
        let room = build_room(&mic, &system, &turns, &params(), &person);
        let names: Vec<&str> = room.speakers.iter().map(|s| s.name.as_str()).collect();
        assert_eq!(names, ["Person 1", "Person 2", "Person 3"]);
        let lines: Vec<(&str, &str)> = room
            .lines
            .iter()
            .map(|l| (l.speaker.as_str(), l.text.as_str()))
            .collect();
        assert_eq!(
            lines,
            [("p1", "hello"), ("p2", "hi"), ("p1", "far"), ("p3", "ding")],
            "the computer's word is one more person, and its echo is dropped"
        );
        assert_eq!(
            room.voices,
            [
                ("S0".to_string(), "p1".to_string()),
                ("S1".to_string(), "p2".to_string()),
                ("others".to_string(), "p3".to_string())
            ]
        );
    }

    // spec: recording R33
    #[test]
    fn a_room_recording_numbers_everyone_from_1() {
        let words = [
            w("hello", 0.0, 0.5),
            w("there", 0.6, 1.0),
            w("hi", 3.0, 3.4),
            w("again", 6.0, 6.5),
        ];
        let turns = [t("S0", 0.0, 2.0), t("S1", 2.5, 4.0), t("S0", 5.5, 7.0)];
        let room = build_room(&words, &[], &turns, &params(), &person);
        let speakers: Vec<(&str, &str, bool)> = room
            .speakers
            .iter()
            .map(|s| (s.id.as_str(), s.name.as_str(), s.is_me))
            .collect();
        assert_eq!(
            speakers,
            [("p1", "Person 1", false), ("p2", "Person 2", false)],
            "no Me: everyone is on the microphone"
        );
        let lines: Vec<(&str, &str)> = room
            .lines
            .iter()
            .map(|l| (l.speaker.as_str(), l.text.as_str()))
            .collect();
        assert_eq!(
            lines,
            [("p1", "hello there"), ("p2", "hi"), ("p1", "again")]
        );
        assert_eq!(
            room.voices,
            [
                ("S0".to_string(), "p1".to_string()),
                ("S1".to_string(), "p2".to_string())
            ]
        );
    }

    // spec: recording R18
    #[test]
    fn a_pause_or_a_new_speaker_starts_a_new_line() {
        let words = [
            ("me".to_string(), w("bonjour", 0.0, 0.4)),
            ("me".to_string(), w("à", 0.5, 0.6)),
            ("me".to_string(), w("tous", 0.7, 0.9)),
            ("me".to_string(), w("alors", 3.0, 3.3)), // 2.1 s after the last word: a pause
            ("p2".to_string(), w("salut", 3.4, 3.7)),
        ];
        let l = lines(&words, &params());
        assert_eq!(l.len(), 3);
        assert_eq!(l[0].text, "bonjour à tous");
        assert_eq!((l[0].start, l[0].end), (0.0, 0.9));
        assert_eq!(l[2].text, "salut");

        // A line never passes maxLineSeconds, even without a pause.
        let long: Vec<(String, TimedWord)> = (0..40)
            .map(|i| {
                (
                    "me".to_string(),
                    w("mot", i as f64 * 1.2, i as f64 * 1.2 + 0.4),
                )
            })
            .collect();
        let l = lines(&long, &params());
        assert_eq!(l.len(), 2);
        assert!(l[0].end - l[0].start < 40.0, "{:?}", l[0]);
    }

    // spec: recording R19
    #[test]
    fn words_go_to_the_voice_speaking_or_the_nearest_one() {
        let turns = [t("A", 0.0, 2.0), t("B", 5.0, 7.0)];
        let words = [
            w("hi", 0.5, 0.8),    // inside A
            w("there", 3.0, 3.4), // 1.0 s after A ends: the nearest, within 2.0 s
            w("you", 5.5, 5.8),   // inside B
            w("far", 20.0, 20.4), // 13 s from any turn: the voice shared by the others
        ];
        let got: Vec<String> = assign(&words, &turns, params().assign_within_s)
            .into_iter()
            .map(|(s, _)| s)
            .collect();
        assert_eq!(got, ["A", "A", "B", "others"]);
    }

    // spec: recording R20
    #[test]
    fn the_others_voices_heard_in_the_microphone_are_dropped() {
        // Four of the microphone's five words also come out of the computer's sound at the same time: echo.
        let mine = draft(
            "me",
            &[
                w("on", 1.0, 1.1),
                w("se", 1.2, 1.3),
                w("voit", 1.4, 1.6),
                w("demain", 1.7, 2.0),
                w("oui", 10.0, 10.2),
            ],
        );
        let others = [
            w("on", 1.05, 1.15),
            w("se", 1.25, 1.35),
            w("voit", 1.45, 1.65),
            w("demain", 1.75, 2.05),
        ];
        let kept = removing_echo(&mine, &others, &params());
        assert_eq!(kept.len(), 1);
        assert_eq!(kept[0].text, "oui");

        // A single word that comes back within the one-word margin is echo too.
        let mine = draft("me", &[w("exactement", 4.0, 4.3), w("merci", 9.0, 9.2)]);
        let others = [w("exactement", 4.1, 4.4)];
        let kept = removing_echo(&mine, &others, &params());
        assert_eq!(
            kept.iter().map(|l| l.text.as_str()).collect::<Vec<_>>(),
            ["merci"]
        );
    }

    // spec: recording R20
    #[test]
    fn echo_is_matched_against_the_others_words_near_the_line_not_their_whole_line() {
        // The others talk without a pause from 1 s to 30 s: one line, which overlaps everything the user says.
        let mut others: Vec<TimedWord> = (1..=30)
            .map(|s| w("mot", s as f64, s as f64 + 0.5))
            .collect();
        others[28] = w("oui", 29.0, 29.5);
        for (i, text) in ["on", "se", "voit", "demain"].into_iter().enumerate() {
            others[19 + i] = w(text, 20.0 + i as f64, 20.5 + i as f64);
        }
        assert_eq!(lines(&assign(&others, &[], 2.0), &params()).len(), 1);
        // The user says the same words ten seconds away from the others': not echo.
        let mine = [
            w("oui", 10.0, 10.2),
            w("on", 13.0, 13.1),
            w("se", 13.2, 13.3),
            w("voit", 13.4, 13.6),
            w("demain", 13.7, 14.0),
        ];
        let transcript = build(&mine, &others, &[], &params(), "Me", &person);
        let me: Vec<&str> = transcript
            .lines
            .iter()
            .filter(|l| l.speaker == "me")
            .map(|l| l.text.as_str())
            .collect();
        assert_eq!(me, ["oui", "on se voit demain"]);
    }

    // spec: recording R21
    #[test]
    fn a_call_is_you_then_the_people_in_the_order_they_speak() {
        let mine = [w("hello", 0.0, 0.5)];
        let others = [w("salut", 2.0, 2.4), w("hey", 6.0, 6.3)];
        let turns = [t("X", 1.5, 3.0), t("Y", 5.5, 7.0)];
        let transcript = build(&mine, &others, &turns, &params(), "Me", &person);
        assert_eq!(
            transcript
                .speakers
                .iter()
                .map(|s| s.name.as_str())
                .collect::<Vec<_>>(),
            ["Me", "Person 2", "Person 3"]
        );
        assert!(transcript.speakers[0].is_me);
        assert_eq!(transcript.speakers[1].color, 1); // as ready-call.json pins: me 0, p2 1, p3 2
        assert_eq!(transcript.speakers[2].color, 2);
        assert_eq!(
            transcript
                .lines
                .iter()
                .map(|l| (l.id.as_str(), l.speaker.as_str(), l.start_ms, l.end_ms))
                .collect::<Vec<_>>(),
            [
                ("l1", "me", 0, 500),
                ("l2", "p2", 2000, 2400),
                ("l3", "p3", 6000, 6300)
            ]
        );
        assert_eq!(
            transcript.voices,
            [
                ("X".to_string(), "p2".to_string()),
                ("Y".to_string(), "p3".to_string())
            ]
        );
    }

    // spec: recording R20 R21
    #[test]
    fn me_is_not_a_speaker_when_every_microphone_line_was_echo() {
        // The user only listens on laptop speakers: the microphone hears the others and nothing else.
        let mine = [w("salut", 2.05, 2.45)];
        let others = [w("salut", 2.0, 2.4)];
        let transcript = build(&mine, &others, &[], &params(), "Me", &person);
        assert_eq!(
            transcript
                .speakers
                .iter()
                .map(|s| s.name.as_str())
                .collect::<Vec<_>>(),
            ["Person 2"]
        );
        assert!(transcript.lines.iter().all(|l| l.speaker == "p2"));
    }

    // spec: recording R21
    #[test]
    fn no_words_give_me_and_no_lines() {
        let transcript = build(&[], &[], &[], &params(), "Me", &person);
        assert_eq!(transcript.speakers.len(), 1);
        assert_eq!(transcript.speakers[0].id, "me");
        assert!(transcript.speakers[0].is_me);
        assert!(transcript.lines.is_empty());
        assert!(transcript.voices.is_empty());
    }
}
