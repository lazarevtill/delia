// Spec: docs/specs/mcp.md
//! Settings › AI apps (R1): the local MCP server's switch, and what to paste into an AI app to connect it, with the
//! path of `delia-mcp.exe` beside the running `delia.exe`. Delia never edits another program's files.

use crate::notes::NotesState;
use crate::strings::s;
use delia_store::settings::{mcp_server_on, save_settings};
use serde::{Deserialize, Serialize};
use std::path::Path;
use std::sync::LazyLock;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Setup {
    exe: String,
    claude_code: String,
    json: String,
}

#[derive(Deserialize)]
struct Config {
    setup: Setup,
}

static SETUP: LazyLock<Setup> = LazyLock::new(|| {
    serde_json::from_str::<Config>(include_str!("../../../../shared/config/mcp.json"))
        .expect("shared/config/mcp.json holds setup; a test reads it")
        .setup
});

/// The switch and the two setup texts.
#[derive(Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct McpView {
    on: bool,
    claude_code: String,
    json: String,
}

/// R1: the switch as the server reads it from `settings.json`, also in a launch that could not read the file and so
/// holds the defaults, and the setup texts.
#[tauri::command(async)]
pub fn mcp_get(state: tauri::State<NotesState>) -> Result<McpView, String> {
    view(mcp_server_on(state.data_dir.root()))
}

/// R1: the switch, saved first and only then taken, so a choice that cannot be saved changes nothing (recording
/// R28). The server reads it at its next tool call.
#[tauri::command(async)]
pub fn mcp_set(state: tauri::State<NotesState>, on: bool) -> Result<McpView, String> {
    {
        let mut settings = state.settings.lock().unwrap();
        let mut changed = settings.clone();
        changed.mcp_server = on;
        save_settings(&state.data_dir, &changed)
            .map_err(|e| s::settings_error_save(&e.to_string()))?;
        *settings = changed;
    }
    view(on)
}

fn view(on: bool) -> Result<McpView, String> {
    let exe = std::env::current_exe().map_err(|e| s::error_unexpected(&e.to_string()))?;
    Ok(texts(on, &exe.with_file_name(&SETUP.exe)))
}

/// R1: `{0}` is the program's path, written as a JSON string in the JSON entry.
fn texts(on: bool, program: &Path) -> McpView {
    let path = program.display().to_string();
    let quoted = serde_json::Value::String(path.clone()).to_string();
    McpView {
        on,
        claude_code: SETUP.claude_code.replace("{0}", &path),
        json: SETUP.json.replace("{0}", &quoted),
    }
}

#[cfg(test)]
mod tests {
    use super::texts;
    use std::path::Path;

    // spec: mcp R1
    #[test]
    fn the_setup_texts_name_the_program_beside_delia() {
        let view = texts(true, Path::new(r"C:\Program Files\Delia\delia-mcp.exe"));
        assert_eq!(
            view.claude_code,
            r#"claude mcp add --scope user delia -- "C:\Program Files\Delia\delia-mcp.exe""#
        );
        let entry: serde_json::Value = serde_json::from_str(&view.json).unwrap();
        assert_eq!(
            entry["mcpServers"]["delia"]["command"],
            r"C:\Program Files\Delia\delia-mcp.exe"
        );
    }
}
