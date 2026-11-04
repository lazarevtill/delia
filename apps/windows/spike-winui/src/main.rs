#![windows_subsystem = "windows"]
//! THROWAWAY spike: can windows-reactor 0.100.0 (WinUI 3 in Rust) carry Delia's Windows UI in place of Tauri and
//! Svelte? A tray app with Home, Notes and Settings over the real `delia_notes::Notes`, a Record control fed by the
//! recorder's events from background threads, and the generated strings.
//!
//! Flags, so it can be driven without keyboard or mouse input:
//! `--show` opens the window at launch (else it starts hidden in the tray), `--page home|notes|settings` picks the
//! first page, `--record-for <seconds>` records that long and stops, `--island shown|hidden` opens the island window,
//! `--island-keep-canvas` keeps its animation in the tree while hidden, `--notes-words <n>` fills the notes editor of
//! a note without a saved notes file with n words, `--notes-textbox` uses a multi-line TextBox for it instead of the
//! RichEditBox.

mod island;
mod tray;
#[allow(dead_code)] // the shell's whole catalogue; the spike shows a few
#[path = "../../shell/src/strings.rs"]
mod strings;

use delia_core::note::{Language, Note, NoteStatus};
use delia_notes::{Labels, Notes, NotesEvent, ProgressStage, RecorderStatus, SpeechEngines, StartError};
use delia_store::DataDir;
use delia_store::notes::NoteStore;
use delia_store::settings::load_settings;
use std::rc::Rc;
use std::sync::mpsc::{self, Receiver};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};
use strings::s;
use windows_reactor::*;
use windows_sys::Win32::System::Threading::GetCurrentThreadId;

static LAUNCH: OnceLock<Instant> = OnceLock::new();
static NOTES: OnceLock<Arc<Notes>> = OnceLock::new();
/// Every event the recorder and the runner report, from their own threads.
static EVENTS: OnceLock<Mutex<Receiver<NotesEvent>>> = OnceLock::new();

fn notes() -> &'static Notes {
    NOTES.get().expect("the notes open before the window")
}

fn thread() -> u32 {
    // SAFETY: no arguments, cannot fail.
    unsafe { GetCurrentThreadId() }
}

fn since_launch() -> u128 {
    LAUNCH.get().map_or(0, |t| t.elapsed().as_millis())
}

#[derive(Clone, PartialEq)]
struct Options {
    page: String,
    record_for: Option<u64>,
    language: Language,
    data: String,
    island: Option<bool>,
    island_keep_canvas: bool,
    notes_words: Option<usize>,
    textbox_editor: bool,
}

enum Msg {
    Page(Option<String>),
    Select(Option<usize>),
    Events(Vec<NotesEvent>),
    Record,
    Started(Result<String, String>),
    Stop,
    Stopped(Result<(), String>),
    Open,
    Quit,
    OpenIsland,
    Island(bool),
    NotesText(String),
    SaveTick,
    Saved(Result<usize, String>),
}

/// shortcut: the spike's save delay for the notes editor; a port reads it from shared/config.
const SAVE_AFTER: Duration = Duration::from_millis(700);

struct Root {
    page: String,
    notes: Vec<Note>,
    unreadable: usize,
    selected: Option<String>,
    detail: Option<Rc<Note>>,
    /// Grows with each new `detail`, so the virtualized lines rebuild their keys.
    revision: u64,
    status: RecorderStatus,
    progress: Option<String>,
    /// A start or a stop is running.
    busy: bool,
    error: Option<String>,
    can_record: bool,
    record_for: Option<u64>,
    language: Language,
    /// The "My notes" text of `notes_owner`, as the editor reported it.
    my_notes: String,
    notes_owner: Option<String>,
    notes_changed_at: Option<Instant>,
    /// A save timer is running; there is never more than one.
    save_timer: bool,
    notes_words: Option<usize>,
    notes_dir: std::path::PathBuf,
    island: Option<bool>,
    island_keep_canvas: bool,
    textbox_editor: bool,
}

/// Waits on a pool thread for the next events and hands them to `update` as one message; `update` then waits again.
/// Reactor's only way into a component from another thread is a background task's one result.
fn listen(context: &ComponentContext<Root>) {
    context.spawn_background(|_| {
        let events = EVENTS.get().expect("the event channel").lock().unwrap();
        let mut batch: Vec<NotesEvent> = events.recv().into_iter().collect();
        batch.extend(events.try_iter());
        Msg::Events(batch)
    });
}

