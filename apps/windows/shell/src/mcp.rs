// Spec: docs/specs/mcp.md
//! Settings › AI apps (R1): the local MCP server's switch, and a row for each AI app of `setup.clients`, the ones
//! found on this PC first. Connect runs the app's own command or opens its install link, and Copy gives what to paste
//! into it, each with the path of `delia-mcp.exe` beside the running `delia.exe`. Delia never edits another program's
//! files: the app adds Delia itself.

use crate::notes::NotesState;
use crate::strings::s;
use delia_store::settings::{mcp_server_on, save_mcp_access, saved_mcp_access};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
#[cfg(windows)]
use std::os::windows::io::AsRawHandle;
#[cfg(windows)]
use std::os::windows::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{LazyLock, Mutex};
use tauri::{AppHandle, Manager};
#[cfg(windows)]
use windows_sys::Win32::Foundation::WAIT_OBJECT_0;
#[cfg(windows)]
use windows_sys::Win32::System::Registry::{
    HKEY, HKEY_CLASSES_ROOT, HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE,
};
#[cfg(windows)]
use windows_sys::Win32::System::Threading::{
    CREATE_NO_WINDOW, CREATE_SUSPENDED, WaitForSingleObject,
};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Setup {
    #[cfg_attr(target_os = "linux", allow(dead_code))]
    exe: String,
    command_seconds: u32,
    #[cfg_attr(target_os = "linux", allow(dead_code))]
    folders: Vec<String>,
    extensions: Vec<String>,
    clients: Vec<Client>,
}

/// How an app takes Delia: its own command, its install link, a request the user sends in its chat, or a text the user
/// pastes into its settings.
#[derive(Deserialize, Serialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Kind {
    Command,
    Link,
    /// A request to the app's own assistant, which its link opens ready to send: the assistant adds Delia.
    Prompt,
    Copy,
    /// Only the user runs this command. Used for upserts without lookup and for packaged Linux apps.
    Terminal,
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
    /// Some desktop clients do not run on Linux.
    #[serde(default)]
    windows_only: bool,
    /// The local compatibility manifest to name in a request for Plugin Creator.
    #[serde(default)]
    plugin_manifest: Option<String>,
    /// A command app's program, found by its name with one of `extensions`.
    #[serde(default)]
    program: Option<String>,
    /// Check for an existing entry before an add. Never display the output.
    #[serde(default)]
    lookup: Vec<String>,
    /// Remove Delia's own entry, only at a separate Replace click.
    #[serde(default)]
    before: Vec<String>,
    #[serde(default)]
    arguments: Vec<String>,
    /// The URL scheme a named app registers, by which it is found.
    #[serde(default)]
    scheme: Option<String>,
    #[serde(default)]
    link: Option<String>,
    #[serde(default)]
    payload: Option<String>,
    #[serde(default)]
    encoding: Option<Encoding>,
    /// Optional JSON for people using the app without its command-line client.
    #[serde(default)]
    manual: Option<String>,
    copy: String,
}

impl Client {
    fn can_connect(&self) -> bool {
        matches!(self.kind, Kind::Command | Kind::Link | Kind::Prompt)
    }

    fn manual_entry(&self, helper: &Path) -> Option<String> {
        if self.kind == Kind::Prompt {
            return Some(copy_text(self, helper));
        }
        self.manual
            .as_ref()
            .map(|entry| entry.replace("{0}", &json_path(helper)))
    }

    fn supports_replace(&self) -> bool {
        self.kind == Kind::Command
            && match self.id.as_str() {
                "codex" => !self.lookup.is_empty(),
                "claude-code" => !self.before.is_empty(),
                _ => false,
            }
    }
}

#[derive(Deserialize)]
struct Config {
    setup: Setup,
}

static SETUP: LazyLock<Setup> = LazyLock::new(|| {
    let setup = serde_json::from_str::<Config>(include_str!("../../../../shared/config/mcp.json"))
        .expect("shared/config/mcp.json holds setup; a test reads it")
        .setup;
    #[cfg(target_os = "linux")]
    let setup = {
        let mut setup = setup;
        setup.extensions = vec![String::new()];
        if crate::system::flatpak() {
            flatpak_setup(&mut setup);
        } else if crate::system::appimage().is_some() {
            appimage_setup(&mut setup);
        }
        setup
    };
    setup
});

/// Host clients launch the helper through Flatpak. Command clients get copyable commands;
/// the sandbox never tries to execute a host CLI or edit its configuration.
#[cfg(target_os = "linux")]
fn flatpak_setup(setup: &mut Setup) {
    let config: serde_json::Value =
        serde_json::from_str(include_str!("../../../../shared/config/linux.json")).unwrap();
    let identity: serde_json::Value =
        serde_json::from_str(include_str!("../../../../shared/config/app.json")).unwrap();
    let args = vec![
        "run".to_owned(),
        format!("--command={}", config["mcpExecutable"].as_str().unwrap()),
        identity["identifier"].as_str().unwrap().to_owned(),
    ];
    launcher_setup(setup, &args);
}

#[cfg(target_os = "linux")]
fn appimage_setup(setup: &mut Setup) {
    let config: serde_json::Value =
        serde_json::from_str(include_str!("../../../../shared/config/linux.json")).unwrap();
    launcher_setup(setup, &[config["mcpArgument"].as_str().unwrap().to_owned()]);
}

