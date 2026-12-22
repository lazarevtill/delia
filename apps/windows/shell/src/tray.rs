// Spec: docs/specs/recording.md
//! The tray icon and its menu (recording R37, design 7.9, docs/brand/identity.md). The menu is Tauri's, a native Win32
//! popup: tray-icon shows muda's HMENU with TrackPopupMenu. The icon is the brand's tray art for the primary monitor's
//! scale, solid at rest and recording while recording, made white on a dark taskbar. Both follow the recorder's
//! reports, the theme and the scale as they change. A left click opens the window.

use crate::notes::{self, NotesState};
use crate::strings::s;
use delia_core::log::log;
use delia_core::markdown::clock;
use delia_core::note::{NoteHeader, NoteStatus, SourceKind};
use delia_notes::{ActionError, RecorderStatus};
use serde::Serialize;
#[cfg(windows)]
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use tauri::image::Image;
use tauri::menu::{Menu, MenuItem, PredefinedMenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};
use tauri::{App, AppHandle, Manager, Wry};
#[cfg(windows)]
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
#[cfg(windows)]
use windows_sys::Win32::System::Registry::{HKEY_CURRENT_USER, REG_DWORD};
#[cfg(windows)]
use windows_sys::Win32::UI::Shell::{DefSubclassProc, SetWindowSubclass};
#[cfg(windows)]
use windows_sys::Win32::UI::WindowsAndMessaging::{
    PBT_APMRESUMEAUTOMATIC, RegisterWindowMessageW, WM_DISPLAYCHANGE, WM_DPICHANGED, WM_HOTKEY,
    WM_POWERBROADCAST, WM_SETTINGCHANGE,
};
#[cfg(windows)]
use windows_sys::core::w;

pub(crate) const TRAY_ID: &str = "main";

/// The display scale each tray size is made for, its size in pixels, and its solid and recording PNGs.
const ART: [(f64, u32, &[u8], &[u8]); 7] = [
    (
        1.0,
        16,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-16.png"),
        include_bytes!("../../../../shared/brand/tray/delia-tray-recording-16.png"),
    ),
    (
        1.25,
        20,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-20.png"),
        include_bytes!("../../../../shared/brand/tray/delia-tray-recording-20.png"),
    ),
    (
        1.5,
        24,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-24.png"),
        include_bytes!("../../../../shared/brand/tray/delia-tray-recording-24.png"),
    ),
    (
        2.0,
        32,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-32.png"),
        include_bytes!("../../../../shared/brand/tray/delia-tray-recording-32.png"),
    ),
    (
        2.5,
        40,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-40.png"),
        include_bytes!("../../../../shared/brand/tray/delia-tray-recording-40.png"),
    ),
    (
        3.0,
        48,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-48.png"),
        include_bytes!("../../../../shared/brand/tray/delia-tray-recording-48.png"),
    ),
    (
        4.0,
        64,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-64.png"),
        include_bytes!("../../../../shared/brand/tray/delia-tray-recording-64.png"),
    ),
];

/// The size and the PNG for this scale, recording or not: the first size made for this scale or a larger one; above
/// the largest, the largest.
fn art(scale: f64, recording: bool) -> (u32, &'static [u8]) {
    let (_, px, solid, recording_art) = ART
        .iter()
        .find(|a| scale <= a.0)
        .unwrap_or(&ART[ART.len() - 1]);
    (*px, if recording { recording_art } else { solid })
}

/// `SystemUsesLightTheme`: 1 is a light taskbar, which shows the black art as it is; 0 or no value is a dark one,
/// which shows it inverted to white.
fn light(value: Option<u32>) -> bool {
    value.is_some_and(|value| value != 0)
}

/// `SystemUsesLightTheme` under `HKCU\...\Themes\Personalize`, read now; `None` when it cannot be read.
#[cfg(windows)]
fn system_uses_light_theme() -> Option<u32> {
    match crate::system::read(
        HKEY_CURRENT_USER,
        r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
        "SystemUsesLightTheme",
    ) {
        Ok(Some((REG_DWORD, bytes))) => bytes.try_into().ok().map(u32::from_le_bytes),
        _ => None,
    }
}