impl Root {
    fn refresh(&mut self) {
        (self.notes, self.unreadable) = notes().list();
        self.detail = self.selected.as_deref().and_then(|id| notes().get(id)).map(Rc::new);
        self.revision += 1;
        if self.notes_owner != self.selected {
            self.load_my_notes();
        }
    }

    /// Takes the selected note's "My notes" from its file, or the generated words of `--notes-words`.
    /// shortcut: read on the UI thread; a port reads in the background.
    fn load_my_notes(&mut self) {
        self.notes_owner = self.selected.clone();
        self.notes_changed_at = None;
        self.my_notes = match &self.selected {
            None => String::new(),
            Some(id) => std::fs::read_to_string(self.notes_dir.join(format!("{id}.txt")))
                .ok()
                .or_else(|| self.notes_words.map(words))
                .unwrap_or_default(),
        };
        eprintln!("[{} ms] my notes loaded: {} bytes", since_launch(), self.my_notes.len());
    }

    /// Writes the notes text in the background, with LF line endings (the editor reports CR).
    fn save_my_notes(&self, context: &ComponentContext<Self>) {
        let Some(id) = self.notes_owner.clone() else {
            return;
        };
        let path = self.notes_dir.join(format!("{id}.txt"));
        let text = lf(&self.my_notes);
        context.spawn_background(move |_| {
            let written = path
                .parent()
                .map_or(Ok(()), std::fs::create_dir_all)
                .and_then(|()| std::fs::write(&path, text.as_bytes()))
                .map(|()| text.len())
                .map_err(|e| e.to_string());
            Msg::Saved(written)
        });
    }
}

/// The text with LF line ends and no trailing line ends: the form saved, and the form two texts are compared in.
fn lf(text: &str) -> String {
    text.replace("\r\n", "\n").replace('\r', "\n").trim_end_matches('\n').to_string()
}

/// `n` words of filler in lines of 12, for the notes editor's memory measurement.
fn words(n: usize) -> String {
    const WORDS: [&str; 8] = ["agenda", "release", "Friday", "budget", "заметка", "follow-up", "owner", "review"];
    let mut text = String::new();
    for i in 0..n {
        text.push_str(WORDS[i % WORDS.len()]);
        text.push(if (i + 1) % 12 == 0 { '\n' } else { ' ' });
    }
    text
}

impl Component for Root {
    type Input = Options;
    type Message = Msg;

    fn create(options: &Options, context: &ComponentContext<Self>) -> Self {
        let sender = context.sender();
        tray::create(&s::app_name(), &s::tray_open(), &s::tray_quit(), move |command| {
            sender.send(match command {
                tray::Command::Open => Msg::Open,
                tray::Command::Quit => Msg::Quit,
                tray::Command::Island(show) => Msg::Island(show),
            });
        });
        listen(context);
        if options.record_for.is_some() {
            context.sender().send(Msg::Record);
        }
        if options.island.is_some() {
            context.sender().send(Msg::OpenIsland);
        }
        let (list, unreadable) = notes().list();
        Root {
            page: options.page.clone(),
            notes: list,
            unreadable,
            selected: None,
            detail: None,
            revision: 0,
            status: RecorderStatus::default(),
            progress: None,
            busy: false,
            error: None,
            can_record: notes().engines_installed(options.language),
            record_for: options.record_for,
            language: options.language,
            my_notes: String::new(),
            notes_owner: None,
            notes_changed_at: None,
            save_timer: false,
            notes_words: options.notes_words,
            notes_dir: std::path::PathBuf::from(&options.data).join("spike-my-notes"),
            island: options.island,
            island_keep_canvas: options.island_keep_canvas,
            textbox_editor: options.textbox_editor,
        }
    }

