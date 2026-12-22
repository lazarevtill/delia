// Spec: docs/specs/calendar.md
//! A connected calendar (R7 to R9, R13 to R15): a Google Calendar, with the user's own OAuth client and the refresh
//! token in Credential Manager and the sign-in in the browser, or any calendar by its private link, kept in Credential
//! Manager too; and, while a calendar is connected, a thread of its own that reads the next events every
//! `refreshMinutes` and does nothing else; and the Meetings page's own read of its days, when it asks (R16).

use crate::credentials;
use crate::island::Offer;
use crate::notes::NotesState;
use crate::strings::s;
use crate::system::open_uri;
use delia_core::calendar::{Call, Event, EventLimits, heads_up_together, next_heads_up, taken};
use delia_core::ics::{self, Civil, Unread};
use delia_core::log::log;
use delia_net::Http;
use delia_net::google::{
    self, Client, Endpoints, Fetched, FlowError, Google, Limits, Pages, Token, TokenError, Window,
};
use delia_net::link::{self, Answer, LinkError, Validators, link_host, link_url};
use delia_store::now_ms;
use serde::{Deserialize, Serialize};
use std::io;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, OnceLock, PoisonError};
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter, Manager, State};
#[cfg(windows)]
use windows_sys::Win32::Security::Cryptography::{
    BCRYPT_USE_SYSTEM_PREFERRED_RNG, BCryptGenRandom,
};

/// `shared/config/calendar.json`; the keys a recording and the home read come with them.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Config {
    google: Endpoints,
    lead_minutes: i64,
    overrun_minutes: i64,
    heads_up_minutes: i64,
    refresh_minutes: u64,
    max_attendees: usize,
    max_agenda_chars: usize,
    conference_hosts: Vec<String>,
    sign_in_timeout_seconds: u64,
    poll_milliseconds: u64,
    connection_milliseconds: u64,
    max_head_bytes: usize,
    request_timeout_seconds: u64,
    max_response_bytes: u64,
    max_events: u32,
    max_pages: u32,
    window_hours: i64,
    expiry_skew_seconds: u64,
    link: LinkConfig,
    past_days: i64,
    ahead_days: i64,
    page_max_events: u32,
    page_max_pages: u32,
}

/// A calendar link's read (R14, R15).
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct LinkConfig {
    request_timeout_seconds: u64,
    max_response_bytes: u64,
    max_value_chars: usize,
    redirect_hosts: Vec<String>,
    max_repeat_steps: u64,
}

fn config() -> &'static Config {
    static CONFIG: OnceLock<Config> = OnceLock::new();
    CONFIG.get_or_init(|| {
        serde_json::from_str(include_str!("../../../../shared/config/calendar.json"))
            .expect("shared/config/calendar.json; a test reads it")
    })
}

fn limits() -> Limits {
    let config = config();
    Limits {
        sign_in: Duration::from_secs(config.sign_in_timeout_seconds),
        poll: Duration::from_millis(config.poll_milliseconds),
        connection: Duration::from_millis(config.connection_milliseconds),
        max_head_bytes: config.max_head_bytes,
        max_answer_bytes: config.max_response_bytes,
    }
}

fn event_limits() -> EventLimits<'static> {
    let config = config();
    EventLimits {
        conference_hosts: &config.conference_hosts,
        max_attendees: config.max_attendees,
        max_agenda_chars: config.max_agenda_chars,
    }
}

/// R9: the credential that holds the user's client: its ID as the user name and its secret as the blob.
fn client_target() -> String {
    credentials::named("calendar-client")
}

/// R9: the credential that holds the refresh token, with the ID of the client Google gave it to as the user name.
fn refresh_target() -> String {
    credentials::named("calendar-refresh")
}

/// R13: the credential that holds the calendar's private link, with its host as the user name.
fn link_target() -> String {
    credentials::named("calendar-link")
}

/// R13: the saved link and its host.
fn saved_link() -> Result<Option<credentials::Saved>, String> {
    credentials::read(&link_target()).map_err(|e| s::calendar_error_link_key(&e.to_string()))
}

/// The user's client as saved. It holds the secret, so it has no `Debug`.
struct SavedClient {
    id: String,
    secret: String,
}

impl SavedClient {
    fn client(&self) -> Client<'_> {
        Client {
            id: &self.id,
            secret: &self.secret,
        }
    }
}

fn saved_client() -> Result<Option<SavedClient>, String> {
    credentials::read(&client_target())
        .map(|saved| {
            saved.map(|saved| SavedClient {
                id: saved.host,
                secret: saved.key,
            })
        })
        .map_err(|e| s::calendar_error_key(&e.to_string()))
}

/// R9: the saved client and the refresh token Google gave that client; none when either is missing, as a refresh
/// token of a client the user has replaced since.
fn saved_connection() -> Result<Option<(SavedClient, String)>, String> {
    let Some(client) = saved_client()? else {
        return Ok(None);
    };
    let refresh =
        credentials::read(&refresh_target()).map_err(|e| s::calendar_error_key(&e.to_string()))?;
    Ok(refresh
        .filter(|saved| saved.host == client.id)
        .map(|saved| (client, saved.key)))
}

/// The calendar's state; nothing in it is kept in a file.
pub struct CalendarState {
    inner: Mutex<Inner>,
    wake: Condvar,
}

#[derive(Default)]
struct Inner {
    /// Bumped by each connect and disconnect, so a read that began before one is dropped.
    epoch: u64,
    connected: bool,
    /// The cancel of the sign-in under way.
    signing_in: Option<Arc<AtomicBool>>,
    /// The access token and when to stop using it.
    access: Option<(String, Instant)>,
    events: Vec<Event>,
    /// R11: whether a read of the connected calendar has ended, well or not, so an empty list says something.
    read: bool,
    /// Why the last sign-in, read or disconnect failed, worded.
    error: Option<String>,
    /// Whether the reading thread runs.
    reading: bool,
    /// Set when a read is due before the next tick.
    woken: bool,
    /// Revokes on their way to Google. No sign-in starts meanwhile: a late revoke would end its grant too.
    revoking: u32,
    /// The events that had their heads-up this launch (R12).
    warned: Vec<String>,
    /// R13: the connected calendar is a private link.
    link: bool,
    /// R14: the link's last answer, for its next read to be conditional and a 304 to be read again.
    kept: Option<Arc<Kept>>,
    /// R16: the Meetings page's last read and its number, which the page shows a brief under, only while it shows.
    page: Option<(u64, Vec<Event>)>,
    /// The number of the last page read kept.
    page_reads: u64,
    /// R16: the lease of the Meetings page that shows, none when 0: only a read made under it keeps its meetings.
    page_lease: u64,
    /// The last lease given.
    leases: u64,
}

/// R16: one read of the calendar at a time, the reading thread's or the Meetings page's.
static READS: Mutex<()> = Mutex::new(());

fn one_read() -> MutexGuard<'static, ()> {
    READS.lock().unwrap_or_else(PoisonError::into_inner)
}

/// R14: a link's last answer: what makes the next read conditional, and the calendar it gave. It holds the calendar,
/// so it has no `Debug`, and it lives in memory only.
struct Kept {
    validators: Validators,
    body: Vec<u8>,
}

impl CalendarState {
    /// R9, R13: connected when a refresh token for the saved client, or a link, is in Credential Manager.
    #[cfg(windows)]
    pub fn open() -> CalendarState {
        let (connected, link) = match (saved_connection(), saved_link()) {
            (Ok(google), Ok(link)) => (google.is_some() || link.is_some(), link.is_some()),
            _ => {
                log("the calendar's sign-in could not be read", &[]);
                (false, false)
            }
        };
        CalendarState {
            inner: Mutex::new(Inner {
                connected,
                link,
                woken: connected,
                ..Inner::default()
            }),
            wake: Condvar::new(),
        }
    }

    /// Linux may wait for a desktop keyring to unlock. Never do that on GTK's main thread.
    #[cfg(target_os = "linux")]
    pub fn open() -> CalendarState {
        CalendarState {
            inner: Mutex::new(Inner::default()),
            wake: Condvar::new(),
        }
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(|e| e.into_inner())
    }
}

#[cfg(target_os = "linux")]
fn restore_connection(inner: &mut Inner, epoch: u64, connected: bool, link: bool) -> bool {
    if inner.epoch != epoch || inner.signing_in.is_some() {
        return false;
    }
    inner.connected = connected;
    inner.link = link;
    inner.woken = connected;
    true
}

/// One startup lookup, off the event loop, fenced against later Connect/Disconnect choices.
#[cfg(target_os = "linux")]
pub(crate) fn restore(app: &AppHandle) {
    let epoch = app.state::<CalendarState>().lock().epoch;
    let app = app.clone();
    tauri::async_runtime::spawn_blocking(move || {
        let (connected, link) = match (saved_connection(), saved_link()) {
            (Ok(google), Ok(link)) => (google.is_some() || link.is_some(), link.is_some()),
            _ => {
                log("the calendar's sign-in could not be read", &[]);
                return;
            }
        };
        let state = app.state::<CalendarState>();
        let restored = restore_connection(&mut state.lock(), epoch, connected, link);
        if restored {
            changed(&app);
            start(&app);
        }
    });
}

/// An event as the page shows it.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct EventView {
    id: String,
    title: String,
    start_ms: i64,
    end_ms: i64,
    conference: bool,
    attendees: Vec<String>,
    agenda: String,
}