#[cfg(target_os = "linux")]
fn launcher_setup(setup: &mut Setup, args: &[String]) {
    let json = serde_json::to_string(&args).unwrap();
    let text = args
        .iter()
        .map(|s| serde_json::to_string(s).unwrap())
        .collect::<Vec<_>>()
        .join(" ");
    let value = format!("{{0}}, \"args\": {json}");
    for client in &mut setup.clients {
        client.manual = client
            .manual
            .as_ref()
            .map(|entry| entry.replace("{0}", &value));
        if matches!(client.kind, Kind::Command | Kind::Terminal) {
            client.copy = client.copy.replace("\"{0}\"", &format!("{{0}} {text}"));
            client.kind = Kind::Terminal;
        } else {
            client.copy = client.copy.replace("{0}", &value);
            client.payload = client
                .payload
                .as_ref()
                .map(|payload| payload.replace("{0}", &value));
        }
    }
}

/// An app's row: whether it is on this PC, and its setup text.
#[derive(Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct Row {
    id: String,
    kind: Kind,
    found: bool,
    copy: String,
    /// Manual setup without running a command or asking an assistant.
    entry: Option<String>,
}

/// The switch and the rows.
#[derive(Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct McpView {
    on: Option<bool>,
    helper_ready: bool,
    restart_required: bool,
    rows: Vec<Row>,
}

/// What a Connect did.
#[derive(Serialize, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum Connected {
    /// The app's command added Delia.
    Added,
    /// The program found an entry and Delia left it unchanged.
    Existing,
    /// The app's command ended with another status, or could not start.
    Failed,
    /// Replace removed the old entry but the app did not confirm the new one.
    Removed,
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
pub fn mcp_get(state: tauri::State<NotesState>) -> McpView {
    let restart = state.settings.lock().unwrap().unreadable;
    let on = saved_mcp_access(state.data_dir.root());
    // A recovered file can still authorize an existing client. Do not offer further
    // setup until settings are writable. A missing launcher must never disable Off.
    let helper = if restart || on.is_none() {
        None
    } else {
        checked_helper().ok()
    };
    view(on, restart, helper.as_deref())
}

/// R1: the switch, saved first and only then taken, so a choice that cannot be saved changes nothing (recording
/// R28). The server reads it at its next tool call.
#[tauri::command(async)]
pub fn mcp_set(state: tauri::State<NotesState>, on: bool) -> Result<(), String> {
    if on {
        checked_helper()?;
    } else {
        Running::cancel_pending();
    }
    save_switch(&state, on)
}

/// R1: Connect adds an entry or opens a link. Only Replace may remove an entry. A picker opened
/// before access was turned off cannot connect an app later, even if access has since returned.
#[tauri::command]
pub async fn mcp_connect(
    app: AppHandle,
    id: String,
    choose: bool,
    replace: bool,
) -> Result<Connected, String> {
    let client = SETUP
        .clients
        .iter()
        .find(|client| client.id == id && client.can_connect())
        .ok_or_else(|| s::error_unexpected(&id))?;
    if replace && !client.supports_replace() {
        return Ok(Connected::Cancelled);
    }
    let Some(running) = Running::start(&client.id) else {
        return Ok(Connected::Cancelled);
    };
    let state = app.state::<NotesState>();
    if state.settings.lock().unwrap().unreadable {
        return Err(s::mcp_settings_restart());
    }
    if !mcp_server_on(state.data_dir.root()) {
        return Ok(Connected::Cancelled);
    }
    let helper = checked_helper()?;
    match client.kind {
        Kind::Link | Kind::Prompt => {
            let link = link(client, &helper).ok_or_else(|| s::error_unexpected(&id))?;
            Ok(match open_on_main(&app, link, running) {
                Ok(()) => Connected::Opened,
                Err(_) => Connected::NotFound,
            })
        }
        _ => {
            let checked = !client.lookup.is_empty() && replace;
            let program = if checked {
                // Update only the installation whose entry the user has just been told about.
                let Some(program) = running.take_checked().filter(|path| is_program(path)) else {
                    return Ok(Connected::NotFound);
                };
                program
            } else if choose {
                let owner = crate::dialog_owner(&app);
                let title = s::mcp_choose_label(&app_name(&client.id));
                let types = [(s::mcp_choose_filter(), pattern(&SETUP.extensions))];
                match tauri::async_runtime::spawn_blocking(move || {
                    crate::import::show(owner, &title, &types)
                })
                .await
                .map_err(|e| e.to_string())?
                .map_err(|e| s::error_unexpected(&e.to_string()))?
                {
                    Some(program) if is_program(&program) => program,
                    Some(_) => return Ok(Connected::NotFound),
                    None => return Ok(Connected::Cancelled),
                }
            } else {
                let name = client.program.clone().unwrap_or_default();
                match find_program(&name, &search_folders(), &SETUP.extensions, is_program) {
                    Some(program) => program,
                    None => return Ok(Connected::NotFound),
                }
            };
            let (before, arguments) = (
                filled(&client.before, &helper),
                filled(&client.arguments, &helper),
            );
            tauri::async_runtime::spawn_blocking(move || {
                if !checked {
                    running.take_checked();
                }
                let result = add_entry(&client.lookup, &before, &arguments, replace, |words| {
                    if !running.active()
                        || !mcp_server_on(app.state::<NotesState>().data_dir.root())
                    {
                        return Err(Connected::Cancelled);
                    }
                    if !helper_ready(&helper) {
                        return Err(Connected::Failed);
                    }
                    run(&program, words)
                });
                if result == Connected::Existing && client.supports_replace() {
                    running.remember(&program);
                }
                result
            })
            .await
            .map_err(|e| e.to_string())
        }
    }
}

