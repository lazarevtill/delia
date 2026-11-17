// Spec: docs/specs/webhook.md
//! The user's webhook (R1 to R4): its address, a secret kept only in Credential Manager with its host as the user name,
//! its format in `settings.json`, the test, and a ready call sent to it on a click.

use crate::credentials;
use crate::notes::NotesState;
use crate::strings::s;
use delia_core::markdown::{clock, minutes};
use delia_net::summary::{SendError, SendLimits, WireRequest, send};
use delia_net::webhook::{Call, CallLine, Format, payload, webhook_host, webhook_url};
use delia_store::DataDir;
use delia_store::meeting_file::MeetingFile;
use delia_store::notes::{NoteStore, Peeked};
use delia_store::settings::{Settings, save_settings};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::sync::{Arc, LazyLock, Mutex};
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

/// R1: where the address is kept: Credential Manager in the app; the tests keep it in memory, so they never write the
/// user's Credential Manager.
pub(crate) trait Keys {
    fn read(&self, target: &str) -> std::io::Result<Option<credentials::Saved>>;
    fn save(&self, target: &str, key: &str, host: &str) -> std::io::Result<()>;
    fn delete(&self, target: &str) -> std::io::Result<()>;
}

/// Credential Manager.
struct System;

impl Keys for System {
    fn read(&self, target: &str) -> std::io::Result<Option<credentials::Saved>> {
        credentials::read(target)
    }
    fn save(&self, target: &str, key: &str, host: &str) -> std::io::Result<()> {
        credentials::save(target, key, host)
    }
    fn delete(&self, target: &str) -> std::io::Result<()> {
        credentials::delete(target)
    }
}

/// R4: the webhook's revision, one more at each Save or Remove, held while the address and the format change or are
/// taken for a send, so a send goes only as the page showed it before the click.
static REVISION: Mutex<u64> = Mutex::new(0);

/// R1, R3, R4: what Settings and the note page show: the address's host, never the address, the format, and the
/// revision they were read at.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WebhookView {
    host: Option<String>,
    format: &'static str,
    revision: u64,
}

fn format_of(settings: &Mutex<Settings>) -> Format {
    let settings = settings.lock().unwrap();
    settings
        .webhook_format
        .as_deref()
        .and_then(Format::parse)
        .unwrap_or(Format::Json)
}

fn key_error(e: std::io::Error) -> String {
    s::webhook_error_key(&e.to_string())
}

#[tauri::command(async)]
pub fn webhook_get(state: State<NotesState>) -> Result<WebhookView, String> {
    let revision = REVISION.lock().unwrap();
    let saved = credentials::read(&target()).map_err(key_error)?;
    Ok(WebhookView {
        host: saved.map(|saved| saved.host),
        format: format_of(&state.settings).name(),
        revision: *revision,
    })
}

/// R1: saves the address, taken by `webhook_url`, in Credential Manager for its host; an empty one keeps the saved
/// one. The format is saved in `settings.json` before it is taken (recording R28).
#[tauri::command(async)]
pub fn webhook_set(state: State<NotesState>, url: String, format: String) -> Result<(), String> {
    set(
        &System,
        &target(),
        &state.settings,
        &state.data_dir,
        &url,
        &format,
    )
}

/// R1: `webhook_set` on the credential `target`; when the format cannot be saved, the address saved before is put
/// back, so the address and the format a send takes stay the pair Settings shows.
fn set(
    keys: &dyn Keys,
    target: &str,
    settings: &Mutex<Settings>,
    dir: &DataDir,
    url: &str,
    format: &str,
) -> Result<(), String> {
    let format = Format::parse(format).ok_or_else(|| s::error_unexpected("format"))?;
    let typed = match url.trim() {
        "" => None,
        url => {
            let url = webhook_url(url).map_err(|e| s::webhook_error_url(e.code()))?;
            let host = webhook_host(&url).ok_or_else(|| s::webhook_error_url("invalid"))?;
            Some((url, host))
        }
    };
    // A refused address changed nothing: only a write moves the revision on.
    let mut revision = REVISION.lock().unwrap();
    *revision += 1;
    let mut settings = settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.webhook_format = Some(format.name().to_string());
    let mut before = None;
    if let Some((url, host)) = typed {
        before = Some(keys.read(target).map_err(key_error)?);
        keys.save(target, &url, &host).map_err(key_error)?;
    }
    if let Err(e) = save_settings(dir, &changed) {
        let put_back = match before {
            Some(Some(saved)) => keys.save(target, &saved.key, &saved.host),
            Some(None) => keys.delete(target),
            None => Ok(()),
        };
        if let Err(e) = put_back {
            delia_core::log::log(
                "the webhook address saved before could not be put back",
                &[("error", &e)],
            );
        }
        return Err(s::settings_error_save(&e.to_string()));
    }
    *settings = changed;
    Ok(())
}