/// Inverts the colour channels of RGBA pixels and keeps their alpha.
fn invert_rgb(rgba: &mut [u8]) {
    for pixel in rgba.as_chunks_mut::<4>().0 {
        for channel in &mut pixel[..3] {
            *channel = 255 - *channel;
        }
    }
}

/// The icon of a PNG from `ART`, inverted to white for a dark taskbar.
fn icon(png: &[u8], light: bool) -> tauri::Result<Image<'static>> {
    let image = Image::from_bytes(png)?;
    let mut rgba = image.rgba().to_vec();
    if !light {
        invert_rgb(&mut rgba);
    }
    Ok(Image::new_owned(rgba, image.width(), image.height()))
}

/// What a menu command does; its id is the menu item's and the fixture's name for it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) enum Command {
    Record,
    Stop,
    Pause,
    Resume,
    Open,
    LastNote,
    Quit,
    /// The pill's meeting prompt: Record for the meeting it offers (detection R5); never in the menu.
    RecordMeeting,
    /// The pill's meeting prompt: Not now (detection R4); never in the menu.
    NotNow,
}

impl Command {
    pub(crate) const ALL: [Command; 9] = [
        Command::Record,
        Command::Stop,
        Command::Pause,
        Command::Resume,
        Command::Open,
        Command::LastNote,
        Command::Quit,
        Command::RecordMeeting,
        Command::NotNow,
    ];

    fn id(self) -> &'static str {
        match self {
            Command::Record => "record",
            Command::Stop => "stop",
            Command::Pause => "pause",
            Command::Resume => "resume",
            Command::Open => "open",
            Command::LastNote => "lastNote",
            Command::Quit => "quit",
            Command::RecordMeeting => "recordMeeting",
            Command::NotNow => "notNow",
        }
    }
}

/// One line of the menu, in the shape of `shared/fixtures/recording/tray-menu.json`.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(tag = "item", rename_all = "camelCase")]
enum Entry {
    Command {
        command: Command,
        enabled: bool,
    },
    /// The elapsed time on the recording's timeline, which counts a pause (R36).
    Elapsed {
        ms: u64,
        paused: bool,
    },
    /// A source and its device: none when it is not connected, or while paused, when both are closed on purpose.
    Source {
        #[serde(serialize_with = "kind_name")]
        kind: SourceKind,
        device: Option<String>,
        paused: bool,
    },
    Separator,
}

fn kind_name<S: serde::Serializer>(kind: &SourceKind, serializer: S) -> Result<S::Ok, S::Error> {
    serializer.serialize_str(kind.as_str())
}

/// The menu for the recorder's status (R37); `last_note` says whether a note that is not a draft exists.
fn menu(status: &RecorderStatus, last_note: bool) -> Vec<Entry> {
    let command = |command, enabled| Entry::Command { command, enabled };
    let mut entries = Vec::new();
    if status.recording.is_some() {
        entries.push(Entry::Elapsed {
            ms: status.elapsed_ms,
            paused: status.paused,
        });
        entries.extend(status.sources.iter().map(|source| Entry::Source {
            kind: source.kind,
            device: (source.connected && !status.paused).then(|| source.device.clone()),
            paused: status.paused,
        }));
        entries.push(Entry::Separator);
        entries.push(command(Command::Stop, true));
        entries.push(command(
            if status.paused {
                Command::Resume
            } else {
                Command::Pause
            },
            true,
        ));
    } else {
        entries.push(command(Command::Record, true));
    }
    entries.extend([
        Entry::Separator,
        command(Command::Open, true),
        // The note being recorded is the last note.
        command(Command::LastNote, last_note || status.recording.is_some()),
        Entry::Separator,
        command(Command::Quit, true),
    ]);
    entries
}

/// The last note (R37): the newest note of the list (note R7) that is not a draft.
fn last_note(notes: &[NoteHeader]) -> Option<String> {
    notes
        .iter()
        .find(|note| note.status != NoteStatus::Draft)
        .map(|note| note.id.clone())
}

