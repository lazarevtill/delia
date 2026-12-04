//! An event-driven native recording panel. Wayland owns placement and stacking.
use crate::{notes::NotesState, strings::s, tray::Command};
use delia_core::note::NoteStatus;
use delia_notes::RecorderStatus;
use delia_store::settings::save_settings;
use gtk::prelude::*;
use std::cell::RefCell;
use std::collections::HashSet;
use std::sync::{LazyLock, Mutex};
use tauri::{AppHandle, Manager};

#[derive(Clone, Debug, PartialEq)]
pub(crate) enum Offer {
    Meeting(String),
    Event { ids: Vec<String>, line: String },
    Stopped { note: String, line: String },
}

impl Offer {
    fn line(&self) -> String {
        match self {
            Self::Meeting(name) => s::detection_prompt(name),
            Self::Event { line, .. } | Self::Stopped { line, .. } => line.clone(),
        }
    }
    fn duration(&self) -> std::time::Duration {
        std::time::Duration::from_millis(u64::from(match self {
            Self::Event { .. } => crate::calendar::heads_up_ms(),
            _ => crate::detection::prompt_ms(),
        }))
    }
}

static LATEST: LazyLock<Mutex<RecorderStatus>> = LazyLock::new(Mutex::default);
static PROCESSING: LazyLock<Mutex<HashSet<String>>> = LazyLock::new(Mutex::default);
thread_local! { static PANEL: RefCell<Option<Panel>> = const { RefCell::new(None) }; }

struct Panel {
    window: gtk::Window,
    label: gtk::Label,
    primary: gtk::Button,
    stop: gtk::Button,
    dismiss: gtk::Button,
    offer: Option<Offer>,
    timer: Option<gtk::glib::SourceId>,
}

impl Panel {
    fn new(app: &AppHandle) -> Self {
        let window = gtk::Window::new(gtk::WindowType::Toplevel);
        window.set_title(&s::pill_name());
        window.set_decorated(false);
        window.set_resizable(false);
        window.set_keep_above(true);
        window.set_skip_taskbar_hint(true);
        window.set_skip_pager_hint(true);
        window.set_focus_on_map(false);
        window.set_type_hint(gtk::gdk::WindowTypeHint::Utility);
        let layout = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        let label = gtk::Label::new(None);
        label.set_selectable(false);
        let primary = gtk::Button::new();
        let stop = gtk::Button::with_label(&s::record_stop());
        let dismiss = gtk::Button::with_label(&s::detection_dismiss());
        let open = gtk::Button::with_label(&s::tray_open());
        for child in [
            &label.clone().upcast::<gtk::Widget>(),
            &primary.clone().upcast(),
            &stop.clone().upcast(),
            &dismiss.clone().upcast(),
            &open.clone().upcast(),
        ] {
            layout.pack_start(child, false, false, 0);
        }
        window.add(&layout);
        let handle = app.clone();
        open.connect_clicked(move |_| crate::show_main(&handle));
        let handle = app.clone();
        stop.connect_clicked(move |_| crate::tray::run(&handle, Command::Stop));
        let handle = app.clone();
        primary.connect_clicked(move |_| activate(&handle));
        let handle = app.clone();
        dismiss.connect_clicked(move |_| clear(&handle));
        window.connect_delete_event(|window, _| {
            window.hide();
            gtk::glib::Propagation::Stop
        });
        Self {
            window,
            label,
            primary,
            stop,
            dismiss,
            offer: None,
            timer: None,
        }
    }

    fn show(&self, status: &RecorderStatus) {
        let active = status.recording.is_some();
        let elapsed = delia_core::markdown::clock(status.elapsed_ms);
        let title = if status.saving {
            s::record_saving_elapsed(&elapsed)
        } else if active && status.paused {
            s::tray_paused(&elapsed)
        } else if active {
            s::tray_recording(&elapsed)
        } else {
            self.offer
                .as_ref()
                .map(Offer::line)
                .unwrap_or_else(s::app_name)
        };
        self.label.set_text(&title);
        self.window.set_title(&title);
        self.primary.set_label(&if active && status.paused {
            s::record_resume()
        } else if active {
            s::record_pause()
        } else if matches!(self.offer, Some(Offer::Stopped { .. })) {
            s::island_open()
        } else if matches!(&self.offer, Some(Offer::Event { ids, .. }) if ids.len() > 1) {
            s::tray_open()
        } else {
            s::record_start()
        });
        self.primary
            .set_sensitive(!status.saving && !status.resuming);
        self.stop.set_sensitive(!status.saving);
        // Source names remain local. The panel's tooltip explains disconnected sources;
        // the main recording view retains its full warning and level display.
        let sources = status
            .sources
            .iter()
            .map(|source| {
                let name = if source.connected {
                    source.device.clone()
                } else {
                    s::record_source_off()
                };
                let kind = if source.kind == delia_core::note::SourceKind::Microphone {
                    s::record_source_microphone()
                } else {
                    s::record_source_system()
                };
                s::tray_source(&kind, &name)
            })
            .collect::<Vec<_>>()
            .join("\n");
        self.label
            .set_tooltip_text((!sources.is_empty()).then_some(sources.as_str()));
        self.window.show_all();
        self.stop.set_visible(active);
        self.dismiss.set_visible(!active && self.offer.is_some());
    }
}