/// R1: removes the address; removing one that is not there is no error.
#[tauri::command(async)]
pub fn webhook_clear() -> Result<(), String> {
    let mut revision = REVISION.lock().unwrap();
    *revision += 1;
    credentials::delete(&target()).map_err(key_error)
}

/// R4: the saved address and format, while they are still those of revision `shown`.
fn taken(
    keys: &dyn Keys,
    target: &str,
    settings: &Mutex<Settings>,
    shown: u64,
) -> Result<(credentials::Saved, Format), String> {
    let revision = REVISION.lock().unwrap();
    if *revision != shown {
        return Err(s::webhook_error_changed());
    }
    let Some(saved) = keys.read(target).map_err(key_error)? else {
        return Err(s::webhook_error_none());
    };
    Ok((saved, format_of(settings)))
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
    let format = format_of(&state.settings);
    tauri::async_runtime::spawn_blocking(move || {
        let Some(saved) = credentials::read(&target()).map_err(key_error)? else {
            return Err(s::webhook_error_none());
        };
        post_to(
            &saved.key,
            &saved.host,
            test_body(format, &s::webhook_test_line()),
        )
    })
    .await
    .map_err(|e| e.to_string())?
}

/// R4: the call's summary and meeting file as saved: none when there is no file, and an error, so nothing is sent,
/// when one is there but cannot be read, is not valid or was written by a newer version.
fn saved_parts(store: &NoteStore, id: &str) -> Result<(Option<String>, MeetingFile), String> {
    let read_error = |e: std::io::Error| s::webhook_error_read(&e.to_string());
    let summary = match store.peek_summary(id).map_err(read_error)? {
        Peeked::Missing => None,
        Peeked::File(file) => file.summary.map(|summary| summary.text),
        Peeked::Unreadable => return Err(s::webhook_error_read("summary.json")),
    };
    let meeting = match store.peek_meeting(id).map_err(read_error)? {
        Peeked::Missing => MeetingFile::default(),
        Peeked::File(file) => file,
        Peeked::Unreadable => return Err(s::webhook_error_read("meeting.json")),
    };
    Ok((summary, meeting))
}

/// R4: sends a ready call, as the saved note, summary and meeting file hold it, to the address and in the format of
/// revision `revision`, the one the page showed; a file that cannot be read sends nothing.
#[tauri::command]
pub async fn notes_webhook(
    state: State<'_, NotesState>,
    id: String,
    revision: u64,
) -> Result<(), String> {
    let (saved, format) = taken(&System, &target(), &state.settings, revision)?;
    let notes = Arc::clone(&state.notes);
    tauri::async_runtime::spawn_blocking(move || {
        let Some(note) = notes.get(&id) else {
            return Err(s::notes_error_gone());
        };
        if note.status != delia_core::note::NoteStatus::Ready {
            return Err(s::notes_error_changed());
        }
        let store = notes.store();
        let (summary, meeting) = saved_parts(store, &id)?;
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
        post_to(
            &saved.key,
            &saved.host,
            payload(&call, format, &s::export_minutes(), CONFIG.slack_chars),
        )
    })
    .await
    .map_err(|e| e.to_string())?
}

#[cfg(test)]
mod tests {
    use super::{CONFIG, Keys, REVISION, post_to, saved_parts, set, taken, test_body};
    use crate::credentials;
    use delia_net::webhook::Format;
    use delia_store::DataDir;
    use delia_store::settings::Settings;
    use serde_json::json;
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;
    use std::sync::{Mutex, mpsc};

    /// The tests that change the revision run one at a time.
    static SERIAL: Mutex<()> = Mutex::new(());

    /// Saved addresses in memory, by credential name.
    #[derive(Default)]
    struct Memory(Mutex<std::collections::HashMap<String, (String, String)>>);

    impl Keys for Memory {
        fn read(&self, target: &str) -> std::io::Result<Option<credentials::Saved>> {
            Ok(self
                .0
                .lock()
                .unwrap()
                .get(target)
                .map(|(key, host)| credentials::Saved {
                    key: key.clone(),
                    host: host.clone(),
                }))
        }
        fn save(&self, target: &str, key: &str, host: &str) -> std::io::Result<()> {
            self.0
                .lock()
                .unwrap()
                .insert(target.to_string(), (key.to_string(), host.to_string()));
            Ok(())
        }
        fn delete(&self, target: &str) -> std::io::Result<()> {
            self.0.lock().unwrap().remove(target);
            Ok(())
        }
    }