fn add_entry(
    lookup: &[String],
    before: &[String],
    arguments: &[String],
    replace: bool,
    mut execute: impl FnMut(&[String]) -> Result<i32, Connected>,
) -> Connected {
    // Codex and Copilot get return 0 for an existing entry and 1 for no match.
    if !replace && !lookup.is_empty() {
        match execute(lookup) {
            Ok(0) => return Connected::Existing,
            Ok(1) => {}
            Ok(_) => return Connected::Failed,
            Err(outcome) => return outcome,
        }
    }
    let removing = replace && !before.is_empty();
    if removing {
        match execute(before) {
            Ok(0) => {}
            Ok(_) => return Connected::Failed,
            Err(outcome) => return outcome,
        }
    }
    match execute(arguments) {
        Ok(0) => Connected::Added,
        _ if removing => Connected::Removed,
        Ok(_) => Connected::Failed,
        Err(outcome) => outcome,
    }
}

/// One command at a time per client across windows. Only an explicit Replace can reuse a checked path.
struct Commands {
    active: BTreeMap<String, bool>,
    checked: BTreeMap<String, PathBuf>,
}
static COMMANDS: Mutex<Commands> = Mutex::new(Commands {
    active: BTreeMap::new(),
    checked: BTreeMap::new(),
});

/// An app's place in `active`, given back when its Connect ends, however it ends.
struct Running(String);

impl Running {
    fn start(id: &str) -> Option<Running> {
        let mut commands = COMMANDS.lock().unwrap();
        if commands.active.contains_key(id) {
            return None;
        }
        commands.active.insert(id.to_string(), true);
        Some(Running(id.to_string()))
    }

    fn cancel_pending() {
        let mut commands = COMMANDS.lock().unwrap();
        commands.checked.clear();
        for active in commands.active.values_mut() {
            *active = false;
        }
    }

    fn active(&self) -> bool {
        COMMANDS.lock().unwrap().active.get(&self.0) == Some(&true)
    }

    fn remember(&self, program: &Path) {
        let mut commands = COMMANDS.lock().unwrap();
        if commands.active.get(&self.0) == Some(&true) {
            commands.checked.insert(self.0.clone(), program.to_owned());
        }
    }

    fn take_checked(&self) -> Option<PathBuf> {
        COMMANDS.lock().unwrap().checked.remove(&self.0)
    }
}

impl Drop for Running {
    fn drop(&mut self) {
        COMMANDS.lock().unwrap().active.remove(&self.0);
    }
}

fn save_switch(state: &NotesState, on: bool) -> Result<(), String> {
    let mut settings = state.settings.lock().unwrap();
    if settings.unreadable {
        return Err(s::mcp_settings_restart());
    }
    save_mcp_access(&state.data_dir, &mut settings, on)
        .map_err(|e| s::settings_error_save(&e.to_string()))
}

/// The bundled executable must exist even if the host uses a different launcher.
fn helper_ready(command: &Path) -> bool {
    #[cfg(target_os = "linux")]
    if crate::system::flatpak() || crate::system::appimage().is_some() {
        return (crate::system::flatpak() || is_program(command))
            && bundled_helper().is_ok_and(|file| is_program(&file));
    }
    is_program(command)
}

fn checked_helper() -> Result<PathBuf, String> {
    let command = helper()?;
    if helper_ready(&command) {
        Ok(command)
    } else {
        Err(s::mcp_helper_missing())
    }
}

fn helper() -> Result<PathBuf, String> {
    #[cfg(target_os = "linux")]
    if crate::system::flatpak() {
        return Ok(PathBuf::from("flatpak"));
    }
    #[cfg(target_os = "linux")]
    if let Some(launcher) = crate::system::appimage() {
        return Ok(launcher);
    }
    bundled_helper()
}

fn bundled_helper() -> Result<PathBuf, String> {
    let exe = std::env::current_exe().map_err(|e| s::error_unexpected(&e.to_string()))?;
    #[cfg(windows)]
    let name = SETUP.exe.clone();
    #[cfg(target_os = "linux")]
    let name = serde_json::from_str::<serde_json::Value>(include_str!(
        "../../../../shared/config/linux.json"
    ))
    .unwrap()["mcpExecutable"]
        .as_str()
        .unwrap()
        .to_owned();
    Ok(exe.with_file_name(name))
}

