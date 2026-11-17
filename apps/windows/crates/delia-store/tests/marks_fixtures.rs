// Spec: docs/specs/marks.md
// Replays shared/fixtures/marks/marks.json: which marks files this version reads (R1), each change of the marks (R2)
// and the export with the highlights (R3).

use delia_core::markdown::{MarkdownLabels, markdown_marked};
use delia_store::marks_file::{LIMITS, Mark, MarkError, MarksFile};
use delia_store::note_file::parse_note;
use delia_store::notes::Side;
use serde_json::Value;
use std::path::Path;

fn fixture() -> Value {
    serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/marks/marks.json"
    ))
    .unwrap()
}

fn marks(value: &Value) -> Vec<Mark> {
    serde_json::from_value(value.clone()).unwrap()
}

// spec: marks R1
#[test]
fn only_a_valid_marks_file_of_this_version_is_read() {
    let fixture = fixture();
    assert_eq!(fixture["limits"]["maxMarks"], LIMITS.max_marks);
    assert_eq!(
        fixture["limits"]["maxCommentChars"],
        LIMITS.max_comment_chars
    );
    for file in fixture["files"].as_array().unwrap() {
        let bytes = file["bytes"].as_str().unwrap().as_bytes();
        let read = MarksFile::parse(bytes);
        assert_eq!(
            read.is_some(),
            file["valid"].as_bool().unwrap(),
            "{}",
            file["name"]
        );
        if let Some(read) = read {
            assert_eq!(
                MarksFile::parse(&read.write()),
                Some(read),
                "{} reads back",
                file["name"]
            );
        }
    }
}

// spec: marks R2
#[test]
fn each_change_gives_the_marks_after_it_or_says_why_not() {
    for case in fixture()["changes"].as_array().unwrap() {
        let before = MarksFile {
            marks: marks(&case["before"]),
        };
        let got = before.changed(
            case["line"].as_str().unwrap(),
            case["startMs"].as_u64().unwrap(),
            case["marked"].as_bool().unwrap(),
            case["comment"].as_str(),
        );
        match case["expected"]["error"].as_str() {
            Some("comment-long") => {
                assert_eq!(got, Err(MarkError::CommentLong), "{}", case["name"])
            }
            Some(other) => panic!("unknown error {other}"),
            None => assert_eq!(
                got,
                Ok(MarksFile {
                    marks: marks(&case["expected"]["after"])
                }),
                "{}",
                case["name"]
            ),
        }
    }
}

// spec: marks R3
#[test]
fn the_export_lists_the_highlights_after_the_summary() {
    let area = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../shared/fixtures/marks");
    for case in fixture()["export"].as_array().unwrap() {
        let note =
            parse_note(&std::fs::read(area.join(case["note"].as_str().unwrap())).unwrap()).unwrap();
        let label = |key: &str| case["labels"][key].as_str().unwrap();
        let labels = MarkdownLabels {
            transcript: label("transcript"),
            minutes: label("minutes"),
            my_notes: label("myNotes"),
            summary: label("summary"),
        };
        let held = marks(&case["marks"]);
        let pairs: Vec<(&str, u64, Option<&str>)> = held
            .iter()
            .map(|m| (m.line.as_str(), m.start_ms, m.comment.as_deref()))
            .collect();
        let expected =
            std::fs::read_to_string(area.join(case["markdown"].as_str().unwrap())).unwrap();
        assert_eq!(
            markdown_marked(
                &note,
                case["summary"].as_str(),
                &pairs,
                case["highlights"].as_str().unwrap(),
                &labels
            ),
            expected,
            "{}",
            case["name"]
        );
    }
}
