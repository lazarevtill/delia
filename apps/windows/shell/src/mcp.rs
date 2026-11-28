// Spec: docs/specs/mcp.md
//! Settings › AI apps (R1): the local MCP server's switch, and a row for each AI app of `setup.clients`, the ones
//! found on this PC first. Connect runs the app's own command or opens its install link, and Copy gives what to paste
//! into it, each with the path of `delia-mcp.exe` beside the running `delia.exe`. Delia never edits another program's
//! files: the app adds Delia itself.

use crate::notes::NotesState;
use crate::strings::s;
use delia_store::settings::{mcp_server_on, save_settings};
use serde::{Deserialize, Serialize};
use std::os::windows::io::AsRawHandle;
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::LazyLock;
use tauri::{AppHandle, Manager};
use windows_sys::Win32::Foundation::WAIT_OBJECT_0;
use windows_sys::Win32::System::Registry::{
    HKEY, HKEY_CLASSES_ROOT, HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE,
};
use windows_sys::Win32::System::Threading::{
    CREATE_NO_WINDOW, CREATE_SUSPENDED, WaitForSingleObject,
};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Setup {
    exe: String,
    command_seconds: u32,
    folders: Vec<String>,
    extensions: Vec<String>,
    clients: Vec<Client>,
}

/// How an app takes Delia: its own command, its install link, or a text the user pastes into its settings.
#[derive(Deserialize, Serialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Kind {
    Command,
    Link,
    Copy,
}

/// How a link carries its payload.
#[derive(Deserialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Encoding {
    Base64,
    Percent,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Client {
    id: String,
    kind: Kind,
    /// A command app's program, found by its name with one of `extensions`.
    #[serde(default)]
    program: Option<String>,
    /// Run first, its outcome ignored: it removes Delia's own entry, so connecting again replaces it.
    #[serde(default)]
    before: Vec<String>,
    #[serde(default)]
    arguments: Vec<String>,
    /// The URL scheme a link or copy app registers, by which it is found.
    #[serde(default)]
    scheme: Option<String>,
    #[serde(default)]
    link: Option<String>,
    #[serde(default)]
    payload: Option<String>,
    #[serde(default)]
    encoding: Option<Encoding>,
    copy: String,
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

/// An app's row: whether it is on this PC, and its setup text.
#[derive(Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct Row {
    id: String,
    kind: Kind,
    found: bool,
    copy: String,
}

/// The switch and the rows.
#[derive(Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct McpView {
    on: bool,
    rows: Vec<Row>,
}

/// What a Connect did.
#[derive(Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum Connected {
    /// The app's command added Delia.
    Added,
    /// The app's command ended with another status, or could not start.
    Failed,
    /// The app's command did not end within `commandSeconds`.
    Slow,
    /// The app's install link opened; the user finishes there.
    Opened,
    /// Neither its program nor its link was found.
    NotFound,
    /// Choose… was cancelled.
    Cancelled,
}

/// R1: the switch as the server reads it from `settings.json`, also in a launch that could not read the file and so
/// holds the defaults, and the rows.
#[tauri::command(async)]
pub fn mcp_get(state: tauri::State<NotesState>) -> Result<McpView, String> {
    view(mcp_server_on(state.data_dir.root()))
}

/// R1: the switch, saved first and only then taken, so a choice that cannot be saved changes nothing (recording
/// R28). The server reads it at its next tool call.
#[tauri::command(async)]
pub fn mcp_set(state: tauri::State<NotesState>, on: bool) -> Result<McpView, String> {
    save_switch(&state, on)?;
    view(on)
}

/// R1: Copy: the switch is saved on first when the server reads it off, and a save that fails stops there, so nothing
/// is copied; then the app's setup text.
#[tauri::command(async)]
pub fn mcp_copy(state: tauri::State<NotesState>, id: String) -> Result<String, String> {
    let client = SETUP
        .clients
        .iter()
        .find(|client| client.id == id)
        .ok_or_else(|| s::error_unexpected(&id))?;
    if !mcp_server_on(state.data_dir.root()) {
        save_switch(&state, true)?;
    }
    Ok(copy_text(client, &helper()?))
}