/// What an entry says in the UI language, before its `&` are doubled and its access key is marked.
fn label(entry: &Entry) -> String {
    match entry {
        Entry::Command { command, .. } => match command {
            Command::Record => s::record_start(),
            Command::Stop => s::record_stop(),
            Command::Pause => s::record_pause(),
            Command::Resume => s::record_resume(),
            Command::Open => s::tray_open(),
            Command::LastNote => s::tray_last_note(),
            Command::Quit => s::tray_quit(),
            Command::RecordMeeting => s::record_start(),
            Command::NotNow => s::detection_dismiss(),
        },
        Entry::Elapsed { ms, paused: false } => s::tray_recording(&clock(*ms)),
        Entry::Elapsed { ms, paused: true } => s::tray_paused(&clock(*ms)),
        Entry::Source {
            kind,
            device,
            paused,
        } => {
            let name = match kind {
                SourceKind::Microphone => s::record_source_microphone(),
                SourceKind::System => s::record_source_system(),
            };
            let state = match (paused, device) {
                (true, _) => s::record_paused(),
                (false, Some(device)) => device.clone(),
                (false, None) => s::record_source_off(),
            };
            s::tray_source(&name, &state)
        }
        Entry::Separator => String::new(),
    }
}

/// Each entry's text as the menu shows it: every `&` doubled, so it shows as itself, and an `&` before each command's
/// access key (`with_key`). Open Delia, Open last note and Quit take theirs first, so they keep them while recording.
/// Record and Stop end with the global combination, `shortcut`, after a tab: Windows shows it in the menu's shortcut
/// column (shortcuts R8).
fn texts(entries: &[Entry], shortcut: Option<&str>) -> Vec<String> {
    let mut order: Vec<usize> = (0..entries.len()).collect();
    // A stable sort: the three first, in menu order, then the rest in menu order.
    order.sort_by_key(|&index| {
        !matches!(
            entries[index],
            Entry::Command {
                command: Command::Open | Command::LastNote | Command::Quit,
                ..
            }
        )
    });
    let mut taken = Vec::new();
    let mut texts = vec![String::new(); entries.len()];
    for index in order {
        let text = label(&entries[index]);
        texts[index] = match entries[index] {
            Entry::Command { command, .. } => {
                // The combination follows the access key's choice, so its letters are never one.
                let keyed = with_key(&text, &mut taken);
                match shortcut {
                    Some(shortcut) if matches!(command, Command::Record | Command::Stop) => {
                        format!("{keyed}	{shortcut}")
                    }
                    _ => keyed,
                }
            }
            _ => text.replace('&', "&&"),
        };
    }
    texts
}

/// `text` with every `&` doubled and an `&` before its access key: the first letter starting a word that `taken`
/// does not hold, else its first letter `taken` does not hold, else none. The key, lowercase, joins `taken`.
fn with_key(text: &str, taken: &mut Vec<char>) -> String {
    let lower = |c: char| c.to_lowercase().next().unwrap_or(c);
    let chars: Vec<char> = text.chars().collect();
    let free = |at: usize| chars[at].is_alphabetic() && !taken.contains(&lower(chars[at]));
    let starts_word = |at: usize| at == 0 || !chars[at - 1].is_alphanumeric();
    let key = (0..chars.len())
        .find(|&at| free(at) && starts_word(at))
        .or_else(|| (0..chars.len()).find(|&at| free(at)));
    if let Some(at) = key {
        taken.push(lower(chars[at]));
    }
    let mut out = String::with_capacity(text.len() + 2);
    for (at, &c) in chars.iter().enumerate() {
        if key == Some(at) {
            out.push('&');
        }
        if c == '&' {
            out.push('&');
        }
        out.push(c);
    }
    out
}

/// Which item an entry is, to tell whether the menu can keep its items and change only their texts.
fn key(entry: &Entry) -> &'static str {
    match entry {
        Entry::Command { command, .. } => command.id(),
        Entry::Elapsed { .. } => "elapsed",
        Entry::Source {
            kind: SourceKind::Microphone,
            ..
        } => "microphone",
        Entry::Source {
            kind: SourceKind::System,
            ..
        } => "system",
        Entry::Separator => "separator",
    }
}

/// The tray's menu and what it shows.
pub struct Tray {
    menu: Menu<Wry>,
    /// The recorder's last report and the last note. Never held across a Win32 call, so any thread may set it.
    state: Mutex<(RecorderStatus, Option<String>)>,
    /// The global combination while Windows gives it to Delia (shortcuts R8), set as `state` is.
    shortcut: Mutex<Option<String>>,
    /// What the menu and the icon show, changed on the main thread only.
    shown: Mutex<Shown>,
    /// Set by each change. A render that finds another one running leaves it to that one, which goes round again: a
    /// broadcast such as WM_SETTINGCHANGE can arrive while Shell_NotifyIcon waits for Explorer, inside a render.
    dirty: AtomicBool,
    /// Explorer restarted, and tray-icon added the icon again with the art it had last set.
    art_lost: AtomicBool,
}

