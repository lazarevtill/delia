// Spec: docs/specs/calendar.md
// Replays shared/fixtures/calendar-link/links.json through the reading of a pasted calendar link.

use delia_net::link::{link_host, link_url};
use serde_json::Value;

// spec: calendar R13
#[test]
fn links_fixtures_match() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/calendar-link/links.json"
    ))
    .unwrap();
    let cases = fixture["cases"].as_array().unwrap();
    assert!(!cases.is_empty());
    for case in cases {
        let text = case["text"].as_str().unwrap();
        match (link_url(text), case["url"].as_str()) {
            (Ok(url), Some(want)) => {
                assert_eq!(url, want, "{text:?}");
                assert_eq!(
                    link_host(&url).as_deref(),
                    case["host"].as_str(),
                    "{text:?}"
                );
            }
            (Err(e), None) => assert_eq!(Some(e.code()), case["error"].as_str(), "{text:?}"),
            (got, _) => panic!("{text:?}: {:?}", got.map_err(|e| e.code())),
        }
    }
}
