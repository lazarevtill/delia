// Spec: docs/specs/summary.md
//! The summary engines as the window sees them (R12, R13): which engines there are, from `shared/config/summary.json`,
//! the one the user chose with its base URL and model, each engine's key in Credential Manager (R9), and the check
//! that sends an engine one fixed line.

use crate::credentials;
use crate::notes::NotesState;
use crate::strings::s;
use crate::summary_run::Host;
use delia_core::log::log;
use delia_net::summary::{
    AnthropicConfig, Failure, Protocol, SendError, SendLimits, UrlError, WireRequest, answer,
    anthropic_request, auto_on, base_url, edited_base, host, openai_request, responses_request,
    send,
};
use delia_store::settings::{AutoChoice, EngineChoice, Settings, save_settings};
use serde::{Deserialize, Serialize};
use std::sync::LazyLock;
use tauri::{AppHandle, State};

/// The part of `shared/config/summary.json` the app reads here.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    presets: Vec<Preset>,
    /// R29: the engine on this PC, Windows' own, first in the list.
    on_this_pc: Preset,
    anthropic: AnthropicJson,
    openai: OpenAiJson,
    detail_chars: usize,
    request_seconds: u64,
    max_answer_bytes: u64,
    check: CheckJson,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Preset {
    id: String,
    /// A model filled only on a first explicit choice, and the provider's own page for creating a key.
    first_model: Option<String>,
    #[serde(default)]
    model_choices: Vec<String>,
    key_page: Option<String>,
    protocol: String,
    base_url: String,
    model: String,
    key: String,
    max_request_chars: usize,
    /// R28: the engine is the program Delia runs on this PC, answering on the port of its lease.
    #[serde(default)]
    program: bool,
    /// R29: its own limit for one request, instead of `requestSeconds`.
    #[serde(default)]
    request_seconds: Option<u64>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct AnthropicJson {
    path: String,
    version: String,
    max_tokens: u32,
    effort: String,
    fallback: FallbackJson,
}

#[derive(Deserialize)]
struct FallbackJson {
    beta: String,
    value: String,
    models: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct OpenAiJson {
    path: String,
    responses_path: String,
}

#[derive(Deserialize)]
struct CheckJson {
    system: String,
    user: String,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/summary.json"))
        .expect("shared/config/summary.json is valid; a test parses it")
});

/// R29, R30: the id of the engine on this PC.
pub(crate) fn on_this_pc_id() -> &'static str {
    &CONFIG.on_this_pc.id
}

/// Every engine, the one on this PC first (R29).
fn presets() -> impl Iterator<Item = &'static Preset> {
    std::iter::once(&CONFIG.on_this_pc).chain(&CONFIG.presets)
}

/// An engine the config names; any other text the window sends is refused.
fn preset(id: &str) -> Result<&'static Preset, String> {
    presets()
        .find(|p| p.id == id)
        .ok_or_else(|| s::error_unexpected(id))
}

impl Preset {
    /// R5 R7: a normalised HTTPS base may spell out port 443 or vary the host case.
    /// Keep the path exact so an alternate API stays a gateway.
    fn is_provider_base(&self, base: &str) -> bool {
        if base == self.base_url {
            return true;
        }
        let Some(rest) = base.strip_prefix("https://") else {
            return false;
        };
        let (authority, path) = rest.split_at(rest.find('/').unwrap_or(rest.len()));
        let host = authority.strip_suffix(":443").unwrap_or(authority);
        self.base_url == format!("https://{}{path}", host.to_ascii_lowercase())
    }

    /// R5: the same model on a custom gateway may require Chat Completions.
    fn protocol(&self, base: &str, model: &str) -> Protocol {
        if self.protocol == "openai"
            && self.model_choices.iter().any(|name| name == model)
            && self.is_provider_base(base)
        {
            return Protocol::Responses;
        }
        match self.protocol.as_str() {
            "anthropic" => Protocol::Anthropic,
            "responses" => Protocol::Responses,
            _ => Protocol::OpenAi,
        }
    }

    fn path(&self, base: &str, model: &str) -> &'static str {
        match self.protocol(base, model) {
            Protocol::Responses => &CONFIG.openai.responses_path,
            Protocol::Anthropic => &CONFIG.anthropic.path,
            Protocol::OpenAi => &CONFIG.openai.path,
        }
    }
}

/// R12: an engine as the user has it: the config's preset, with the base URL and model the user set, else the config's.
#[derive(Clone)]
pub(crate) struct Engine {
    preset: &'static Preset,
    base: String,
    model: String,
}

/// R25: where an engine's calls go: which engine, and the host of its address.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Destination {
    engine: &'static str,
    host: Option<String>,
}

impl Destination {
    /// R30: the engine on this PC, whose address nothing changes.
    pub(crate) fn on_this_pc() -> Destination {
        Destination {
            engine: on_this_pc_id(),
            host: host(&CONFIG.on_this_pc.base_url),
        }
    }
}

impl Engine {
    pub(crate) fn destination(&self) -> Destination {
        Destination {
            engine: self.preset_id(),
            host: host(&self.base),
        }
    }

    /// Where its requests go, when its base URL is taken (R7).
    pub(crate) fn endpoint(&self) -> Option<String> {
        base_url(&self.base)
            .ok()
            .map(|base| format!("{base}{}", self.preset.path(&base, &self.model)))
    }

    /// R12 R13: the fields at the click must still describe the saved engine after any waits.
    /// A draft key requires a usable destination even when the saved address is also blank.
    fn require_fields(&self, base: &str, model: &str) -> Result<String, String> {
        let shown = base_url(base).map_err(url_words)?;
        if base_url(&self.base).as_ref() != Ok(&shown) || self.model.trim() != model.trim() {
            return Err(s::summary_error_engine_changed());
        }
        host(&shown).ok_or_else(s::summary_url_invalid)
    }

    /// R14: refuses a click made while the page named another address: `shown` is the `endpoint` the page had, of
    /// `summary_engines`, so what the user sends goes only where the page said, also when the engine changed while the
    /// click waited for a save.
    pub(crate) fn shown_as(&self, shown: Option<&str>) -> Result<(), String> {
        if self.endpoint().as_deref() == shown {
            Ok(())
        } else {
            Err(s::summary_error_engine_changed())
        }
    }

    pub(crate) fn preset_id(&self) -> &'static str {
        &self.preset.id
    }

    pub(crate) fn model(&self) -> &str {
        &self.model
    }

    /// R25: the base URL the user has for it, as `settings.json` holds it.
    pub(crate) fn base(&self) -> &str {
        &self.base
    }

    /// R28: whether the engine is the program on this PC.
    pub(crate) fn on_this_pc(&self) -> bool {
        self.preset.program
    }

    /// R9, R28: the bundled program uses its own per-start key. Every external engine,
    /// including one with an optional key, must stop if the system store cannot be read.
    pub(crate) fn key_using(
        &self,
        read: impl FnOnce(&str) -> std::io::Result<Option<credentials::Saved>>,
    ) -> std::io::Result<Option<credentials::Saved>> {
        if self.on_this_pc() {
            Ok(None)
        } else {
            read(self.preset_id())
        }
    }

    /// R8, R29: how long one request may take.
    pub(crate) fn request_seconds(&self) -> u64 {
        self.preset
            .request_seconds
            .unwrap_or(CONFIG.request_seconds)
    }

    /// R3: the longest user's text the engine takes.
    pub(crate) fn max_request_chars(&self) -> usize {
        self.preset.max_request_chars
    }
}

pub(crate) fn engine(settings: &Settings, id: &str) -> Result<Engine, String> {
    let preset = preset(id)?;
    // R29: the engine on this PC keeps its own address and AI; one saved for it, as by hand, is not taken.
    let choice = (!preset.program)
        .then(|| settings.summary_engines.get(id))
        .flatten();
    Ok(Engine {
        preset,
        base: choice.map_or(preset.base_url.clone(), |c| c.base_url.clone()),
        model: choice.map_or_else(|| preset.model.clone(), |c| c.model.trim().to_owned()),
    })
}