fn view(on: Option<bool>, restart_required: bool, helper: Option<&Path>) -> McpView {
    let Some(helper) = helper else {
        return McpView {
            on,
            helper_ready: false,
            restart_required,
            rows: Vec::new(),
        };
    };
    let folders = search_folders();
    let found = |client: &Client| match client.kind {
        Kind::Command | Kind::Terminal => client.program.as_deref().is_some_and(|program| {
            find_program(program, &folders, &SETUP.extensions, is_program).is_some()
        }),
        Kind::Link | Kind::Prompt | Kind::Copy => client.scheme.as_deref().is_some_and(registered),
    };
    let rows: Vec<Row> = SETUP
        .clients
        .iter()
        .filter(|client| !client.windows_only || cfg!(windows))
        .map(|client| Row {
            id: client.id.clone(),
            kind: client.kind,
            found: found(client),
            copy: setup_text(client, helper),
            entry: client.manual_entry(helper),
        })
        .collect();
    McpView {
        on,
        helper_ready: true,
        restart_required,
        rows: found_first(rows),
    }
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
        "copilot" => s::mcp_app_copilot(),
        "antigravity" => s::mcp_app_antigravity(),
        "claude-desktop" => s::mcp_app_claude_desktop(),
        "chatgpt-desktop" => s::mcp_app_chatgpt(),
        "cursor" => s::mcp_app_cursor(),
        "vscode" => s::mcp_app_vscode(),
        "other-mcp" => s::mcp_app_other(),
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
    // Linux terminal commands need POSIX quoting, including native installs with spaces or quotes in their path.
    #[cfg(target_os = "linux")]
    if matches!(client.kind, Kind::Command | Kind::Terminal) {
        let quoted = format!(
            "'{}'",
            helper.display().to_string().replace('\'', "'\"'\"'")
        );
        return client
            .copy
            .replace("\"{0}\"", "{0}")
            .replace("{0}", &quoted);
    }
    let path = match client.kind {
        Kind::Command | Kind::Terminal => helper.display().to_string(),
        Kind::Link | Kind::Prompt | Kind::Copy => json_path(helper),
    };
    client.copy.replace("{0}", &path)
}

/// R1: what Copy gives: a prompt app's whole request, in the app's language and around the entry, else `copy_text`.
fn setup_text(client: &Client, helper: &Path) -> String {
    let entry = copy_text(client, helper);
    if let Some(manifest) = &client.plugin_manifest {
        [
            s::mcp_plugin_create(),
            s::mcp_plugin_layout(manifest),
            s::mcp_plugin_path(),
            s::mcp_plugin_preserve(),
            s::mcp_plugin_privacy(),
            s::mcp_plugin_check(),
            entry,
        ]
        .join("\n")
    } else if client.kind == Kind::Prompt {
        [
            s::mcp_request(),
            s::mcp_request_privacy(),
            s::mcp_request_check(),
            s::mcp_request_merge(),
            s::mcp_request_data(),
            s::mcp_request_end(),
            entry,
        ]
        .join("\n")
    } else {
        entry
    }
}

/// A command's arguments with `{0}` the helper's path, each one argument, never through a shell.
fn filled(arguments: &[String], helper: &Path) -> Vec<String> {
    let path = helper.display().to_string();
    arguments
        .iter()
        .map(|argument| argument.replace("{0}", &path))
        .collect()
}