/// R1: Connect, or with `choose` Choose…: the switch is saved on first when the server reads it off, and a save that
/// fails stops there. A command app's program, found or chosen, runs `before` and then its `arguments`; a link app's
/// link opens.
#[tauri::command]
pub async fn mcp_connect(app: AppHandle, id: String, choose: bool) -> Result<Connected, String> {
    let client = SETUP
        .clients
        .iter()
        .find(|client| client.id == id && client.kind != Kind::Copy)
        .ok_or_else(|| s::error_unexpected(&id))?;
    {
        let state = app.state::<NotesState>();
        if !mcp_server_on(state.data_dir.root()) {
            save_switch(&state, true)?;
        }
    }
    let helper = helper()?;
    match client.kind {
        Kind::Link => {
            let link = link(client, &helper).ok_or_else(|| s::error_unexpected(&id))?;
            Ok(match open_on_main(&app, link) {
                Ok(()) => Connected::Opened,
                Err(_) => Connected::NotFound,
            })
        }
        _ => {
            let program = if choose {
                let owner = app
                    .get_webview_window("main")
                    .and_then(|window| window.hwnd().ok())
                    .map_or(0, |hwnd| hwnd.0 as isize);
                let title = s::mcp_choose_label(&app_name(&client.id));
                let types = [(s::mcp_choose_filter(), pattern(&SETUP.extensions))];
                match tauri::async_runtime::spawn_blocking(move || {
                    crate::import::show(owner, &title, &types)
                })
                .await
                .map_err(|e| e.to_string())?
                .map_err(|e| s::error_unexpected(&e.to_string()))?
                {
                    Some(program) => program,
                    None => return Ok(Connected::Cancelled),
                }
            } else {
                let name = client.program.clone().unwrap_or_default();
                match find_program(&name, &search_folders(), &SETUP.extensions, Path::is_file) {
                    Some(program) => program,
                    None => return Ok(Connected::NotFound),
                }
            };
            let (before, arguments) = (
                filled(&client.before, &helper),
                filled(&client.arguments, &helper),
            );
            tauri::async_runtime::spawn_blocking(move || {
                let _ = run(&program, &before);
                run(&program, &arguments)
            })
            .await
            .map_err(|e| e.to_string())
        }
    }
}

fn save_switch(state: &NotesState, on: bool) -> Result<(), String> {
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.mcp_server = on;
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    Ok(())
}

/// The full path of `delia-mcp.exe` beside the running `delia.exe`.
fn helper() -> Result<PathBuf, String> {
    let exe = std::env::current_exe().map_err(|e| s::error_unexpected(&e.to_string()))?;
    Ok(exe.with_file_name(&SETUP.exe))
}

fn view(on: bool) -> Result<McpView, String> {
    let helper = helper()?;
    let folders = search_folders();
    let found = |client: &Client| match client.kind {
        Kind::Command => client.program.as_deref().is_some_and(|program| {
            find_program(program, &folders, &SETUP.extensions, Path::is_file).is_some()
        }),
        Kind::Link | Kind::Copy => client.scheme.as_deref().is_some_and(registered),
    };
    let rows: Vec<Row> = SETUP
        .clients
        .iter()
        .map(|client| Row {
            id: client.id.clone(),
            kind: client.kind,
            found: found(client),
            copy: copy_text(client, &helper),
        })
        .collect();
    Ok(McpView {
        on,
        rows: found_first(rows),
    })
}

/// R1: found rows first, each group in the order of `clients`.
fn found_first(rows: Vec<Row>) -> Vec<Row> {
    let (mut found, missing): (Vec<Row>, Vec<Row>) = rows.into_iter().partition(|row| row.found);
    found.extend(missing);
    found
}

/// The app's name, as the window shows it.
fn app_name(id: &str) -> String {
    match id {
        "claude-code" => s::mcp_app_claude_code(),
        "codex" => s::mcp_app_codex(),
        "claude-desktop" => s::mcp_app_claude_desktop(),
        "cursor" => s::mcp_app_cursor(),
        "vscode" => s::mcp_app_vscode(),
        other => other.to_string(),
    }
}

/// The helper's path as a JSON string, as an entry for an app's settings and a link's payload write it.
fn json_path(helper: &Path) -> String {
    serde_json::Value::String(helper.display().to_string()).to_string()
}

/// R1: `copy` with `{0}` the helper's path: as written, inside the command's own quotes, for a command; as a JSON
/// string in an entry for an app's settings.
fn copy_text(client: &Client, helper: &Path) -> String {
    let path = match client.kind {
        Kind::Command => helper.display().to_string(),
        Kind::Link | Kind::Copy => json_path(helper),
    };
    client.copy.replace("{0}", &path)
}

/// A command's arguments with `{0}` the helper's path, each one argument, never through a shell.
fn filled(arguments: &[String], helper: &Path) -> Vec<String> {
    let path = helper.display().to_string();
    arguments
        .iter()
        .map(|argument| argument.replace("{0}", &path))
        .collect()
}