/// What Settings and the home show; the client's secret, the tokens and the link never leave the shell.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CalendarView {
    client_id: Option<String>,
    /// R13: the saved link's host, never the link.
    link_host: Option<String>,
    connected: bool,
    signing_in: bool,
    /// A revoke is on its way to Google, and Connect waits for it.
    disconnecting: bool,
    events: Vec<EventView>,
    /// R11: a read has ended since the calendar connected or Delia started.
    read: bool,
    error: Option<String>,
}

fn event_view(e: &Event) -> EventView {
    EventView {
        id: e.id.clone(),
        title: e.title.clone(),
        start_ms: e.start_ms,
        end_ms: e.end_ms,
        conference: e.conference,
        attendees: e.attendees.clone(),
        agenda: e.agenda.clone(),
    }
}

fn view(state: &CalendarState) -> Result<CalendarView, String> {
    let client_id = saved_client()?.map(|client| client.id);
    let link_host = saved_link()?.map(|link| link.host);
    let inner = state.lock();
    Ok(CalendarView {
        client_id,
        link_host,
        connected: inner.connected,
        signing_in: inner.signing_in.is_some(),
        disconnecting: inner.revoking > 0,
        events: inner.events.iter().map(event_view).collect(),
        read: inner.read,
        error: inner.error.clone(),
    })
}

/// R16: what the Meetings page shows of its days: whether a calendar is connected, and its meetings that start in
/// them, by start, or none when the read failed.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PageView {
    connected: bool,
    events: Option<Vec<EventView>>,
    /// The read's number while the shell keeps its meetings for a brief, else 0.
    read: u64,
}

/// R16: the Meetings page shows: the lease its reads are made under, until it is closed.
#[tauri::command]
pub fn calendar_page_open(state: State<CalendarState>) -> u64 {
    open_page(&mut state.lock())
}

fn open_page(inner: &mut Inner) -> u64 {
    inner.leases += 1;
    inner.page_lease = inner.leases;
    inner.page = None;
    inner.leases
}

/// R16: reads the connected calendar's meetings that start from `from_ms` to `to_ms`, the page's whole local days, one
/// read at a time with the reading thread's: every one of them, up to `pageMaxEvents`, which the page keeps in memory
/// for a brief while it shows, under `lease`. Google's access token it gets is kept, a link's answer too, as R8 and
/// R14 keep them. Off the commands' own threads, as every read of the calendar is.
#[tauri::command]
pub async fn calendar_page(
    app: AppHandle,
    lease: u64,
    from_ms: i64,
    to_ms: i64,
) -> Result<PageView, String> {
    tauri::async_runtime::spawn_blocking(move || read_page(&app, lease, from_ms, to_ms))
        .await
        .map_err(|e| e.to_string())?
}

fn read_page(app: &AppHandle, lease: u64, from_ms: i64, to_ms: i64) -> Result<PageView, String> {
    let state = app.state::<CalendarState>();
    let config = config();
    // The page's days and one more, for a day that summer time makes longer.
    let most = (config.past_days + config.ahead_days + 2) * 86_400_000;
    if to_ms <= from_ms || to_ms - from_ms > most {
        return Err(s::error_unexpected("range"));
    }
    let _one = one_read();
    let (epoch, access, link, kept) = {
        let inner = state.lock();
        if !inner.connected {
            return Ok(PageView {
                connected: false,
                events: Some(Vec::new()),
                read: 0,
            });
        }
        // A page left before its read begins reads nothing.
        if inner.page_lease != lease {
            return Ok(PageView {
                connected: true,
                events: None,
                read: 0,
            });
        }
        (
            inner.epoch,
            access_of(&inner),
            inner.link,
            inner.kept.clone(),
        )
    };
    let window = Window {
        from_ms,
        to_ms,
        max: config.page_max_events,
        max_pages: config.page_max_pages,
    };
    let outcome = read(access, link, kept, &window);
    let mut inner = state.lock();
    let (fetched, kept) = match outcome {
        Ok(read) => read,
        Err(failure) => {
            let revoked = page_failed(&mut inner, epoch, failure);
            let connected = inner.connected;
            drop(inner);
            if revoked {
                forget_refresh_token();
            }
            if !connected {
                changed(app);
            }
            return Ok(PageView {
                connected,
                events: None,
                read: 0,
            });
        }
    };
    keep(&mut inner, epoch, kept);
    if inner.epoch != epoch || !inner.connected {
        return Ok(PageView {
            connected: inner.connected,
            events: None,
            read: 0,
        });
    }
    if let Some(token) = fetched.token {
        inner.access = Some((token.access, expiry(token.expires_in)));
    }
    // A meeting that started before the first day is not the page's, though its read gives it.
    let mut events: Vec<Event> = fetched
        .events
        .into_iter()
        .filter(|e| e.start_ms >= from_ms && e.start_ms < to_ms)
        .collect();
    events.sort_by(|a, b| a.start_ms.cmp(&b.start_ms).then_with(|| a.id.cmp(&b.id)));
    let views = events.iter().map(event_view).collect();
    let read = page_read(&mut inner, lease, events);
    Ok(PageView {
        connected: true,
        events: read.map(|_| views),
        read: read.unwrap_or(0),
    })
}

/// R16: keeps a page's read while the page it was made under still shows, numbered after the one before; its number
/// when it does.
fn page_read(inner: &mut Inner, lease: u64, events: Vec<Event>) -> Option<u64> {
    if lease == 0 || inner.page_lease != lease {
        return None;
    }
    inner.page_reads += 1;
    inner.page = Some((inner.page_reads, events));
    Some(inner.page_reads)
}

/// R16: the window is gone, as when it is closed, so the page that showed in it is gone too, though it said nothing.
pub(crate) fn main_window_gone(app: &AppHandle) {
    if let Some(state) = app.try_state::<CalendarState>() {
        window_gone(&mut state.lock());
    }
}

fn window_gone(inner: &mut Inner) {
    inner.page_lease = 0;
    inner.page = None;
}

/// R16: the page under `lease` no longer shows, so its meetings go, and a read of it still under way keeps nothing.
#[tauri::command]
pub fn calendar_page_closed(state: State<CalendarState>, lease: u64) {
    close_page(&mut state.lock(), lease);
}

fn close_page(inner: &mut Inner, lease: u64) {
    if inner.page_lease == lease {
        inner.page_lease = 0;
        inner.page = None;
    }
}

/// R16: what a failed read of the page changes: as the reading thread's would, a refresh token revoked or a link gone
/// disconnects the calendar and a refused access token is not used again; any other failure leaves Settings' line,
/// which the thread's own reads give, as it is. Whether the refresh token is to be removed.
fn page_failed(inner: &mut Inner, epoch: u64, failure: Failure) -> bool {
    match failure {
        Failure::Flow(FlowError::Token(TokenError::Revoked)) | Failure::LinkGone => {
            take(inner, epoch, Err(failure))
        }
        Failure::Flow(FlowError::Unauthorized) => {
            if inner.epoch == epoch {
                inner.access = None;
            }
            false
        }
        _ => false,
    }
}

/// The access token while it is still to be used.
fn access_of(inner: &Inner) -> Option<String> {
    inner
        .access
        .as_ref()
        .filter(|(_, until)| Instant::now() < *until)
        .map(|(token, _)| token.clone())
}

fn forget_refresh_token() {
    log("the calendar's refresh token was revoked", &[]);
    if let Err(e) = credentials::delete(&refresh_target()) {
        log(
            "the calendar's refresh token could not be removed",
            &[("error", &e)],
        );
    }
}

fn changed(app: &AppHandle) {
    let _ = app.emit("calendar-changed", ());
}

/// The words for a failure, by its code; a cancel has none.
fn words(error: FlowError) -> Option<String> {
    Some(match error {
        FlowError::Cancelled => return None,
        FlowError::TimedOut => s::calendar_error_timed_out(),
        FlowError::Denied => s::calendar_error_denied(),
        FlowError::Browser => s::calendar_error_browser(),
        FlowError::Listen => s::calendar_error_listen(),
        FlowError::Token(TokenError::Revoked) => s::calendar_error_revoked(),
        FlowError::Token(TokenError::Refused) => s::calendar_error_refused(),
        FlowError::Token(TokenError::Invalid) | FlowError::Invalid => s::calendar_error_invalid(),
        FlowError::Unrevoked => s::calendar_error_revoke(),
        FlowError::Unauthorized => s::calendar_error_unauthorized(),
        FlowError::Status(status) => s::calendar_error_status(&status.to_string()),
        FlowError::Timeout => s::calendar_error_timeout(),
        FlowError::TooLarge => s::calendar_error_too_large(),
        FlowError::Network => s::calendar_error_network(),
    })
}

/// R14: the words for a link's failure.
fn link_words(error: LinkError) -> String {
    match error {
        LinkError::Status(status) => s::calendar_error_link_status(&status.to_string()),
        LinkError::Redirect => s::calendar_error_link_redirect(),
        LinkError::Invalid => s::calendar_error_link_invalid(),
        LinkError::TooComplex => s::calendar_error_link_too_complex(),
        LinkError::Timeout => s::calendar_error_link_timeout(),
        LinkError::TooLarge => s::calendar_error_too_large(),
        LinkError::Network => s::calendar_error_link_network(),
    }
}

