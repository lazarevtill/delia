//! Replays `shared/fixtures/speaker-merge/merge.json` (docs/specs/note.md, section Fixtures).
// spec: note R19

use delia_core::note::{Language, Line, Note, NoteStatus, Speaker, VoicePrint};
use delia_core::speakers::{merge, unmerge};
use serde::Deserialize;
use serde::de::IgnoredAny;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Fixture {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    cases: Vec<Case>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Case {
    name: String,
    /// The names Delia gave by itself.
    automatic: Vec<String>,
    speakers: Vec<Voice>,
    lines: Vec<String>,
    from: String,
    into: String,
    expected: Option<Expected>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Expected {
    speakers: Vec<Voice>,
    lines: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Voice {
    id: String,
    name: String,
    is_me: bool,
    print: Option<Vec<i16>>,
}

fn note(speakers: &[Voice], lines: &[String]) -> Note {
    Note {
        id: "1".into(),
        title: "Call".into(),
        start_ms: 0,
        end_ms: Some(1),
        start_local: "2026-12-22 12:00".into(),
        status: NoteStatus::Ready,
        language: Language::Auto,
        error: None,
        my_notes: String::new(),
        edited: false,
        sources: Vec::new(),
        speakers: speakers
            .iter()
            .map(|v| Speaker {
                id: v.id.clone(),
                name: v.name.clone(),
                color: 0,
                is_me: v.is_me,
                voice_print: v.print.clone().map(|q15| VoicePrint {
                    model: "m".into(),
                    q15,
                }),
            })
            .collect(),
        lines: lines
            .iter()
            .enumerate()
            .map(|(i, speaker)| Line {
                id: format!("l{i}"),
                speaker: speaker.clone(),
                start_ms: i as u64,
                end_ms: i as u64 + 1,
                text: "Hi.".into(),
            })
            .collect(),
    }
}

#[test]
fn two_speakers_become_one_as_the_fixtures_say_and_undo_brings_both_back() {
    let fixture: Fixture = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/speaker-merge/merge.json"
    ))
    .unwrap();
    for case in fixture.cases {
        let before = note(&case.speakers, &case.lines);
        let mut now = before.clone();
        let merged = merge(&mut now, &case.from, &case.into, |s| {
            case.automatic.contains(&s.name)
        });
        let Some(expected) = case.expected else {
            assert_eq!((merged, now), (None, before), "{}", case.name);
            continue;
        };
        assert_eq!(
            now,
            note(&expected.speakers, &expected.lines),
            "{}",
            case.name
        );
        let merged = merged.unwrap();
        let given = |n: &Note| {
            let into = n.speakers.iter().find(|s| s.id == case.into).unwrap();
            into.name.clone()
        };
        let name = given(&now);
        let mut undone = now.clone();
        assert_eq!(
            unmerge(&mut undone, &merged, &name),
            Some(()),
            "{}",
            case.name
        );
        assert_eq!(undone, before, "{}", case.name);
        assert_eq!(
            unmerge(&mut undone, &merged, &name),
            None,
            "once: {}",
            case.name
        );
        // A name given after the merge stays with the speaker that was kept.
        let kept = now.speakers.iter().position(|s| s.id == case.into).unwrap();
        now.speakers[kept].name = "Bob".into();
        unmerge(&mut now, &merged, &name).unwrap();
        assert_eq!(given(&now), "Bob", "{}", case.name);
    }
}
