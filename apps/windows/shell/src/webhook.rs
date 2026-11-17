// Spec: docs/specs/webhook.md
//! The user's webhook (R1 to R4): its address, a secret kept only in Credential Manager with its host as the user name,
//! its format in `settings.json`, the test, and a ready call sent to it on a click.

use crate::credentials;
use crate::notes::NotesState;
use crate::strings::s;
use delia_core::markdown::{clock, minutes};
use delia_net::summary::{SendError, SendLimits, WireRequest, send};
use delia_net::webhook::{Call, CallLine, Format, payload, webhook_host, webhook_url};
use delia_store::settings::save_settings;
use delia_store::summary_file::Loaded;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::sync::{Arc, LazyLock};
use tauri::State;

/// `shared/config/webhook.json`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    slack_chars: usize,
    request_seconds: u64,
    max_answer_bytes: u64,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/webhook.json"))
        .expect("shared/config/webhook.json is valid; a test parses it")
});

/// R1: the credential that holds the address.
fn target() -> String {
    credentials::named("webhook")
}

/// R1, R3: what Settings and the note page show: the address's host, never the address, and the format.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WebhookView {
    host: Option<String>,
    format: &'static str,
}

fn format_of(state: &NotesState) -> Format {
    let settings = state.settings.lock().unwrap();
    settings
        .webhook_format
        .as_deref()
        .and_then(Format::parse)
        .unwrap_or(Format::Json)
}

#[tauri::command(async)]
pub fn webhook_get(state: State<NotesState>) -> Result<WebhookView, String> {
    let saved = credentials::read(&target()).map_err(|e| s::webhook_error_key(&e.to_string()))?;
    Ok(WebhookView {
        host: saved.map(|saved| saved.host),
        format: format_of(&state).name(),
    })
}

/// R1: saves the address, taken by `webhook_url`, in Credential Manager for its host; an empty one keeps the saved
/// one. The format is saved in `settings.json` before it is taken (recording R28).
#[tauri::command(async)]
pub fn webhook_set(state: State<NotesState>, url: String, format: String) -> Result<(), String> {
    let format = Format::parse(&format).ok_or_else(|| s::error_unexpected("format"))?;
    if !url.trim().is_empty() {
        let url = webhook_url(&url).map_err(|e| s::webhook_error_url(e.code()))?;
        let host = webhook_host(&url).ok_or_else(|| s::webhook_error_url("invalid"))?;
        credentials::save(&target(), &url, &host)
            .map_err(|e| s::webhook_error_key(&e.to_string()))?;
    }
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.webhook_format = Some(format.name().to_string());
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    Ok(())
}

/// R1: removes the address; removing one that is not there is no error.
#[tauri::command(async)]
pub fn webhook_clear() -> Result<(), String> {
    credentials::delete(&target()).map_err(|e| s::webhook_error_key(&e.to_string()))
}

/// R4: posts `body` to the saved address.
fn post(body: Value) -> Result<(), String> {
    let Some(saved) =
        credentials::read(&target()).map_err(|e| s::webhook_error_key(&e.to_string()))?
    else {
        return Err(s::webhook_error_none());
    };
    post_to(&saved.key, &saved.host, body)
}

/// R4: posts `body` to `address`, only to the host it was saved for; a 2xx is done, anything else says why.
fn post_to(address: &str, host: &str, body: Value) -> Result<(), String> {
    // The address is used as R1 takes it now; one that no longer passes, or names another host, is not sent to.
    let url = webhook_url(address).map_err(|e| s::webhook_error_url(e.code()))?;
    if webhook_host(&url).as_deref() != Some(host) {
        return Err(s::webhook_error_url("host"));
    }
    let request = WireRequest {
        url,
        headers: vec![("content-type", "application/json".to_string())],
        body,
    };
    let limits = SendLimits {
        request_seconds: CONFIG.request_seconds,
        max_answer_bytes: CONFIG.max_answer_bytes,
    };
    match send(&request, &limits) {
        Ok((200..=299, _)) => Ok(()),
        Ok((status, _)) => Err(s::webhook_error_status(&status.to_string())),
        Err(SendError::Insecure) => Err(s::webhook_error_url("insecure")),
        Err(e) => Err(s::webhook_error_send(e.code())),
    }
}

/// R3: the test's body: one fixed line, with no call content.
fn test_body(format: Format, line: &str) -> Value {
    match format {
        Format::Json => json!({ "test": true, "text": line }),
        Format::Slack => json!({ "text": line }),
    }
}

/// R3: sends one fixed line, with no call content.
#[tauri::command]
pub async fn webhook_test(state: State<'_, NotesState>) -> Result<(), String> {
    let body = test_body(format_of(&state), &s::webhook_test_line());
    tauri::async_runtime::spawn_blocking(move || post(body))
        .await
        .map_err(|e| e.to_string())?
}