/// One engine as the page shows it. `endpoint` is where its requests go, when its base URL is taken (R7); `auto`
/// whether it writes a ready note's summary by itself, for its host now (R25).
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EngineView {
    id: &'static str,
    protocol: &'static str,
    base_url: String,
    model: String,
    key_needed: bool,
    key_page_host: Option<String>,
    suggested_model: Option<&'static str>,
    model_options: Option<ModelOptions>,
    endpoint: Option<String>,
    auto: bool,
    /// R25: when the saved address is unusable, show the preference for its first valid save.
    auto_when_saved: bool,
    /// R29: the engine on this PC, which has no address, AI or key to change.
    on_this_pc: bool,
}

/// R5 R12 R16: preview the actual endpoint for a preset choice or an unlisted name.
/// For Claude both use Messages. Only the direct OpenAI preset switches by model.
#[derive(Serialize)]
struct ModelOptions {
    base: &'static str,
    choices: &'static [String],
    endpoint: String,
    other: String,
}

/// The engines, the one chosen, and why automatic summaries are paused, if they are (R26).
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EnginesView {
    chosen: Option<String>,
    engines: Vec<EngineView>,
    auto_paused: Option<String>,
}

pub(crate) fn read_key(preset: &str) -> std::io::Result<Option<credentials::Saved>> {
    credentials::read(&credentials::target(preset))
}

/// R9, R12: this lookup can wait for an OS unlock prompt. It runs separately from
/// listing the engines and never holds the settings lock or returns the saved value.
#[tauri::command(async)]
pub fn summary_key_status(
    state: State<NotesState>,
    preset: String,
    base_url: String,
) -> Option<bool> {
    let settings = state.settings.lock().unwrap().clone();
    key_status(&settings, &preset, &base_url, read_key)
}

fn key_status(
    settings: &Settings,
    preset: &str,
    base_url: &str,
    read: impl FnOnce(&str) -> std::io::Result<Option<credentials::Saved>>,
) -> Option<bool> {
    if settings.summary_engine.as_deref() != Some(preset) {
        return None;
    }
    let chosen = engine(settings, preset).ok()?;
    if chosen.on_this_pc() || chosen.base() != base_url {
        return None;
    }
    // A failed read is unknown. A key for another host is no key for this address.
    Some(
        chosen
            .key_using(read)
            .ok()?
            .is_some_and(|saved| Some(saved.host) == host(base_url)),
    )
}

fn engine_views(settings: &Settings) -> Result<Vec<EngineView>, String> {
    presets()
        .map(|p| {
            let engine = engine(settings, &p.id)?;
            let chosen = settings
                .summary_auto
                .get(&p.id)
                .map(|c| (c.host.as_str(), c.on));
            Ok(EngineView {
                auto: auto_on(&engine.base, chosen),
                auto_when_saved: chosen.is_none_or(|(_, on)| on),
                id: &p.id,
                protocol: &p.protocol,
                endpoint: engine.endpoint(),
                base_url: engine.base,
                model: engine.model,
                key_needed: p.key == "required",
                key_page_host: p.key_page.as_ref().and_then(|_| host(&p.base_url)),
                suggested_model: p
                    .key_page
                    .as_ref()
                    .map(|_| p.first_model.as_deref().unwrap_or(&p.model)),
                model_options: p.model_choices.first().map(|first| ModelOptions {
                    base: &p.base_url,
                    choices: &p.model_choices,
                    endpoint: format!("{}{}", p.base_url, p.path(&p.base_url, first)),
                    other: format!("{}{}", p.base_url, p.path(&p.base_url, "")),
                }),
                on_this_pc: p.program,
            })
        })
        .collect()
}

/// R12: every engine, with the one chosen. Listing engines never opens the keyring.
#[tauri::command(async)]
pub fn summary_engines(state: State<NotesState>) -> Result<EnginesView, String> {
    let settings = state.settings.lock().unwrap().clone();
    let engines = engine_views(&settings)?;
    Ok(EnginesView {
        chosen: settings.summary_engine,
        engines,
        auto_paused: crate::summary_auto::paused(),
    })
}

/// R12: the engine summaries go to, or none; saved before it is taken. R30: On this PC on a PC that cannot run it is
/// refused with the reason; chosen before its file is in place, its download starts.
#[tauri::command(async)]
pub fn summary_engine_choose(app: AppHandle, engine: Option<String>) -> Result<(), String> {
    let here = engine.as_deref() == Some(on_this_pc_id());
    if here {
        crate::local_download::fit(&app)?;
    }
    // Chosen before the download starts, so a file already in place releases the held notes after the choice's
    // cancel of automatic runs, never into it.
    choose_engine(&app, engine)?;
    if here {
        crate::local_download::fetch(&app)?;
    }
    // R30: Settings' card offers On this PC by the engine chosen.
    crate::local_download::emit(&app);
    Ok(())
}

pub(crate) fn choose_engine<H: Host>(app: &H, engine: Option<String>) -> Result<(), String> {
    choose(app, engine, false).map(|_| ())
}

/// R30: the engine on this PC becomes the engine, once its file is in place: while a Download and use waits for it, or
/// no engine is chosen and the one default is still pending, checked and saved under the settings' lock, so a choice
/// made meanwhile is never replaced. Whether it did.
pub(crate) fn choose_by_default<H: Host>(app: &H) -> bool {
    choose(app, Some(on_this_pc_id().to_string()), true).unwrap_or(false)
}

/// R30: how many choices of an engine were saved in this launch, counted under the settings' lock, so an action begun
/// before one never undoes it.
static CHOICES: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

/// R30: the choices saved so far, as an action reads them when the click comes.
pub(crate) fn choices() -> u64 {
    CHOICES.load(std::sync::atomic::Ordering::SeqCst)
}

/// R30: a Download and use clicked when `choices` gave `since` is saved, `summaryUsePending`, under the settings'
/// lock, unless an engine was chosen since, which wins. Whether it is saved.
pub(crate) fn wait_to_use<H: Host>(app: &H, since: u64) -> Result<bool, String> {
    set_use(app, |_| choices() == since, true)
}

/// R30: Remove ends a Download and use.
pub(crate) fn forget_use<H: Host>(app: &H) -> Result<(), String> {
    set_use(app, |_| true, false).map(|_| ())
}

/// R30: saves `summaryUsePending` as `on` while `when` holds under the settings' lock; whether it did.
fn set_use<H: Host>(
    app: &H,
    when: impl FnOnce(&Settings) -> bool,
    on: bool,
) -> Result<bool, String> {
    let state = app.notes_state();
    let mut settings = state.settings.lock().unwrap();
    if !when(&settings) {
        return Ok(false);
    }
    if settings.summary_use_pending != on {
        let changed = Settings {
            summary_use_pending: on,
            ..settings.clone()
        };
        save_settings(&state.data_dir, &changed)
            .map_err(|e| s::settings_error_save(&e.to_string()))?;
        *settings = changed;
    }
    Ok(true)
}