    fn update(&mut self, message: Msg, context: &ComponentContext<Self>) {
        match message {
            Msg::Page(Some(page)) => self.page = page,
            Msg::Page(None) => {}
            Msg::Select(index) => {
                if self.save_timer {
                    self.save_my_notes(context); // the last edits of the note being left
                }
                self.selected = index.and_then(|i| self.notes.get(i)).map(|n| n.id.clone());
                self.refresh();
            }
            Msg::Events(batch) => {
                let count = batch.len();
                let mut changed = false;
                for event in batch {
                    match event {
                        NotesEvent::Changed(_) => changed = true,
                        NotesEvent::Recorder(status) => self.status = status,
                        NotesEvent::Progress(p) => {
                            self.progress = Some(match p.stage {
                                ProgressStage::Microphone => s::notes_stage_microphone(&secs(p.done_ms), &secs(p.total_ms)),
                                ProgressStage::System => s::notes_stage_system(&secs(p.done_ms), &secs(p.total_ms)),
                                ProgressStage::Speakers => s::notes_stage_speakers(),
                                ProgressStage::Saving => s::notes_stage_saving(),
                            })
                        }
                    }
                }
                if changed {
                    self.refresh();
                }
                let levels: Vec<String> = self
                    .status
                    .sources
                    .iter()
                    .map(|t| format!("{}={:.3}", t.kind.as_str(), t.level))
                    .collect();
                eprintln!(
                    "[{} ms] ui thread {}: {count} events, recording={:?} elapsed={} ms levels={levels:?} selected lines={}",
                    since_launch(),
                    thread(),
                    self.status.recording,
                    self.status.elapsed_ms,
                    self.detail.as_ref().map_or(0, |n| n.lines.len()),
                );
                if count > 0 {
                    listen(context);
                }
            }
            Msg::Record => {
                if self.busy || self.status.recording.is_some() {
                    return;
                }
                self.busy = true;
                self.error = None;
                let language = self.language;
                context.spawn_background(move |_| {
                    let stamp = local_stamp();
                    let title = s::notes_title_default(stamp.get(5..).unwrap_or(&stamp));
                    Msg::Started(notes().start(title, stamp, language).map_err(start_error))
                });
            }
            Msg::Started(result) => {
                self.busy = false;
                match result {
                    Ok(id) => {
                        eprintln!("[{} ms] ui: recording note {id}", since_launch());
                        self.status.recording = Some(id.clone());
                        self.page = "notes".into();
                        self.selected = Some(id);
                        self.refresh();
                        if let Some(seconds) = self.record_for {
                            context.spawn_background(move |_| {
                                std::thread::sleep(Duration::from_secs(seconds));
                                Msg::Stop
                            });
                        }
                    }
                    Err(e) => self.error = Some(e),
                }
            }
            Msg::Stop => {
                if self.busy || self.status.recording.is_none() {
                    return;
                }
                self.busy = true;
                context.spawn_background(|_| Msg::Stopped(notes().stop().map_err(|e| format!("{e:?}"))));
            }
            Msg::Stopped(result) => {
                eprintln!("[{} ms] ui: stopped {result:?}", since_launch());
                self.busy = false;
                self.status.recording = None;
                self.error = result.err();
                self.refresh();
            }
            Msg::Open => tray::show_main(),
            Msg::Quit => {
                // R22: Quit during a call stops it as Stop does. shortcut: blocks the UI thread for the stop.
                let _ = notes().stop();
                if self.save_timer {
                    self.save_my_notes(context);
                }
                island::send(island::IslandMsg::Close);
                tray::allow_close();
                let _ = context.window().request_close();
            }
            Msg::OpenIsland => {
                let opened = context.open_window(View::component::<island::Island>(island::IslandInput {
                    visible: self.island == Some(true),
                    keep_canvas: self.island_keep_canvas,
                    label: s::app_name(),
                }));
                eprintln!("[{} ms] island window requested: {opened}", since_launch());
            }
            Msg::Island(show) => {
                let sent = island::send(if show { island::IslandMsg::Show } else { island::IslandMsg::Hide });
                eprintln!("[{} ms] island show={show} sent={sent}", since_launch());
            }
            Msg::NotesText(text) => {
                // The editor reports its own form of the same text (CR line ends, a final CR): not an edit. The text
                // is still kept as reported, so handing it back to the editor sets nothing.
                let same = lf(&text) == lf(&self.my_notes);
                self.my_notes = text;
                if same {
                    return;
                }
                eprintln!("[{} ms] my notes changed: {} bytes", since_launch(), self.my_notes.len());
                self.notes_changed_at = Some(Instant::now());
                if !self.save_timer {
                    self.save_timer = true;
                    context.spawn_background(|_| {
                        std::thread::sleep(SAVE_AFTER);
                        Msg::SaveTick
                    });
                }
            }
            Msg::SaveTick => {
                let quiet = self.notes_changed_at.map_or(SAVE_AFTER, |t| t.elapsed());
                if quiet < SAVE_AFTER {
                    let left = SAVE_AFTER - quiet;
                    context.spawn_background(move |_| {
                        std::thread::sleep(left);
                        Msg::SaveTick
                    });
                } else {
                    self.save_timer = false;
                    self.save_my_notes(context);
                }
            }
            Msg::Saved(result) => eprintln!("[{} ms] my notes saved: {result:?}", since_launch()),
        }
    }