/// R7: `N` bytes from the system's preferred random number generator.
#[cfg(windows)]
pub(crate) fn random<const N: usize>() -> io::Result<[u8; N]> {
    let mut bytes = [0; N];
    let length = u32::try_from(N).map_err(|_| io::ErrorKind::InvalidInput)?;
    // SAFETY: the buffer outlives the call and holds `length` bytes.
    let status = unsafe {
        BCryptGenRandom(
            std::ptr::null_mut(),
            bytes.as_mut_ptr(),
            length,
            BCRYPT_USE_SYSTEM_PREFERRED_RNG,
        )
    };
    match status {
        0 => Ok(bytes),
        status => Err(io::Error::other(format!("BCryptGenRandom {status:#x}"))),
    }
}

/// When to stop using an access token that lives `expires_in` seconds: `expirySkewSeconds` before Google does.
fn expiry(expires_in: u64) -> Instant {
    Instant::now() + Duration::from_secs(expires_in.saturating_sub(config().expiry_skew_seconds))
}

#[tauri::command(async)]
pub fn calendar_get(state: State<CalendarState>) -> Result<CalendarView, String> {
    view(&state)
}

/// R9: saves the user's client, the ID and the secret trimmed; both empty removes it. Not while a calendar is
/// connected or a sign-in is under way, so a refresh token always belongs to the saved client.
#[tauri::command(async)]
pub fn calendar_set_client(
    app: AppHandle,
    state: State<CalendarState>,
    id: String,
    secret: String,
) -> Result<CalendarView, String> {
    let (id, secret) = (id.trim(), secret.trim());
    {
        let mut inner = state.lock();
        if inner.connected || inner.signing_in.is_some() {
            return Err(s::calendar_error_connected());
        }
        match (id.is_empty(), secret.is_empty()) {
            (true, true) => credentials::delete(&client_target()),
            (false, false) => credentials::save(&client_target(), secret, id),
            _ => return Err(s::calendar_error_client()),
        }
        .map_err(|e| s::calendar_error_key(&e.to_string()))?;
        inner.error = None;
        inner.epoch += 1;
    }
    changed(&app);
    view(&state)
}

/// R13: saves the calendar's private link in Credential Manager for its host, never anywhere else, and connects it; the
/// first read follows at once. Not while a Google Calendar is connected or signing in: one calendar at a time.
#[tauri::command(async)]
pub fn calendar_set_link(
    app: AppHandle,
    state: State<CalendarState>,
    url: String,
) -> Result<CalendarView, String> {
    let url = link_url(&url).map_err(|e| s::calendar_error_link_url(e.code()))?;
    let host = link_host(&url).ok_or_else(|| s::calendar_error_link_url("invalid"))?;
    {
        let mut inner = state.lock();
        may_link(&inner)?;
        credentials::save(&link_target(), &url, &host)
            .map_err(|e| s::calendar_error_link_key(&e.to_string()))?;
        linked(&mut inner);
    }
    log("a calendar link was saved", &[]);
    start(&app);
    changed(&app);
    view(&state)
}

/// R13: a link is saved only while no calendar is connected and no Google sign-in is under way.
fn may_link(inner: &Inner) -> Result<(), String> {
    if inner.connected {
        return Err(s::calendar_error_connected());
    }
    if inner.signing_in.is_some() {
        return Err(s::calendar_error_running());
    }
    Ok(())
}

/// R13, R14: a link just saved connects the calendar, and the reading thread reads it at once; a read that began
/// before is dropped.
fn linked(inner: &mut Inner) {
    inner.epoch += 1;
    inner.connected = true;
    inner.link = true;
    inner.kept = None;
    inner.access = None;
    inner.events.clear();
    inner.read = false;
    inner.page = None;
    inner.error = None;
    inner.woken = true;
}

/// R7: signs in in the browser with the saved client and keeps the refresh token; the first read follows at once.
#[tauri::command]
pub async fn calendar_connect(
    app: AppHandle,
    state: State<'_, CalendarState>,
) -> Result<CalendarView, String> {
    let random = random::<48>().map_err(|e| s::error_unexpected(&e.to_string()))?;
    let cancel = Arc::new(AtomicBool::new(false));
    // The client is read under the lock that starts the sign-in, so it cannot change before the sign-in begins.
    let client = {
        let mut inner = state.lock();
        may_sign_in(&inner)?;
        let Some(client) = saved_client()? else {
            return Err(s::calendar_error_no_client());
        };
        inner.signing_in = Some(cancel.clone());
        inner.error = None;
        client
    };
    changed(&app);
    let (waiting, main) = (cancel.clone(), app.clone());
    let signed = tauri::async_runtime::spawn_blocking(move || {
        let (done, failed) = (s::calendar_page_done(), s::calendar_page_failed());
        let pages = Pages {
            done: &done,
            failed: &failed,
        };
        let signed = with_google(&client, |google| {
            google::sign_in(google, &random, &waiting, &pages, |address| {
                open_on_main(&main, address)
            })
        });
        (client, signed)
    })
    .await;
    let (client, signed) = match signed {
        Ok(ended) => ended,
        Err(e) => {
            let mut inner = state.lock();
            inner.signing_in = None;
            inner.error = Some(s::error_unexpected(&e.to_string()));
            drop(inner);
            changed(&app);
            return view(&state);
        }
    };
    let revoke = {
        let mut inner = state.lock();
        // The cancel is read under the lock: a Cancel before this point wins over an answer that came meanwhile.
        match ended(&mut inner, cancel.load(Ordering::SeqCst), signed) {
            Ended::Failed => None,
            Ended::Revoke(token) => {
                inner.revoking += u32::from(token.refresh.is_some());
                token.refresh
            }
            Ended::Keep(token) => {
                let refresh = token.refresh.clone().unwrap_or_default();
                let saved = credentials::save(&refresh_target(), &refresh, &client.id);
                kept(&mut inner, token, saved)
            }
        }
    };
    start(&app);
    changed(&app);
    if let Some(refresh) = revoke {
        // A refresh token Delia keeps nowhere is revoked at Google too, so no grant stays that Disconnect cannot end.
        let revoked = tauri::async_runtime::spawn_blocking(move || {
            with_google(&client, |google| google::revoke(google, &refresh))
        })
        .await;
        if let Ok(Err(e)) = &revoked {
            log("an unkept sign-in's revoke failed", &[("code", &e.code())]);
        }
        revoke_ended(&mut state.lock(), matches!(revoked, Ok(Ok(()))));
        changed(&app);
    }
    view(&state)
}

/// R7, R9: takes a sign-in's token once Credential Manager has `saved` its refresh token: the calendar connects. When
/// it could not keep it, the token's refresh comes back for the caller to revoke, counted as a revoke on its way.
fn kept(inner: &mut Inner, token: Token, saved: io::Result<()>) -> Option<String> {
    match saved {
        Err(e) => {
            inner.error = Some(s::calendar_error_key(&e.to_string()));
            inner.revoking += 1;
            Some(token.refresh.unwrap_or_default())
        }
        Ok(()) => {
            log("a calendar was connected", &[]);
            inner.epoch += 1;
            inner.connected = true;
            inner.access = Some((token.access, expiry(token.expires_in)));
            inner.events.clear();
            inner.read = false;
            inner.page = None;
            inner.woken = true;
            None
        }
    }
}

/// R9: the end of a revoke: one that failed, or could not be sent, says so while no calendar is connected, since the
/// grant it was to end stays at Google and only the user can remove it there.
fn revoke_ended(inner: &mut Inner, done: bool) {
    inner.revoking -= 1;
    if !done && !inner.connected {
        inner.error = Some(s::calendar_error_revoke());
    }
}

/// R9: a sign-in starts only with no calendar connected, no other sign-in and no revoke on its way.
fn may_sign_in(inner: &Inner) -> Result<(), String> {
    if inner.connected {
        return Err(s::calendar_error_connected());
    }
    if inner.signing_in.is_some() {
        return Err(s::calendar_error_running());
    }
    if inner.revoking > 0 {
        return Err(s::calendar_error_disconnecting());
    }
    Ok(())
}

/// R9: forgets the calendar here: a sign-in under way is cancelled, and a read under way dropped. `revokes` says
/// whether the caller sends a revoke next, counted; `None` when the refresh token could not be read, so no revoke can
/// be sent, which the page says.
fn forget(inner: &mut Inner, revokes: Option<bool>) {
    if let Some(cancel) = &inner.signing_in {
        cancel.store(true, Ordering::SeqCst);
    }
    inner.epoch += 1;
    inner.connected = false;
    inner.link = false;
    inner.kept = None;
    inner.access = None;
    inner.events.clear();
    inner.read = false;
    inner.page = None;
    inner.error = revokes.is_none().then(s::calendar_error_revoke);
    inner.revoking += u32::from(revokes == Some(true));
}

/// What the end of a sign-in leaves.
enum Ended {
    /// A token to keep: the calendar connects.
    Keep(Token),
    /// A token that came after the user cancelled: it is revoked, not kept.
    Revoke(Token),
    Failed,
}

/// R7: ends the sign-in: a token is kept only when the user did not cancel first; a failure but a cancel is worded.
fn ended(inner: &mut Inner, cancelled: bool, signed: Result<Token, FlowError>) -> Ended {
    inner.signing_in = None;
    match signed {
        Ok(token) if cancelled => Ended::Revoke(token),
        Ok(token) => Ended::Keep(token),
        Err(e) => {
            log("a calendar sign-in ended", &[("code", &e.code())]);
            inner.error = words(e);
            Ended::Failed
        }
    }
}

