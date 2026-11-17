// Spec: docs/specs/insights.md
// Replays shared/fixtures/insights/insights.json through the speaker insights (R1).

use delia_core::insights::{Limits, SpeakerInsight, insights};
use delia_core::note::Line;
use serde_json::Value;

// spec: insights R1
#[test]
fn each_speakers_share_talk_time_longest_monologue_pace_questions_and_runs() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/insights/insights.json"
    ))
    .unwrap();
    let number = |v: &Value, key: &str| v[key].as_u64().unwrap();
    let l = &fixture["limits"];
    let limits = Limits {
        monologue_gap_ms: number(l, "monologueGapMs"),
        min_pace_seconds: number(l, "minPaceSeconds"),
        fast_wpm: number(l, "fastWpm"),
    };
    for case in fixture["cases"].as_array().unwrap() {
        let lines: Vec<Line> = case["lines"]
            .as_array()
            .unwrap()
            .iter()
            .enumerate()
            .map(|(i, l)| Line {
                id: format!("l{i}"),
                speaker: l["speaker"].as_str().unwrap().to_string(),
                start_ms: l["startMs"].as_u64().unwrap(),
                end_ms: l["endMs"].as_u64().unwrap(),
                text: l["text"].as_str().unwrap().to_string(),
            })
            .collect();
        let expected: Vec<SpeakerInsight> = case["expected"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| SpeakerInsight {
                speaker: e["speaker"].as_str().unwrap().to_string(),
                talk_ms: number(e, "talkMs"),
                share: number(e, "share"),
                words: number(e, "words"),
                wpm: e["wpm"].as_u64(),
                fast: e["fast"].as_bool().unwrap(),
                longest_ms: number(e, "longestMs"),
                questions: number(e, "questions"),
                segments: e["segments"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|s| [s[0].as_u64().unwrap(), s[1].as_u64().unwrap()])
                    .collect(),
            })
            .collect();
        assert_eq!(insights(&lines, limits), expected, "{}", case["name"]);
    }
}
