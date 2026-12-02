// Spec: docs/specs/playback.md
//! A call's kept audio heard in the window (R1): the two tracks served as one WAV by the `scheme` of
//! `shared/config/playback.json`, a part at a time, never written; and a clip of it saved where the user says (R4).

use crate::export;
use crate::notes::{NotesState, export_file_name};
use crate::strings::s;
use delia_audio::mix::Tracks;
use delia_core::note::SourceKind;
use delia_core::playback::byte_range;
use serde::Deserialize;
use std::sync::{Arc, LazyLock};
use tauri::http::{Request, Response, StatusCode, header};
use tauri::{AppHandle, Manager, State, UriSchemeResponder};

/// `shared/config/playback.json`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    scheme: String,
    max_part_bytes: u64,
    clip_part_seconds: u64,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/playback.json"))
        .expect("shared/config/playback.json is valid; a test parses it")
});

/// R4: the samples a clip is mixed and written by at a time; a call's copy too (recording R47).
pub(crate) fn clip_part() -> usize {
    (CONFIG.clip_part_seconds * u64::from(delia_audio::SAMPLE_RATE)) as usize
}

/// R1: the scheme the window asks for a call's audio by.
pub fn scheme() -> &'static str {
    &CONFIG.scheme
}

/// R1: answers a request for `/<note id>` on its own thread, as reading and mixing the tracks takes a moment.
pub fn serve(app: &AppHandle, request: Request<Vec<u8>>, responder: UriSchemeResponder) {
    let app = app.clone();
    let spawned = std::thread::Builder::new()
        .name("delia-playback".into())
        .spawn(move || responder.respond(answer(&app, &request)));
    if spawned.is_err() {
        delia_core::log::log("could not answer a request for a call's audio", &[]);
    }
}

fn status(code: StatusCode) -> Response<Vec<u8>> {
    let mut response = Response::new(Vec::new());
    *response.status_mut() = code;
    response
}

/// R1: the bytes of the mixed call a request's `Range` asks for: 206 with them, 200 with the whole without a range,
/// 416 for a range that cannot be served, 404 for a note that is not there or whose audio is no longer kept.
fn answer(app: &AppHandle, request: &Request<Vec<u8>>) -> Response<Vec<u8>> {
    let state = app.state::<NotesState>();
    let id = request.uri().path().trim_start_matches('/');
    // Only an id of a note in the list reaches the store, so no request names a path of its own.
    if state.notes.note_status(id).is_none() {
        return status(StatusCode::NOT_FOUND);
    }
    let store = state.notes.store();
    let Ok(tracks) = Tracks::open(
        &store.audio_path(id, SourceKind::Microphone),
        &store.audio_path(id, SourceKind::System),
    ) else {
        return status(StatusCode::NOT_FOUND);
    };
    // Checked once the tracks are open: a sweep before it is seen here, and one after takes nothing from them.
    if !state.notes.audio_kept(id) {
        return status(StatusCode::NOT_FOUND);
    }
    let Ok(total) = tracks.wav_len() else {
        return status(StatusCode::NOT_FOUND);
    };
    let range = request
        .headers()
        .get(header::RANGE)
        .and_then(|value| value.to_str().ok());
    let Some((start, end, partial)) = byte_range(range, total, CONFIG.max_part_bytes) else {
        let mut response = status(StatusCode::RANGE_NOT_SATISFIABLE);
        if let Ok(value) = format!("bytes */{total}").parse() {
            response.headers_mut().insert(header::CONTENT_RANGE, value);
        }
        return response;
    };
    let Ok(bytes) = tracks.wav_bytes(start, end) else {
        return status(StatusCode::NOT_FOUND);
    };
    let mut builder = Response::builder()
        .status(if partial {
            StatusCode::PARTIAL_CONTENT
        } else {
            StatusCode::OK
        })
        .header(header::CONTENT_TYPE, "audio/wav")
        .header(header::ACCEPT_RANGES, "bytes")
        .header(header::CONTENT_LENGTH, bytes.len());
    if partial {
        builder = builder.header(
            header::CONTENT_RANGE,
            format!("bytes {start}-{end}/{total}"),
        );
    }
    builder
        .body(bytes)
        .unwrap_or_else(|_| status(StatusCode::INTERNAL_SERVER_ERROR))
}

/// R4: saves the mixed call from `start_ms` to `end_ms` as a WAV where the Save As dialog says; `None` when the user
/// cancels. Refused while the note's audio is not kept.
#[tauri::command]
pub async fn notes_save_clip(
    app: AppHandle,
    state: State<'_, NotesState>,
    id: String,
    start_ms: u64,
    end_ms: u64,
) -> Result<Option<String>, String> {
    let notes = Arc::clone(&state.notes);
    let owner = app
        .get_webview_window("main")
        .and_then(|window| window.hwnd().ok())
        .map(|hwnd| hwnd.0 as isize)
        .unwrap_or(0);
    tauri::async_runtime::spawn_blocking(move || {
        let Some(note) = notes.get(&id) else {
            return Err(s::notes_error_gone());
        };
        if !notes.audio_kept(&id) || end_ms <= start_ms {
            return Err(s::playback_gone());
        }
        let name = export_file_name(&note.title);
        let name = format!("{}.wav", name.strip_suffix(".md").unwrap_or(&name));
        let Some(path) = export::choose_path(owner, &name, &s::playback_clip(), export::Kind::Wave)
            .map_err(|e| s::playback_clip_failed(&e))?
        else {
            return Ok(None);
        };
        // The tracks are held open first, then the audio is checked to be still kept: the dialog may have stood open
        // while another note's end swept this one's, and a sweep after this takes nothing from the open tracks.
        let store = notes.store();
        let tracks = Tracks::open(
            &store.audio_path(&id, SourceKind::Microphone),
            &store.audio_path(&id, SourceKind::System),
        )
        .map_err(|e| s::playback_clip_failed(&e.to_string()))?;
        if !notes.audio_kept(&id) {
            return Err(s::playback_gone());
        }
        tracks
            .write_clip(start_ms, end_ms, clip_part(), &path)
            .map_err(|e| s::playback_clip_failed(&e.to_string()))?;
        Ok(Some(path.to_string_lossy().into_owned()))
    })
    .await
    .map_err(|e| e.to_string())?
}

#[cfg(test)]
mod tests {
    use super::{CONFIG, clip_part};

    #[test]
    fn the_playback_config_is_read() {
        assert!(!CONFIG.scheme.is_empty() && CONFIG.max_part_bytes > 0 && clip_part() > 0);
    }
}