/// R7: opens the sign-in address in the browser from the main thread, whose COM the shell call may need.
fn open_on_main(app: &AppHandle, address: &str) -> io::Result<()> {
    let (sender, opened) = std::sync::mpsc::channel();
    let address = address.to_string();
    app.run_on_main_thread(move || {
        let _ = sender.send(open_uri(&address));
    })
    .map_err(io::Error::other)?;
    opened
        .recv()
        .map_err(io::Error::other)?
        .map_err(io::Error::other)
}

/// R8: `act` with the Google client of `client`, and the endpoints and limits of the shipped config.
fn with_google<T>(client: &SavedClient, act: impl FnOnce(&Google) -> T) -> T {
    let config = config();
    let http = Http::calendar(config.request_timeout_seconds);
    let limits = limits();
    act(&Google {
        http: &http,
        endpoints: &config.google,
        client: client.client(),
        limits: &limits,
    })
}

/// R7: ends the sign-in under way.
#[tauri::command]
pub fn calendar_cancel(state: State<CalendarState>) {
    if let Some(cancel) = &state.lock().signing_in {
        cancel.store(true, Ordering::SeqCst);
    }
}

/// R9, R13: forgets the calendar on this computer at once, its link or a sign-in under way with it, then revokes the
/// refresh token at Google; a revoke that fails leaves the calendar forgotten here and says so.
#[tauri::command]
pub async fn calendar_disconnect(
    app: AppHandle,
    state: State<'_, CalendarState>,
) -> Result<CalendarView, String> {
    let saved = {
        let mut inner = state.lock();
        // A sign-in that cannot be read is still removed; its revoke cannot be sent, and the page says so.
        let saved = saved_connection();
        credentials::delete(&link_target())
            .map_err(|e| s::calendar_error_link_key(&e.to_string()))?;
        credentials::delete(&refresh_target())
            .map_err(|e| s::calendar_error_key(&e.to_string()))?;
        forget(&mut inner, saved.as_ref().ok().map(Option::is_some));
        saved.ok().flatten()
    };
    state.wake.notify_all();
    log("a calendar was disconnected", &[]);
    changed(&app);
    if let Some((client, refresh)) = saved {
        let revoked = tauri::async_runtime::spawn_blocking(move || {
            with_google(&client, |google| google::revoke(google, &refresh))
        })
        .await;
        if let Ok(Err(e)) = &revoked {
            log("a calendar revoke failed", &[("code", &e.code())]);
        }
        revoke_ended(&mut state.lock(), matches!(revoked, Ok(Ok(()))));
        changed(&app);
    }
    view(&state)
}

/// R10: the event a recording takes: the one `id` names, else the one R2 chooses now for the call of the meeting app
/// `meeting`, or with none of the one on the microphone (detection R5); none while no calendar is connected, or when
/// the event named is no longer among the last read's.
pub(crate) fn event_for(
    app: &AppHandle,
    id: Option<&str>,
    start: Option<i64>,
    meeting: Option<&str>,
) -> Option<Event> {
    let state = app.try_state::<CalendarState>()?;
    if !state.lock().connected {
        return None;
    }
    // Its windows' titles are read outside the lock, and only when R2 chooses.
    let (hosts, titles) = match id {
        Some(_) => Default::default(),
        None => crate::detection::call(meeting),
    };
    let call = Call {
        hosts: &hosts,
        titles: &titles,
        overrun_ms: config().overrun_minutes * 60_000,
    };
    recording_event(&state.lock(), id, start, now_ms(), &call)
}

/// Ask R5: why a brief has no meeting: it is not in the list it was asked from or has ended, or the Meetings page shows
/// another read than the one it was asked under, so what goes changed.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum NoMeeting {
    Gone,
    Changed,
}

/// Ask R5, R16: the meeting a brief is for, as the list it was asked from shows it: Home's, the last read's, or with
/// `page` the Meetings page's read of that number while the page shows; only until it ends, so no brief is written for
/// a meeting that has ended.
pub(crate) fn brief_event(
    app: &AppHandle,
    id: &str,
    page: Option<u64>,
) -> Result<Event, NoMeeting> {
    let state = app.try_state::<CalendarState>().ok_or(NoMeeting::Gone)?;
    let inner = state.lock();
    briefed(&inner, id, page, now_ms())
}

fn briefed(inner: &Inner, id: &str, page: Option<u64>, now_ms: i64) -> Result<Event, NoMeeting> {
    if !inner.connected {
        return Err(NoMeeting::Gone);
    }
    let shown: &[Event] = match (page, &inner.page) {
        (None, _) => &inner.events,
        (Some(read), Some((kept, events))) if read == *kept => events,
        (Some(_), Some(_)) => return Err(NoMeeting::Changed),
        (Some(_), None) => &[],
    };
    shown
        .iter()
        .find(|e| e.id == id && e.end_ms > now_ms)
        .cloned()
        .ok_or(NoMeeting::Gone)
}

fn recording_event(
    inner: &Inner,
    id: Option<&str>,
    start: Option<i64>,
    now_ms: i64,
    call: &Call,
) -> Option<Event> {
    let lead = config().lead_minutes * 60_000;
    inner
        .connected
        .then(|| taken(&inner.events, id, now_ms, lead, call))
        .flatten()
        // R16: a Record of the occurrence the Meetings page shows takes no other start of its id.
        .filter(|event| start.is_none_or(|start| event.start_ms == start))
        .cloned()
}

/// R9: starts the reading thread while a calendar is connected and none runs; wakes the one that runs.
pub(crate) fn start(app: &AppHandle) {
    let state = app.state::<CalendarState>();
    let mut inner = state.lock();
    if !inner.connected {
        return;
    }
    if inner.reading {
        inner.woken = true;
        state.wake.notify_all();
        return;
    }
    inner.reading = true;
    let app = app.clone();
    std::thread::spawn(move || read_while_connected(&app));
}

/// R9: clears `reading` when the reading thread ends by a panic, so the next connect starts a new thread. An end
/// without a panic clears it itself, under the lock where it decides to end, so a thread started after that keeps its
/// own flag.
struct Reading<'a>(&'a CalendarState);

impl Drop for Reading<'_> {
    fn drop(&mut self) {
        if std::thread::panicking() {
            self.0.lock().reading = false;
        }
    }
}

/// R9, R12: reads now and every `refreshMinutes`, and gives each event its heads-up, until the calendar is
/// disconnected; between the two it waits on nothing else.
fn read_while_connected(app: &AppHandle) {
    let state = app.state::<CalendarState>();
    let _reading = Reading(state.inner());
    let every = Duration::from_secs(config().refresh_minutes * 60);
    let ahead = config().heads_up_minutes * 60_000;
    let mut next_read = Instant::now();
    loop {
        let due = {
            let mut inner = state.lock();
            if !inner.connected {
                inner.reading = false;
                return;
            }
            let due = inner.woken || Instant::now() >= next_read;
            inner.woken = false;
            due.then(|| (inner.epoch, inner.link))
        };
        if let Some((epoch, link)) = due {
            // A read can take a minute, as one after the PC slept: a heads-up already due does not wait for it.
            offer_due(app, now_ms(), ahead);
            // One read at a time with the Meetings page's (R16), whose token and answer this one then takes.
            let _one = one_read();
            let (access, kept) = {
                let inner = state.lock();
                (access_of(&inner), inner.kept.clone())
            };
            let config = config();
            let (from_ms, to_ms) = read_window(now_ms());
            let window = Window {
                from_ms,
                to_ms,
                max: config.max_events,
                max_pages: config.max_pages,
            };
            let (outcome, kept) = match read(access, link, kept, &window) {
                Ok((fetched, kept)) => (Ok(fetched), kept),
                Err(failure) => (Err(failure), None),
            };
            {
                let mut inner = state.lock();
                keep(&mut inner, epoch, kept);
                if take(&mut inner, epoch, outcome) {
                    forget_refresh_token();
                }
            }
            next_read = Instant::now() + every;
            changed(app);
        }
        // One moment for both, so a heads-up that falls due between them is neither missed nor left to the next read.
        let now = now_ms();
        offer_due(app, now, ahead);
        let wait = {
            let inner = state.lock();
            let until_read = next_read.saturating_duration_since(Instant::now());
            next_heads_up(&inner.events, now, ahead, &inner.warned).map_or(until_read, |at| {
                until_read.min(Duration::from_millis((at - now).max(0) as u64))
            })
        };
        let inner = state.lock();
        drop(
            state
                .wake
                .wait_timeout_while(inner, wait, |i| i.connected && !i.woken)
                .unwrap_or_else(|e| e.into_inner()),
        );
    }
}

/// R12: the heads-up due now, if any, only while nothing records; it is spent either way.
fn offer_due(app: &AppHandle, now: i64, ahead: i64) {
    let offer = due_heads_up(&mut app.state::<CalendarState>().lock(), now, ahead);
    if let Some(offer) = offer
        && app.state::<NotesState>().notes.status().recording.is_none()
    {
        crate::island::prompt(app, Some(offer));
    }
}

/// R12: how long a heads-up shows: until about its event's start.
pub(crate) fn heads_up_ms() -> u32 {
    u32::try_from(config().heads_up_minutes * 60_000).unwrap_or(u32::MAX)
}