#[derive(Default)]
struct Shown {
    entries: Vec<Entry>,
    texts: Vec<String>,
    /// The PNG and the theme the icon was last set to.
    art: Option<(&'static [u8], bool)>,
}

/// Makes the tray icon and its menu for the notes as they are at launch. A taskbar that cannot take the icon yet, as
/// before Explorer starts, does not stop the launch: tray-icon adds it when the taskbar comes.
pub fn create(app: &App) -> tauri::Result<()> {
    let last = last_note(&app.state::<NotesState>().notes.list().0);
    let menu = Menu::new(app)?;
    let (_, png) = art(primary_scale(app.handle()), false);
    let light = light(system_uses_light_theme());
    let tray = TrayIconBuilder::with_id(TRAY_ID)
        .icon(icon(png, light)?)
        .tooltip(s::app_name())
        .menu(&menu)
        .show_menu_on_left_click(false)
        .on_menu_event(|app, event| {
            if let Some(command) = Command::ALL
                .into_iter()
                .find(|command| command.id() == event.id().as_ref())
            {
                run(app, command);
            }
        })
        .on_tray_icon_event(|tray, event| {
            if let TrayIconEvent::Click {
                button: MouseButton::Left,
                button_state: MouseButtonState::Up,
                ..
            } = event
            {
                crate::show_main(tray.app_handle());
            }
        })
        .build(app)?;
    app.manage(Tray {
        menu,
        state: Mutex::new((RecorderStatus::default(), last)),
        shortcut: Mutex::new(None),
        shown: Mutex::new(Shown {
            art: Some((png, light)),
            ..Shown::default()
        }),
        dirty: AtomicBool::new(false),
        art_lost: AtomicBool::new(false),
    });
    render(app.handle());
    follow_system(app.handle(), &tray)
}

/// A recorder report (R37): the menu and the icon follow it. The note of a recording is the last note from its start
/// on, as it leads the list (note R7).
pub fn recorder(app: &AppHandle, status: RecorderStatus) {
    let Some(tray) = app.try_state::<Tray>() else {
        return; // before the tray is made: it reads the notes then
    };
    {
        let mut state = tray.state.lock().unwrap();
        if let Some(id) = &status.recording {
            state.1 = Some(id.clone());
        }
        state.0 = status;
    }
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || render(&handle));
}

/// Note R17: a note moved to the Recycle Bin may have been the last note (R37); the menu takes the list's newest again.
pub fn note_gone(app: &AppHandle) {
    let Some(tray) = app.try_state::<Tray>() else {
        return;
    };
    let last = last_note(&app.state::<NotesState>().notes.list().0);
    tray.state.lock().unwrap().1 = last;
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || render(&handle));
}

/// The global combination changed (shortcuts R8): Record and Stop show it, or none when Windows does not give it.
pub fn shortcut(app: &AppHandle, shortcut: Option<String>) {
    let Some(tray) = app.try_state::<Tray>() else {
        return;
    };
    *tray.shortcut.lock().unwrap() = shortcut;
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || render(&handle));
}

/// Settings' Language changed (setup R24): the menu's texts in it.
pub fn retell(app: &AppHandle) {
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || render(&handle));
}

/// Brings the menu and the icon up to the recorder's last report, the theme and the scale. Main thread only.
fn render(app: &AppHandle) {
    let Some(tray) = app.try_state::<Tray>() else {
        return;
    };
    tray.dirty.store(true, Ordering::SeqCst);
    let Ok(mut shown) = tray.shown.try_lock() else {
        return; // the render running now goes round again
    };
    while tray.dirty.swap(false, Ordering::SeqCst) {
        if tray.art_lost.swap(false, Ordering::SeqCst) {
            shown.art = None;
        }
        // A device name can be in its text: the log holds none of it.
        if apply(app, &tray, &mut shown).is_err() {
            log("could not update the tray menu", &[]);
        }
    }
}

