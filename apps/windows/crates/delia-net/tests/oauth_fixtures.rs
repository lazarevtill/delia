// Spec: docs/specs/calendar.md
// Replays shared/fixtures/calendar/oauth.json and read.json through the Google sign-in's and reads' pure rules.

use delia_net::google::{
    Client, Token, Window, auth_url, base64url, challenge, events_url, exchange_form,
    read_redirect, refresh_form, revoke_form, token_answer,
};
use serde_json::Value;

fn fixture() -> Value {
    serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/calendar/oauth.json"
    ))
    .unwrap()
}

// spec: calendar R7
// spec: calendar R8
#[test]
fn every_read_address_and_token_form_matches_the_fixture() {
    let f: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/calendar/read.json"
    ))
    .unwrap();
    let events = f["eventsUrl"].as_str().unwrap();
    for case in f["reads"].as_array().unwrap() {
        let window = Window {
            from_ms: case["fromMs"].as_i64().unwrap(),
            to_ms: case["toMs"].as_i64().unwrap(),
            max: case["max"].as_u64().unwrap() as u32,
            max_pages: 1,
        };
        assert_eq!(
            events_url(events, &window, case["page"].as_str()),
            case["url"].as_str().unwrap()
        );
    }
    let s = |case: &Value, k: &str| case[k].as_str().unwrap().to_string();
    let e = &f["exchange"];
    let client = Client {
        id: &s(e, "clientId"),
        secret: &s(e, "clientSecret"),
    };
    assert_eq!(
        exchange_form(&s(e, "code"), &client, &s(e, "redirect"), &s(e, "verifier")),
        s(e, "form")
    );
    let r = &f["refresh"];
    assert_eq!(refresh_form(&client, &s(r, "refresh")), s(r, "form"));
    let v = &f["revoke"];
    assert_eq!(revoke_form(&s(v, "token")), s(v, "form"));
}

// spec: calendar R5
#[test]
fn the_sign_in_address_and_its_challenge_match_the_fixture() {
    let f = fixture();
    for case in f["base64url"].as_array().unwrap() {
        let bytes: Vec<u8> = case["bytes"]
            .as_array()
            .unwrap()
            .iter()
            .map(|b| b.as_u64().unwrap() as u8)
            .collect();
        assert_eq!(
            base64url(&bytes),
            case["text"].as_str().unwrap(),
            "{bytes:?}"
        );
    }
    for case in f["challenge"].as_array().unwrap() {
        assert_eq!(
            challenge(case["verifier"].as_str().unwrap()),
            case["challenge"].as_str().unwrap()
        );
    }
    for case in f["authUrl"].as_array().unwrap() {
        let s = |k: &str| case[k].as_str().unwrap();
        assert_eq!(
            auth_url(
                s("authUrl"),
                s("clientId"),
                s("redirect"),
                s("scope"),
                s("challenge"),
                s("state")
            ),
            s("url")
        );
    }
}

// spec: calendar R5
#[test]
fn only_this_sign_in_s_redirect_gives_a_code() {
    for case in fixture()["redirect"].as_array().unwrap() {
        let line = case["line"].as_str().unwrap();
        let got = read_redirect(line, case["state"].as_str().unwrap());
        match case["code"].as_str() {
            Some(code) => assert_eq!(got, Ok(code.to_string()), "{line}"),
            None => assert_eq!(
                got.map_err(|e| e.code()),
                Err(case["error"].as_str().unwrap()),
                "{line}"
            ),
        }
    }
}

// spec: calendar R6
#[test]
fn every_token_answer_means_what_the_fixture_says() {
    for case in fixture()["token"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let body = match &case["body"] {
            Value::String(text) => text.clone().into_bytes(),
            other => other.to_string().into_bytes(),
        };
        let got = token_answer(case["status"].as_u64().unwrap() as u16, &body);
        let expected = &case["expected"];
        match expected["error"].as_str() {
            Some(code) => assert_eq!(got.map_err(|e| e.code()), Err(code), "{name}"),
            None => assert_eq!(
                got,
                Ok(Token {
                    access: expected["access"].as_str().unwrap().to_string(),
                    expires_in: expected["expiresIn"].as_u64().unwrap(),
                    refresh: expected["refresh"].as_str().map(str::to_string),
                }),
                "{name}"
            ),
        }
    }
}