/// R12: the pill's offer for the heads-up due at `now_ms`, if any, naming every event starting by then.
fn due_heads_up(inner: &mut Inner, now_ms: i64, ahead_ms: i64) -> Option<Offer> {
    let Inner { events, warned, .. } = inner;
    let named = heads_up_together(events, now_ms, ahead_ms, warned);
    let titles: Vec<&str> = named.iter().map(|e| e.title.as_str()).collect();
    (!named.is_empty()).then(|| Offer::Event {
        ids: named.iter().map(|e| e.id.clone()).collect(),
        line: s::calendar_heads_up(&titles.join(", ")),
    })
}

/// R12: the heads-up's Record: a recording of that event, off the main thread; one refused says why.
pub(crate) fn record_event(app: &AppHandle, id: String) {
    let app = app.clone();
    tauri::async_runtime::spawn_blocking(move || {
        if let Err(text) = crate::notes::record(&app, None, Some(&id), None) {
            crate::error_dialog(&text);
        }
    });
}

/// Why a read gave no events.
enum Failure {
    Flow(FlowError),
    Link(LinkError),
    /// R13: the connected link is no longer in Credential Manager.
    LinkGone,
    /// Credential Manager could not be read, worded.
    Key(String),
}

/// R8, R14: one read of `window`, the next `windowHours` or the Meetings page's days (R16): of the link while it is the
/// calendar connected, with its last answer `kept`, which comes back for its next read; else of Google with the saved
/// refresh token when the access token is missing or refused.
fn read(
    access: Option<String>,
    link: bool,
    kept: Option<Arc<Kept>>,
    window: &Window,
) -> Result<(Fetched, Option<Arc<Kept>>), Failure> {
    if link {
        return match saved_link() {
            Ok(Some(saved)) => read_link(&saved.key, kept, window).map(|(f, k)| (f, Some(k))),
            Ok(None) => Err(Failure::LinkGone),
            Err(words) => Err(Failure::Key(words)),
        };
    }
    let (client, refresh) = match saved_connection() {
        Ok(Some(saved)) => saved,
        // The refresh token is gone, as the calendar no longer is connected.
        Ok(None) => return Err(Failure::Flow(FlowError::Token(TokenError::Revoked))),
        Err(words) => return Err(Failure::Key(words)),
    };
    with_google(&client, |google| {
        google::read(google, &refresh, access.as_deref(), window, &event_limits())
    })
    .map(|fetched| (fetched, None))
    .map_err(|e| {
        log("a calendar read failed", &[("code", &e.code())]);
        Failure::Flow(e)
    })
}

/// R8, R15: the window a read at `now_ms` asks for, in ms: from `overrunMinutes` back, so a meeting that overruns
/// stays among the events for R2, to `windowHours` ahead.
fn read_window(now_ms: i64) -> (i64, i64) {
    let config = config();
    (
        now_ms - config.overrun_minutes * 60_000,
        now_ms + config.window_hours * 3_600_000,
    )
}

/// R14, R15: one read of the link, conditional on its last answer `kept`: its meetings in `window`, the first of its
/// `max`, read from its new answer, or from `kept` again when the server says it has not changed, so the window moves
/// on; and the answer to keep.
fn read_link(
    url: &str,
    kept: Option<Arc<Kept>>,
    window: &Window,
) -> Result<(Fetched, Arc<Kept>), Failure> {
    let config = config();
    let failed = |e: LinkError| {
        log("a calendar link read failed", &[("code", &e.code())]);
        Failure::Link(e)
    };
    let http = Http::calendar(config.link.request_timeout_seconds);
    let answer = link::fetch(
        &http,
        url,
        &config.link.redirect_hosts,
        config.link.max_response_bytes,
        kept.as_ref().map(|kept| &kept.validators),
        Duration::from_secs(config.link.request_timeout_seconds),
    )
    .map_err(failed)?;
    let kept = match (answer, kept) {
        (Answer::Fresh { body, validators }, _) => Arc::new(Kept { validators, body }),
        (Answer::Same, Some(kept)) => kept,
        (Answer::Same, None) => return Err(failed(LinkError::Status(304))),
    };
    let limits = event_limits();
    let read = ics::Read {
        from_ms: window.from_ms,
        to_ms: window.to_ms,
        max: window.max as usize,
        limits: &limits,
        max_value_chars: config.link.max_value_chars,
        max_steps: config.link.max_repeat_steps,
        zone: &zone_ms,
    };
    let events = ics::meetings(&kept.body, &read).map_err(|e| {
        failed(match e {
            Unread::NotCalendar => LinkError::Invalid,
            Unread::TooComplex => LinkError::TooComplex,
        })
    })?;
    let fetched = Fetched {
        events,
        token: None,
    };
    Ok((fetched, kept))
}

/// R14: keeps a link's answer for its next read, when no connect or disconnect came since the read began at `epoch`;
/// a read that failed, with none, leaves the last one kept.
fn keep(inner: &mut Inner, epoch: u64, kept: Option<Arc<Kept>>) {
    if inner.epoch == epoch && inner.connected && kept.is_some() {
        inner.kept = kept;
    }
}

/// R15: the UTC time in ms of the wall-clock time `at` in the zone `name`, an IANA or a Windows name, or with none in
/// the computer's zone as Windows names it now, by the ICU Windows ships, an hour that comes twice read the first time;
/// none for a name it does not know.
#[cfg(windows)]
fn zone_ms(name: Option<&str>, at: Civil) -> Option<i64> {
    #[cfg(windows)]
    use windows_sys::Win32::Globalization::{
        U_ZERO_ERROR, UCAL_GREGORIAN, UCAL_REPEATED_WALL_TIME, UCAL_WALLTIME_FIRST, ucal_clear,
        ucal_close, ucal_getCanonicalTimeZoneID, ucal_getMillis, ucal_getTimeZoneIDForWindowsID,
        ucal_open, ucal_setAttribute, ucal_setDateTime,
    };
    let name: Vec<u16> = match name {
        Some(name) => name.encode_utf16().collect(),
        None => current_zone()?,
    };
    let length = i32::try_from(name.len()).ok()?;
    let mut id = [0u16; 128];
    let capacity = id.len() as i32;
    // SAFETY: `name` holds `length` UTF-16 units and `id` `capacity`; `status` and `system` are out parameters.
    let id_length = unsafe {
        let (mut status, mut system) = (U_ZERO_ERROR, 0);
        let found = ucal_getCanonicalTimeZoneID(
            name.as_ptr(),
            length,
            id.as_mut_ptr(),
            capacity,
            &mut system,
            &mut status,
        );
        if status <= U_ZERO_ERROR && found > 0 {
            found
        } else {
            // Not an IANA name: a Windows one, as Outlook writes, is mapped to its IANA zone.
            status = U_ZERO_ERROR;
            let found = ucal_getTimeZoneIDForWindowsID(
                name.as_ptr(),
                length,
                std::ptr::null(),
                id.as_mut_ptr(),
                capacity,
                &mut status,
            );
            if status > U_ZERO_ERROR || found <= 0 {
                return None;
            }
            found
        }
    };
    let field = |n: i64| i32::try_from(n).ok();
    let (year, month, day) = (field(at.year)?, field(at.month - 1)?, field(at.day)?);
    let (hour, minute, second) = (field(at.hour)?, field(at.minute)?, field(at.second)?);
    // SAFETY: `id` holds `id_length` units of a zone ICU knows; the calendar ICU opens is closed before the block ends.
    unsafe {
        let mut status = U_ZERO_ERROR;
        let calendar = ucal_open(
            id.as_ptr(),
            id_length,
            std::ptr::null(),
            UCAL_GREGORIAN,
            &mut status,
        );
        if calendar.is_null() || status > U_ZERO_ERROR {
            return None;
        }
        ucal_clear(calendar);
        // An hour that comes twice is read the first time, as a zone of the file reads it.
        ucal_setAttribute(calendar, UCAL_REPEATED_WALL_TIME, UCAL_WALLTIME_FIRST);
        ucal_setDateTime(
            calendar,
            year,
            month,
            day,
            hour,
            minute,
            second,
            &mut status,
        );
        let ms = ucal_getMillis(calendar.cast_const().cast(), &mut status);
        ucal_close(calendar);
        (status <= U_ZERO_ERROR).then_some(ms as i64)
    }
}

/// The Windows name of the computer's zone now, as `W. Europe Standard Time`.
#[cfg(windows)]
fn current_zone() -> Option<Vec<u16>> {
    #[cfg(windows)]
    use windows_sys::Win32::System::Time::{
        DYNAMIC_TIME_ZONE_INFORMATION, GetDynamicTimeZoneInformation,
    };
    // SAFETY: `zone` is an out parameter the call fills.
    let zone = unsafe {
        let mut zone: DYNAMIC_TIME_ZONE_INFORMATION = std::mem::zeroed();
        (GetDynamicTimeZoneInformation(&mut zone) != u32::MAX).then_some(zone)
    }?;
    let name = &zone.TimeZoneKeyName;
    let length = name.iter().position(|c| *c == 0).unwrap_or(name.len());
    (length > 0).then(|| name[..length].to_vec())
}