/// R4: sends a ready call, as the saved note, summary and meeting file hold it, in the saved format.
#[tauri::command]
pub async fn notes_webhook(state: State<'_, NotesState>, id: String) -> Result<(), String> {
    let format = format_of(&state);
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || {
        let Some(note) = notes.get(&id) else {
            return Err(s::notes_error_gone());
        };
        if note.status != delia_core::note::NoteStatus::Ready {
            return Err(s::notes_error_changed());
        }
        let store = notes.store();
        let summary = match store.load_summary(&id) {
            Ok(Loaded::File(file)) => file.summary.map(|s| s.text),
            _ => None,
        };
        let meeting = store.read_meeting(&id).ok().flatten().unwrap_or_default();
        let name = |speaker: &str| {
            note.speakers
                .iter()
                .find(|s| s.id == speaker)
                .map_or(speaker.to_string(), |s| s.name.clone())
        };
        let names: Vec<String> = note.lines.iter().map(|l| name(&l.speaker)).collect();
        let call = Call {
            title: &note.title,
            start: &note.start_local,
            start_ms: note.start_ms,
            minutes: u64::try_from(minutes(note.start_ms, note.end_ms)).unwrap_or(u64::MAX),
            people: &meeting.attendees,
            agenda: meeting.agenda.as_deref(),
            my_notes: &note.my_notes,
            summary: summary.as_deref(),
            lines: note
                .lines
                .iter()
                .zip(&names)
                .map(|(l, speaker)| CallLine {
                    speaker,
                    start: clock(l.start_ms),
                    start_ms: l.start_ms,
                    text: &l.text,
                })
                .collect(),
        };
        post(payload(
            &call,
            format,
            &s::export_minutes(),
            CONFIG.slack_chars,
        ))
    })
    .await
    .map_err(|e| e.to_string())?
}

#[cfg(test)]
mod tests {
    use super::{CONFIG, post_to, test_body};
    use delia_net::webhook::Format;
    use serde_json::json;
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;
    use std::sync::mpsc;

    #[test]
    fn the_webhook_config_is_read() {
        assert!(
            CONFIG.slack_chars > 0 && CONFIG.request_seconds > 0 && CONFIG.max_answer_bytes > 0
        );
    }

    // spec: webhook R3
    #[test]
    fn the_test_is_one_fixed_line_in_the_format() {
        assert_eq!(
            test_body(Format::Json, "hi"),
            json!({"test": true, "text": "hi"})
        );
        assert_eq!(test_body(Format::Slack, "hi"), json!({"text": "hi"}));
    }

    /// A webhook on 127.0.0.1 answering each POST with `status`; it reports each request's content type and body.
    fn hook(status: &'static str) -> (String, mpsc::Receiver<(String, serde_json::Value)>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!(
            "http://{}/hooks/catch/1/abc?token=t",
            listener.local_addr().unwrap()
        );
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let (mut length, mut kind) = (0, String::new());
                loop {
                    let mut line = String::new();
                    reader.read_line(&mut line).unwrap();
                    let lower = line.to_ascii_lowercase();
                    if let Some(v) = lower.strip_prefix("content-length:") {
                        length = v.trim().parse().unwrap();
                    }
                    if let Some(v) = lower.strip_prefix("content-type:") {
                        kind = v.trim().to_string();
                    }
                    if line == "\r\n" {
                        break;
                    }
                }
                let mut sent = vec![0; length];
                reader.read_exact(&mut sent).unwrap();
                let _ = tx.send((kind, serde_json::from_slice(&sent).unwrap()));
                let head = format!(
                    "HTTP/1.1 {status}\r\nLocation: http://127.0.0.1:1/x\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                );
                let _ = stream.write_all(head.as_bytes());
            }
        });
        (url, rx)
    }

    // spec: webhook R4
    #[test]
    fn a_call_goes_as_a_json_post_to_the_saved_host_and_only_a_2xx_is_sent() {
        let (url, sent) = hook("200 OK");
        assert_eq!(post_to(&url, "127.0.0.1", json!({"title": "Call"})), Ok(()));
        let (kind, body) = sent.recv().unwrap();
        assert_eq!(kind, "application/json");
        assert_eq!(body, json!({"title": "Call"}));
        // Another host than the one it was saved for: nothing goes.
        assert!(post_to(&url, "example.com", json!({})).is_err());
        assert!(sent.try_recv().is_err());
        // A refusal, and a redirect, which is not followed, each say why.
        let (refusing, _seen) = hook("500 Internal Server Error");
        assert!(
            post_to(&refusing, "127.0.0.1", json!({}))
                .unwrap_err()
                .contains("500")
        );
        let (moving, _moved) = hook("302 Found");
        assert!(
            post_to(&moving, "127.0.0.1", json!({}))
                .unwrap_err()
                .contains("302")
        );
    }
}