/// R1: a prompt app's link, with its request, or a link app's, its payload with `{0}` the helper's path as a JSON string, encoded as `encoding` says.
fn link(client: &Client, helper: &Path) -> Option<String> {
    let payload = if client.kind == Kind::Prompt {
        setup_text(client, helper)
    } else {
        client
            .payload
            .as_deref()?
            .replace("{0}", &json_path(helper))
    };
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
#[cfg(any(windows, test))]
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
#[cfg(windows)]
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
#[cfg(windows)]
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
#[cfg(windows)]
fn registered(scheme: &str) -> bool {
    matches!(
        crate::system::read(HKEY_CLASSES_ROOT, scheme, "URL Protocol"),
        Ok(Some(_))
    )
}

#[cfg(windows)]
fn is_program(path: &Path) -> bool {
    path.is_file()
}

#[cfg(target_os = "linux")]
fn is_program(path: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    path.metadata()
        .is_ok_and(|meta| meta.is_file() && meta.permissions().mode() & 0o111 != 0)
}

/// R1: the first matching program, folder by folder, each extension in order.
fn find_program(
    program: &str,
    folders: &[PathBuf],
    extensions: &[String],
    exists: impl Fn(&Path) -> bool,
) -> Option<PathBuf> {
    folders.iter().find_map(|folder| {
        extensions
            .iter()
            .map(|extension| {
                folder.join(if extension.is_empty() {
                    program.to_owned()
                } else {
                    format!("{program}.{extension}")
                })
            })
            .find(|path| exists(path))
    })
}

/// R1: runs `program` with `arguments`, each one argument (a `.cmd` or `.bat` through `cmd.exe`, which Rust's standard
/// library quotes, refusing an argument it cannot), with no window, its input closed and its output dropped, never
/// logged, in the home folder, with its own folder, the search folders and Delia's `PATH` as its `PATH`. It runs in a
/// job, from before its first instruction, which ends it and everything it started once it ends, at `commandSeconds`,
/// or when Delia ends.
#[cfg(windows)]
fn run(program: &Path, arguments: &[String]) -> Result<i32, Connected> {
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
        return Err(Connected::Failed);
    };
    let job = match crate::local_engine::job(&child)
        .and_then(|job| crate::local_engine::resume(child.id()).map(|()| job))
    {
        Ok(job) => job,
        Err(_) => {
            let _ = child.kill();
            let _ = child.wait();
            return Err(Connected::Failed);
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
        child
            .wait()
            .ok()
            .and_then(|status| status.code())
            .ok_or(Connected::Failed)
    } else {
        Err(Connected::Slow)
    };
    // Closing the job ends whatever the command left running.
    drop(job);
    let _ = child.kill();
    let _ = child.wait();
    outcome
}

/// R1: opens a link app's link from the main thread, whose COM the shell call may need; an error when nothing opens it.
fn open_on_main(app: &AppHandle, link: String, running: Running) -> Result<(), String> {
    let (sender, opened) = std::sync::mpsc::channel();
    app.run_on_main_thread(move || {
        if running.active() {
            let _ = sender.send(crate::system::open_uri(&link));
        }
    })
    .map_err(|e| e.to_string())?;
    opened.recv().map_err(|e| e.to_string())?
}

#[cfg(target_os = "linux")]
fn search_folders() -> Vec<PathBuf> {
    std::env::var_os("PATH")
        .map(|path| {
            std::env::split_paths(&path)
                .filter(|p| p.is_absolute())
                .collect()
        })
        .unwrap_or_default()
}

#[cfg(target_os = "linux")]
fn registered(scheme: &str) -> bool {
    gio::AppInfo::default_for_uri_scheme(scheme).is_some()
}

#[cfg(target_os = "linux")]
fn run(program: &Path, arguments: &[String]) -> Result<i32, Connected> {
    let mut command = Command::new(program);
    // A desktop launcher may not see the user's runtime manager. Let an env shebang find the
    // runtime beside the chosen program, without changing Delia's own search path.
    if let Some(folder) = program.parent().filter(|p| p.is_absolute()) {
        let folders = std::iter::once(folder.to_path_buf()).chain(search_folders());
        if let Ok(path) = std::env::join_paths(folders) {
            command.env("PATH", path);
        }
    }
    command
        .args(arguments)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    if let Some(home) = std::env::var_os("HOME") {
        command.current_dir(home);
    }
    let Ok((mut child, guard)) = crate::child::spawn(command) else {
        return Err(Connected::Failed);
    };
    let until = std::time::Instant::now()
        + std::time::Duration::from_secs(u64::from(SETUP.command_seconds));
    let outcome = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status.code().ok_or(Connected::Failed),
            Err(_) => break Err(Connected::Failed),
            Ok(None) if std::time::Instant::now() >= until => break Err(Connected::Slow),
            Ok(None) => std::thread::sleep(std::time::Duration::from_millis(
                crate::local_engine::poll_ms(),
            )),
        }
    };
    drop(guard);
    let _ = child.kill();
    let _ = child.wait();
    outcome
}

#[cfg(test)]
mod tests {
    use super::{
        Kind, Row, Running, SETUP, base64, copy_text, expand, filled, find_program, found_first,
        link, percent, setup_text,
    };
    use crate::strings::s;
    use serde::Deserialize;
    use std::collections::HashMap;
    use std::path::{Path, PathBuf};

    // spec: mcp R1. A missing helper still leaves Off available. A read-only launch must explain why it cannot save.
    #[test]
    fn access_is_visible_even_when_no_new_setup_is_possible() {
        for restart in [false, true] {
            for on in [Some(true), Some(false), None] {
                let view = super::view(on, restart, None);
                assert_eq!(view.on, on);
                assert_eq!(view.restart_required, restart);
                assert!(!view.helper_ready && view.rows.is_empty());
            }
        }
    }

    // spec: mcp R1. A user-picked CLI may use an interpreter installed alongside it.
    #[cfg(target_os = "linux")]
    #[test]
    fn a_picked_cli_finds_its_sibling_runtime() {
        use std::os::unix::fs::PermissionsExt;
        let folder = std::env::temp_dir().join(format!("delia picked cli {}", std::process::id()));
        std::fs::create_dir(&folder).unwrap();
        let client = folder.join("test-client");
        let runtime = folder.join("delia-test-runtime");
        std::fs::write(&client, "#!/usr/bin/env delia-test-runtime\n").unwrap();
        std::fs::write(&runtime, "#!/bin/sh\ntest \"$2\" = add\n").unwrap();
        for file in [&client, &runtime] {
            std::fs::set_permissions(file, std::fs::Permissions::from_mode(0o700)).unwrap();
        }
        let outcome = super::run(&client, &["add".into()]);
        std::fs::remove_dir_all(folder).unwrap();
        assert_eq!(outcome, Ok(0));
    }

    // spec: mcp R1
    #[cfg(target_os = "linux")]
    #[test]
    fn a_native_command_has_one_literal_helper_path() {
        let helper = Path::new("/home/Théo's $files/Delia/delia-mcp");
        let client = SETUP.clients.iter().find(|c| c.id == "codex").unwrap();
        assert_eq!(
            copy_text(client, helper),
            "codex mcp add delia -- '/home/Théo'\"'\"'s $files/Delia/delia-mcp'"
        );
    }

