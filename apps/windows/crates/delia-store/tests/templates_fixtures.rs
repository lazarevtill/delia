// Spec: docs/specs/summary.md
// Replays shared/fixtures/summary/templates.json through the user's templates file and its changes (R19).

use delia_store::templates_file::{Change, Limits, Templates};
use serde_json::Value;

fn fixture() -> Value {
    serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/summary/templates.json"
    ))
    .unwrap()
}

fn limits(fixture: &Value) -> Limits {
    serde_json::from_value(fixture["limits"].clone()).unwrap()
}

fn templates(file: &Value) -> Templates {
    Templates::parse(
        file.to_string().as_bytes(),
        Limits {
            max_templates: usize::MAX,
            max_name_chars: usize::MAX,
            max_instructions_chars: usize::MAX,
        },
    )
    .unwrap_or_else(|| panic!("a valid file: {file}"))
}

fn text(case: &Value, key: &str) -> String {
    case[key].as_str().unwrap().to_string()
}

// spec: summary R19
#[test]
fn files_are_read_as_the_fixture_says() {
    let fixture = fixture();
    let limits = limits(&fixture);
    for case in fixture["files"].as_array().unwrap() {
        let bytes = case["file"].to_string();
        let parsed = Templates::parse(bytes.as_bytes(), limits);
        assert_eq!(
            parsed.is_some(),
            case["valid"].as_bool().unwrap(),
            "{}",
            case["name"]
        );
        if let Some(parsed) = parsed {
            let written: Value = serde_json::from_slice(&parsed.write()).unwrap();
            assert_eq!(written, case["file"], "{}: written back", case["name"]);
        }
    }
}

// spec: summary R19
#[test]
fn changes_give_the_file_after_or_why_they_are_refused() {
    let fixture = fixture();
    let limits = limits(&fixture);
    for case in fixture["changes"].as_array().unwrap() {
        let name = &case["name"];
        let change = &case["change"];
        let change = if let Some(add) = change.get("add") {
            Change::Add {
                name: text(add, "name"),
                instructions: text(add, "instructions"),
            }
        } else if let Some(edit) = change.get("edit") {
            Change::Edit {
                id: text(edit, "id"),
                name: text(edit, "name"),
                instructions: text(edit, "instructions"),
            }
        } else {
            Change::Delete {
                id: change["delete"].as_str().unwrap().to_string(),
            }
        };
        let before = templates(&case["before"]);
        let got = before.changed(&change, limits);
        match case["expected"].get("after") {
            Some(after) => {
                let got = got.unwrap_or_else(|e| panic!("{name}: refused {e:?}"));
                let written: Value = serde_json::from_slice(&got.write()).unwrap();
                assert_eq!(&written, after, "{name}");
                assert!(got.valid(limits), "{name}: valid after");
            }
            None => assert_eq!(
                got.map_err(|e| e.code()),
                Err(case["expected"]["error"].as_str().unwrap()),
                "{name}"
            ),
        }
    }
}