/// R9: takes a read's outcome when no connect or disconnect came since it began at `epoch`. A revoked refresh token
/// disconnects the calendar, and the answer says so, for the caller to remove it; any other failure keeps it
/// connected, with the last events, until the next read.
fn take(inner: &mut Inner, epoch: u64, outcome: Result<Fetched, Failure>) -> bool {
    if inner.epoch != epoch || !inner.connected {
        return false;
    }
    inner.read = true;
    match outcome {
        Ok(fetched) => {
            inner.events = fetched.events;
            inner.error = None;
            if let Some(token) = fetched.token {
                inner.access = Some((token.access, expiry(token.expires_in)));
            }
            false
        }
        Err(Failure::Flow(FlowError::Token(TokenError::Revoked))) => {
            inner.epoch += 1;
            inner.connected = false;
            inner.access = None;
            inner.events.clear();
            inner.read = false;
            inner.page = None;
            inner.error = Some(s::calendar_error_revoked());
            true
        }
        // R13: a link removed by hand outside Delia: the calendar is no longer connected, in its own words.
        Err(Failure::LinkGone) => {
            inner.epoch += 1;
            inner.connected = false;
            inner.link = false;
            inner.kept = None;
            inner.events.clear();
            inner.read = false;
            inner.page = None;
            inner.error = Some(s::calendar_error_link_gone());
            false
        }
        Err(failure) => {
            inner.error = match failure {
                Failure::Key(words) => Some(words),
                Failure::Link(e) => Some(link_words(e)),
                Failure::LinkGone => None,
                Failure::Flow(e) => {
                    // A token Google refused is not used again.
                    if e == FlowError::Unauthorized {
                        inner.access = None;
                    }
                    words(e)
                }
            };
            false
        }
    }
}

#[cfg(target_os = "linux")]
pub(crate) fn random<const N: usize>() -> io::Result<[u8; N]> {
    use std::io::Read;
    let mut bytes = [0; N];
    std::fs::File::open("/dev/urandom")?.read_exact(&mut bytes)?;
    Ok(bytes)
}

#[cfg(target_os = "linux")]
fn zone_ms(name: Option<&str>, at: Civil) -> Option<i64> {
    let zone = match name {
        Some(name) => {
            static MAPPING: OnceLock<serde_json::Value> = OnceLock::new();
            let mapping = MAPPING.get_or_init(|| {
                serde_json::from_str(include_str!("../../../../shared/config/windows-zones.json"))
                    .unwrap()
            });
            let iana = mapping["zones"][name].as_str().unwrap_or(name);
            jiff::tz::TimeZone::get(iana).ok()?
        }
        None => jiff::tz::TimeZone::try_system().ok()?,
    };
    let local = jiff::civil::DateTime::new(
        at.year.try_into().ok()?,
        at.month.try_into().ok()?,
        at.day.try_into().ok()?,
        at.hour.try_into().ok()?,
        at.minute.try_into().ok()?,
        at.second.try_into().ok()?,
        0,
    )
    .ok()?;
    zone.to_ambiguous_zoned_datetime(local)
        .compatible()
        .ok()
        .map(|z| z.timestamp().as_millisecond())
}

#[cfg(test)]
mod tests {
    use super::*;

    // spec: calendar R9. A delayed credential lookup cannot reconnect after a newer choice.
    #[cfg(target_os = "linux")]
    #[test]
    fn startup_calendar_credentials_never_replace_a_newer_choice() {
        let mut state = Inner::default();
        assert!(restore_connection(&mut state, 0, true, true));
        assert!(state.connected && state.link && state.woken);
        state.epoch = 1;
        state.connected = false;
        assert!(!restore_connection(&mut state, 0, true, false));
        assert!(!state.connected);
        state.epoch = 0;
        state.signing_in = Some(Arc::new(AtomicBool::new(false)));
        assert!(!restore_connection(&mut state, 0, true, false));
    }

    fn event(id: &str) -> Event {
        Event {
            id: id.into(),
            title: "Sync".into(),
            start_ms: 0,
            end_ms: 1,
            conference: false,
            attendees: Vec::new(),
            agenda: String::new(),
            links: Vec::new(),
        }
    }

    fn connected() -> Inner {
        Inner {
            epoch: 3,
            connected: true,
            events: vec![event("old")],
            access: Some(("ya29.old".into(), Instant::now() + Duration::from_secs(60))),
            ..Inner::default()
        }
    }

    // spec: calendar R9 R14
    #[test]
    fn the_shipped_config_reads() {
        let config = config();
        assert!(config.refresh_minutes > 0 && config.max_events > 0 && config.window_hours > 0);
        assert!(config.overrun_minutes > 0);
        assert!(config.google.events_url.starts_with("https://"));
        assert!(limits().sign_in > limits().connection);
        let link = &config.link;
        assert!(
            link.request_timeout_seconds > 0
                && link.max_response_bytes > 0
                && link.max_repeat_steps > 0
        );
        assert!(
            link.max_value_chars >= config.max_agenda_chars,
            "a whole agenda fits in a value"
        );
        // R16: the page's days, and as many meetings as Google gives on a page, more than Home reads.
        assert!(config.past_days > 0 && config.ahead_days > 0);
        assert!(config.page_max_events > config.max_events && config.page_max_events <= 2500);
        assert!(config.page_max_pages > 0);
    }

    // spec: calendar R16; ask R5
    #[test]
    fn a_brief_takes_a_meeting_as_the_list_it_was_asked_from_shows_it_until_it_ends() {
        let at = |id: &str, start_ms, end_ms| Event {
            start_ms,
            end_ms,
            ..event(id)
        };
        let moved = Event {
            title: "Moved".into(),
            ..at("both", 100, 300)
        };
        let mut inner = Inner {
            events: vec![at("home", 100, 200), at("both", 100, 300)],
            page: Some((
                7,
                vec![at("tomorrow", 5_000, 6_000), at("past", 10, 50), moved],
            )),
            ..connected()
        };
        assert_eq!(
            briefed(&inner, "home", None, 150).ok().map(|e| e.id),
            Some("home".into())
        );
        assert!(
            briefed(&inner, "home", Some(7), 150).is_err(),
            "not the page's"
        );
        assert_eq!(
            briefed(&inner, "tomorrow", Some(7), 150).ok().map(|e| e.id),
            Some("tomorrow".into()),
            "the page's meeting past the day Home reads"
        );
        assert!(
            briefed(&inner, "tomorrow", None, 150).is_err(),
            "not Home's"
        );
        // A meeting both read is briefed as the list asked shows it.
        assert_eq!(
            briefed(&inner, "both", Some(7), 150).ok().map(|e| e.title),
            Some("Moved".into())
        );
        assert_eq!(
            briefed(&inner, "both", None, 150).ok().map(|e| e.title),
            Some(event("both").title)
        );
        assert!(briefed(&inner, "past", Some(7), 150).is_err(), "ended");
        assert!(
            briefed(&inner, "home", None, 200).is_err(),
            "ended at its end"
        );
        assert!(briefed(&inner, "nowhere", None, 150).is_err());
        // A page that shows another read than the one the brief was asked under: what goes changed.
        assert_eq!(
            briefed(&inner, "tomorrow", Some(6), 150).err(),
            Some(NoMeeting::Changed)
        );
        inner.page = None;
        assert_eq!(
            briefed(&inner, "tomorrow", Some(7), 150).err(),
            Some(NoMeeting::Gone),
            "the page left"
        );
        inner.connected = false;
        assert!(briefed(&inner, "home", None, 150).is_err());
    }

    // spec: calendar R16
    #[test]
    fn a_page_read_keeps_its_meetings_only_while_the_page_it_was_made_under_shows() {
        let mut inner = connected();
        assert!(
            page_read(&mut inner, 0, vec![event("a")]).is_none(),
            "no page shows"
        );
        let first = open_page(&mut inner);
        close_page(&mut inner, first);
        // A read under way when its page was left keeps nothing.
        assert!(page_read(&mut inner, first, vec![event("a")]).is_none());
        assert!(inner.page.is_none());
        let second = open_page(&mut inner);
        assert_ne!(first, second);
        assert!(
            page_read(&mut inner, first, vec![event("a")]).is_none(),
            "an earlier page's"
        );
        // Each read kept is numbered after the one before, which the page shows a brief under.
        let kept = page_read(&mut inner, second, vec![event("b")]).unwrap();
        let next = page_read(&mut inner, second, vec![event("b"), event("c")]).unwrap();
        assert!(next > kept);
        assert_eq!(inner.page.as_ref().map(|(read, _)| *read), Some(next));
        // The earlier page's close leaves the one that shows.
        close_page(&mut inner, first);
        assert_eq!(inner.page.as_ref().map(|(_, events)| events.len()), Some(2));
        close_page(&mut inner, second);
        assert!(inner.page.is_none() && inner.page_lease == 0);
        // The window gone, as when it is closed, the page that showed in it goes too, and its read under way keeps
        // nothing.
        let third = open_page(&mut inner);
        assert!(page_read(&mut inner, third, vec![event("d")]).is_some());
        window_gone(&mut inner);
        assert!(inner.page.is_none() && inner.page_lease == 0);
        assert!(page_read(&mut inner, third, vec![event("d")]).is_none());
    }

