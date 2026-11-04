//! Replays every shared fixture in `shared/fixtures/voice-prints/` (docs/specs/voice-prints.md, section Fixtures).
// spec: voice-prints R1 R2 R3 R4 R5 R6

use delia_core::transcript::Turn;
use delia_core::voice::{
    FragmentParams, centroid, linking_parts, merging_fragments, print_of, print_span, quantize_q15,
};
use serde::Deserialize;
use serde::de::IgnoredAny;
use std::path::PathBuf;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct MergeFixture {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    params: Params,
    turns: Vec<FixtureTurn>,
    expected: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Params {
    longest_s: f64,
    total_s: f64,
    share: f64,
}

#[derive(Clone, Deserialize)]
#[serde(deny_unknown_fields)]
struct FixtureTurn {
    speaker: String,
    start: f64,
    end: f64,
    print: Option<Vec<f32>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CentroidFixture {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    cases: Vec<CentroidCase>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CentroidCase {
    speaker: String,
    turns: Vec<FixtureTurn>,
    expected: Option<Vec<f32>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PrintsFixture {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    params: PrintParams,
    spans: Vec<SpanCase>,
    embeddings: Vec<EmbeddingCase>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PrintParams {
    min_print_s: f64,
    print_max_s: f64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SpanCase {
    start: f64,
    end: f64,
    span: Option<(f64, f64)>,
}

/// JSON has no NaN: a `null` component stands for one, as the embedding model can give.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct EmbeddingCase {
    embedding: Vec<Option<f32>>,
    print: Option<Vec<f32>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LinkFixture {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    min_similarity: f64,
    parts: Vec<Vec<FixtureTurn>>,
    expected: Vec<String>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Q15Fixture {
    #[serde(rename = "rules")]
    _rules: IgnoredAny,
    cases: Vec<Q15Case>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Q15Case {
    unit: Vec<f32>,
    q15: Vec<i16>,
}

fn folder() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../../shared/fixtures/voice-prints")
}

fn read<T: serde::de::DeserializeOwned>(name: &str) -> T {
    let path = folder().join(name);
    let text = std::fs::read_to_string(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
    serde_json::from_str(&text).unwrap_or_else(|e| panic!("{name}: {e}"))
}

fn turns(list: &[FixtureTurn]) -> Vec<Turn> {
    list.iter()
        .map(|t| Turn {
            speaker: t.speaker.clone(),
            start: t.start,
            end: t.end,
            print: t.print.clone(),
        })
        .collect()
}

#[test]
fn every_fixture_file_is_replayed() {
    let mut names: Vec<String> = std::fs::read_dir(folder())
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    names.sort();
    let mut merged = 0;
    let mut linked = 0;
    for name in &names {
        match name.as_str() {
            "centroid.json" => {
                let fixture: CentroidFixture = read(name);
                for case in &fixture.cases {
                    let found = centroid(&turns(&case.turns), &case.speaker);
                    match (&found, &case.expected) {
                        (Some(found), Some(expected)) => {
                            assert_eq!(found.len(), expected.len(), "{name}");
                            for (f, e) in found.iter().zip(expected) {
                                assert!((f - e).abs() < 1e-6, "{name}: {found:?} vs {expected:?}");
                            }
                        }
                        (None, None) => {}
                        _ => panic!("{name}: {found:?} vs {:?}", case.expected),
                    }
                }
            }
            "prints.json" => {
                let fixture: PrintsFixture = read(name);
                let p = &fixture.params;
                for case in &fixture.spans {
                    let turn = Turn {
                        speaker: "A".into(),
                        start: case.start,
                        end: case.end,
                        print: None,
                    };
                    assert_eq!(
                        print_span(&turn, p.min_print_s, p.print_max_s),
                        case.span,
                        "{name}: {} to {} s",
                        case.start,
                        case.end
                    );
                }
                for case in &fixture.embeddings {
                    let embedding: Vec<f32> = case
                        .embedding
                        .iter()
                        .map(|x| x.unwrap_or(f32::NAN))
                        .collect();
                    assert_eq!(print_of(&embedding), case.print, "{name}: {embedding:?}");
                }
            }
            link if link.starts_with("link-") => {
                let fixture: LinkFixture = read(name);
                let before: Vec<Vec<Turn>> = fixture.parts.iter().map(|part| turns(part)).collect();
                let after = linking_parts(before.clone(), fixture.min_similarity);
                let speakers: Vec<&str> = after.iter().map(|t| t.speaker.as_str()).collect();
                assert_eq!(speakers, fixture.expected, "{name}");
                for (a, b) in after.iter().zip(before.iter().flatten()) {
                    assert_eq!(
                        (a.start, a.end, &a.print),
                        (b.start, b.end, &b.print),
                        "{name}: turns keep their times and prints"
                    );
                }
                linked += 1;
            }
            "q15.json" => {
                let fixture: Q15Fixture = read(name);
                for case in &fixture.cases {
                    assert_eq!(
                        quantize_q15(&case.unit),
                        case.q15,
                        "{name}: {:?}",
                        case.unit
                    );
                }
            }
            _ => {
                let fixture: MergeFixture = read(name);
                let params = FragmentParams {
                    longest_s: fixture.params.longest_s,
                    total_s: fixture.params.total_s,
                    share: fixture.params.share,
                };
                let before = turns(&fixture.turns);
                let after = merging_fragments(before.clone(), &params);
                let speakers: Vec<&str> = after.iter().map(|t| t.speaker.as_str()).collect();
                assert_eq!(speakers, fixture.expected, "{name}");
                for (a, b) in after.iter().zip(&before) {
                    assert_eq!(
                        (a.start, a.end),
                        (b.start, b.end),
                        "{name}: turn times never change"
                    );
                }
                merged += 1;
            }
        }
    }
    assert_eq!((merged, linked), (6, 4), "{names:?}");
}
