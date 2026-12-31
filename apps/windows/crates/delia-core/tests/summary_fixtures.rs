// Spec: docs/specs/summary.md
// Replays shared/fixtures/summary/request.json, summary-closing/request.json with its closing line and
// summary-language/request.json with a language named, through the request builder, and summary-language/language.json
// through the transcript's language.

use delia_core::summary::{
    Input, Labels, Line, Plan, PlanError, Prompt, Request, from_parts, language_of, part_request,
    plan,
};
use serde::Deserialize;
use serde::de::IgnoredAny;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Fixture {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    prompt: PromptJson,
    cases: Vec<Case>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct PromptJson {
    system: String,
    part_system: String,
    closing: Option<String>,
    written_closing: Option<String>,
    #[serde(default)]
    named: Option<String>,
    labels: LabelsJson,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct LabelsJson {
    title: String,
    attendees: String,
    agenda: String,
    my_notes: String,
    summary: String,
    transcript: String,
    transcript_part: String,
    part_notes: String,
    part: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct Case {
    name: String,
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    instructions: String,
    #[serde(default)]
    language: Option<String>,
    max_request_chars: usize,
    part_share: f64,
    note: NoteJson,
    #[serde(default)]
    answers: Vec<String>,
    expected: Expected,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct NoteJson {
    title: String,
    #[serde(default)]
    attendees: Vec<String>,
    #[serde(default)]
    agenda: Option<String>,
    my_notes: String,
    lines: Vec<LineJson>,
    summary: Option<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct LineJson {
    speaker: String,
    start_ms: u64,
    text: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RequestJson {
    system: String,
    user: String,
}

#[derive(Deserialize)]
#[serde(untagged, deny_unknown_fields)]
enum Final {
    Error { error: String },
    Request(RequestJson),
}

#[derive(Deserialize)]
#[serde(untagged, deny_unknown_fields)]
enum Expected {
    Single {
        single: RequestJson,
    },
    Parts {
        parts: Vec<RequestJson>,
        r#final: Final,
    },
    Error {
        error: String,
    },
}

fn request(r: &RequestJson) -> Request {
    Request {
        system: r.system.clone(),
        user: r.user.clone(),
    }
}

fn error(code: &str) -> PlanError {
    match code {
        "nothing" => PlanError::Nothing,
        "tooLong" => PlanError::TooLong,
        other => panic!("unknown error {other}"),
    }
}

// spec: summary R1 R2 R3
#[test]
fn every_request_case_builds_what_the_fixture_expects() {
    replay(include_str!(
        "../../../../../shared/fixtures/summary/request.json"
    ));
}

// spec: summary R2 R3 — the closing line ends a summary's and a follow-up's system text, never a part's.
#[test]
fn every_closing_case_builds_what_the_fixture_expects() {
    replay(include_str!(
        "../../../../../shared/fixtures/summary-closing/request.json"
    ));
}

// spec: summary R2 R3 — a language named takes the closing line's place, and a part's system text names it too.
#[test]
fn every_named_language_case_builds_what_the_fixture_expects() {
    replay(include_str!(
        "../../../../../shared/fixtures/summary-language/request.json"
    ));
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
struct LanguageFixture {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    cyrillic_share: f64,
    cases: Vec<LanguageCase>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LanguageCase {
    name: String,
    lines: Vec<String>,
    language: Option<String>,
}

// spec: summary R2
#[test]
fn every_transcript_language_case_is_told_as_the_fixture_expects() {
    let fixture: LanguageFixture = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/summary-language/language.json"
    ))
    .unwrap();
    assert!(!fixture.cases.is_empty());
    for case in &fixture.cases {
        let lines: Vec<Line> = case
            .lines
            .iter()
            .map(|text| Line {
                speaker: "Me",
                start_ms: 0,
                text,
            })
            .collect();
        assert_eq!(
            language_of(&lines, fixture.cyrillic_share),
            case.language.as_deref(),
            "{}",
            case.name
        );
    }
}

fn replay(text: &str) {
    let fixture: Fixture = serde_json::from_str(text).expect("a request fixture");
    assert!(!fixture.cases.is_empty());
    let p = &fixture.prompt;
    let prompt = Prompt {
        system: &p.system,
        part_system: &p.part_system,
        closing: p.closing.as_deref(),
        written_closing: p.written_closing.as_deref(),
        named: p.named.as_deref(),
        labels: Labels {
            title: &p.labels.title,
            attendees: &p.labels.attendees,
            agenda: &p.labels.agenda,
            my_notes: &p.labels.my_notes,
            summary: &p.labels.summary,
            transcript: &p.labels.transcript,
            transcript_part: &p.labels.transcript_part,
            part_notes: &p.labels.part_notes,
            part: &p.labels.part,
        },
    };
    for case in &fixture.cases {
        let input = Input {
            title: &case.note.title,
            attendees: &case.note.attendees,
            agenda: case.note.agenda.as_deref(),
            my_notes: &case.note.my_notes,
            lines: case
                .note
                .lines
                .iter()
                .map(|l| Line {
                    speaker: &l.speaker,
                    start_ms: l.start_ms,
                    text: &l.text,
                })
                .collect(),
            summary: case.note.summary.as_deref(),
            language: case.language.as_deref(),
        };
        let planned = plan(
            &prompt,
            &input,
            &case.instructions,
            case.max_request_chars,
            case.part_share,
        );
        match &case.expected {
            Expected::Single { single } => {
                assert_eq!(planned, Ok(Plan::Single(request(single))), "{}", case.name);
            }
            Expected::Error { error: code } => {
                assert_eq!(planned, Err(error(code)), "{}", case.name);
            }
            Expected::Parts { parts, r#final } => {
                let expected: Vec<Request> = parts.iter().map(request).collect();
                let Ok(Plan::Parts(lines)) = &planned else {
                    panic!("{}: {planned:?}", case.name)
                };
                let asked: Vec<Request> = lines
                    .iter()
                    .enumerate()
                    .map(|(i, part)| part_request(&prompt, &input, part, i + 1, lines.len()))
                    .collect();
                assert_eq!(asked, expected, "{}", case.name);
                let last = from_parts(
                    &prompt,
                    &input,
                    &case.instructions,
                    &case.answers,
                    case.max_request_chars,
                );
                match r#final {
                    Final::Request(r) => assert_eq!(last, Ok(request(r)), "{}", case.name),
                    Final::Error { error: code } => {
                        assert_eq!(last, Err(error(code)), "{}", case.name);
                    }
                }
            }
        }
    }
}

// spec: summary R2
#[test]
fn the_shipped_prompt_has_every_template_and_follow_up_the_app_offers() {
    let config: serde_json::Value =
        serde_json::from_str(include_str!("../../../../../shared/config/summary.json")).unwrap();
    let ids = |key: &str| -> Vec<String> {
        config["prompt"][key]
            .as_array()
            .unwrap()
            .iter()
            .map(|t| {
                assert!(!t["instructions"].as_str().unwrap().trim().is_empty());
                t["id"].as_str().unwrap().to_string()
            })
            .collect()
    };
    assert_eq!(ids("templates"), ["general", "one-on-one", "standup"]);
    assert_eq!(ids("followUps"), ["actions", "email"]);
    assert_eq!(
        config["prompt"]["closing"],
        "Write in the language most of the transcript is in."
    );
    // spec: summary R2 — the line that names the language to write in.
    assert_eq!(
        config["prompt"]["named"],
        "Write in {0}, whatever language the transcript is in."
    );
    // spec: summary R23 — the speakers follow-up, offered apart, and the longest name it may suggest.
    assert_eq!(config["prompt"]["speakers"]["id"], "speakers");
    assert!(
        !config["prompt"]["speakers"]["instructions"]
            .as_str()
            .unwrap()
            .trim()
            .is_empty()
    );
    assert!(config["speakerNameMaxChars"].as_u64().unwrap() > 0);
}

// spec: summary R18
#[test]
fn tick_fixtures_match() {
    let fixture: serde_json::Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/summary/tick.json"
    ))
    .unwrap();
    for case in fixture["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let index = case["index"].as_u64().unwrap() as usize;
        let ticked = delia_core::summary::tick(
            case["text"].as_str().unwrap(),
            index,
            case["checked"].as_bool().unwrap(),
        );
        match case["expected"]["text"].as_str() {
            Some(text) => assert_eq!(ticked.as_deref(), Some(text), "{name}"),
            None => {
                assert_eq!(case["expected"]["error"], "noTask", "{name}");
                assert_eq!(ticked, None, "{name}");
            }
        }
    }
}

// spec: summary R27
#[test]
fn title_fixtures_match() {
    let fixture: serde_json::Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/summary/title.json"
    ))
    .unwrap();
    let strings = |key: &str| -> Vec<&str> {
        fixture[key]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| v.as_str().unwrap())
            .collect()
    };
    let (labels, defaults) = (strings("labels"), strings("defaults"));
    let (app_defaults, apps) = (strings("appDefaults"), strings("apps"));
    let max_chars = fixture["maxChars"].as_u64().unwrap() as usize;
    for case in fixture["clean"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let cleaned =
            delia_core::summary::clean_title(case["answer"].as_str().unwrap(), &labels, max_chars);
        assert_eq!(cleaned.as_deref(), case["expected"].as_str(), "{name}");
    }
    for case in fixture["own"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let own = delia_core::summary::own_title(
            case["title"].as_str().unwrap(),
            case["startLocal"].as_str().unwrap(),
            &defaults,
            &app_defaults,
            &apps,
        );
        assert_eq!(own, case["expected"].as_bool().unwrap(), "{name}");
    }
}

// spec: summary R27
#[test]
fn the_shipped_title_request_names_a_language_and_its_limits_hold() {
    let config: serde_json::Value =
        serde_json::from_str(include_str!("../../../../../shared/config/summary.json")).unwrap();
    let title = &config["title"];
    let system = title["system"].as_str().unwrap();
    assert!(system.contains("{0}"));
    // Measured on a local model: asked for a natural phrase, not keywords, it names a meeting as a person would.
    assert!(system.contains("a short, natural phrase"), "{system}");
    assert!(system.contains("not a list of keywords"), "{system}");
    for language in ["en", "ru", "es"] {
        assert!(!title["languages"][language].as_str().unwrap().is_empty());
    }
    assert!(!title["labels"].as_array().unwrap().is_empty());
    assert!(title["maxChars"].as_u64().unwrap() > 0);
    // The title request holds the note's slot, so it gets a bound of its own, shorter than a summary's.
    let seconds = title["requestSeconds"].as_u64().unwrap();
    assert!(seconds > 0 && seconds < config["requestSeconds"].as_u64().unwrap());
}
