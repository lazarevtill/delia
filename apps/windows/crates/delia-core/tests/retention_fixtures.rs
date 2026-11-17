// Spec: docs/specs/recording.md
// Replays shared/fixtures/retention/age.json through the sweep with the days kept (R43), every delete succeeding.

use delia_core::retention::{KeptAudio, next_to_sweep};
use serde_json::Value;

// spec: recording R43
#[test]
fn audio_older_than_the_days_kept_goes_first_then_the_budget() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/retention/age.json"
    ))
    .unwrap();
    for case in fixture["cases"].as_array().unwrap() {
        let mut notes: Vec<KeptAudio> = case["notes"]
            .as_array()
            .unwrap()
            .iter()
            .map(|n| KeptAudio {
                id: n["id"].as_str().unwrap().to_string(),
                start_ms: n["startMs"].as_i64().unwrap(),
                ready: n["status"] == "ready",
                bytes: n["bytes"].as_u64().unwrap(),
                stuck: false,
            })
            .collect();
        let (budget, before) = (case["budget"].as_u64().unwrap(), case["beforeMs"].as_i64());
        let mut swept = Vec::new();
        while let Some(id) = next_to_sweep(&notes, budget, before).map(str::to_string) {
            notes.iter_mut().find(|n| n.id == id).unwrap().bytes = 0;
            swept.push(id);
        }
        let expected: Vec<&str> = case["swept"]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| v.as_str().unwrap())
            .collect();
        assert_eq!(swept, expected, "{}", case["name"]);
    }
}