/// R1: a link app's link, its payload with `{0}` the helper's path as a JSON string, encoded as `encoding` says.
fn link(client: &Client, helper: &Path) -> Option<String> {
    let payload = client
        .payload
        .as_deref()?
        .replace("{0}", &json_path(helper));
    let encoded = match client.encoding? {
        Encoding::Base64 => base64(payload.as_bytes())
            .replace('+', "%2B")
            .replace('/', "%2F")
            .replace('=', "%3D"),
        Encoding::Percent => percent(payload.as_bytes()),
    };
    Some(client.link.as_deref()?.replace("{0}", &encoded))
}

/// Standard base64, padded.
fn base64(bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let n = (u32::from(chunk[0]) << 16)
            | (u32::from(*chunk.get(1).unwrap_or(&0)) << 8)
            | u32::from(*chunk.get(2).unwrap_or(&0));
        for (i, shift) in [18, 12, 6, 0].into_iter().enumerate() {
            out.push(if i <= chunk.len() {
                ALPHABET[(n >> shift) as usize & 63] as char
            } else {
                '='
            });
        }
    }
    out
}

/// Every byte but the unreserved ones (letters, digits, `-`, `.`, `_`, `~`) as `%XX`.
fn percent(bytes: &[u8]) -> String {
    bytes
        .iter()
        .map(|&b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => {
                (b as char).to_string()
            }
            _ => format!("%{b:02X}"),
        })
        .collect()
}

/// `*.exe;*.cmd;*.bat` of the extensions.
fn pattern(extensions: &[String]) -> String {
    extensions
        .iter()
        .map(|e| format!("*.{e}"))
        .collect::<Vec<_>>()
        .join(";")
}

/// `text` with each `%NAME%` replaced by what `lookup` gives for it; a name with no value stays as it is written.
fn expand(text: &str, lookup: impl Fn(&str) -> Option<String>) -> String {
    let mut out = String::new();
    let mut rest = text;
    while let Some(start) = rest.find('%') {
        let Some(length) = rest[start + 1..].find('%') else {
            break;
        };
        let name = &rest[start + 1..start + 1 + length];
        out.push_str(&rest[..start]);
        match lookup(name).filter(|_| !name.is_empty()) {
            Some(value) => out.push_str(&value),
            None => out.push_str(&rest[start..start + 2 + length]),
        }
        rest = &rest[start + 2 + length..];
    }
    out.push_str(rest);
    out
}

/// R1: where a program is looked for, in order: the `folders`, then each folder of Delia's own `PATH`, then of the
/// user's and the computer's `Path` as Windows keeps them, which a program installed since Delia started is on.
fn search_folders() -> Vec<PathBuf> {
    let lookup = |name: &str| std::env::var(name).ok();
    let mut folders: Vec<PathBuf> = SETUP
        .folders
        .iter()
        .map(|folder| PathBuf::from(expand(folder, lookup)))
        .collect();
    // Windows' own reading of a `Path`, a quoted folder among them.
    let mut add = |path: &str| {
        folders.extend(
            std::env::split_paths(path)
                .filter(|folder| !folder.as_os_str().is_empty())
                .map(|folder| PathBuf::from(expand(&folder.to_string_lossy(), lookup))),
        );
    };
    if let Ok(path) = std::env::var("PATH") {
        add(&path);
    }
    for (root, key) in [
        (HKEY_CURRENT_USER, "Environment"),
        (
            HKEY_LOCAL_MACHINE,
            r"SYSTEM\CurrentControlSet\Control\Session Manager\Environment",
        ),
    ] {
        if let Some(path) = registry_text(root, key, "Path") {
            add(&path);
        }
    }
    folders
}

/// A text value of the registry, without its terminating NULs; none when it is missing or cannot be read.
fn registry_text(root: HKEY, key: &str, name: &str) -> Option<String> {
    let (_, bytes) = crate::system::read(root, key, name).ok()??;
    let units: Vec<u16> = bytes
        .as_chunks::<2>()
        .0
        .iter()
        .map(|pair| u16::from_le_bytes(*pair))
        .take_while(|&unit| unit != 0)
        .collect();
    Some(String::from_utf16_lossy(&units))
}

/// R1: whether an app has registered its URL scheme with Windows, as installing it does.
fn registered(scheme: &str) -> bool {
    matches!(
        crate::system::read(HKEY_CLASSES_ROOT, scheme, "URL Protocol"),
        Ok(Some(_))
    )
}