    fn view(&self, options: &Options, context: &mut ViewContext<Self>) -> View {
        context.window_title(s::app_name());
        context.window_visuals(WindowVisuals::new().backdrop(WindowBackdrop::Mica).client_size(1000.0, 680.0));
        context.use_effect("mounted", (), || {
            eprintln!("[{} ms] mounted on ui thread {}", since_launch(), thread());
            None
        });
        let items = [("home", s::page_home()), ("notes", s::page_notes()), ("settings", s::page_settings())]
            .map(|(tag, label)| {
                KeyedView::new(
                    tag,
                    NavigationViewItem::new()
                        .tag(tag)
                        .is_selected(self.page == tag)
                        .automation_id(format!("nav-{tag}"))
                        .slot(NavigationViewItemSlot::Content, label),
                )
            });
        let page = match self.page.as_str() {
            "notes" => self.notes_page(context),
            "settings" => settings_page(options),
            _ => home_page(),
        };
        NavigationView::new()
            .pane_display_mode(NavigationViewPaneDisplayMode::Left)
            .pane_title(s::app_name())
            .is_settings_visible(false)
            .is_back_button_visible(NavigationViewBackButtonVisible::Collapsed)
            .on_selected_tag_changed(context.callback(Msg::Page))
            .slots([
                SlotView::collection(NavigationViewSlot::MenuItems, items),
                SlotView::new(
                    NavigationViewSlot::Content,
                    Grid::new().rows([GridLength::Auto, GridLength::STAR]).children((
                        Border::new().grid_row(0).padding(Thickness::xy(16.0, 12.0)).content(self.record_bar(context)),
                        Border::new().grid_row(1).padding(Thickness::xy(16.0, 0.0)).content(page),
                    )),
                ),
            ])
    }
}

impl Root {
    fn record_bar(&self, context: &mut ViewContext<Self>) -> View {
        let recording = self.status.recording.is_some();
        let sources = self.status.sources.iter().map(|track| {
            let name = match track.kind.as_str() {
                "microphone" => s::record_source_microphone(),
                _ => s::record_source_system(),
            };
            let percent = (track.level * 100.0).round().clamp(0.0, 100.0);
            (
                track.kind.as_str().to_string(),
                StackPanel::new().orientation(Orientation::Horizontal).spacing(6.0).children((
                    TextBlock::new().text(name),
                    ProgressBar::new()
                        .minimum(0.0)
                        .maximum(100.0)
                        .value(f64::from(percent))
                        .width(80.0)
                        .vertical_alignment(VerticalAlignment::Center)
                        .automation_id(format!("meter-{}", track.kind.as_str())),
                    TextBlock::new()
                        .text(s::unit_percent(&percent.to_string()))
                        .automation_id(format!("level-{}", track.kind.as_str())),
                )),
            )
        });
        let note = if let Some(e) = &self.error {
            e.clone()
        } else if !self.can_record && !recording {
            s::record_needs_model()
        } else {
            self.progress.clone().unwrap_or_default()
        };
        StackPanel::new().orientation(Orientation::Horizontal).spacing(16.0).children((
            Button::new()
                .is_enabled(!self.busy && (recording || self.can_record))
                .automation_id("record")
                .on_click(context.callback(move |()| if recording { Msg::Stop } else { Msg::Record }))
                .content(if recording { s::record_stop() } else { s::record_start() }),
            TextBlock::new()
                .text(clock(self.status.elapsed_ms))
                .font_size(20.0)
                .automation_id("elapsed"),
            StackPanel::new().orientation(Orientation::Horizontal).spacing(16.0).keyed_children(sources),
            TextBlock::new().text(note).automation_id("record-note"),
        ))
    }