/// R12, R30: saves `engine` as the engine, or none; by default only as `choose_by_default` says. A choice of the
/// user's, as a default's, uses the one default up and ends a Download and use that waits.
fn choose<H: Host>(app: &H, engine: Option<String>, by_default: bool) -> Result<bool, String> {
    let state = app.notes_state();
    let engine = engine
        .map(|id| preset(&id).map(|p| p.id.clone()))
        .transpose()?;
    let mut settings = state.settings.lock().unwrap();
    let waits = settings.summary_use_pending
        || settings.summary_default_pending && settings.summary_engine.is_none();
    if by_default && !waits {
        return Ok(false);
    }
    let mut changed = settings.clone();
    changed.summary_engine = engine.clone();
    changed.summary_default_pending = false;
    // R30: any choice ends a Download and use in the same save, so a later choice always wins and a save that fails
    // leaves both as they were.
    changed.summary_use_pending = false;
    // R24, R30: a choice of the user's of another engine leaves the engine on this PC owing nothing, in the same save.
    if !by_default && engine.as_deref() != Some(on_this_pc_id()) {
        changed.summary_auto_waiting.clear();
    }
    if let Some(id) = &engine {
        let provider = preset(id)?;
        // An existing address and AI (even a deliberately empty one) stay unchanged.
        if let Some(model) = &provider.first_model {
            changed
                .summary_engines
                .entry(id.clone())
                .or_insert_with(|| EngineChoice {
                    base_url: provider.base_url.clone(),
                    model: model.clone(),
                });
        }
        changed = consented(changed, id);
    }
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    CHOICES.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
    drop(settings);
    // R30: the notes saved ready for the engine on this PC get nothing once the user chose another.
    if !by_default && engine.as_deref() != Some(on_this_pc_id()) {
        crate::summary_auto::drop_held(app);
    }
    // R25: an automatic run of the engine it had stops.
    crate::summary_run::cancel_autos();
    crate::summary_auto::resume(app);
    // R30: then, and only then, so this choice never stops them, the notes held for the engine on this PC run once it
    // is chosen with its file in place; without it, they wait for it still.
    if engine.as_deref() == Some(on_this_pc_id()) {
        crate::summary_auto::release(app);
    }
    // R30: no click made this choice, so the open Settings and note hear it to show the engine.
    if by_default {
        app.auto_changed();
    }
    Ok(true)
}

/// R25: change the switch alone. The page identifies the saved engine it showed,
/// never an edit to its address, model or key.
#[tauri::command(async)]
pub fn summary_auto_set(
    app: AppHandle,
    id: String,
    on: bool,
    expected_base_url: String,
    expected_model: String,
) -> Result<(), String> {
    set_auto(&app, &id, on, &expected_base_url, &expected_model)
}

pub(crate) fn set_auto<H: Host>(
    app: &H,
    id: &str,
    on: bool,
    expected_base: &str,
    expected_model: &str,
) -> Result<(), String> {
    let state = app.notes_state();
    let mut settings = state.settings.lock().unwrap();
    if settings.summary_engine.as_deref() != Some(id) {
        return Err(s::summary_error_engine_changed());
    }
    let saved = engine(&settings, id)?;
    if saved.base != expected_base || saved.model != expected_model {
        return Err(s::summary_error_engine_changed());
    }
    // R25: no host authorizes no destination. Store the preference so that the
    // first Save or Check can keep automatic summaries off in that same save.
    let host = host(&saved.base).unwrap_or_default();
    let mut changed = settings.clone();
    changed
        .summary_auto
        .insert(id.to_owned(), AutoChoice { host, on });
    // R24 R25: turning off the engine on this PC also releases its waiting notes.
    if saved.on_this_pc() && !on {
        changed.summary_auto_waiting.clear();
    }
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    drop(settings);
    if !on {
        crate::summary_run::cancel_autos();
    }
    Ok(())
}

/// R25: choosing the engine `id`, or saving its address, is the user's consent to its writing by itself: on for the
/// host of its address then, unless the user turned it off, which stays off; nothing for an address R7 refuses.
pub(crate) fn consented(mut settings: Settings, id: &str) -> Settings {
    if settings.summary_auto.get(id).is_some_and(|c| !c.on) {
        return settings;
    }
    if let Some(host) = engine(&settings, id).ok().and_then(|e| host(&e.base)) {
        settings
            .summary_auto
            .insert(id.to_string(), AutoChoice { host, on: true });
    }
    settings
}

/// R12: the settings with an engine's new base URL and model, and whether its key must go first: a key belongs to the
/// host it was saved for, so a new host drops it, and automatic summaries turned on for it too (R25). A base URL R7
/// refuses is refused here; an empty one is kept empty.
pub(crate) fn edited(
    settings: &Settings,
    id: &str,
    base: &str,
    model: &str,
) -> Result<(Settings, bool), String> {
    let before = engine(settings, id)?;
    if before.on_this_pc() {
        return Err(s::summary_error_on_this_pc());
    }
    let (base, drop_key) = edited_base(&before.base, base).map_err(url_words)?;
    let mut changed = settings.clone();
    changed.summary_engines.insert(
        before.preset.id.clone(),
        EngineChoice {
            base_url: base,
            model: model.trim().to_string(),
        },
    );
    // R25: a choice turned on holds for its host only; one turned off stays at any address.
    if drop_key
        && changed
            .summary_auto
            .get(&before.preset.id)
            .is_some_and(|c| c.on)
    {
        changed.summary_auto.remove(&before.preset.id);
    }
    Ok((changed, drop_key))
}

/// R12: saves an engine's base URL and model; a new host removes its key first, so the key never goes to it.
#[tauri::command(async)]
pub fn summary_engine_edit(
    app: AppHandle,
    id: String,
    base_url: String,
    model: String,
) -> Result<(), String> {
    edit_engine(&app, &id, &base_url, &model)
}

pub(crate) fn edit_engine<H: Host>(
    app: &H,
    id: &str,
    base: &str,
    model: &str,
) -> Result<(), String> {
    let state = app.notes_state();
    let mut settings = state.settings.lock().unwrap();
    let (changed, drop_key) = edited(&settings, id, base, model)?;
    let changed = consented(changed, id);
    if drop_key {
        credentials::delete(&credentials::target(id))
            .map_err(|e| s::summary_error_key(&e.to_string()))?;
    }
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    // R25: an automatic run with the address and AI it had stops.
    crate::summary_run::cancel_autos();
    crate::summary_auto::resume(app);
    Ok(())
}

/// R9, R12: saves the engine's key, trimmed, for the host of its base URL now; an empty one removes it.
#[tauri::command(async)]
pub fn summary_key_set(
    app: AppHandle,
    state: State<NotesState>,
    preset: String,
    key: String,
    base_url: String,
    model: String,
) -> Result<(), String> {
    let settings = state.settings.lock().unwrap();
    let engine = engine(&settings, &preset)?;
    // R29: the engine on this PC takes no key; each start of its program has its own.
    if engine.on_this_pc() {
        return Err(s::summary_error_on_this_pc());
    }
    let host = if key.trim().is_empty() {
        String::new()
    } else {
        engine.require_fields(&base_url, &model)?
    };
    credentials::save(&credentials::target(&engine.preset.id), &key, &host)
        .map_err(|e| s::summary_error_key(&e.to_string()))?;
    drop(settings);
    // R25: a run going on with the key it read stops; the next one reads the new key.
    crate::summary_run::cancel_autos();
    crate::summary_auto::resume(&app);
    Ok(())
}

/// R9: removes the engine's key.
#[tauri::command(async)]
pub fn summary_key_clear(app: AppHandle, preset: String) -> Result<(), String> {
    let target = credentials::target(&self::preset(&preset)?.id);
    credentials::delete(&target).map_err(|e| s::summary_error_key(&e.to_string()))?;
    crate::summary_run::cancel_autos();
    crate::summary_auto::resume(&app);
    Ok(())
}

/// R4, R5, R8, R12: `system` and `user` sent to the engine with its saved key, and its answer, or the code and the words
/// for why not. The base URL is taken again at sending (R7), as the settings file may have been edited by hand; a key is
/// sent only to the host it was saved for, and an engine that needs a key is not sent to without one.
pub(crate) fn ask(
    engine: &Engine,
    saved: Option<&credentials::Saved>,
    system: &str,
    user: &str,
) -> Result<String, (&'static str, String)> {
    ask_within(engine, saved, system, user, engine.request_seconds())
}