/// R1: the first `<folder>\<program>.<extension>` that `exists`, folder by folder, each extension in order.
fn find_program(
    program: &str,
    folders: &[PathBuf],
    extensions: &[String],
    exists: impl Fn(&Path) -> bool,
) -> Option<PathBuf> {
    folders.iter().find_map(|folder| {
        extensions
            .iter()
            .map(|extension| folder.join(format!("{program}.{extension}")))
            .find(|path| exists(path))
    })
}

/// R1: runs `program` with `arguments`, each one argument (a `.cmd` or `.bat` through `cmd.exe`, which Rust's standard
/// library quotes, refusing an argument it cannot), with no window, its input closed and its output dropped, never
/// logged, in the home folder, with its own folder, the search folders and Delia's `PATH` as its `PATH`. It runs in a
/// job, from before its first instruction, which ends it and everything it started once it ends, at `commandSeconds`,
/// or when Delia ends.
fn run(program: &Path, arguments: &[String]) -> Connected {
    let mut path: Vec<PathBuf> = program
        .parent()
        .map(Path::to_path_buf)
        .into_iter()
        .collect();
    path.extend(search_folders());
    let mut command = Command::new(program);
    // A folder that cannot be part of a `Path`, as one with a quote in its name, is left out, never the whole `Path`.
    let path: Vec<PathBuf> = path
        .into_iter()
        .filter(|folder| std::env::join_paths([folder]).is_ok())
        .collect();
    if let Ok(path) = std::env::join_paths(path) {
        command.env("PATH", path);
    }
    command
        .args(arguments)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .creation_flags(CREATE_NO_WINDOW | CREATE_SUSPENDED);
    if let Some(home) = std::env::var_os("USERPROFILE") {
        command.current_dir(home);
    }
    let Ok(mut child) = command.spawn() else {
        return Connected::Failed;
    };
    let job = match crate::local_engine::job(&child)
        .and_then(|job| crate::local_engine::resume(child.id()).map(|()| job))
    {
        Ok(job) => job,
        Err(_) => {
            let _ = child.kill();
            let _ = child.wait();
            return Connected::Failed;
        }
    };
    // SAFETY: the child's process handle is valid until `child` drops, after the wait.
    let waited = unsafe {
        WaitForSingleObject(
            child.as_raw_handle(),
            SETUP.command_seconds.saturating_mul(1000),
        )
    };
    let outcome = if waited == WAIT_OBJECT_0 {
        match child.wait() {
            Ok(status) if status.success() => Connected::Added,
            _ => Connected::Failed,
        }
    } else {
        Connected::Slow
    };
    // Closing the job ends whatever the command left running.
    drop(job);
    let _ = child.kill();
    let _ = child.wait();
    outcome
}

/// R1: opens a link app's link from the main thread, whose COM the shell call may need; an error when nothing opens it.
fn open_on_main(app: &AppHandle, link: String) -> Result<(), String> {
    let (sender, opened) = std::sync::mpsc::channel();
    app.run_on_main_thread(move || {
        let _ = sender.send(crate::system::open_uri(&link));
    })
    .map_err(|e| e.to_string())?;
    opened.recv().map_err(|e| e.to_string())?
}

#[cfg(test)]
mod tests {
    use super::{
        Client, Encoding, Kind, Row, SETUP, base64, copy_text, expand, filled, find_program,
        found_first, link, percent,
    };
    use std::path::{Path, PathBuf};

    const HELPER: &str = r"C:\Users\Ana Ruiz\AppData\Local\Delia\delia-mcp.exe";