    // spec: mcp R1. AppImage mounts disappear; setup must invoke its persistent launcher.
    #[cfg(target_os = "linux")]
    #[test]
    fn appimage_clients_use_the_stdio_entry_point_and_quote_the_persistent_path() {
        let mut setup = serde_json::from_str::<super::Config>(include_str!(
            "../../../../shared/config/mcp.json"
        ))
        .unwrap()
        .setup;
        super::appimage_setup(&mut setup);
        let helper = Path::new("/home/Test $user's/Delia.AppImage");
        assert_packaged_assistants(
            &setup,
            helper,
            "'/home/Test $user'\"'\"'s/Delia.AppImage' \"--mcp\"",
            &["--mcp"],
        );
        for client in &setup.clients {
            let text = copy_text(client, helper);
            assert!(text.contains("--mcp"));
            assert_ne!(client.kind, Kind::Command);
            if client.program.is_some() {
                assert_eq!(client.kind, Kind::Terminal);
                assert!(text.contains("'/home/Test $user'\"'\"'s/Delia.AppImage'"));
            } else {
                let value: serde_json::Value = serde_json::from_str(&text).unwrap();
                let server = value["mcpServers"]["delia"].as_object().unwrap();
                assert_eq!(server["command"], helper.display().to_string());
                assert_eq!(server["args"][0], "--mcp");
            }
        }
    }

    // spec: mcp R1. A host AI app must enter the sandbox to read this installation's data.
    #[cfg(target_os = "linux")]
    #[test]
    fn flatpak_clients_launch_the_sandbox_helper_and_never_a_host_configuration_editor() {
        let mut setup = serde_json::from_str::<super::Config>(include_str!(
            "../../../../shared/config/mcp.json"
        ))
        .unwrap()
        .setup;
        super::flatpak_setup(&mut setup);
        assert_packaged_assistants(
            &setup,
            Path::new("flatpak"),
            "'flatpak' \"run\" \"--command=delia-mcp\" \"cloud.lazarev.delia\"",
            &["run", "--command=delia-mcp", "cloud.lazarev.delia"],
        );
        for client in &setup.clients {
            let text = copy_text(client, Path::new("flatpak"));
            assert!(text.contains("--command=delia-mcp"));
            assert!(text.contains("cloud.lazarev.delia"));
            assert_ne!(client.kind, Kind::Command);
            if client.program.is_some() {
                assert_eq!(client.kind, Kind::Terminal);
            } else {
                let value: serde_json::Value = serde_json::from_str(&text).unwrap();
                let server = &value["mcpServers"]["delia"];
                assert_eq!(server["command"], "flatpak");
                assert_eq!(server["args"][0], "run");
            }
            if let Some(payload) = &client.payload {
                let payload = payload.replace("{0}", "\"flatpak\"");
                let value: serde_json::Value = serde_json::from_str(&payload).unwrap();
                assert_eq!(value["command"], "flatpak");
                assert_eq!(value["args"][0], "run");
            }
        }
    }

    // spec: mcp R1. Manual and command setup point to the same package.
    #[cfg(target_os = "linux")]
    fn assert_packaged_assistants(
        setup: &super::Setup,
        helper: &Path,
        command: &str,
        args: &[&str],
    ) {
        let client = |id: &str| setup.clients.iter().find(|c| c.id == id).unwrap();
        let agy = client("antigravity");
        assert_eq!(agy.kind, Kind::Terminal);
        assert_eq!(
            copy_text(agy, helper),
            format!("agy mcp add --type stdio delia -- {command}")
        );
        let tools = ["list_calls", "search_calls", "read_call"];
        let entry: serde_json::Value =
            serde_json::from_str(&agy.manual_entry(helper).unwrap()).unwrap();
        assert_eq!(
            entry,
            serde_json::json!({
                "mcpServers": { "delia": {
                    "command": helper, "args": args, "enabledTools": tools
                }}
            })
        );
        assert_eq!(
            copy_text(client("copilot"), helper),
            format!(
                "copilot mcp add --tools {} delia -- {command}",
                tools.join(",")
            )
        );
        let settings: serde_json::Value =
            serde_json::from_str(&copy_text(client("vscode"), helper)).unwrap();
        assert_eq!(
            settings,
            serde_json::json!({
                "mcpServers": { "delia": {
                    "type": "stdio", "command": helper, "args": args, "tools": tools
                }}
            })
        );
    }

    #[derive(Deserialize)]
    struct Text {
        id: String,
        copy: String,
        /// What Copy gives when it is more than `copy`, a prompt app's request.
        #[serde(default)]
        text: Option<String>,
        #[serde(default)]
        arguments: Vec<String>,
        #[serde(default)]
        lookup: Vec<String>,
        #[serde(default)]
        before: Vec<String>,
        #[serde(default)]
        link: Option<String>,
    }

    #[derive(Deserialize)]
    struct Search {
        name: String,
        program: String,
        folders: Vec<PathBuf>,
        extensions: Vec<String>,
        files: Vec<PathBuf>,
        found: Option<PathBuf>,
    }

    #[derive(Deserialize)]
    struct Expand {
        text: String,
        variables: HashMap<String, String>,
        expanded: String,
    }

    #[derive(Deserialize)]
    struct Fixture {
        helper: PathBuf,
        texts: Vec<Text>,
        search: Vec<Search>,
        expand: Vec<Expand>,
    }

    fn fixture() -> Fixture {
        serde_json::from_str(include_str!(
            "../../../../shared/fixtures/mcp/windows-apps.json"
        ))
        .unwrap()
    }