/// `ask`, bounded by `request_seconds` instead of `requestSeconds` (the title request, R27).
pub(crate) fn ask_within(
    engine: &Engine,
    saved: Option<&credentials::Saved>,
    system: &str,
    user: &str,
    request_seconds: u64,
) -> Result<String, (&'static str, String)> {
    if engine.preset.program {
        let lease = crate::local_engine::lease();
        return on_this_pc(&lease, engine, system, user, request_seconds);
    }
    let base = base_url(&engine.base).map_err(|e| (e.code(), url_words(e)))?;
    if saved.is_some_and(|s| Some(&s.host) != host(&base).as_ref()) {
        return Err(("keyHost", s::summary_error_key_host()));
    }
    let key = saved.map(|s| s.key.as_str());
    if engine.preset.key == "required" && key.is_none() {
        return Err(("noKey", s::summary_error_no_key()));
    }
    exchange(engine, &base, key, system, user, request_seconds, None)
}

/// R28: the request to the program on this PC: its preset's base URL on the port of the lease's start, with that
/// start's key, sent once the program answers and while it runs.
fn on_this_pc(
    lease: &crate::local_engine::Lease,
    engine: &Engine,
    system: &str,
    user: &str,
    request_seconds: u64,
) -> Result<String, (&'static str, String)> {
    let failed = |f: crate::local_engine::Failure| (f.code(), f.words());
    let program = crate::local_engine::shipped().map_err(failed)?;
    // One request at a time: its time limit starts once it holds the program's one slot.
    let _slot = crate::local_engine::Slot::take().map_err(failed)?;
    let ready = lease.ready(program).map_err(failed)?;
    let base = base_url(&with_port(&engine.preset.base_url, ready.port))
        .map_err(|e| (e.code(), url_words(e)))?;
    let answer = exchange(
        engine,
        &base,
        Some(&ready.key),
        system,
        user,
        request_seconds,
        crate::local_engine::grammar(system, user),
    );
    // A failed request ends its own start, and no other; the next request starts the program again.
    if answer.is_err() {
        crate::local_engine::end(ready.start);
    }
    answer
}

/// R29: the base URL with the port of the program's start after its host, as `http://127.0.0.1:<port>/v1`.
fn with_port(base: &str, port: u16) -> String {
    let host = base.find("://").map_or(0, |i| i + 3);
    let path = base[host..].find('/').map_or(base.len(), |i| host + i);
    format!("{}:{port}{}", &base[..path], &base[path..])
}

/// R4 to R6, R8: the request sent to `base` with `key`, and the answer's text; `grammar`, llama.cpp's, goes with the
/// request to the program on this PC alone (R28).
fn exchange(
    engine: &Engine,
    base: &str,
    key: Option<&str>,
    system: &str,
    user: &str,
    request_seconds: u64,
    grammar: Option<String>,
) -> Result<String, (&'static str, String)> {
    let protocol = engine.preset.protocol(base, &engine.model);
    let request: WireRequest = match protocol {
        Protocol::Responses => {
            let mut request = responses_request(
                base,
                &CONFIG.openai.responses_path,
                &engine.model,
                key,
                system,
                user,
            );
            if let Some(grammar) = grammar {
                request.body["extra_params"] = serde_json::json!({ "grammar": grammar });
            }
            request
        }
        Protocol::Anthropic => {
            let a = &CONFIG.anthropic;
            anthropic_request(
                base,
                &engine.model,
                key,
                system,
                user,
                &AnthropicConfig {
                    path: &a.path,
                    version: &a.version,
                    max_tokens: a.max_tokens,
                    effort: &a.effort,
                    fallback_beta: &a.fallback.beta,
                    fallback_value: &a.fallback.value,
                    fallback_models: &a.fallback.models,
                },
            )
        }
        Protocol::OpenAi => {
            openai_request(base, &CONFIG.openai.path, &engine.model, key, system, user)
        }
    };
    let limits = SendLimits {
        request_seconds,
        max_answer_bytes: CONFIG.max_answer_bytes,
    };
    let (status, body) = match crate::local_engine::requests() {
        Some(run) => run.send(&request, &limits),
        None => send(&request, &limits),
    }
    .map_err(|e| (e.code(), send_words(e)))?;
    let text = answer(protocol, status, &body, key, CONFIG.detail_chars)
        .map_err(|f| (f.code, failure_words(&f)))?;
    // R6, R9: refused, never rewritten, so no page shows the key and no file keeps it.
    if key.is_some_and(|k| !k.is_empty() && text.contains(k)) {
        return Err(("keyInAnswer", s::summary_error_key_in_answer()));
    }
    Ok(text)
}

/// R13: sends the engine the config's fixed check, no call content, and gives back its answer.
#[tauri::command]
pub async fn summary_check(
    app: AppHandle,
    state: State<'_, NotesState>,
    id: String,
    base_url: String,
    model: String,
) -> Result<String, String> {
    let engine = engine(&state.settings.lock().unwrap(), &id)?;
    engine.require_fields(&base_url, &model)?;
    tauri::async_runtime::spawn_blocking(move || {
        let key = engine
            .key_using(read_key)
            .map_err(|_| s::summary_key_unavailable())?;
        ask(
            &engine,
            key.as_ref(),
            &CONFIG.check.system,
            &CONFIG.check.user,
        )
        .inspect_err(|(code, _)| log("the summary engine check failed", &[("code", code)]))
        .map_err(|(_, words)| words)
        // R26: a check that passes lets automatic summaries go on.
        .inspect(|_| crate::summary_auto::resume(&app))
    })
    .await
    .map_err(|e| s::error_unexpected(&e.to_string()))?
}

/// R7: why a base URL is refused, in the user's words.
fn url_words(error: UrlError) -> String {
    match error {
        UrlError::Invalid => s::summary_url_invalid(),
        UrlError::Scheme => s::summary_url_scheme(),
        UrlError::Userinfo => s::summary_url_userinfo(),
        UrlError::Query => s::summary_url_query(),
        UrlError::Insecure => s::summary_error_insecure(),
    }
}

/// R8: why a request got no answer.
fn send_words(error: SendError) -> String {
    match error {
        SendError::Insecure => s::summary_error_insecure(),
        SendError::Timeout => s::summary_error_timeout(),
        SendError::TooLarge => s::summary_error_too_large(),
        SendError::Network => s::summary_error_network(),
    }
}

/// R6: why an answer is no summary, with the engine's own message when it gave one.
fn failure_words(failure: &Failure) -> String {
    let words = match failure.code {
        "redirect" => s::summary_error_redirect(),
        "unauthorized" => s::summary_error_unauthorized(),
        "notFound" => s::summary_error_not_found(),
        "rateLimited" => s::summary_error_rate_limited(),
        "server" => s::summary_error_server(),
        "refused" => s::summary_error_refused(),
        "cut" => s::summary_error_cut(),
        "empty" => s::summary_error_empty(),
        "invalid" => s::summary_error_invalid(),
        _ => s::summary_error_rejected(),
    };
    match &failure.detail {
        Some(detail) => s::summary_error_detail(&words, detail),
        None => words,
    }
}

/// `mailto` of `shared/config/summary.json`.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct MailConfig {
    mailto: MailLimits,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct MailLimits {
    max_chars: usize,
}

static MAIL: std::sync::LazyLock<MailConfig> = std::sync::LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../shared/config/summary.json"))
        .expect("shared/config/summary.json is valid; a test parses it")
});

/// R12: only the bundled page for this provider, never an address supplied by the window.
fn key_page(id: &str) -> Result<&'static str, String> {
    preset(id)?
        .key_page
        .as_deref()
        .filter(|url| url.starts_with("https://"))
        .ok_or_else(|| s::error_unexpected(id))
}

#[tauri::command]
pub fn summary_open_key_page(id: String) -> Result<(), String> {
    crate::system::open_uri(key_page(&id)?)
}

/// R21: opens a follow-up email as a draft in the user's mail app; only a `mailto:` link within `mailto.maxChars` is
/// opened, so no other kind of address can be handed to Windows. On the main thread, whose COM the shell call may
/// need.
#[tauri::command]
pub fn summary_open_mail(url: String) -> Result<(), String> {
    if !url.starts_with("mailto:") || url.chars().count() > MAIL.mailto.max_chars {
        return Err(s::error_unexpected("mailto"));
    }
    crate::system::open_uri(&url)
}