    fn client(id: &str) -> &'static Client {
        SETUP.clients.iter().find(|client| client.id == id).unwrap()
    }

    // spec: mcp R1
    #[test]
    fn each_app_of_the_config_has_what_its_kind_needs() {
        assert!(SETUP.command_seconds > 0 && !SETUP.extensions.is_empty());
        for client in &SETUP.clients {
            assert!(client.copy.contains("{0}"), "{}", client.id);
            match client.kind {
                Kind::Command => {
                    assert!(client.program.is_some(), "{}", client.id);
                    assert!(client.arguments.iter().any(|a| a == "{0}"), "{}", client.id);
                }
                Kind::Link => {
                    assert!(
                        client.scheme.is_some() && client.encoding.is_some(),
                        "{}",
                        client.id
                    );
                    assert!(
                        client.link.as_deref().is_some_and(|l| l.contains("{0}")),
                        "{}",
                        client.id
                    );
                    assert!(
                        client.payload.as_deref().is_some_and(|p| p.contains("{0}")),
                        "{}",
                        client.id
                    );
                }
                Kind::Copy => assert!(client.scheme.is_some(), "{}", client.id),
            }
        }
    }

    // spec: mcp R1
    #[test]
    fn a_command_takes_the_path_as_one_argument_and_an_entry_as_a_json_string() {
        let helper = Path::new(HELPER);
        let code = client("claude-code");
        assert_eq!(
            copy_text(code, helper),
            format!(r#"claude mcp add --scope user --transport stdio delia -- "{HELPER}""#)
        );
        assert_eq!(
            filled(&code.arguments, helper).last().map(String::as_str),
            Some(HELPER)
        );
        let entry: serde_json::Value =
            serde_json::from_str(&copy_text(client("claude-desktop"), helper)).unwrap();
        assert_eq!(entry["mcpServers"]["delia"]["command"], HELPER);
        let entry: serde_json::Value =
            serde_json::from_str(&copy_text(client("vscode"), helper)).unwrap();
        assert_eq!(entry["servers"]["delia"]["command"], HELPER);
    }

    // spec: mcp R1
    #[test]
    fn a_link_carries_its_payload_as_its_encoding_says() {
        assert_eq!(base64(b""), "");
        assert_eq!(base64(b"f"), "Zg==");
        assert_eq!(base64(b"fo"), "Zm8=");
        assert_eq!(base64(b"foo"), "Zm9v");
        assert_eq!(base64(b"\xfb\xff"), "+/8=");
        assert_eq!(percent(b"a b/\"~"), "a%20b%2F%22~");
        let helper = Path::new(HELPER);
        let cursor = link(client("cursor"), helper).unwrap();
        let config = cursor
            .strip_prefix("cursor://anysphere.cursor-deeplink/mcp/install?name=delia&config=")
            .unwrap();
        assert!(!config.contains(['+', '/', '=']), "{config}");
        let unescaped = config
            .replace("%2B", "+")
            .replace("%2F", "/")
            .replace("%3D", "=");
        let payload = format!(
            r#"{{"command": {}}}"#,
            serde_json::Value::String(HELPER.into())
        );
        assert_eq!(unescaped, base64(payload.as_bytes()));
        let vscode = link(client("vscode"), helper).unwrap();
        let query = vscode.strip_prefix("vscode:mcp/install?").unwrap();
        assert!(
            query
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || "%-._~".contains(c)),
            "{query}"
        );
        assert_eq!(client("vscode").encoding, Some(Encoding::Percent));
    }

    // spec: mcp R1
    #[test]
    fn a_program_is_found_folder_by_folder_each_extension_in_order() {
        let folders = [PathBuf::from(r"C:\a"), PathBuf::from(r"C:\b")];
        let extensions = ["exe".to_string(), "cmd".to_string()];
        let there = |paths: &'static [&'static str]| {
            move |path: &Path| paths.iter().any(|p| Path::new(p) == path)
        };
        assert_eq!(
            find_program(
                "claude",
                &folders,
                &extensions,
                there(&[r"C:\b\claude.exe", r"C:\a\claude.cmd"])
            ),
            Some(PathBuf::from(r"C:\a\claude.cmd")),
            "the first folder wins"
        );
        assert_eq!(
            find_program(
                "claude",
                &folders,
                &extensions,
                there(&[r"C:\a\claude.cmd", r"C:\a\claude.exe"])
            ),
            Some(PathBuf::from(r"C:\a\claude.exe")),
            "then the first extension"
        );
        assert_eq!(
            find_program("codex", &folders, &extensions, there(&[r"C:\a\claude.exe"])),
            None
        );
    }

    // spec: mcp R1
    #[test]
    fn a_folder_names_its_variables_and_found_rows_come_first() {
        let lookup =
            |name: &str| (name == "APPDATA").then(|| r"C:\Users\Ana\AppData\Roaming".to_string());
        assert_eq!(
            expand(r"%APPDATA%\npm", lookup),
            r"C:\Users\Ana\AppData\Roaming\npm"
        );
        assert_eq!(
            expand(r"%NOPE%\bin", lookup),
            r"%NOPE%\bin",
            "a name with no value stays"
        );
        assert_eq!(expand("100% sure", lookup), "100% sure");
        let row = |id: &str, found| Row {
            id: id.into(),
            kind: Kind::Command,
            found,
            copy: String::new(),
        };
        let order: Vec<String> = found_first(vec![
            row("a", false),
            row("b", true),
            row("c", false),
            row("d", true),
        ])
        .into_iter()
        .map(|row| row.id)
        .collect();
        assert_eq!(order, ["b", "d", "a", "c"]);
    }
}