    /// A credential name and a data folder of the test's own, the folder removed again by it.
    fn throwaway(name: &str) -> (String, DataDir) {
        let target = format!("webhook-{name}");
        let root =
            std::env::temp_dir().join(format!("delia-webhook-{}-{name}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        std::fs::create_dir_all(&root).unwrap();
        (target, DataDir::at(root).unwrap())
    }

    // spec: webhook R1
    #[test]
    fn an_address_whose_format_cannot_be_saved_puts_back_the_one_saved_before() {
        let _serial = SERIAL.lock().unwrap();
        let (target, dir) = throwaway("put-back");
        let keys = Memory::default();
        // Settings read from a file another program held are never saved (recording R28).
        let held = Mutex::new(Settings {
            unreadable: true,
            ..Settings::default()
        });
        keys.save(
            &target,
            "https://hooks.example.com/old",
            "hooks.example.com",
        )
        .unwrap();
        assert!(
            set(
                &keys,
                &target,
                &held,
                &dir,
                "https://other.example.org/new",
                "slack"
            )
            .is_err()
        );
        let saved = keys.read(&target).unwrap().unwrap();
        assert_eq!(
            (saved.key.as_str(), saved.host.as_str()),
            ("https://hooks.example.com/old", "hooks.example.com")
        );
        keys.delete(&target).unwrap();
        assert!(
            set(
                &keys,
                &target,
                &held,
                &dir,
                "https://other.example.org/new",
                "slack"
            )
            .is_err()
        );
        assert!(keys.read(&target).unwrap().is_none());
        let _ = std::fs::remove_dir_all(dir.root());
    }

    // spec: webhook R4
    #[test]
    fn a_side_file_that_is_there_but_cannot_be_read_sends_nothing() {
        let root = std::env::temp_dir().join(format!("delia-webhook-{}-sides", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let store = delia_store::notes::NoteStore::at(root.clone()).unwrap();
        let id = store.create(1_762_070_400_000).unwrap();
        let (summary, meeting) = saved_parts(&store, &id).unwrap();
        assert!(
            summary.is_none() && meeting.attendees.is_empty(),
            "no files: nothing to add"
        );
        for file in ["summary.json", "meeting.json"] {
            std::fs::write(root.join(&id).join(file), "{not json").unwrap();
            assert!(
                saved_parts(&store, &id).unwrap_err().contains(file),
                "{file}"
            );
            std::fs::write(root.join(&id).join(file), "{\"version\": 99}").unwrap();
            assert!(
                saved_parts(&store, &id).is_err(),
                "{file} of a newer version"
            );
            std::fs::remove_file(root.join(&id).join(file)).unwrap();
        }
        let _ = std::fs::remove_dir_all(root);
    }

    // spec: webhook R4
    #[test]
    fn a_send_goes_only_as_the_page_showed_the_webhook() {
        let _serial = SERIAL.lock().unwrap();
        let (target, dir) = throwaway("revision");
        let keys = Memory::default();
        let settings = Mutex::new(Settings::default());
        set(
            &keys,
            &target,
            &settings,
            &dir,
            "https://hooks.example.com/a",
            "slack",
        )
        .unwrap();
        let shown = *REVISION.lock().unwrap();
        let (saved, format) = taken(&keys, &target, &settings, shown).unwrap();
        assert_eq!(
            (saved.host.as_str(), format),
            ("hooks.example.com", Format::Slack)
        );
        // A refused address changes nothing, so what the page showed still holds.
        assert!(
            set(
                &keys,
                &target,
                &settings,
                &dir,
                "ftp://hooks.example.com/b",
                "json"
            )
            .is_err()
        );
        assert!(taken(&keys, &target, &settings, shown).is_ok());
        // Saved again after the page showed it, to JSON: what was shown no longer holds, and nothing is taken.
        set(&keys, &target, &settings, &dir, "", "json").unwrap();
        assert!(taken(&keys, &target, &settings, shown).is_err());
        let now = *REVISION.lock().unwrap();
        assert_eq!(
            taken(&keys, &target, &settings, now).unwrap().1,
            Format::Json
        );
        keys.delete(&target).unwrap();
        let _ = std::fs::remove_dir_all(dir.root());
    }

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
