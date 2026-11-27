// Spec: docs/specs/search.md
// Replays shared/fixtures/search/search.json through the search's match and snippets (R1) and the Notes page's
// filters (R2), and the ranks of shared/fixtures/search/sidebar.json through the sidebar's order (R3).

use delia_core::search::{Filter, found, passes, rank, words};
use serde_json::Value;

fn fixture() -> Value {
    serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/search/search.json"
    ))
    .unwrap()
}

fn text(value: &Value) -> Option<String> {
    value.as_str().map(str::to_string)
}

// spec: search R1
#[test]
fn a_call_matches_when_every_word_is_in_it_with_its_snippets() {
    for case in fixture()["found"].as_array().unwrap() {
        let fields: Vec<(&'static str, String)> = case["fields"]
            .as_array()
            .unwrap()
            .iter()
            .map(|pair| {
                let field: &'static str = match pair[0].as_str().unwrap() {
                    "title" => "title",
                    "myNotes" => "myNotes",
                    "summary" => "summary",
                    _ => "transcript",
                };
                (field, pair[1].as_str().unwrap().to_string())
            })
            .collect();
        let got = found(
            &fields,
            &words(case["query"].as_str().unwrap()),
            case["maxChars"].as_u64().unwrap() as usize,
            case["perCall"].as_u64().unwrap() as usize,
        );
        let expected: Option<Vec<(String, String)>> = case["expected"].as_array().map(|list| {
            list.iter()
                .map(|pair| (text(&pair[0]).unwrap(), text(&pair[1]).unwrap()))
                .collect()
        });
        let got: Option<Vec<(String, String)>> =
            got.map(|list| list.into_iter().map(|(f, t)| (f.to_string(), t)).collect());
        assert_eq!(got, expected, "{}", case["name"]);
    }
}

// spec: search R2
#[test]
fn the_filters_pass_a_call_by_its_day_and_its_people() {
    for case in fixture()["filters"].as_array().unwrap() {
        let filter = &case["filter"];
        let filter = Filter {
            person: text(&filter["person"]),
            from: text(&filter["from"]),
            to: text(&filter["to"]),
        };
        let people: Vec<String> = case["people"]
            .as_array()
            .unwrap()
            .iter()
            .map(|p| p.as_str().unwrap().to_string())
            .collect();
        assert_eq!(
            passes(case["startLocal"].as_str().unwrap(), &people, &filter),
            case["passes"].as_bool().unwrap(),
            "{}",
            case["name"]
        );
    }
}

// spec: search R3
#[test]
fn a_title_match_ranks_first_then_people_and_the_collection_then_the_rest() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/search/sidebar.json"
    ))
    .unwrap();
    let cases = fixture["ranks"].as_array().unwrap();
    assert!(!cases.is_empty());
    for case in cases {
        let people: Vec<String> = case["people"]
            .as_array()
            .unwrap()
            .iter()
            .map(|p| p.as_str().unwrap().to_string())
            .collect();
        assert_eq!(
            u64::from(rank(
                case["title"].as_str().unwrap(),
                &people,
                case["collection"].as_str(),
                &words(case["query"].as_str().unwrap()),
            )),
            case["rank"].as_u64().unwrap(),
            "{}",
            case["name"]
        );
    }
}