/// One render. The menu stays the same Menu and HMENU, so one open meanwhile is changed, never destroyed: with the
/// same items, only the texts and the enabled states that differ change; otherwise its items are replaced.
fn apply(app: &AppHandle, tray: &Tray, shown: &mut Shown) -> tauri::Result<()> {
    let (status, last) = tray.state.lock().unwrap().clone();
    let recording = status.recording.is_some();
    let entries = menu(&status, last.is_some());
    let shortcut = tray.shortcut.lock().unwrap().clone();
    let texts = texts(&entries, shortcut.as_deref());
    if entries.iter().map(key).eq(shown.entries.iter().map(key)) {
        let items = tray.menu.items()?;
        for (index, (entry, text)) in entries.iter().zip(&texts).enumerate() {
            let Some(item) = items.get(index).and_then(|item| item.as_menuitem()) else {
                continue; // a separator
            };
            if *text != shown.texts[index] {
                item.set_text(text)?;
            }
            if let (
                Entry::Command { enabled, .. },
                Entry::Command {
                    enabled: before, ..
                },
            ) = (entry, &shown.entries[index])
                && enabled != before
            {
                item.set_enabled(*enabled)?;
            }
        }
    } else {
        while tray.menu.remove_at(0)?.is_some() {}
        for (entry, text) in entries.iter().zip(&texts) {
            match entry {
                Entry::Separator => tray.menu.append(&PredefinedMenuItem::separator(app)?)?,
                Entry::Command { command, enabled } => tray.menu.append(&MenuItem::with_id(
                    app,
                    command.id(),
                    text,
                    *enabled,
                    None::<&str>,
                )?)?,
                // A line that only tells is disabled: it reads, and does nothing.
                _ => tray
                    .menu
                    .append(&MenuItem::new(app, text, false, None::<&str>)?)?,
            }
        }
    }
    shown.entries = entries;
    shown.texts = texts;
    let (_, png) = art(primary_scale(app), recording);
    let art = (png, light(system_uses_light_theme()));
    if shown.art != Some(art) {
        shown.art = Some(art);
        // A taskbar that cannot take it, as while Explorer restarts, gets it at TaskbarCreated.
        if let Some(tray) = app.tray_by_id(TRAY_ID)
            && tray.set_icon(Some(icon(art.0, art.1)?)).is_err()
        {
            log("could not change the tray icon", &[]);
        }
    }
    Ok(())
}

/// The primary monitor's scale, where the taskbar shows the tray; 1 when Windows does not say.
fn primary_scale(app: &AppHandle) -> f64 {
    app.primary_monitor()
        .ok()
        .flatten()
        .map_or(1.0, |monitor| monitor.scale_factor())
}

/// What a click on a command does. Record, Stop, Pause and Resume are the window's own (R36), run off the main thread
/// as its commands are, since a device can take `deviceAnswerMs` to open.
pub(crate) fn run(app: &AppHandle, command: Command) {
    let notes_state = app.state::<NotesState>();
    let notes = Arc::clone(&notes_state.notes);
    let action: fn(&delia_notes::Notes) -> Result<(), ActionError> = match command {
        Command::Open => return crate::show_main(app),
        Command::Quit => return crate::quit(app),
        // The pill runs its prompt's buttons itself.
        Command::RecordMeeting | Command::NotNow => return,
        Command::LastNote => {
            let last = app.state::<Tray>().state.lock().unwrap().1.clone();
            if let Some(id) = last {
                crate::show_note(app, &id);
            }
            return;
        }
        Command::Record => {
            let app = app.clone();
            tauri::async_runtime::spawn_blocking(move || {
                // Record anywhere but on an open draft makes a new note (note R14).
                if let Err(text) = notes::record(&app, None, None, None) {
                    crate::error_dialog(&text);
                }
            });
            return;
        }
        Command::Stop => delia_notes::Notes::stop,
        Command::Pause => delia_notes::Notes::pause,
        Command::Resume => delia_notes::Notes::resume,
    };
    tauri::async_runtime::spawn_blocking(move || match action(&notes) {
        // The recording ended meanwhile, which is what was asked or no longer matters.
        Ok(()) | Err(ActionError::NotRecording) => {}
        Err(e) => crate::error_dialog(&notes::action_error(e)),
    });
}