impl Drop for Panel {
    fn drop(&mut self) {
        if let Some(timer) = self.timer.take() {
            timer.remove();
        }
        // SAFETY: the panel and all its widgets are being dropped on the GTK thread.
        unsafe {
            self.window.destroy();
        }
    }
}

fn render(app: &AppHandle) {
    let on = app.state::<NotesState>().settings.lock().unwrap().show_pill;
    PANEL.with(|panel| {
        let mut panel = panel.borrow_mut();
        if !on {
            panel.take();
            return;
        }
        panel
            .get_or_insert_with(|| Panel::new(app))
            .show(&LATEST.lock().unwrap());
    });
}

fn update(app: &AppHandle) {
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || render(&handle));
}

fn clear(app: &AppHandle) {
    PANEL.with(|panel| {
        if let Some(panel) = panel.borrow_mut().as_mut() {
            panel.offer = None;
            if let Some(timer) = panel.timer.take() {
                timer.remove();
            }
        }
    });
    render(app);
}

fn activate(app: &AppHandle) {
    let status = LATEST.lock().unwrap().clone();
    if status.saving || status.resuming {
        return;
    }
    if status.recording.is_some() {
        crate::tray::run(
            app,
            if status.paused {
                Command::Resume
            } else {
                Command::Pause
            },
        );
        return;
    }
    let offer = PANEL.with(|panel| panel.borrow_mut().as_mut().and_then(|p| p.offer.take()));
    clear(app);
    match offer {
        Some(Offer::Meeting(name)) => crate::detection::record_prompted(app, name),
        Some(Offer::Event { ids, .. }) if ids.len() == 1 => {
            crate::calendar::record_event(app, ids[0].clone())
        }
        Some(Offer::Event { .. }) => crate::show_home(app),
        Some(Offer::Stopped { note, .. }) => crate::show_note(app, &note),
        None => crate::tray::run(app, Command::Record),
    }
}

pub(crate) fn note_processing(id: &str) {
    PROCESSING.lock().unwrap().insert(id.to_owned());
}

pub(crate) fn note_changed(app: &AppHandle, id: &str) {
    let Some(state) = app.try_state::<NotesState>() else {
        return;
    };
    if let Some(note) = state.notes.get(id)
        && note.status == NoteStatus::Ready
        && PROCESSING.lock().unwrap().remove(id)
        && !recording()
    {
        prompt(
            app,
            Some(Offer::Stopped {
                note: id.to_owned(),
                line: s::island_notes_ready(),
            }),
        );
    }
}

pub(crate) fn recording() -> bool {
    LATEST.lock().unwrap().recording.is_some()
}

pub(crate) fn recorder(app: &AppHandle, status: &RecorderStatus) {
    *LATEST.lock().unwrap() = status.clone();
    update(app);
}

pub(crate) fn prompt(app: &AppHandle, offer: Option<Offer>) {
    let app = app.clone();
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || {
        render(&handle);
        PANEL.with(|panel| {
            let mut panel = panel.borrow_mut();
            let Some(panel) = panel.as_mut() else {
                return;
            };
            if matches!(panel.offer, Some(Offer::Event { .. }))
                && !matches!(offer, Some(Offer::Event { .. }))
            {
                if let Some(Offer::Stopped { note, line }) = &offer {
                    crate::toast::stopped(&handle, note, line);
                }
                return;
            }
            if let Some(Offer::Stopped { note, line }) = &panel.offer
                && matches!(offer, Some(Offer::Event { .. }))
            {
                crate::toast::stopped(&handle, note, line);
            }
            if let Some(timer) = panel.timer.take() {
                timer.remove();
            }
            panel.offer = offer;
            if let Some(offer) = &panel.offer {
                let app = handle.clone();
                panel.timer = Some(gtk::glib::timeout_add_local_once(
                    offer.duration(),
                    move || {
                        PANEL.with(|p| {
                            if let Some(p) = p.borrow_mut().as_mut() {
                                p.timer = None;
                                p.offer = None;
                            }
                        });
                        render(&app);
                    },
                ));
            }
            panel.show(&LATEST.lock().unwrap());
        });
    });
}

pub(crate) fn stopped(app: &AppHandle, note: String, line: String) {
    if !app.state::<NotesState>().settings.lock().unwrap().show_pill || recording() {
        crate::toast::stopped(app, &note, &line);
    } else {
        prompt(app, Some(Offer::Stopped { note, line }));
    }
}

pub(crate) fn start(app: &AppHandle) {
    update(app);
}
pub(crate) fn quit() {
    PANEL.with(|panel| {
        panel.borrow_mut().take();
    });
}

#[tauri::command(async)]
pub fn pill_get(state: tauri::State<NotesState>) -> bool {
    state.settings.lock().unwrap().show_pill
}

#[tauri::command(async)]
pub fn pill_set(app: AppHandle, state: tauri::State<NotesState>, on: bool) -> Result<(), String> {
    let mut settings = state.settings.lock().unwrap();
    let mut changed = settings.clone();
    changed.show_pill = on;
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    drop(settings);
    update(&app);
    Ok(())
}