    // spec: mcp R1
    #[test]
    fn looking_up_a_copilot_entry_never_authorizes_replacement() {
        let client = SETUP.clients.iter().find(|c| c.id == "copilot").unwrap();
        assert_eq!(client.lookup, ["mcp", "get", "delia"]);
        assert!(!client.supports_replace());
        let mut calls = vec![];
        let result = super::add_entry(
            &client.lookup,
            &client.before,
            &client.arguments,
            false,
            |args| {
                calls.push(args.to_vec());
                Ok(0)
            },
        );
        assert_eq!(result, super::Connected::Existing);
        assert_eq!(calls, std::slice::from_ref(&client.lookup));
    }

    // spec: mcp R1
    #[test]
    fn antigravity_offers_a_local_entry_but_cannot_run_the_upsert() {
        let agy = SETUP
            .clients
            .iter()
            .find(|c| c.id == "antigravity")
            .unwrap();
        assert!(!agy.can_connect() && !agy.supports_replace());
        assert_eq!(agy.program.as_deref(), Some("agy"));
        let path = fixture().helper;
        let entry: serde_json::Value =
            serde_json::from_str(&agy.manual_entry(&path).unwrap()).unwrap();
        assert_eq!(
            entry,
            serde_json::json!({
                "mcpServers": { "delia": {
                    "command": path, "enabledTools": ["list_calls", "search_calls", "read_call"]
                }}
            })
        );
    }

