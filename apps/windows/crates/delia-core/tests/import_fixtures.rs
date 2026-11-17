// Spec: docs/specs/import.md
// Replays shared/fixtures/import/titles.json through the title an imported file's note takes (R2).

use delia_core::import::import_title;
use serde_json::Value;

// spec: import R2
#[test]
fn an_imported_file_is_titled_by_its_name_without_its_extension() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/import/titles.json"
    ))
    .unwrap();
    for case in fixture["cases"].as_array().unwrap() {
        let file = case["file"].as_str().unwrap();
        assert_eq!(
            import_title(file).as_deref(),
            case["expected"].as_str(),
            "{}",
            case["name"]
        );
    }
}