    fn notes_page(&self, context: &mut ViewContext<Self>) -> View {
        let selected = self.selected.as_ref().and_then(|id| self.notes.iter().position(|n| &n.id == id));
        let items = self.notes.iter().map(|note| {
            KeyedView::new(
                note.id.clone(),
                ListViewItem::new()
                    .tag(note.id.clone())
                    .automation_name(note.title.clone())
                    .automation_id(format!("note-{}", note.id))
                    .content(StackPanel::new().margin(Thickness::xy(4.0, 6.0)).children((
                        TextBlock::new().text(note.title.clone()).font_weight(FontWeight::SEMI_BOLD),
                        TextBlock::new().text(format!("{} · {}", note.start_local, status_text(note.status))),
                    ))),
            )
        });
        let unreadable = TextBlock::new()
            .grid_row(0)
            .text(if self.unreadable > 0 { s::notes_unreadable(&self.unreadable.to_string()) } else { String::new() });
        let detail: View = match &self.detail {
            None => TextBlock::new()
                .text(if self.notes.is_empty() { s::notes_empty() } else { s::notes_select() })
                .into(),
            Some(note) => Grid::new().columns([GridLength::STAR, GridLength::STAR]).column_spacing(16.0).children((
                ScrollViewer::new().grid_column(0).content(StackPanel::new().spacing(6.0).children((
                TextBlock::new()
                    .text(note.title.clone())
                    .font_size(22.0)
                    .font_weight(FontWeight::BOLD)
                    .is_text_selection_enabled(true)
                    .automation_id("detail-title"),
                TextBlock::new()
                    .text(format!("{} · {} · {}", note.start_local, status_text(note.status), note.lines.len()))
                    .automation_id("detail-meta"),
                // Virtualized: only the lines in view are built, so an hour-long transcript stays cheap.
                ItemsRepeater::new().virtual_source(VirtualSource::new(
                    self.revision,
                    note.lines.len(),
                    {
                        let note = Rc::clone(note);
                        move |i| note.lines[i].id.clone()
                    },
                    {
                        let note = Rc::clone(note);
                        move |i| {
                            let line = &note.lines[i];
                            TextBlock::new()
                                .text(format!("[{}] {}: {}", clock(line.start_ms), speaker(&note, &line.speaker), line.text))
                                .text_wrapping(TextWrapping::Wrap)
                                .is_text_selection_enabled(true)
                                .margin(Thickness::xy(0.0, 2.0))
                                .automation_id(format!("line-{}", line.id))
                        }
                    },
                )),
                ))),
                // Phase 2's "My notes": the editor reports its whole text on each change; the text is kept as it
                // reports it (CR line ends), so handing it back never resets the caret, and saved after a quiet spell.
                // shortcut: label and name not in the string catalog.
                if self.textbox_editor {
                    TextBox::new()
                        .grid_column(1)
                        .accepts_return(true)
                        .text_wrapping(TextWrapping::Wrap)
                        .automation_id("my-notes")
                        .automation_name("My notes")
                        .placeholder_text("My notes")
                        .text(self.my_notes.clone())
                        .on_text_changed(context.callback(Msg::NotesText))
                        .into()
                } else {
                    View::from(
                        RichEditBox::new()
                            .grid_column(1)
                            .automation_id("my-notes")
                            .automation_name("My notes")
                            .placeholder_text("My notes")
                            .text(self.my_notes.clone())
                            .on_text_changed(context.callback(Msg::NotesText)),
                    )
                },
            )),
        };
        Grid::new()
            .columns([GridLength::Pixel(300.0), GridLength::STAR])
            .column_spacing(16.0)
            .children((
                Grid::new().grid_column(0).rows([GridLength::Auto, GridLength::STAR]).children((
                    unreadable,
                    ListView::new()
                        .grid_row(1)
                        .automation_id("notes-list")
                        .automation_name(s::page_notes())
                        .selected_index(selected)
                        .on_selection_changed(context.callback(Msg::Select))
                        .collection_slot(ListViewSlot::Items, items),
                )),
                Border::new().grid_column(1).content(detail),
            ))
    }
}

fn home_page() -> View {
    StackPanel::new().spacing(8.0).children((
        TextBlock::new().text(s::page_home()).font_size(28.0).font_weight(FontWeight::BOLD),
        TextBlock::new().text(s::app_name()),
    ))
}

fn settings_page(options: &Options) -> View {
    let language = match options.language {
        Language::Russian => s::settings_meeting_language_ru(),
        _ => s::settings_meeting_language_auto(),
    };
    StackPanel::new().spacing(8.0).children((
        TextBlock::new().text(s::page_settings()).font_size(28.0).font_weight(FontWeight::BOLD),
        TextBlock::new().text(format!("{}: {language}", s::settings_meeting_language())),
        TextBlock::new().text(options.data.clone()).is_text_selection_enabled(true),
    ))
}