#[cfg(test)]
mod tests {
    use super::{CONFIG, ask, auto_on, consented, edited, engine, preset, presets};
    use crate::credentials::Saved;
    use delia_store::settings::{EngineChoice, Settings};
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;

    // spec: summary R9 R12 R29. Listing engines and changing to local AI never wait for the keyring.
    #[test]
    fn a_missing_keyring_does_not_hide_the_engine_picker() {
        let mut settings = Settings::default();
        let unused =
            |_: &str| -> std::io::Result<Option<Saved>> { panic!("no key lookup expected") };
        let views = super::engine_views(&settings).unwrap();
        assert!(views.first().unwrap().on_this_pc);
        assert_eq!(views.len(), CONFIG.presets.len() + 1);
        settings.summary_engine = Some("delia".into());
        let local = engine(&settings, "delia").unwrap();
        assert!(local.key_using(unused).unwrap().is_none());
        assert_eq!(
            super::key_status(&settings, "delia", local.base(), unused),
            None
        );

        settings.summary_engine = Some("openai".into());
        assert_eq!(super::engine_views(&settings).unwrap().len(), views.len());
        let cloud = engine(&settings, "openai").unwrap();
        let base = cloud.base();
        assert_eq!(super::key_status(&settings, "custom", base, unused), None);
        assert_eq!(super::key_status(&settings, "openai", "", unused), None);
        let failed = super::key_status(&settings, "openai", base, |id| {
            assert_eq!(id, "openai");
            Err(std::io::ErrorKind::PermissionDenied.into())
        });
        assert_eq!(failed, None);
        assert_eq!(
            super::key_status(&settings, "openai", base, |_| Ok(None)),
            Some(false)
        );
        for (host, expected) in [
            (super::host(base).unwrap(), true),
            ("other.example".into(), false),
        ] {
            let found = super::key_status(&settings, "openai", base, |_| {
                Ok(Some(Saved {
                    host,
                    key: String::new(),
                }))
            });
            assert_eq!(found, Some(expected));
        }
    }

    // spec: summary R8 R9. No request to an external engine may treat a failed key lookup as an empty store.
    #[test]
    fn key_lookup_errors_still_stop_required_and_optional_key_requests() {
        for id in ["openai", "custom", "ollama"] {
            let remote = engine(&Settings::default(), id).unwrap();
            assert!(
                remote
                    .key_using(|_| Err(std::io::ErrorKind::PermissionDenied.into()))
                    .is_err()
            );
        }
    }

    // spec: summary R5 R12
    #[test]
    fn a_padded_saved_model_uses_the_previewed_api_without_rewriting_settings() {
        let mut settings = Settings::default();
        settings.summary_engines.insert(
            "openai".into(),
            EngineChoice {
                base_url: "https://api.openai.com/v1/".into(),
                model: " gpt-6-luna  ".into(),
            },
        );
        let saved = engine(&settings, "openai").unwrap();
        assert_eq!(saved.model, "gpt-6-luna");
        assert_eq!(
            saved.endpoint().as_deref(),
            Some("https://api.openai.com/v1/responses")
        );
        assert_eq!(settings.summary_engines["openai"].model, " gpt-6-luna  ");
    }

    // spec: summary R5 R12
    #[test]
    fn responses_has_a_separate_empty_address_and_leaves_other_gateways_alone() {
        let settings = Settings::default();
        let explicit = engine(&settings, "responses").unwrap();
        assert!(
            explicit.base.is_empty() && explicit.model.is_empty() && explicit.endpoint().is_none()
        );
        let base = "http://localhost:11434/v1";
        let (settings, _) = edited(&settings, "responses", base, "local").unwrap();
        assert_eq!(
            engine(&settings, "responses").unwrap().endpoint().unwrap(),
            format!("{base}/responses")
        );
        assert_eq!(
            engine(&settings, "ollama").unwrap().endpoint().unwrap(),
            format!("{base}/chat/completions")
        );
        assert!(engine(&settings, "custom").unwrap().base.is_empty());
    }

    // spec: summary R9 R12
    #[test]
    fn only_an_engine_the_config_names_is_taken() {
        let ids: Vec<&str> = CONFIG.presets.iter().map(|p| p.id.as_str()).collect();
        assert_eq!(
            ids,
            [
                "anthropic",
                "openai",
                "litellm",
                "llamacpp",
                "ollama",
                "lmstudio",
                "custom",
                "responses"
            ]
        );
        assert!(preset("ollama").is_ok());
        for other in ["", "Anthropic", "../anthropic", "anthropic.cloud"] {
            assert!(preset(other).is_err(), "{other}");
        }
    }

    // spec: summary R12
    #[test]
    fn get_a_key_opens_only_the_two_bundled_provider_pages() {
        for p in presets() {
            let page = super::key_page(&p.id);
            assert_eq!(
                page.is_ok(),
                matches!(p.id.as_str(), "anthropic" | "openai")
            );
            if let Ok(url) = page {
                assert_eq!(Some(url), p.key_page.as_deref());
            }
        }
        assert!(super::key_page("https://example.com/").is_err());
    }

    // spec: summary R9 R12 R13
    #[test]
    fn a_key_and_check_require_the_address_and_model_shown_at_the_click() {
        let settings = Settings::default();
        let blank = engine(&settings, "custom").unwrap();
        assert!(blank.require_fields("", "").is_err());
        let hosted = engine(&settings, "anthropic").unwrap();
        assert!(
            hosted
                .require_fields(&format!(" {}/ ", hosted.base), &hosted.model)
                .is_ok()
        );
        assert!(
            hosted
                .require_fields("https://another.example.com", &hosted.model)
                .is_err()
        );
        assert!(hosted.require_fields(&hosted.base, "changed").is_err());
    }

    // spec: summary R29
    #[test]
    fn the_engine_on_this_pc_comes_first_and_keeps_its_own_address_limits_and_no_key() {
        let ids: Vec<&str> = presets().map(|p| p.id.as_str()).collect();
        assert_eq!(ids[0], "delia");
        assert_eq!(
            &ids[1..],
            CONFIG
                .presets
                .iter()
                .map(|p| p.id.as_str())
                .collect::<Vec<_>>()
        );
        let mut settings = Settings::default();
        settings.summary_engines.insert(
            "delia".into(),
            EngineChoice {
                base_url: "https://elsewhere.example/v1".into(),
                model: "other".into(),
            },
        );
        let here = engine(&settings, "delia").unwrap();
        assert!(here.on_this_pc());
        assert_eq!(
            (here.base(), here.model()),
            ("http://127.0.0.1/v1", ""),
            "a saved address is ignored"
        );
        assert_eq!(here.max_request_chars(), 60_000);
        assert_eq!(here.request_seconds(), 1_800);
        assert_eq!(here.preset.key, "none");
        assert_eq!(
            engine(&settings, "ollama").unwrap().request_seconds(),
            CONFIG.request_seconds
        );
        assert!(
            edited(&settings, "delia", "http://127.0.0.1:9/v1", "m").is_err(),
            "no address to edit"
        );
        assert_eq!(
            super::with_port(here.base(), 51234),
            "http://127.0.0.1:51234/v1"
        );
        assert!(
            !engine(&Settings::default(), "anthropic")
                .unwrap()
                .on_this_pc()
        );
    }

    // spec: summary R25 R29
    #[test]
    fn the_engine_on_this_pc_writes_by_itself_as_this_computer_until_turned_off() {
        let here = engine(&Settings::default(), "delia").unwrap();
        assert!(auto_on(here.base(), None));
        assert!(!auto_on(here.base(), Some(("127.0.0.1", false))));
    }