    // spec: calendar R16 R9 R13
    #[test]
    fn a_failed_page_read_disconnects_only_as_the_threads_would_and_leaves_settings_line() {
        let mut inner = connected();
        assert!(!page_failed(
            &mut inner,
            3,
            Failure::Flow(FlowError::Status(500))
        ));
        assert!(inner.connected && inner.error.is_none() && inner.access.is_some());
        assert!(!page_failed(
            &mut inner,
            3,
            Failure::Flow(FlowError::Unauthorized)
        ));
        assert!(
            inner.connected && inner.access.is_none(),
            "a refused token goes"
        );
        inner.page = Some((1, vec![event("p")]));
        assert!(page_failed(
            &mut inner,
            3,
            Failure::Flow(FlowError::Token(TokenError::Revoked))
        ));
        assert!(!inner.connected && inner.page.is_none() && inner.events.is_empty());
        let mut inner = Inner {
            link: true,
            ..connected()
        };
        assert!(!page_failed(&mut inner, 3, Failure::LinkGone));
        assert!(!inner.connected && !inner.link);
    }

    // spec: calendar R2 R8 R15
    #[test]
    fn a_read_reaches_back_overrun_minutes_so_a_meeting_that_overruns_stays_read() {
        let now = 1_795_694_400_000;
        assert_eq!(
            read_window(now),
            (
                now - config().overrun_minutes * 60_000,
                now + config().window_hours * 3_600_000
            )
        );
    }

    // spec: calendar R9
    #[test]
    fn a_read_that_began_before_a_connect_or_a_disconnect_is_dropped() {
        let mut inner = connected();
        let fetched = || {
            Ok(Fetched {
                events: vec![event("new")],
                token: None,
            })
        };
        assert!(!take(&mut inner, 2, fetched()));
        assert_eq!(inner.events[0].id, "old");
        inner.connected = false;
        assert!(!take(&mut inner, 3, fetched()));
        assert_eq!(inner.events[0].id, "old");
    }

    // spec: calendar R9
    #[test]
    fn a_read_keeps_its_events_and_the_access_token_it_got() {
        let mut inner = connected();
        inner.error = Some("before".into());
        let fetched = Fetched {
            events: vec![event("new")],
            token: Some(Token {
                access: "ya29.new".into(),
                expires_in: 3599,
                refresh: None,
            }),
        };
        assert!(!take(&mut inner, 3, Ok(fetched)));
        assert_eq!(inner.events[0].id, "new");
        assert_eq!(inner.error, None);
        assert_eq!(inner.access.as_ref().unwrap().0, "ya29.new");
    }

    // spec: calendar R9
    #[test]
    fn only_a_revoked_refresh_token_disconnects_the_calendar() {
        for failure in [
            Failure::Flow(FlowError::Network),
            Failure::Flow(FlowError::Token(TokenError::Refused)),
            Failure::Key("no store".into()),
        ] {
            let mut inner = connected();
            assert!(!take(&mut inner, 3, Err(failure)));
            assert!(inner.connected);
            assert_eq!(inner.events[0].id, "old", "the last events stay");
            assert!(inner.error.is_some());
            assert!(inner.access.is_some());
        }
        let mut inner = connected();
        assert!(!take(
            &mut inner,
            3,
            Err(Failure::Flow(FlowError::Unauthorized))
        ));
        assert!(inner.connected && inner.access.is_none());

        let mut inner = connected();
        let revoked = Failure::Flow(FlowError::Token(TokenError::Revoked));
        assert!(take(&mut inner, 3, Err(revoked)));
        assert!(!inner.connected);
        assert!(inner.events.is_empty() && inner.access.is_none());
        assert_eq!(inner.epoch, 4);
        assert_eq!(inner.error, Some(s::calendar_error_revoked()));
    }

    // spec: calendar R7
    #[test]
    fn a_token_that_comes_after_a_cancel_is_not_kept() {
        let token = || Token {
            access: "ya29.tok".into(),
            expires_in: 3599,
            refresh: Some("1//ref".into()),
        };
        let signing = || Inner {
            signing_in: Some(Arc::new(AtomicBool::new(false))),
            ..Inner::default()
        };
        let mut inner = signing();
        let ended_ = ended(&mut inner, true, Ok(token()));
        assert!(matches!(ended_, Ended::Revoke(t) if t.refresh.as_deref() == Some("1//ref")));
        assert!(inner.signing_in.is_none() && !inner.connected && inner.error.is_none());

        let mut inner = signing();
        assert!(matches!(
            ended(&mut inner, false, Ok(token())),
            Ended::Keep(_)
        ));

        let mut inner = signing();
        let cancelled = ended(&mut inner, true, Err(FlowError::Cancelled));
        assert!(matches!(cancelled, Ended::Failed) && inner.error.is_none());
        let mut inner = signing();
        let denied = ended(&mut inner, false, Err(FlowError::Denied));
        assert!(matches!(denied, Ended::Failed));
        assert_eq!(inner.error, Some(s::calendar_error_denied()));
        assert!(inner.signing_in.is_none());
    }

    // spec: calendar R9
    #[test]
    fn no_sign_in_starts_while_one_runs_a_calendar_is_connected_or_a_revoke_is_on_its_way() {
        assert_eq!(may_sign_in(&Inner::default()), Ok(()));
        assert_eq!(
            may_sign_in(&connected()),
            Err(s::calendar_error_connected())
        );
        let signing = Inner {
            signing_in: Some(Arc::new(AtomicBool::new(false))),
            ..Inner::default()
        };
        assert_eq!(may_sign_in(&signing), Err(s::calendar_error_running()));
        let revoking = Inner {
            revoking: 1,
            ..Inner::default()
        };
        assert_eq!(
            may_sign_in(&revoking),
            Err(s::calendar_error_disconnecting())
        );
    }

    // spec: calendar R9
    #[test]
    fn a_disconnect_cancels_the_sign_in_under_way_and_drops_the_read_under_way() {
        let cancel = Arc::new(AtomicBool::new(false));
        let mut inner = Inner {
            signing_in: Some(cancel.clone()),
            ..connected()
        };
        forget(&mut inner, Some(true));
        assert!(cancel.load(Ordering::SeqCst));
        assert!(!inner.connected && inner.events.is_empty() && inner.access.is_none());
        assert_eq!(
            (inner.epoch, inner.revoking, inner.error.clone()),
            (4, 1, None)
        );
        // A refresh token that could not be read cannot be revoked, and the page says so.
        let mut unread = connected();
        forget(&mut unread, None);
        assert_eq!(unread.revoking, 0);
        assert_eq!(unread.error, Some(s::calendar_error_revoke()));
        let mut nothing = connected();
        forget(&mut nothing, Some(false));
        assert_eq!((nothing.revoking, nothing.error), (0, None));
        let fetched = Fetched {
            events: vec![event("late")],
            token: None,
        };
        assert!(!take(&mut inner, 3, Ok(fetched)));
        assert!(inner.events.is_empty());
    }

    // spec: calendar R9
    #[test]
    fn a_refresh_token_credential_manager_cannot_keep_is_revoked_not_dropped() {
        let token = || Token {
            access: "ya29.tok".into(),
            expires_in: 3599,
            refresh: Some("1//ref".into()),
        };
        let mut inner = Inner::default();
        let refused = kept(&mut inner, token(), Err(io::Error::other("no store")));
        assert_eq!(refused.as_deref(), Some("1//ref"));
        assert!(!inner.connected && inner.error.is_some());
        assert_eq!(inner.revoking, 1);

        let mut inner = Inner::default();
        assert_eq!(kept(&mut inner, token(), Ok(())), None);
        assert!(inner.connected && inner.woken && inner.revoking == 0);
        assert_eq!(
            (inner.epoch, inner.access.unwrap().0.as_str()),
            (1, "ya29.tok")
        );
    }

    // spec: calendar R9
    #[test]
    fn a_revoke_that_fails_says_so_while_no_calendar_is_connected() {
        let mut inner = Inner {
            revoking: 2,
            ..Inner::default()
        };
        revoke_ended(&mut inner, true);
        assert_eq!((inner.revoking, inner.error.clone()), (1, None));
        revoke_ended(&mut inner, false);
        assert_eq!(inner.revoking, 0);
        assert_eq!(inner.error, Some(s::calendar_error_revoke()));
        let mut inner = Inner {
            revoking: 1,
            ..connected()
        };
        revoke_ended(&mut inner, false);
        assert_eq!((inner.revoking, inner.error), (0, None));
    }

    // spec: calendar R10
    #[test]
    fn a_recording_takes_an_event_only_while_a_calendar_is_connected() {
        let mut inner = Inner {
            connected: true,
            events: vec![event("now")],
            ..Inner::default()
        };
        let id = |e: Option<Event>| e.map(|e| e.id);
        let call = Call::default();
        assert_eq!(
            id(recording_event(&inner, Some("now"), None, 0, &call)),
            Some("now".into())
        );
        assert_eq!(
            id(recording_event(&inner, None, None, 0, &call)),
            Some("now".into())
        );
        inner.connected = false;
        assert_eq!(
            id(recording_event(&inner, Some("now"), None, 0, &call)),
            None
        );
        assert_eq!(id(recording_event(&inner, None, None, 0, &call)), None);
    }

    // spec: calendar R16
    #[test]
    fn a_record_from_the_meetings_page_takes_its_event_only_at_the_start_the_page_shows() {
        let inner = Inner {
            connected: true,
            events: vec![Event {
                start_ms: 1000,
                ..event("e1")
            }],
            ..Inner::default()
        };
        let id = |e: Option<Event>| e.map(|e| e.id);
        let call = Call::default();
        assert_eq!(
            id(recording_event(&inner, Some("e1"), Some(1000), 0, &call)),
            Some("e1".into())
        );
        // Home's list has it at another start than the page showed: the note takes none, as for a meeting gone.
        assert_eq!(
            id(recording_event(&inner, Some("e1"), Some(5000), 0, &call)),
            None
        );
    }