/// The message Explorer broadcasts when it starts, as after a crash.
#[cfg(windows)]
pub(crate) fn taskbar_created() -> u32 {
    static MESSAGE: OnceLock<u32> = OnceLock::new();
    // SAFETY: the name is a NUL-terminated literal.
    *MESSAGE.get_or_init(|| unsafe { RegisterWindowMessageW(w!("TaskbarCreated")) })
}

/// Follows the theme and the scale on the tray's own window, tray-icon's hidden top-level window, which muda subclasses
/// for the menu too, and takes the global shortcut's `WM_HOTKEY` there (shortcuts R3). Windows sends it WM_SETTINGCHANGE when the taskbar's theme changes, WM_DISPLAYCHANGE when the
/// displays change, and WM_DPICHANGED when the scale of its monitor, the primary one, changes. Tauri reports these only
/// for its own windows, and with the main window closed there is none.
#[cfg(windows)]
fn follow_system(app: &AppHandle, tray: &TrayIcon) -> tauri::Result<()> {
    let hwnd = tray.with_inner_tray_icon(|inner| inner.window_handle() as isize)?;
    taskbar_created();
    // The handle lives as long as the window, which lives as long as the app, so it is never freed.
    let data = Box::into_raw(Box::new(app.clone())) as usize;
    // SAFETY: the window is the tray icon's, alive and on this thread; `data` is a leaked AppHandle the procedure reads.
    if unsafe { SetWindowSubclass(hwnd as HWND, Some(on_message), 1, data) } == 0 {
        log(
            "the tray will not follow the theme and the scale: no subclass",
            &[],
        );
    }
    Ok(())
}

#[cfg(windows)]
unsafe extern "system" fn on_message(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    _id: usize,
    data: usize,
) -> LRESULT {
    // tray-icon handles each message first: at TaskbarCreated it adds the icon again, which can then change.
    // SAFETY: the arguments are the ones this subclass procedure was called with.
    let result = unsafe { DefSubclassProc(hwnd, message, wparam, lparam) };
    if message == WM_HOTKEY && wparam == crate::shortcuts::HOTKEY_ID as WPARAM {
        // SAFETY: `data` is the AppHandle `follow_system` leaked for this window.
        crate::shortcuts::pressed(unsafe { &*(data as *const AppHandle) });
    }
    // Calendar R9: a wait does not count the time the PC slept, so the calendar is read again as it wakes.
    if message == WM_POWERBROADCAST && wparam == PBT_APMRESUMEAUTOMATIC as WPARAM {
        // SAFETY: `data` is the AppHandle `follow_system` leaked for this window.
        crate::calendar::start(unsafe { &*(data as *const AppHandle) });
    }
    let taskbar = message == taskbar_created();
    if taskbar || matches!(message, WM_SETTINGCHANGE | WM_DISPLAYCHANGE | WM_DPICHANGED) {
        // SAFETY: `data` is the AppHandle `follow_system` leaked for this window.
        let app = unsafe { &*(data as *const AppHandle) };
        if taskbar && let Some(tray) = app.try_state::<Tray>() {
            tray.art_lost.store(true, Ordering::SeqCst);
        }
        render(app);
    }
    result
}

#[cfg(target_os = "linux")]
fn system_uses_light_theme() -> Option<u32> {
    use gtk::prelude::*;
    gtk::Settings::default().map(|s| u32::from(!s.is_gtk_application_prefer_dark_theme()))
}