    // spec: summary R30
    #[test]
    fn the_engine_on_this_pc_becomes_the_engine_once_and_never_over_a_choice() {
        use crate::summary_run::Host;
        let _one = crate::local_engine::tests::one();
        let (host, _, root) =
            crate::summary_auto::testing::app("default-once", "http://127.0.0.1:9", &[]);
        let state = host.notes_state();
        let engine_now = || state.settings.lock().unwrap().summary_engine.clone();
        // A first launch's settings: no engine, and the one default still pending.
        *state.settings.lock().unwrap() = Settings {
            summary_default_pending: true,
            ..Settings::default()
        };
        let heard = host.auto_changes();
        assert!(super::choose_by_default(&host));
        assert_eq!(engine_now().as_deref(), Some("delia"));
        assert_eq!(
            host.auto_changes(),
            heard + 1,
            "Settings and the note hear the engine change"
        );
        assert!(
            !state.settings.lock().unwrap().summary_default_pending,
            "used up"
        );
        // The user then sets none: it stays none.
        super::choose_engine(&host, None).unwrap();
        assert!(!super::choose_by_default(&host));
        assert_eq!(engine_now(), None);
        // A user who chose an engine before any default, also one set back to none, never gets one.
        *state.settings.lock().unwrap() = Settings {
            summary_default_pending: true,
            ..Settings::default()
        };
        super::choose_engine(&host, Some("anthropic".into())).unwrap();
        super::choose_engine(&host, None).unwrap();
        assert!(!super::choose_by_default(&host));
        // A file from before the marker reads as not pending (delia-store), so nothing is chosen for it.
        *state.settings.lock().unwrap() = Settings {
            summary_default_pending: false,
            ..Settings::default()
        };
        assert!(!super::choose_by_default(&host));
        assert_eq!(engine_now(), None);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R30
    #[test]
    fn download_and_use_chooses_on_this_pc_once_its_file_lands_unless_a_choice_came_first() {
        use crate::summary_run::Host;
        let _one = crate::local_engine::tests::one();
        let (host, _, root) =
            crate::summary_auto::testing::app("download-and-use", "http://127.0.0.1:9", &[]);
        let state = host.notes_state();
        let engine_now = || state.settings.lock().unwrap().summary_engine.clone();
        let waits = || state.settings.lock().unwrap().summary_use_pending;
        let saved = || delia_store::settings::load_settings(&state.data_dir);
        // Another engine writes while it downloads; the one default was used up long ago.
        super::choose_engine(&host, Some("anthropic".into())).unwrap();
        assert_eq!(super::wait_to_use(&host, super::choices()), Ok(true));
        assert!(waits() && saved().summary_use_pending, "saved");
        let heard = host.auto_changes();
        assert!(super::choose_by_default(&host), "the file landed");
        assert_eq!(engine_now().as_deref(), Some("delia"));
        assert!(!waits(), "used up");
        assert_eq!(
            (
                saved().summary_engine.as_deref(),
                saved().summary_use_pending
            ),
            (Some("delia"), false),
            "in one save"
        );
        assert_eq!(host.auto_changes(), heard + 1, "Settings hears it");
        let settings = state.settings.lock().unwrap().clone();
        assert_eq!(
            settings.summary_auto.get("delia").map(|c| c.on),
            Some(true),
            "as choosing it does"
        );
        assert!(!super::choose_by_default(&host), "once");
        // A choice the user makes after the click wins: the file landing later changes nothing.
        assert_eq!(super::wait_to_use(&host, super::choices()), Ok(true));
        super::choose_engine(&host, Some("anthropic".into())).unwrap();
        assert!(!waits());
        assert_eq!(
            (
                saved().summary_engine.as_deref(),
                saved().summary_use_pending
            ),
            (Some("anthropic"), false),
            "the choice and the end of the Download and use in one save"
        );
        assert!(!super::choose_by_default(&host));
        assert_eq!(engine_now().as_deref(), Some("anthropic"));
        // Remove ends a Download and use too.
        assert_eq!(super::wait_to_use(&host, super::choices()), Ok(true));
        super::forget_use(&host).unwrap();
        assert!(!waits() && !saved().summary_use_pending);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R30
    #[test]
    fn a_download_and_use_never_outlives_a_later_choice_and_outlives_a_save_that_failed() {
        use crate::summary_run::Host;
        let _one = crate::local_engine::tests::one();
        let (host, _, root) =
            crate::summary_auto::testing::app("use-ordered", "http://127.0.0.1:9", &[]);
        let state = host.notes_state();
        let engine_now = || state.settings.lock().unwrap().summary_engine.clone();
        let waits = || state.settings.lock().unwrap().summary_use_pending;
        // An engine chosen after the click and before the Download and use is saved: the later choice wins.
        let since = super::choices();
        super::choose_engine(&host, Some("anthropic".into())).unwrap();
        assert_eq!(super::wait_to_use(&host, since), Ok(false));
        assert!(!waits());
        assert_eq!(super::wait_to_use(&host, super::choices()), Ok(true));
        // The file lands while the settings cannot be saved: both stay as they were, so a later landing or launch
        // uses it.
        state.settings.lock().unwrap().unreadable = true;
        assert!(!super::choose_by_default(&host));
        assert!(waits(), "kept until a save succeeds");
        assert_eq!(engine_now().as_deref(), Some("anthropic"));
        // Nor does a choice that cannot be saved end it.
        assert!(super::choose_engine(&host, Some("openai".into())).is_err());
        assert!(waits());
        assert_eq!(engine_now().as_deref(), Some("anthropic"));
        state.settings.lock().unwrap().unreadable = false;
        assert!(super::choose_by_default(&host));
        assert!(!waits());
        assert_eq!(engine_now().as_deref(), Some("delia"));
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R28
    #[test]
    fn a_request_that_times_out_waiting_behind_another_ends_only_its_own_start() {
        let _one = crate::local_engine::tests::one();
        crate::local_engine::tests::use_the_fake();
        let here = engine(&Settings::default(), "delia").unwrap();
        let first = {
            let here = here.clone();
            std::thread::spawn(move || super::ask_within(&here, None, "s", "first", 60))
        };
        crate::local_engine::tests::wait_until_sending();
        // A title's 1 s limit starts only once the first request is done, then the fake's 2 s answer ends it.
        let second = super::ask_within(&here, None, "s", "title", 1);
        assert_eq!(
            first.join().unwrap(),
            Ok("Notes from this PC.".to_string()),
            "the first request kept its program"
        );
        assert_eq!(second.map_err(|(code, _)| code), Err("timeout"));
        assert!(
            !crate::local_engine::tests::running(),
            "the failed request ended its own start"
        );
    }

    // spec: summary R28 R29
    #[test]
    fn the_check_reaches_the_program_on_this_pc_with_the_key_of_its_start() {
        let _one = crate::local_engine::tests::one();
        crate::local_engine::tests::use_the_fake();
        let here = engine(&Settings::default(), "delia").unwrap();
        // The fake answers only a request with its start's key, which no setting holds.
        let reply = ask(&here, None, &CONFIG.check.system, &CONFIG.check.user);
        assert_eq!(reply, Ok("Notes from this PC.".to_string()));
        crate::local_engine::kill();
    }

    // spec: summary R12
    #[test]
    fn an_engine_has_the_configs_base_url_and_model_until_the_user_changes_them() {
        let settings = Settings::default();
        let claude = engine(&settings, "anthropic").unwrap();
        assert_eq!(claude.base, "https://api.anthropic.com");
        assert_eq!(claude.model, "claude-opus-5-5");
        let (changed, drop_key) = edited(
            &settings,
            "ollama",
            " http://localhost:11434/v1/ ",
            " llama3 ",
        )
        .unwrap();
        assert!(!drop_key, "the same host keeps the key");
        let ollama = engine(&changed, "ollama").unwrap();
        assert_eq!(
            (ollama.base.as_str(), ollama.model.as_str()),
            ("http://localhost:11434/v1", "llama3")
        );
    }

    // spec: summary R5 R12 R16. The labels and previews match a request for each listed and typed name.
    #[test]
    fn provider_choices_match_the_actual_endpoints() {
        let cases: serde_json::Value = serde_json::from_str(include_str!(
            "../../../../shared/fixtures/summary/model-choices.json"
        ))
        .unwrap();
        assert_eq!(cases["rules"], serde_json::json!(["R5", "R12", "R16"]));
        let settings = Settings::default();
        let rows: Vec<_> = super::engine_views(&settings)
            .unwrap()
            .into_iter()
            .filter_map(|view| {
                let mut row = serde_json::to_value(view.model_options?).unwrap();
                row["id"] = view.id.into();
                Some(row)
            })
            .collect();
        assert_eq!(rows, *cases["cases"].as_array().unwrap());
        for row in rows {
            let mut draft = engine(&settings, row["id"].as_str().unwrap()).unwrap();
            assert_eq!(draft.base, row["base"]);
            for model in row["choices"].as_array().unwrap() {
                draft.model = model.as_str().unwrap().into();
                assert_eq!(draft.endpoint().unwrap(), row["endpoint"]);
            }
            draft.model = "custom".into();
            assert_eq!(draft.endpoint().unwrap(), row["other"]);
        }
    }

    // spec: summary R12 R25
    #[test]
    fn a_first_chatgpt_choice_includes_a_model_without_changing_a_saved_one() {
        use crate::summary_run::Host;
        let _one = crate::local_engine::tests::one();
        let (host, _, root) =
            crate::summary_auto::testing::app("first-model", "http://127.0.0.1:9", &[]);
        let state = host.notes_state();
        let chosen = || engine(&state.settings.lock().unwrap(), "openai").unwrap();
        assert!(chosen().model.is_empty());
        super::choose_engine(&host, Some("openai".into())).unwrap();
        assert_eq!(chosen().model, "gpt-6-luna");
        assert_eq!(
            chosen().endpoint().as_deref(),
            Some("https://api.openai.com/v1/responses")
        );
        let mut draft = chosen();
        for model in ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.1-terra"] {
            draft.model = model.into();
            assert_eq!(draft.endpoint(), chosen().endpoint());
        }
        draft.model = "gpt-3.5-turbo".into();
        assert_eq!(
            draft.endpoint().as_deref(),
            Some("https://api.openai.com/v1/chat/completions")
        );
        draft.model = "gpt-6-luna".into();
        draft.base = "https://API.openai.com:443/v1".into();
        assert_eq!(
            draft.endpoint().unwrap(),
            "https://API.openai.com:443/v1/responses"
        );
        draft.base = "https://api.openai.com/V1".into();
        assert_eq!(
            draft.endpoint().unwrap(),
            "https://api.openai.com/V1/chat/completions"
        );
        draft.base = "https://api.openai.com:8443/v1".into();
        assert_eq!(
            draft.endpoint().unwrap(),
            "https://api.openai.com:8443/v1/chat/completions"
        );
        draft.base = "https://gateway.example.com/v1".into();
        assert_eq!(
            draft.endpoint().as_deref(),
            Some("https://gateway.example.com/v1/chat/completions")
        );
        let address = "https://gateway.example.com/v1";
        state.settings.lock().unwrap().summary_engines.insert(
            "openai".into(),
            EngineChoice {
                base_url: address.into(),
                model: String::new(),
            },
        );
        super::choose_engine(&host, Some("openai".into())).unwrap();
        assert_eq!(chosen().base, address);
        assert!(chosen().model.is_empty());
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R25
    #[test]
    fn choosing_an_engine_or_saving_its_address_turns_it_on_for_its_host_unless_turned_off() {
        use delia_store::settings::AutoChoice;
        let chosen =
            |s: &Settings, id: &str| s.summary_auto.get(id).map(|c| (c.host.clone(), c.on));
        // Claude chosen: on for its host, which Settings names under it.
        let on = consented(Settings::default(), "anthropic");
        assert_eq!(
            chosen(&on, "anthropic"),
            Some(("api.anthropic.com".into(), true))
        );
        // Turned off by the user, it stays off.
        let mut off = Settings::default();
        off.summary_auto.insert(
            "anthropic".into(),
            AutoChoice {
                host: "api.anthropic.com".into(),
                on: false,
            },
        );
        assert_eq!(consented(off.clone(), "anthropic"), off);
        // An address saved for another host: on for that host.
        let (moved, _) =
            edited(&on, "anthropic", "https://llm.example.org/anthropic", "m").unwrap();
        assert_eq!(
            chosen(&consented(moved, "anthropic"), "anthropic"),
            Some(("llm.example.org".into(), true))
        );
        // No address, or one R7 refuses, turns nothing on.
        let (empty, _) = edited(&Settings::default(), "custom", "", "m").unwrap();
        assert_eq!(chosen(&consented(empty, "custom"), "custom"), None);
        // Through the command: saved with the choice.
        let _serial = crate::summary_auto::testing::serial();
        let (host, _, root) =
            crate::summary_auto::testing::app("consent", "http://127.0.0.1:9", &[]);
        super::choose_engine(&host, Some("anthropic".into())).unwrap();
        let state = crate::summary_run::Host::notes_state(&host);
        let settings = state.settings.lock().unwrap().clone();
        assert_eq!(
            chosen(&settings, "anthropic"),
            Some(("api.anthropic.com".into(), true))
        );
        assert_eq!(
            delia_store::settings::load_settings(&state.data_dir),
            settings,
            "saved"
        );
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R25
    #[test]
    fn the_switch_changes_only_the_saved_engines_consent_and_rejects_stale_choices() {
        use crate::summary_run::Host;
        use delia_store::settings::{AutoChoice, load_settings};
        let _serial = crate::summary_auto::testing::serial();
        let (host, _, root) =
            crate::summary_auto::testing::app("switch-and-address", "http://127.0.0.1:9", &[]);
        let state = host.notes_state();
        let base = "http://127.0.0.1:9/v1";
        let snapshot = || state.settings.lock().unwrap().clone();
        for on in [false, true] {
            let before = snapshot();
            // The page sends the saved values as preconditions. A draft or stale page
            // cannot edit the server, drop its key, change the model or grant consent.
            for (id, address, model) in [
                ("custom", "https://new.example.org", "local"),
                ("custom", "http://127.0.0.1:9/another", "local"),
                ("custom", "incomplete", "local"),
                ("custom", base, "other"),
                ("ollama", "http://localhost:11434/v1", ""),
            ] {
                assert!(super::set_auto(&host, id, on, address, model).is_err());
                assert_eq!(snapshot(), before);
            }
            super::set_auto(&host, "custom", on, base, "local").unwrap();
            let mut expected = before;
            expected.summary_auto.insert(
                "custom".into(),
                AutoChoice {
                    host: "127.0.0.1".into(),
                    on,
                },
            );
            assert_eq!(snapshot(), expected);
            assert_eq!(load_settings(&state.data_dir), expected);
        }
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R25. Opt out before saving the very first server address.
    #[test]
    fn a_blank_server_can_stay_manual_through_the_first_save() {
        use crate::summary_run::Host;
        let _serial = crate::summary_auto::testing::serial();
        let (host, _, root) =
            crate::summary_auto::testing::app("first-server", "http://127.0.0.1:9", &[]);
        let state = host.notes_state();
        state
            .settings
            .lock()
            .unwrap()
            .summary_engines
            .remove("custom");
        let view = || {
            super::engine_views(&state.settings.lock().unwrap())
                .unwrap()
                .into_iter()
                .find(|v| v.id == "custom")
                .unwrap()
        };
        assert!(view().auto_when_saved && !view().auto);
        for on in [false, true, false] {
            super::set_auto(&host, "custom", on, "", "").unwrap();
            assert_eq!(view().auto_when_saved, on);
            assert!(!view().auto && view().endpoint.is_none());
        }
        {
            let mut settings = state.settings.lock().unwrap();
            let (changed, _) =
                edited(&settings, "custom", "http://localhost:11434/v1", "test").unwrap();
            *settings = super::consented(changed, "custom");
        }
        assert!(!view().auto && view().endpoint.is_some());
        assert!(super::set_auto(&host, "custom", true, "", "").is_err());
        assert!(!view().auto);
        drop(host);
        let _ = std::fs::remove_dir_all(&root);
    }

    // spec: summary R12 R25
    #[test]
    fn a_new_host_drops_the_engines_key_and_a_refused_url_changes_nothing() {
        let settings = Settings::default();
        let (_, drop_key) = edited(
            &settings,
            "anthropic",
            "https://llm.example.org/anthropic",
            "claude-opus-5-5",
        )
        .unwrap();
        assert!(drop_key, "another host");
        // R25: the choice turned on for the old host goes with its key; one turned off stays at any address.
        let mut off = Settings::default();
        off.summary_auto.insert(
            "ollama".into(),
            delia_store::settings::AutoChoice {
                host: "localhost".into(),
                on: false,
            },
        );
        let (still, drop) = edited(&off, "ollama", "http://127.0.0.1:11434/v1", "m").unwrap();
        assert!(drop, "another host");
        assert_eq!(still.summary_auto, off.summary_auto);
        let ollama = engine(&still, "ollama").unwrap();
        let chosen = still
            .summary_auto
            .get("ollama")
            .map(|c| (c.host.as_str(), c.on));
        assert!(
            !delia_net::summary::auto_on(ollama.base(), chosen),
            "still off"
        );
        let mut on = Settings::default();
        on.summary_auto.insert(
            "anthropic".into(),
            delia_store::settings::AutoChoice {
                host: "api.anthropic.com".into(),
                on: true,
            },
        );
        let (moved, _) =
            edited(&on, "anthropic", "https://llm.example.org/anthropic", "m").unwrap();
        assert!(moved.summary_auto.is_empty());
        let (kept, _) = edited(&on, "anthropic", "https://api.anthropic.com/", "m").unwrap();
        assert_eq!(kept.summary_auto, on.summary_auto, "the same host keeps it");
        let (_, same) = edited(
            &settings,
            "anthropic",
            "https://API.anthropic.com/",
            "claude-sonnet-5-5",
        )
        .unwrap();
        assert!(!same, "the same host, written otherwise");
        assert!(edited(&settings, "openai", "http://api.openai.com/v1", "m").is_err());
        assert!(edited(&settings, "openai", "https://u:p@api.openai.com/v1", "m").is_err());
    }

    /// A fake engine on 127.0.0.1 that answers one request with `body` and gives back what it was sent.
    fn engine_once(body: &'static str) -> (String, std::thread::JoinHandle<String>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let handle = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().unwrap();
            let mut reader = BufReader::new(stream.try_clone().unwrap());
            let mut head = String::new();
            let mut length = 0;
            loop {
                let mut line = String::new();
                reader.read_line(&mut line).unwrap();
                if let Some(v) = line.to_ascii_lowercase().strip_prefix("content-length:") {
                    length = v.trim().parse().unwrap();
                }
                head.push_str(&line);
                if line == "\r\n" {
                    break;
                }
            }
            let mut sent = vec![0; length];
            reader.read_exact(&mut sent).unwrap();
            let reply = format!(
                "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            );
            stream.write_all(reply.as_bytes()).unwrap();
            head + &String::from_utf8(sent).unwrap()
        });
        (url, handle)
    }

    // spec: summary R13
    #[test]
    fn the_check_sends_the_fixed_line_to_a_local_engine_and_gives_back_its_answer() {
        let (url, sent) = engine_once(
            r#"{"choices": [{"message": {"content": "OK"}, "finish_reason": "stop"}]}"#,
        );
        let (settings, _) = edited(
            &Settings::default(),
            "custom",
            &format!("{url}/v1"),
            "local",
        )
        .unwrap();
        let custom = engine(&settings, "custom").unwrap();
        let reply = ask(&custom, None, &CONFIG.check.system, &CONFIG.check.user);
        assert_eq!(reply, Ok("OK".to_string()));
        let sent = sent.join().unwrap();
        assert!(sent.starts_with("POST /v1/chat/completions"), "{sent}");
        assert!(sent.contains(&CONFIG.check.user), "{sent}");
        assert!(
            !sent.to_lowercase().contains("authorization"),
            "no key: {sent}"
        );
        assert!(
            !sent.contains("\"grammar\""),
            "a grammar only for the program on this PC: {sent}"
        );
    }

    // spec: summary R28
    #[test]
    fn the_bundled_program_uses_stateless_responses_with_a_script_filter() {
        let (url, sent) = engine_once(
            r#"{"status":"completed","output":[{"type":"message","role":"assistant","status":"completed","content":[{"type":"output_text","text":"OK"}]}]}"#,
        );
        let bundled = engine(&Settings::default(), "delia").unwrap();
        let grammar = crate::local_engine::grammar("s", "Обсудили релиз.").unwrap();
        let reply = super::exchange(
            &bundled,
            &format!("{url}/v1"),
            None,
            "s",
            "Обсудили релиз.",
            30,
            Some(grammar.clone()),
        );
        assert_eq!(reply, Ok("OK".to_string()));
        let sent = sent.join().unwrap();
        let body: serde_json::Value =
            serde_json::from_str(&sent[sent.find("\r\n\r\n").unwrap() + 4..]).unwrap();
        assert!(sent.starts_with("POST /v1/responses"));
        assert_eq!(body["input"], "Обсудили релиз.");
        assert_eq!(body["instructions"], "s");
        assert_eq!(body["store"], false);
        assert!(body.get("messages").is_none() && body.get("grammar").is_none());
        assert_eq!(body["extra_params"]["grammar"], grammar);
    }

    // spec: summary R12 R13
    #[test]
    fn an_engine_that_needs_a_key_is_not_sent_to_without_one_nor_to_a_url_r7_refuses() {
        let claude = engine(&Settings::default(), "anthropic").unwrap();
        assert_eq!(
            ask(&claude, None, "s", "u").map_err(|(code, _)| code),
            Err("noKey")
        );
        // A base URL edited by hand in settings.json is taken again at sending.
        let mut settings = Settings::default();
        settings.summary_engines.insert(
            "openai".into(),
            EngineChoice {
                base_url: "http://api.openai.com/v1".into(),
                model: "m".into(),
            },
        );
        let edited_by_hand = engine(&settings, "openai").unwrap();
        let saved = Saved {
            key: "test-key".into(),
            host: "api.openai.com".into(),
        };
        assert_eq!(
            ask(&edited_by_hand, Some(&saved), "s", "u").map_err(|(code, _)| code),
            Err("insecure")
        );
    }

    // spec: summary R12
    #[test]
    fn a_key_saved_for_another_host_is_never_sent() {
        // The engine's host changed by hand in settings.json after the key was saved for the old one.
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        listener.set_nonblocking(true).unwrap();
        let (settings, _) =
            edited(&Settings::default(), "litellm", &format!("{url}/v1"), "m").unwrap();
        let litellm = engine(&settings, "litellm").unwrap();
        let saved = Saved {
            key: "test-key".into(),
            host: "llm.example.org".into(),
        };
        assert_eq!(
            ask(&litellm, Some(&saved), "s", "u").map_err(|(code, _)| code),
            Err("keyHost")
        );
        assert!(
            listener.accept().is_err(),
            "nothing reached the engine's new host"
        );
    }

    // spec: summary R6 R9
    #[test]
    fn an_answer_that_holds_the_whole_key_is_refused_not_rewritten() {
        let (url, sent) = engine_once(
            r#"{"choices": [{"message": {"content": "Your key is test-key."}, "finish_reason": "stop"}]}"#,
        );
        let (settings, _) =
            edited(&Settings::default(), "litellm", &format!("{url}/v1"), "m").unwrap();
        let litellm = engine(&settings, "litellm").unwrap();
        let saved = Saved {
            key: "test-key".into(),
            host: "127.0.0.1".into(),
        };
        let reply = ask(&litellm, Some(&saved), "s", "u");
        sent.join().unwrap();
        let (code, words) = reply.unwrap_err();
        assert_eq!(code, "keyInAnswer");
        assert!(!words.contains("test-key"), "{words}");
    }
}