fn status_text(status: NoteStatus) -> String {
    match status {
        NoteStatus::Recording => s::notes_status_recording(),
        NoteStatus::Processing => s::notes_status_processing(),
        NoteStatus::Ready => s::notes_status_ready(),
        NoteStatus::Failed => s::notes_status_failed(),
    }
}

/// The speaker's name in the note, else its id.
fn speaker<'a>(note: &'a Note, id: &'a str) -> &'a str {
    note.speakers.iter().find(|s| s.id == id).map_or(id, |s| s.name.as_str())
}

fn secs(ms: u64) -> String {
    (ms / 1000).to_string()
}

fn clock(ms: u64) -> String {
    format!("{:02}:{:02}", ms / 60_000, ms / 1000 % 60)
}

/// What Record says when a start fails (the shell's `start_error`).
fn start_error(error: StartError) -> String {
    match error {
        StartError::AlreadyRecording => s::record_error_busy(),
        StartError::ModelMissing(_) => s::record_needs_model(),
        StartError::NoAudio => s::record_error_no_audio(),
        StartError::Io(reason) => s::record_error_other(&reason),
    }
}

/// `YYYY-MM-DD HH:MM` in local time (the shell's `local_stamp`).
fn local_stamp() -> String {
    use windows_sys::Win32::System::SystemInformation::GetLocalTime;
    // SAFETY: SYSTEMTIME is plain data that GetLocalTime fills.
    let now = unsafe {
        let mut now = std::mem::zeroed();
        GetLocalTime(&mut now);
        now
    };
    format!("{:04}-{:02}-{:02} {:02}:{:02}", now.wYear, now.wMonth, now.wDay, now.wHour, now.wMinute)
}

fn main() {
    LAUNCH.set(Instant::now()).unwrap();
    let mut args = std::env::args().skip(1);
    let mut show = false;
    let mut page = "home".to_string();
    let mut record_for = None;
    let mut island = None;
    let mut island_keep_canvas = false;
    let mut notes_words = None;
    let mut textbox_editor = false;
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "--show" => show = true,
            "--page" => page = args.next().expect("--page needs a page"),
            "--record-for" => record_for = Some(args.next().and_then(|v| v.parse().ok()).expect("--record-for needs seconds")),
            "--island" => island = Some(args.next().expect("--island needs shown or hidden") == "shown"),
            "--island-keep-canvas" => island_keep_canvas = true,
            "--notes-words" => notes_words = Some(args.next().and_then(|v| v.parse().ok()).expect("--notes-words needs a count")),
            "--notes-textbox" => textbox_editor = true,
            other => panic!("unknown argument {other}"),
        }
    }

    let dir = DataDir::system().expect("the data folder");
    let models = std::env::var_os("DELIA_MODELS_DIR").map_or_else(|| dir.root().join("models"), Into::into);
    let language = load_settings(&dir).meeting_language;
    let (send, receive) = mpsc::channel();
    EVENTS.set(Mutex::new(receive)).unwrap();
    let emit_thread_logged = std::sync::atomic::AtomicBool::new(false);
    let emit = Arc::new(move |event: NotesEvent| {
        if !emit_thread_logged.swap(true, std::sync::atomic::Ordering::Relaxed) {
            eprintln!("[{} ms] first event emitted on thread {}", since_launch(), thread());
        }
        let _ = send.send(event);
    });
    let notes = Notes::open(
        NoteStore::open(&dir).expect("the note store"),
        Arc::new(SpeechEngines { models_dir: models }),
        Labels { me: s::notes_speaker_me(), person: s::notes_speaker_person("{0}"), others: s::notes_speaker_others() },
        delia_audio::audio_retention_bytes(),
        emit,
    );
    let _ = NOTES.set(Arc::new(notes));
    eprintln!("[{} ms] notes open on main thread {}", since_launch(), thread());

    tray::watch_main_window(!show);
    let options = Options {
        page,
        record_for,
        language,
        data: dir.root().display().to_string(),
        island,
        island_keep_canvas,
        notes_words,
        textbox_editor,
    };
    let result = App::run_component::<Root>(options);
    tray::remove();
    eprintln!("[{} ms] exit {result:?}", since_launch());
}
