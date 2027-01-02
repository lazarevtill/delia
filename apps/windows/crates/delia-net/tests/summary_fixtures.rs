// Spec: docs/specs/summary.md
// Replays shared/fixtures/summary/url.json and protocol.json through the wire rules of delia-net.

use delia_net::summary::{
    AnthropicConfig, Failure, Protocol, answer, anthropic_request, base_url, edited_base,
    openai_request, responses_request,
};
use serde_json::Value;
use std::collections::BTreeMap;

fn fixture(name: &str) -> Value {
    let path = format!(
        "{}/../../../../shared/fixtures/summary/{name}",
        env!("CARGO_MANIFEST_DIR")
    );
    serde_json::from_str(&std::fs::read_to_string(&path).expect(&path)).expect(&path)
}

fn text(v: &Value) -> &str {
    v.as_str().unwrap()
}

// spec: summary R7
#[test]
fn every_base_url_case_is_taken_or_refused_as_the_fixture_says() {
    let cases = fixture("url.json")["cases"].as_array().unwrap().clone();
    assert!(!cases.is_empty());
    for case in cases {
        let got = base_url(text(&case["text"]));
        let expected = &case["expected"];
        match expected.get("base") {
            Some(base) => assert_eq!(got, Ok(text(base).to_string()), "{}", case["text"]),
            None => assert_eq!(
                got.map_err(|e| e.code()),
                Err(text(&expected["error"])),
                "{}",
                case["text"]
            ),
        }
    }
}

// spec: summary R12
#[test]
fn every_engine_edit_case_keeps_or_drops_the_key_as_the_fixture_says() {
    let cases = fixture("engine.json")["cases"].as_array().unwrap().clone();
    assert!(!cases.is_empty());
    for case in cases {
        let name = text(&case["name"]);
        let got = edited_base(text(&case["before"]), text(&case["text"]));
        let expected = &case["expected"];
        match expected.get("base") {
            Some(base) => assert_eq!(
                got,
                Ok((
                    text(base).to_string(),
                    expected["dropKey"].as_bool().unwrap()
                )),
                "{name}"
            ),
            None => assert_eq!(
                got.map_err(|e| e.code()),
                Err(text(&expected["error"])),
                "{name}"
            ),
        }
    }
}

// spec: summary R4 R5
#[test]
fn every_request_case_goes_on_the_wire_as_the_fixture_says() {
    let cases = fixture("protocol.json")["requests"]
        .as_array()
        .unwrap()
        .clone();
    assert!(!cases.is_empty());
    for case in cases {
        let name = text(&case["name"]);
        let key = case["key"].as_str();
        let wire = match text(&case["protocol"]) {
            "anthropic" => {
                let a = &case["anthropic"];
                let models: Vec<String> = a["fallback"]["models"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|m| text(m).to_string())
                    .collect();
                anthropic_request(
                    text(&case["base"]),
                    text(&case["model"]),
                    key,
                    text(&case["system"]),
                    text(&case["user"]),
                    &AnthropicConfig {
                        path: text(&a["path"]),
                        version: text(&a["version"]),
                        max_tokens: a["maxTokens"].as_u64().unwrap() as u32,
                        effort: text(&a["effort"]),
                        fallback_beta: text(&a["fallback"]["beta"]),
                        fallback_value: text(&a["fallback"]["value"]),
                        fallback_models: &models,
                    },
                )
            }
            "openai" => openai_request(
                text(&case["base"]),
                text(&case["openaiPath"]),
                text(&case["model"]),
                key,
                text(&case["system"]),
                text(&case["user"]),
            ),
            "responses" => responses_request(
                text(&case["base"]),
                text(&case["openaiPath"]),
                text(&case["model"]),
                key,
                text(&case["system"]),
                text(&case["user"]),
            ),
            other => panic!("{name}: unknown protocol {other}"),
        };
        let expected = &case["expected"];
        assert_eq!(wire.url, text(&expected["url"]), "{name}");
        let headers: BTreeMap<&str, &str> =
            wire.headers.iter().map(|(k, v)| (*k, v.as_str())).collect();
        let want: BTreeMap<&str, &str> = expected["headers"]
            .as_object()
            .unwrap()
            .iter()
            .map(|(k, v)| (k.as_str(), text(v)))
            .collect();
        assert_eq!(headers, want, "{name}");
        assert_eq!(headers.len(), wire.headers.len(), "{name}: no header twice");
        assert_eq!(wire.body, expected["body"], "{name}");
    }
}

// spec: summary R6
#[test]
fn every_answer_case_gives_the_text_or_the_failure_the_fixture_says() {
    let cases = fixture("protocol.json")["responses"]
        .as_array()
        .unwrap()
        .clone();
    assert!(!cases.is_empty());
    for case in cases {
        let name = text(&case["name"]);
        let protocol = match text(&case["protocol"]) {
            "anthropic" => Protocol::Anthropic,
            "openai" => Protocol::OpenAi,
            "responses" => Protocol::Responses,
            other => panic!("{name}: unknown protocol {other}"),
        };
        // A string body is sent as it is, as a server that answers with no JSON does.
        let body = match &case["body"] {
            Value::String(raw) => raw.clone().into_bytes(),
            json => serde_json::to_vec(json).unwrap(),
        };
        let got = answer(
            protocol,
            case["status"].as_u64().unwrap() as u16,
            &body,
            case["key"].as_str(),
            case["detailChars"].as_u64().unwrap() as usize,
        );
        let expected = &case["expected"];
        match expected.get("text") {
            Some(t) => assert_eq!(got, Ok(text(t).to_string()), "{name}"),
            None => assert_eq!(
                got,
                Err(Failure {
                    code: match text(&expected["error"]) {
                        "redirect" => "redirect",
                        "unauthorized" => "unauthorized",
                        "notFound" => "notFound",
                        "rateLimited" => "rateLimited",
                        "server" => "server",
                        "rejected" => "rejected",
                        "invalid" => "invalid",
                        "refused" => "refused",
                        "cut" => "cut",
                        "empty" => "empty",
                        other => panic!("{name}: unknown failure {other}"),
                    },
                    detail: expected["detail"].as_str().map(str::to_string),
                }),
                "{name}"
            ),
        }
    }
}