#[cfg(target_os = "linux")]
fn follow_system(app: &AppHandle, _tray: &TrayIcon) -> tauri::Result<()> {
    use gtk::prelude::*;
    if let Some(settings) = gtk::Settings::default() {
        for property in ["gtk-application-prefer-dark-theme", "gtk-theme-name"] {
            let app = app.clone();
            settings.connect_notify_local(Some(property), move |_, _| render(&app));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{Command, Entry, art, invert_rgb, last_note, light, menu, texts, with_key};
    use delia_audio::TrackStatus;
    use delia_core::note::SourceKind;
    use delia_notes::RecorderStatus;
    use delia_store::note_file::parse_note;

    // spec: recording R37
    #[test]
    fn the_menu_follows_the_recorder() {
        let fixture: serde_json::Value = serde_json::from_str(include_str!(
            "../../../../shared/fixtures/recording/tray-menu.json"
        ))
        .unwrap();
        let cases = fixture["cases"].as_array().unwrap();
        assert!(!cases.is_empty());
        for case in cases {
            let name = case["name"].as_str().unwrap();
            let status = &case["status"];
            let status = RecorderStatus {
                seq: 0,
                recording: status["recording"].as_str().map(String::from),
                elapsed_ms: status["elapsedMs"].as_u64().unwrap(),
                paused: status["paused"].as_bool().unwrap(),
                paused_once: false,
                others_lines: 0,
                others_quiet: None,
                resuming: false,
                saving: false,
                sources: status["sources"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|source| TrackStatus {
                        kind: SourceKind::parse(source["kind"].as_str().unwrap()).unwrap(),
                        connected: source["connected"].as_bool().unwrap(),
                        device: source["device"].as_str().unwrap().into(),
                        devices: Vec::new(),
                        level: 0.0,
                        received: true,
                        peak_seen: 0.0,
                        warnings: Vec::new(),
                        stand_in: None,
                    })
                    .collect(),
            };
            let entries = menu(&status, case["lastNote"].as_bool().unwrap());
            assert_eq!(
                serde_json::to_value(&entries).unwrap(),
                case["menu"],
                "{name}"
            );
        }
    }

    // spec: recording R37
    // spec: note R7 R13
    #[test]
    fn the_last_note_is_the_newest_that_is_not_a_draft() {
        let note = |id: &str, file: &[u8]| {
            let mut note = parse_note(file).unwrap();
            note.id = id.into();
            note.header()
        };
        let draft = include_bytes!("../../../../shared/fixtures/note/valid/draft.json");
        let ready = include_bytes!("../../../../shared/fixtures/note/valid/ready-call.json");
        let failed = include_bytes!("../../../../shared/fixtures/note/valid/failed.json");
        let recording = include_bytes!("../../../../shared/fixtures/note/valid/recording.json");
        // The list is newest first (note R7).
        let list = [note("3", draft), note("2", failed), note("1", ready)];
        assert_eq!(last_note(&list).as_deref(), Some("2"));
        let list = [note("2", recording), note("1", ready)];
        assert_eq!(last_note(&list).as_deref(), Some("2"));
        assert_eq!(
            last_note(&[note("1", draft)]),
            None,
            "a draft holds no call"
        );
        assert_eq!(last_note(&[]), None);
    }

    fn recording(paused: bool, device: &str) -> RecorderStatus {
        RecorderStatus {
            seq: 0,
            recording: Some("1762070400000".into()),
            elapsed_ms: 61000,
            paused,
            paused_once: false,
            others_lines: 0,
            others_quiet: None,
            resuming: false,
            saving: false,
            sources: vec![TrackStatus {
                kind: SourceKind::Microphone,
                connected: true,
                device: device.into(),
                devices: Vec::new(),
                level: 0.0,
                received: true,
                peak_seen: 0.0,
                warnings: Vec::new(),
                stand_in: None,
            }],
        }
    }

    // spec: recording R37. Windows' menus take `&` as the mark of an access key (docs/platforms/windows.md).
    #[test]
    fn each_command_has_its_own_access_key_and_keeps_it_while_recording() {
        let rest = menu(&RecorderStatus::default(), true);
        let states = [
            rest.clone(),
            menu(&recording(false, "Mic"), true),
            menu(&recording(true, "Mic"), true),
        ];
        let text_of = |entries: &[Entry], command: Command| {
            let at = entries
                .iter()
                .position(|e| matches!(e, Entry::Command { command: c, .. } if *c == command))
                .unwrap();
            texts(entries, None)[at].clone()
        };
        for entries in &states {
            let mut keys = Vec::new();
            for (entry, text) in entries.iter().zip(texts(entries, None)) {
                if !matches!(entry, Entry::Command { .. }) {
                    continue;
                }
                let marks: Vec<usize> = text.match_indices('&').map(|(at, _)| at).collect();
                assert_eq!(marks.len(), 1, "{text}: one access key");
                let key = text[marks[0] + 1..].chars().next().unwrap();
                keys.push(key.to_lowercase().next().unwrap());
            }
            let mut unique = keys.clone();
            unique.sort();
            unique.dedup();
            assert_eq!(unique.len(), keys.len(), "{keys:?}: no key twice");
            for command in [Command::Open, Command::LastNote, Command::Quit] {
                assert_eq!(text_of(entries, command), text_of(&rest, command));
            }
        }
    }

    // spec: shortcuts R8
    #[test]
    fn record_and_stop_show_the_global_combination_in_the_shortcut_column() {
        let combination = Some("Ctrl+Alt+Shift+R");
        let rest = menu(&RecorderStatus::default(), true);
        let keyed = texts(&rest, combination);
        assert_eq!(
            keyed[0],
            format!("{}\tCtrl+Alt+Shift+R", texts(&rest, None)[0])
        );
        assert!(
            keyed[0].starts_with("&"),
            "the access key is the text's: {}",
            keyed[0]
        );
        let recording = menu(&recording(false, "Mic"), true);
        let keyed = texts(&recording, combination);
        for (entry, text) in recording.iter().zip(&keyed) {
            let shows = text.ends_with("\tCtrl+Alt+Shift+R");
            match entry {
                Entry::Command {
                    command: Command::Stop,
                    ..
                } => assert!(shows, "{text}"),
                _ => assert!(!shows && !text.contains('\t'), "{text}"),
            }
        }
        // No combination while Windows does not give it: no shortcut column.
        assert!(texts(&rest, None).iter().all(|text| !text.contains('\t')));
    }

    // spec: recording R37
    #[test]
    fn an_ampersand_in_a_device_name_shows_as_itself() {
        let entries = menu(&recording(false, "Jabra & Co"), true);
        let line = &texts(&entries, None)[1];
        assert!(line.ends_with("Jabra && Co"), "{line}");
    }

    #[test]
    fn access_keys_take_word_starts_first_and_skip_taken_letters() {
        let keyed = |labels: &[&str]| {
            let mut taken = Vec::new();
            labels
                .iter()
                .map(|label| with_key(label, &mut taken))
                .collect::<Vec<_>>()
        };
        // The order texts() gives them: Open Delia, Open last note and Quit first, then the recording's commands.
        assert_eq!(
            keyed(&[
                "Open Delia",
                "Open last note",
                "Quit Delia",
                "Stop",
                "Pause"
            ]),
            [
                "&Open Delia",
                "Open &last note",
                "&Quit Delia",
                "&Stop",
                "&Pause"
            ]
        );
        assert_eq!(
            keyed(&[
                "Открыть Delia",
                "Открыть последнюю заметку",
                "Выйти из Delia",
                "Остановить",
                "Пауза"
            ]),
            [
                "&Открыть Delia",
                "Открыть &последнюю заметку",
                "&Выйти из Delia",
                "О&становить",
                "П&ауза"
            ]
        );
        assert_eq!(keyed(&["A & B", "a"]), ["&A && B", "a"], "no letter left");
    }

    #[test]
    fn the_art_follows_the_scale_and_the_recording() {
        for (scale, px) in [
            (1.0, 16),
            (1.25, 20),
            (1.75, 32),
            (2.0, 32),
            (0.5, 16),
            (5.0, 64),
        ] {
            assert_eq!(art(scale, false).0, px, "scale {scale}");
            assert_eq!(art(scale, true).0, px, "scale {scale}, recording");
            assert_ne!(art(scale, true).1, art(scale, false).1, "scale {scale}");
        }
        assert_eq!(
            art(1.0, false).1,
            include_bytes!("../../../../shared/brand/tray/delia-tray-solid-16.png")
        );
        assert_eq!(
            art(2.0, true).1,
            include_bytes!("../../../../shared/brand/tray/delia-tray-recording-32.png")
        );
    }

    #[test]
    fn a_light_taskbar_shows_the_black_art_and_a_dark_one_white() {
        assert!(light(Some(1)));
        assert!(!light(Some(0)), "dark");
        assert!(!light(None), "no value: dark, the default since Windows 11");
    }

    #[test]
    fn invert_rgb_keeps_alpha() {
        let mut rgba = [0, 0, 0, 255, 0, 0, 0, 0];
        invert_rgb(&mut rgba);
        assert_eq!(rgba, [255, 255, 255, 255, 255, 255, 255, 0]);
    }
}