    // spec: mcp R1
    #[test]
    fn each_app_of_the_config_has_what_its_kind_needs() {
        assert!(SETUP.command_seconds > 0 && !SETUP.extensions.is_empty());
        for client in &SETUP.clients {
            assert!(client.copy.contains("{0}"), "{}", client.id);
            match client.kind {
                Kind::Command | Kind::Terminal => {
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
                Kind::Prompt => {
                    assert!(client.scheme.is_some() && client.encoding.is_some());
                    assert!(client.link.as_deref().is_some_and(|l| l.contains("{0}")));
                }
                Kind::Copy => {
                    assert!(matches!(
                        client.id.as_str(),
                        "other-mcp" | "chatgpt-desktop"
                    ));
                    assert_eq!(
                        client.id == "chatgpt-desktop",
                        client.plugin_manifest.is_some()
                    );
                    assert_eq!(client.id == "chatgpt-desktop", client.windows_only);
                    assert!(client.scheme.is_none() && client.program.is_none());
                    assert!(client.link.is_none() && client.arguments.is_empty());
                }
            }
        }
    }

    // spec: mcp R1
    #[test]
    fn each_apps_texts_and_link_are_the_fixtures() {
        let fixture = fixture();
        assert_eq!(fixture.texts.len(), SETUP.clients.len());
        for (text, client) in fixture.texts.iter().zip(&SETUP.clients) {
            assert_eq!(text.id, client.id);
            let expected = if cfg!(target_os = "linux")
                && matches!(client.kind, Kind::Command | Kind::Terminal)
            {
                text.copy.replace('"', "'")
            } else {
                text.copy.clone()
            };
            assert_eq!(copy_text(client, &fixture.helper), expected, "{}", text.id);
            assert_eq!(
                s::each(|| setup_text(client, &fixture.helper))[0],
                *text.text.as_ref().unwrap_or(&expected),
                "{}",
                text.id
            );
            assert_eq!(
                filled(&client.arguments, &fixture.helper),
                text.arguments,
                "{}",
                text.id
            );
            assert_eq!(
                filled(&client.before, &fixture.helper),
                text.before,
                "{}",
                text.id
            );
            assert_eq!(client.lookup, text.lookup, "{}", text.id);
            let links = s::each(|| link(client, &fixture.helper));
            assert_eq!(links[0], text.link, "{}", text.id);
            // Windows opens no link longer than INTERNET_MAX_URL_LENGTH, 2083; 120 of it for a longer user name.
            for link in links.into_iter().flatten() {
                assert!(link.len() < 2083 - 120, "{}: {}", text.id, link.len());
            }
        }
    }

    // spec: mcp R1. The user chooses whether to share a private plugin request with ChatGPT Desktop.
    #[test]
    fn plugin_creator_gets_a_local_stdio_entry_only_on_a_supported_desktop() {
        let id = "chatgpt-desktop";
        let helper = Path::new(r"C:\Users\Ana's notes & files\Делия\delia-mcp.exe");
        let view = super::view(Some(false), false, Some(helper));
        assert_eq!(view.rows.iter().any(|row| row.id == id), cfg!(windows));
        let client = SETUP.clients.iter().find(|c| c.id == id).unwrap();
        assert_eq!(client.kind, Kind::Copy);
        assert!(link(client, helper).is_none());
        for text in s::each(|| setup_text(client, helper)) {
            assert!(text.contains(".codex-plugin/plugin.json") && text.contains(".mcp.json"));
            let last = text.lines().last().unwrap();
            let entry: serde_json::Value = serde_json::from_str(last).unwrap();
            assert_eq!(
                entry,
                serde_json::json!({"mcpServers":{"delia":{"command":helper}}})
            );
        }
    }

    // spec: mcp R1
    #[test]
    fn a_link_carries_its_payload_as_its_encoding_says() {
        assert_eq!(base64(b""), "");
        assert_eq!(base64(b"f"), "Zg==");
        assert_eq!(base64(b"fo"), "Zm8=");
        assert_eq!(base64(b"foo"), "Zm9v");
        assert_eq!(base64(&[0xfb, 0xff]), "+/8=");
        assert_eq!(percent(b"a b/\"~"), "a%20b%2F%22~");
    }

    // spec: mcp R1
    #[test]
    fn a_program_is_found_folder_by_folder_each_extension_in_order() {
        for mut case in fixture().search {
            // The fixture's Windows path syntax is normalized before native Path joins.
            let native = |path: PathBuf| PathBuf::from(path.to_string_lossy().replace('\\', "/"));
            case.folders = case.folders.into_iter().map(native).collect();
            case.files = case.files.into_iter().map(native).collect();
            case.found = case.found.map(native);
            let exists = |path: &Path| case.files.iter().any(|file| file == path);
            assert_eq!(
                find_program(&case.program, &case.folders, &case.extensions, exists),
                case.found,
                "{}",
                case.name
            );
        }
    }

    // spec: mcp R1
    #[test]
    fn a_folder_names_its_variables_and_found_rows_come_first() {
        for case in fixture().expand {
            assert_eq!(
                expand(&case.text, |name| case.variables.get(name).cloned()),
                case.expanded,
                "{}",
                case.text
            );
        }
        let row = |id: &str, found| Row {
            id: id.into(),
            kind: Kind::Command,
            found,
            copy: String::new(),
            entry: None,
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

    // spec: mcp R1
    #[test]
    fn an_app_takes_one_connect_at_a_time() {
        let first = Running::start("test-app").unwrap();
        assert!(
            Running::start("test-app").is_none(),
            "a second one while it runs"
        );
        assert!(Running::start("test-other").is_some(), "another app's");
        assert!(first.active());
        let selected = PathBuf::from("selected program");
        first.remember(&selected);
        drop(first);
        let first = Running::start("test-app").unwrap();
        assert!(
            Running::start("test-other")
                .unwrap()
                .take_checked()
                .is_none()
        );
        assert_eq!(first.take_checked().as_ref(), Some(&selected));
        assert!(
            first.take_checked().is_none(),
            "replacement is a single click"
        );
        first.remember(&selected);
        Running::cancel_pending();
        assert!(
            !first.active(),
            "turning access off cancels pending pickers"
        );
        first.remember(&selected);
        drop(first);
        let next = Running::start("test-app").unwrap();
        assert!(next.active(), "a new click can start once it ended");
        assert!(
            next.take_checked().is_none(),
            "revocation clears even a late lookup"
        );
    }

    // spec: mcp R1. Codex overwrites duplicates. It must never get an add after finding an existing entry,
    // a timeout, a failed launch or a cancellation. Its explicit update needs no removal.
    #[test]
    fn codex_adds_only_after_a_missing_entry_or_an_explicit_replace() {
        use super::Connected::{Added, Cancelled, Existing, Failed, Slow};
        let get = ["get".to_string()];
        let add = ["add".to_string()];
        for (replace, first, expected, calls) in [
            (false, Ok(0), Existing, vec!["get"]),
            (false, Ok(1), Added, vec!["get", "add"]),
            (false, Ok(2), Failed, vec!["get"]),
            (false, Err(Slow), Slow, vec!["get"]),
            (false, Err(Cancelled), Cancelled, vec!["get"]),
            (false, Err(Failed), Failed, vec!["get"]),
            (true, Ok(0), Added, vec!["add"]),
            (true, Ok(1), Failed, vec!["add"]),
            (true, Err(Slow), Slow, vec!["add"]),
        ] {
            let mut seen = Vec::new();
            let mut result = Some(first);
            let answer = super::add_entry(&get, &[], &add, replace, |args| {
                seen.push(args[0].clone());
                result.take().unwrap_or(Ok(0))
            });
            assert_eq!(seen, calls);
            assert_eq!(answer, expected);
        }
        let interrupted = super::add_entry(&get, &[], &add, false, |args| {
            if args == get { Ok(1) } else { Err(Cancelled) }
        });
        assert_eq!(interrupted, Cancelled);
    }

    // spec: mcp R1
    #[test]
    fn connect_never_removes_an_entry_and_only_an_explicit_replacement_can_remove_one() {
        use super::Connected::{Added, Failed, Slow};
        let remove = ["remove".to_string()];
        let add = ["add".to_string()];
        for (replace, first, expected, calls) in [
            (false, Ok(1), Failed, vec!["add"]),
            (false, Err(Slow), Slow, vec!["add"]),
            (false, Ok(0), Added, vec!["add"]),
            (true, Ok(1), Failed, vec!["remove"]),
            (true, Err(Slow), Slow, vec!["remove"]),
            (true, Ok(0), Added, vec!["remove", "add"]),
        ] {
            let mut seen = Vec::new();
            let mut result = Some(first);
            let answer = super::add_entry(&[], &remove, &add, replace, |args| {
                seen.push(args[0].clone());
                result.take().unwrap_or(Ok(0))
            });
            assert_eq!(seen, calls);
            assert_eq!(answer, expected);
        }
    }

    // spec: mcp R1
    #[test]
    fn a_rejected_replacement_does_not_claim_the_old_entry_is_still_there() {
        use super::Connected::Removed;
        let outcome = super::add_entry(&[], &["remove".into()], &["add".into()], true, |args| {
            if args[0] == "remove" { Ok(0) } else { Ok(1) }
        });
        assert_eq!(outcome, Removed);
    }
}