    // spec: calendar R12
    #[test]
    fn each_event_gets_one_heads_up_those_starting_together_named_in_one_and_the_next_one_timed() {
        let at = |id: &str, start_ms: i64| Event {
            title: id.to_uppercase(),
            start_ms,
            end_ms: start_ms + 1_800_000,
            ..event(id)
        };
        let ahead = 120_000;
        let mut inner = Inner {
            connected: true,
            events: vec![at("b", 1_000_000), at("a", 990_000), at("c", 2_000_000)],
            ..Inner::default()
        };
        assert_eq!(
            next_heads_up(&inner.events, 0, ahead, &inner.warned),
            Some(870_000)
        );
        assert_eq!(due_heads_up(&mut inner, 0, ahead), None);
        let offer = due_heads_up(&mut inner, 900_000, ahead);
        assert_eq!(
            offer,
            Some(Offer::Event {
                ids: vec!["a".into(), "b".into()],
                line: s::calendar_heads_up("A, B"),
            })
        );
        assert_eq!(inner.warned, ["a", "b"]);
        assert_eq!(
            due_heads_up(&mut inner, 950_000, ahead),
            None,
            "each event once"
        );
        assert_eq!(
            next_heads_up(&inner.events, 950_000, ahead, &inner.warned),
            Some(1_880_000)
        );
        assert_eq!(
            due_heads_up(&mut inner, 1_900_000, ahead),
            Some(Offer::Event {
                ids: vec!["c".into()],
                line: s::calendar_heads_up("C"),
            }),
            "one alone"
        );
        assert_eq!(
            next_heads_up(&inner.events, 1_900_000, ahead, &inner.warned),
            None
        );
    }

    // spec: calendar R13
    #[test]
    fn no_link_is_saved_while_google_is_connected_or_signing_in() {
        assert_eq!(may_link(&Inner::default()), Ok(()));
        assert_eq!(may_link(&connected()), Err(s::calendar_error_connected()));
        let signing = Inner {
            signing_in: Some(Arc::new(AtomicBool::new(false))),
            ..Inner::default()
        };
        assert_eq!(may_link(&signing), Err(s::calendar_error_running()));
    }

    // spec: calendar R13 R14
    #[test]
    fn a_saved_link_connects_and_is_read_at_once() {
        let mut inner = Inner {
            error: Some("before".into()),
            events: vec![event("old")],
            read: true,
            ..Inner::default()
        };
        inner.kept = Some(Arc::new(Kept {
            validators: Validators::default(),
            body: b"old".to_vec(),
        }));
        linked(&mut inner);
        assert!(inner.connected && inner.link && inner.woken && inner.kept.is_none());
        assert!(inner.events.is_empty() && inner.access.is_none() && inner.error.is_none());
        assert!(
            !inner.read,
            "an empty list says nothing until its first read ends"
        );
        assert_eq!(inner.epoch, 1, "a read that began before is dropped");
    }

    // spec: calendar R14
    #[test]
    fn a_link_read_that_fails_keeps_the_calendar_connected_with_its_words() {
        for e in [
            LinkError::Status(404),
            LinkError::Redirect,
            LinkError::Invalid,
            LinkError::TooComplex,
            LinkError::Timeout,
            LinkError::TooLarge,
            LinkError::Network,
        ] {
            let mut inner = connected();
            assert!(!take(&mut inner, 3, Err(Failure::Link(e))));
            assert!(inner.connected && inner.read);
            assert_eq!(inner.events[0].id, "old", "the last events stay");
            assert_eq!(inner.error, Some(link_words(e)));
            assert!(!link_words(e).is_empty(), "{e:?}");
        }
        assert!(link_words(LinkError::Status(410)).contains("410"));
    }

    // spec: calendar R13
    #[test]
    fn a_link_gone_from_credential_manager_disconnects_with_its_own_words() {
        let mut inner = Inner {
            link: true,
            kept: Some(Arc::new(Kept {
                validators: Validators::default(),
                body: b"old".to_vec(),
            })),
            ..connected()
        };
        assert!(
            !take(&mut inner, 3, Err(Failure::LinkGone)),
            "no refresh token to remove"
        );
        assert!(!inner.connected && !inner.link && inner.kept.is_none() && inner.events.is_empty());
        assert_eq!(inner.epoch, 4);
        assert_eq!(inner.error, Some(s::calendar_error_link_gone()));
        assert_ne!(inner.error, Some(s::calendar_error_revoked()));
    }

    // spec: calendar R14
    #[test]
    fn a_links_answer_is_kept_for_its_next_read_only_while_that_link_is_connected() {
        let kept = || {
            Some(Arc::new(Kept {
                validators: Validators {
                    etag: Some("\"v1\"".into()),
                    modified: None,
                },
                body: b"BEGIN:VCALENDAR".to_vec(),
            }))
        };
        let mut inner = Inner {
            link: true,
            ..connected()
        };
        keep(&mut inner, 2, kept());
        assert!(
            inner.kept.is_none(),
            "a read from before a connect is dropped"
        );
        keep(&mut inner, 3, kept());
        assert!(inner.kept.is_some());
        keep(&mut inner, 3, None);
        assert!(inner.kept.is_some(), "a failed read keeps the last answer");
        forget(&mut inner, Some(false));
        assert!(inner.kept.is_none() && !inner.link);
    }

    // spec: calendar R15
    #[test]
    fn a_zone_the_file_does_not_define_is_windows_own_by_either_name() {
        let at = |month, day, hour| Civil {
            year: 2026,
            month,
            day,
            hour,
            minute: 0,
            second: 0,
        };
        // 2026-07-01T08:00:00Z, and 2026-01-15T15:00:00Z.
        for name in ["Europe/Berlin", "W. Europe Standard Time"] {
            assert_eq!(
                zone_ms(Some(name), at(7, 1, 10)),
                Some(1_782_892_800_000),
                "{name}"
            );
        }
        for name in ["America/New_York", "Eastern Standard Time"] {
            assert_eq!(
                zone_ms(Some(name), at(1, 15, 10)),
                Some(1_768_489_200_000),
                "{name}"
            );
        }
        assert_eq!(zone_ms(Some("Mars/Olympus"), at(1, 15, 10)), None);
        // Across the change to summer time, on 2026-03-29 at 02:00 in Berlin: 00:30Z, then 01:30Z.
        let minute = |hour, minute| Civil {
            year: 2026,
            month: 3,
            day: 29,
            hour,
            minute,
            second: 0,
        };
        assert_eq!(
            zone_ms(Some("Europe/Berlin"), minute(1, 30)),
            Some(1_774_744_200_000)
        );
        // Back from summer time on 2026-10-25 at 03:00: 02:30 comes twice, and the first is taken, 00:30Z.
        let back = Civil {
            month: 10,
            day: 25,
            ..minute(2, 30)
        };
        assert_eq!(
            zone_ms(Some("Europe/Berlin"), back),
            Some(1_792_888_200_000)
        );
        // 02:30 never comes on 2026-03-29: it is read with the offset before the change, 01:30Z, as a zone of the
        // file reads it.
        assert_eq!(
            zone_ms(Some("Europe/Berlin"), minute(2, 30)),
            Some(1_774_747_800_000)
        );
        assert_eq!(
            zone_ms(Some("Europe/Berlin"), minute(3, 30)),
            Some(1_774_744_200_000 + 3_600_000)
        );
        // The computer's zone: a floating time reads back as the local time Windows gives for it.
        let floating = zone_ms(None, at(11, 26, 9)).unwrap();
        assert_eq!(crate::notes::local_stamp_at(floating), "2026-11-26 09:00");
    }

    // spec: calendar R9
    #[test]
    fn a_reading_thread_that_panics_leaves_the_next_connect_free_to_start_one() {
        let state = CalendarState {
            inner: Mutex::new(Inner {
                reading: true,
                ..Inner::default()
            }),
            wake: Condvar::new(),
        };
        {
            let _reading = Reading(&state);
        }
        assert!(
            state.lock().reading,
            "an end without a panic clears it itself, under the lock"
        );
        let ended = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let _reading = Reading(&state);
            panic!("a read that went wrong");
        }));
        assert!(ended.is_err());
        assert!(!state.lock().reading);
    }

    // spec: calendar R7
    #[test]
    fn two_draws_from_the_system_differ() {
        let (a, b) = (random::<48>().unwrap(), random::<48>().unwrap());
        assert_ne!(a, b);
    }

    // spec: calendar R7
    #[test]
    fn every_failure_but_a_cancel_has_words() {
        assert_eq!(words(FlowError::Cancelled), None);
        for e in [
            FlowError::TimedOut,
            FlowError::Denied,
            FlowError::Browser,
            FlowError::Listen,
            FlowError::Token(TokenError::Revoked),
            FlowError::Token(TokenError::Refused),
            FlowError::Token(TokenError::Invalid),
            FlowError::Unrevoked,
            FlowError::Unauthorized,
            FlowError::Status(503),
            FlowError::Invalid,
            FlowError::Timeout,
            FlowError::TooLarge,
            FlowError::Network,
        ] {
            assert!(words(e).is_some_and(|w| !w.is_empty()), "{e:?}");
        }
        assert!(words(FlowError::Status(503)).unwrap().contains("503"));
    }
}
