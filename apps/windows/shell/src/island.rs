// Spec: docs/specs/recording.md
//! The pill (recording R40): a thin capsule resting on the right edge of the primary monitor's work area while
//! `showPill` in `settings.json` is on. The pointer over it, or UI Automation's Expand, opens it into Record and Open
//! Delia; while a recording runs, paused or not, it stays open with a dot, the elapsed time, Pause or Resume, and Stop.
//! It is a topmost, layered tool window that never activates: Direct2D draws each look into a memory bitmap, and
//! `UpdateLayeredWindow` shows it with per-pixel alpha. The window keeps that image, so between changes nothing of the
//! pill runs and it holds no drawing resources. Its buttons are a UI Automation provider's, with Invoke.

use crate::notes::NotesState;
use crate::strings::s;
use crate::tray::{self, Command};
use delia_core::log::log;
use delia_core::markdown::clock;
use delia_core::mascot::{self, ArtSet, Eye, MascotArt, PathCommand, Pose};
use delia_core::note::{CaptureWarning, NoteStatus, SourceKind};
use delia_notes::RecorderStatus;
use delia_store::settings::{PillMode, save_settings};
use serde::Deserialize;
use std::cell::RefCell;
use std::sync::{Mutex, OnceLock};
use std::time::Instant;
use tauri::{AppHandle, Emitter, Manager};
use windows::Win32::Foundation::{
    COLORREF, ERROR_CLASS_ALREADY_EXISTS, HINSTANCE, HWND, LPARAM, LRESULT, POINT, RECT, SIZE,
    WPARAM,
};
use windows::Win32::Graphics::Direct2D::Common::{
    D2D_RECT_F, D2D1_ALPHA_MODE_PREMULTIPLIED, D2D1_BEZIER_SEGMENT, D2D1_COLOR_F,
    D2D1_FIGURE_BEGIN_FILLED, D2D1_FIGURE_BEGIN_HOLLOW, D2D1_FIGURE_END_CLOSED,
    D2D1_FIGURE_END_OPEN, D2D1_GRADIENT_STOP, D2D1_PIXEL_FORMAT,
};
use windows::Win32::Graphics::Direct2D::{
    D2D1_CAP_STYLE_ROUND, D2D1_DASH_STYLE_SOLID, D2D1_DRAW_TEXT_OPTIONS_CLIP,
    D2D1_DRAW_TEXT_OPTIONS_NONE, D2D1_ELLIPSE, D2D1_EXTEND_MODE_CLAMP,
    D2D1_FACTORY_TYPE_SINGLE_THREADED, D2D1_GAMMA_2_2, D2D1_LINE_JOIN_ROUND,
    D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES, D2D1_QUADRATIC_BEZIER_SEGMENT,
    D2D1_RENDER_TARGET_PROPERTIES, D2D1_RENDER_TARGET_TYPE_SOFTWARE, D2D1_ROUNDED_RECT,
    D2D1_STROKE_STYLE_PROPERTIES, D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE, D2D1CreateFactory,
    ID2D1Brush, ID2D1DCRenderTarget, ID2D1Factory, ID2D1PathGeometry, ID2D1SolidColorBrush,
    ID2D1StrokeStyle,
};
use windows::Win32::Graphics::DirectWrite::{
    DWRITE_FACTORY_TYPE_SHARED, DWRITE_FONT_FEATURE, DWRITE_FONT_FEATURE_TAG_TABULAR_FIGURES,
    DWRITE_FONT_STRETCH_NORMAL, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_WEIGHT_NORMAL,
    DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_TEXT_ALIGNMENT_CENTER, DWRITE_TEXT_METRICS,
    DWRITE_TEXT_RANGE, DWRITE_TRIMMING, DWRITE_TRIMMING_GRANULARITY_CHARACTER,
    DWRITE_WORD_WRAPPING_WRAP, DWriteCreateFactory, IDWriteFactory, IDWriteTextLayout,
};
use windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM;
use windows::Win32::Graphics::Gdi::{
    AC_SRC_ALPHA, AC_SRC_OVER, BI_RGB, BITMAPINFO, BITMAPINFOHEADER, BLENDFUNCTION, COLOR_GRAYTEXT,
    COLOR_HIGHLIGHT, COLOR_HIGHLIGHTTEXT, COLOR_WINDOW, COLOR_WINDOWTEXT, CreateCompatibleDC,
    CreateDIBSection, DIB_RGB_COLORS, DeleteDC, DeleteObject, GdiFlush, GetMonitorInfoW,
    GetSysColor, HBITMAP, HDC, HGDIOBJ, MONITOR_DEFAULTTOPRIMARY, MONITORINFO, MonitorFromPoint,
    SYS_COLOR_INDEX, SelectObject,
};
use windows::Win32::System::Com::{COINIT_APARTMENTTHREADED, CoInitializeEx, SAFEARRAY};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::System::Ole::{SafeArrayCreateVector, SafeArrayPutElement};
use windows::Win32::System::Threading::GetCurrentThreadId;
use windows::Win32::System::Variant::{VARIANT, VT_I4};
use windows::Win32::UI::Accessibility::{
    ExpandCollapseState, ExpandCollapseState_Collapsed, ExpandCollapseState_Expanded,
    HCF_HIGHCONTRASTON, HIGHCONTRASTW, IExpandCollapseProvider, IExpandCollapseProvider_Impl,
    IInvokeProvider, IInvokeProvider_Impl, IRawElementProviderFragment,
    IRawElementProviderFragment_Impl, IRawElementProviderFragmentRoot,
    IRawElementProviderFragmentRoot_Impl, IRawElementProviderSimple,
    IRawElementProviderSimple_Impl, NavigateDirection, NavigateDirection_FirstChild,
    NavigateDirection_LastChild, NavigateDirection_NextSibling, NavigateDirection_Parent,
    NavigateDirection_PreviousSibling, NotificationKind_Other,
    NotificationProcessing_ImportantMostRecent, ProviderOptions,
    ProviderOptions_ServerSideProvider, ProviderOptions_UseComThreading,
    StructureChangeType_ChildrenInvalidated, UIA_AutomationIdPropertyId, UIA_ButtonControlTypeId,
    UIA_ControlTypePropertyId, UIA_E_ELEMENTNOTAVAILABLE, UIA_E_ELEMENTNOTENABLED,
    UIA_ExpandCollapseExpandCollapseStatePropertyId, UIA_ExpandCollapsePatternId,
    UIA_FullDescriptionPropertyId, UIA_InvokePatternId, UIA_IsEnabledPropertyId,
    UIA_IsKeyboardFocusablePropertyId, UIA_NamePropertyId, UIA_PATTERN_ID, UIA_PROPERTY_ID,
    UIA_PaneControlTypeId, UiaAppendRuntimeId, UiaClientsAreListening, UiaDisconnectProvider,
    UiaHostProviderFromHwnd, UiaRaiseAutomationPropertyChangedEvent, UiaRaiseNotificationEvent,
    UiaRaiseStructureChangedEvent, UiaRect, UiaReturnRawElementProvider, UiaRootObjectId,
};
use windows::Win32::UI::Accessibility::{HWINEVENTHOOK, SetWinEventHook, UnhookWinEvent};
use windows::Win32::UI::Controls::WM_MOUSELEAVE;
use windows::Win32::UI::HiDpi::{GetDpiForMonitor, MDT_EFFECTIVE_DPI, SystemParametersInfoForDpi};
use windows::Win32::UI::Input::KeyboardAndMouse::{
    ReleaseCapture, SetCapture, TME_LEAVE, TRACKMOUSEEVENT, TrackMouseEvent,
};
use windows::Win32::UI::Shell::{
    ABM_NEW, ABM_REMOVE, ABN_FULLSCREENAPP, APPBARDATA, SHAppBarMessage,
};
use windows::Win32::UI::WindowsAndMessaging::{
    CHILDID_SELF, CreateWindowExW, DefWindowProcW, DestroyWindow, EVENT_OBJECT_REORDER,
    EVENT_OBJECT_SHOW, EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_MOVESIZEEND, GA_ROOT, GW_HWNDPREV,
    GWLP_USERDATA, GetAncestor, GetDesktopWindow, GetWindow, GetWindowLongPtrW, GetWindowRect,
    GetWindowThreadProcessId, HWND_TOPMOST, IDC_ARROW, IsIconic, IsWindowVisible, KillTimer,
    LoadCursorW, MA_NOACTIVATE, NONCLIENTMETRICSW, OBJID_WINDOW, PostMessageW, RegisterClassExW,
    SC_CLOSE, SC_MAXIMIZE, SC_MINIMIZE, SIZE_MINIMIZED, SPI_GETCLIENTAREAANIMATION,
    SPI_GETHIGHCONTRAST, SPI_GETNONCLIENTMETRICS, SW_HIDE, SW_SHOWNOACTIVATE, SWP_HIDEWINDOW,
    SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOOWNERZORDER, SWP_NOSIZE, SWP_NOZORDER,
    SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS, SetTimer, SetWindowDisplayAffinity, SetWindowLongPtrW,
    SetWindowPos, SetWindowTextW, ShowWindow, SystemParametersInfoW, ULW_ALPHA,
    UpdateLayeredWindow, WA_INACTIVE, WDA_EXCLUDEFROMCAPTURE, WINDOWPOS, WINEVENT_OUTOFCONTEXT,
    WINEVENT_SKIPOWNPROCESS, WM_ACTIVATE, WM_APP, WM_CAPTURECHANGED, WM_CLOSE, WM_DESTROY,
    WM_DISPLAYCHANGE, WM_DPICHANGED, WM_GETOBJECT, WM_LBUTTONDBLCLK, WM_LBUTTONDOWN, WM_LBUTTONUP,
    WM_MOUSEACTIVATE, WM_MOUSEMOVE, WM_NCDESTROY, WM_SETFOCUS, WM_SETTINGCHANGE, WM_SIZE,
    WM_SYSCOMMAND, WM_TIMER, WM_WINDOWPOSCHANGING, WNDCLASSEXW, WS_EX_LAYERED, WS_EX_NOACTIVATE,
    WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP,
};
use windows::core::BOOL;
use windows::core::{BSTR, HRESULT, HSTRING, Interface, PCWSTR, implement, w};
use windows_core::IUnknownImpl;
use windows_numerics::Vector2;

/// The pill's sizes in DIPs, its alphas and its close grace: `pill` in `shared/config/presence.json`.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Size {
    rest_length_dip: f32,
    rest_thickness_dip: f32,
    rest_alpha: f32,
    rest_outline_dip: f32,
    rest_outline_alpha: f32,
    open_thickness_dip: f32,
    open_alpha: f32,
    open_outline_dip: f32,
    open_outline_alpha: f32,
    edge_dip: f32,
    zone_dip: f32,
    gap_dip: f32,
    button_dip: f32,
    hover_alpha: f32,
    pressed_alpha: f32,
    icon_dip: f32,
    stroke_dip: f32,
    dot_dip: f32,
    mascot_dip: f32,
    clock_dip: f32,
    stop_dip: f32,
    stop_alpha: f32,
    stop_square_dip: f32,
    stop_corner_dip: f32,
    close_grace_ms: u32,
    /// How long the pill waits before it goes back above the same covering window again, and how many windows it goes
    /// back above within that time at most (R40).
    raise_cooldown_ms: u32,
    raise_limit: u32,
    /// How long the spring between the bar and the open capsule takes.
    open_ms: u32,
    /// The card beside the recording pill: its width, padding, text size, level bar, gaps and the live line's lines.
    card_width_dip: f32,
    card_padding_dip: f32,
    card_text_dip: f32,
    card_level_dip: f32,
    card_row_gap_dip: f32,
    card_live_lines: u32,
}

fn size() -> &'static Size {
    #[derive(Deserialize)]
    struct Presence {
        pill: Size,
    }
    static SIZE: OnceLock<Size> = OnceLock::new();
    SIZE.get_or_init(|| {
        serde_json::from_str::<Presence>(include_str!("../../../../shared/config/presence.json"))
            .expect("shared/config/presence.json holds pill; a test reads it")
            .pill
    })
}

/// The mascot's timings in `shared/config/presence.json`, the Mac's too (docs/brand/motion.md).
#[derive(Clone, Copy, Debug, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
struct Timings {
    wave_fps: u32,
    level_interval_ms: u32,
    blink_min_ms: u32,
    blink_max_ms: u32,
    blink_ms: u32,
    ready_spin_ms: u32,
    ready_check_ms: u32,
    ready_hide_ms: u32,
}

fn timings() -> &'static Timings {
    static TIMINGS: OnceLock<Timings> = OnceLock::new();
    TIMINGS.get_or_init(|| {
        serde_json::from_str(include_str!("../../../../shared/config/presence.json"))
            .expect("shared/config/presence.json holds the mascot's timings; a test reads them")
    })
}

/// Which of the pill's timers run: the spring's frames while it moves, the blink while she shows (open or recording,
/// paused too), and the level while she listens. With Windows' animation effects off, none: she stays still.
fn motion_timers(look: Look, paused: bool, motion: bool, springing: bool) -> (bool, bool, bool) {
    let frames = motion && springing;
    // Never in notes ready, as on the Mac.
    let blink = motion && !springing && look != Look::Rest && look != Look::Ready;
    let level = motion && look == Look::Recording && !paused;
    (frames, blink, level)
}

/// What the spring does before a draw.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum SpringStep {
    /// Nothing moves.
    Still,
    /// The spring under way goes on.
    Keep,
    /// The spring under way has run its time: its look is drawn whole.
    Land,
    /// A spring starts toward the look to draw, from the layout drawn last.
    Start,
}

/// The step from the look drawn whole, the spring under way (its look, and whether it has run its time) and the look
/// to draw. A spring under way toward another look, as when the pointer comes back while the pill closes, starts
/// again from where it is, never jumping.
fn spring_step(drawn: Look, under_way: Option<(Look, bool)>, target: Look) -> SpringStep {
    match under_way {
        Some((to, done)) if to == target => {
            if done {
                SpringStep::Land
            } else {
                SpringStep::Keep
            }
        }
        Some(_) => SpringStep::Start,
        None if drawn == target => SpringStep::Still,
        None => SpringStep::Start,
    }
}

/// The spring's place at `t` of its time, 0 to 1: past the end a little, about 10 %, and back (an ease-out-back).
fn spring(t: f32) -> f32 {
    let (c1, t) = (1.70158_f32, t.clamp(0.0, 1.0) - 1.0);
    1.0 + (c1 + 1.0) * t * t * t + c1 * t * t
}

/// The layout `e` of the way from `from` to `to`, the window and the capsule moving on the screen together: the parts
/// come at the end.
fn springing(from: &Layout, to: &Layout, e: f32) -> Layout {
    let mix = |a: f32, b: f32| a + (b - a) * e;
    let round = |v: f32| v.round() as i32;
    let window = RECT {
        left: round(mix(from.window.left as f32, to.window.left as f32)),
        top: round(mix(from.window.top as f32, to.window.top as f32)),
        right: from.window.right.max(to.window.right),
        bottom: round(mix(from.window.bottom as f32, to.window.bottom as f32)),
    };
    // The capsules on the screen, mixed, then in the mixed window's pixels.
    let on_screen = |layout: &Layout| {
        let (x, y) = (layout.window.left as f32, layout.window.top as f32);
        let c = layout.capsule;
        (c.left + x, c.top + y, c.right + x, c.bottom + y)
    };
    let (a, b) = (on_screen(from), on_screen(to));
    let (x, y) = (window.left as f32, window.top as f32);
    Layout {
        window,
        capsule: D2D_RECT_F {
            left: mix(a.0, b.0) - x,
            top: mix(a.1, b.1) - y,
            right: mix(a.2, b.2) - x,
            bottom: mix(a.3, b.3) - y,
        },
        parts: Vec::new(),
    }
}

/// The wave's level, in twentieths: she is drawn again only when it moves a step.
fn wave_step(level: f32) -> f32 {
    (level.clamp(0.0, 1.0) * 20.0).round() / 20.0
}

/// The next blink's wait, from `blinkMinMs` to `blinkMaxMs`, and the next seed (xorshift64).
fn blink_wait(seed: u64, timings: &Timings) -> (u32, u64) {
    let mut x = seed.max(1);
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    let span = u64::from(timings.blink_max_ms.saturating_sub(timings.blink_min_ms)) + 1;
    (timings.blink_min_ms + (x % span) as u32, x)
}

/// Whether Windows' animation effects are on (`SPI_GETCLIENTAREAANIMATION`); one that cannot be read is on.
fn motion_is_on() -> bool {
    let mut on = BOOL(1);
    // SAFETY: the buffer is a BOOL, as the action reads.
    let read = unsafe {
        SystemParametersInfoW(
            SPI_GETCLIENTAREAANIMATION,
            0,
            Some((&raw mut on).cast()),
            SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0),
        )
    };
    read.is_err() || on.as_bool()
}

/// A recording, paused or not, as the pill shows it: a Resume opening the devices shows as recording, and a Stop taken
/// as saving.
#[derive(Clone, Debug, PartialEq)]
struct Model {
    paused: bool,
    elapsed_ms: u64,
    resuming: bool,
    saving: bool,
}

fn model(status: &RecorderStatus) -> Option<Model> {
    status.recording.as_ref().map(|_| Model {
        paused: status.paused && !status.resuming,
        elapsed_ms: status.elapsed_ms,
        resuming: status.resuming,
        saving: status.saving,
    })
}

/// R36, R40: a button the recording holds, dimmed and doing nothing: Pause while a Resume opens the devices, and Pause
/// or Resume and Stop once a Stop is taken, until the recording ends.
fn held(model: Option<&Model>, command: Command) -> bool {
    model.is_some_and(|model| match command {
        Command::Stop => model.saving,
        Command::Pause | Command::Resume => model.saving || model.resuming,
        _ => false,
    })
}

/// R40: of the buttons drawn `now`, each with whether the recording holds it, those drawn `before` too whose hold
/// changed, with whether each is enabled now: a button that stays keeps its element, so UI Automation is told.
fn enabled_changes(before: &[(Command, bool)], now: &[(Command, bool)]) -> Vec<(Command, bool)> {
    now.iter()
        .filter(|(command, held)| {
            before
                .iter()
                .any(|(was, was_held)| was == command && was_held != held)
        })
        .map(|&(command, held)| (command, !held))
        .collect()
}

/// The command of the recording's first button: Pause while recording, Resume while paused.
fn toggle(paused: bool) -> Command {
    if paused {
        Command::Resume
    } else {
        Command::Pause
    }
}

/// The dot's brand colour token: `recording` while recording, `muted` while paused.
fn dot(paused: bool) -> &'static str {
    if paused { "muted" } else { "recording" }
}

/// The clock's text: the elapsed time, after "Saving" once a Stop is taken, else after "Paused" while paused.
fn label(model: &Model) -> String {
    if model.saving {
        s::record_saving_elapsed(&clock(model.elapsed_ms))
    } else if model.paused {
        s::tray_paused(&clock(model.elapsed_ms))
    } else {
        clock(model.elapsed_ms)
    }
}

/// The window's name, which a screen reader reads: "Recording 1:01" or "Paused 1:01" as the tray menu says it, and
/// the pill's own name at rest.
fn name(model: Option<&Model>) -> String {
    match model {
        None => s::pill_name(),
        Some(model) if model.saving => s::record_saving_elapsed(&clock(model.elapsed_ms)),
        Some(model) if model.paused => s::tray_paused(&clock(model.elapsed_ms)),
        Some(model) => s::tray_recording(&clock(model.elapsed_ms)),
    }
}

/// A button's name for a screen reader, its text in the tray menu.
fn button_name(command: Command) -> String {
    match command {
        Command::Record => s::record_start(),
        Command::Open => s::tray_open(),
        Command::Pause => s::record_pause(),
        Command::Resume => s::record_resume(),
        Command::Stop => s::record_stop(),
        Command::LastNote => s::island_open(),
        Command::Quit => s::tray_quit(),
        Command::RecordMeeting => s::record_start(),
        Command::NotNow => s::detection_dismiss(),
    }
}

/// What the pill looks like: the thin bar, open with Record and Open Delia, or the recording.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Look {
    Rest,
    Open,
    Recording,
    /// Notes ready: her ready turn and Open note, after a run, while nothing records.
    Ready,
    /// A meeting app's offer (detection R4): the card with its line and Record, and Not now in the capsule.
    Prompt,
}

/// A recording always shows; then a meeting's prompt; then notes ready; otherwise the pill is open while the pointer
/// is over it or UI Automation expanded it.
fn look(recording: bool, prompt: bool, open: bool, ready: bool) -> Look {
    match (recording, prompt, ready, open) {
        (true, _, _, _) => Look::Recording,
        (false, true, _, _) => Look::Prompt,
        (false, false, true, _) => Look::Ready,
        (false, false, false, true) => Look::Open,
        (false, false, false, false) => Look::Rest,
    }
}

/// Whether a note's change is the end of its run: it was processing, and now it is ready. A failed run, or a note
/// gone, ends it too, but shows nothing.
fn became_ready(was_processing: bool, now: Option<NoteStatus>) -> bool {
    was_processing && now == Some(NoteStatus::Ready)
}

/// R40: a change another program asks of the pill's place keeps it shown and above every other window, as only Quit
/// and the Settings switch take it away; one that leaves the order alone, as Delia's own draws do, keeps its order.
fn kept_on_top(pos: &mut WINDOWPOS) {
    pos.flags &= !SWP_HIDEWINDOW;
    if !pos.flags.contains(SWP_NOZORDER) {
        pos.hwndInsertAfter = HWND_TOPMOST;
    }
}

/// R40: whether a hooked event can mean a window newly covers the pill, so the pill looks at the windows above it:
/// another window came to the front or the user ended moving or sizing one, a top-level window itself showed
/// (`OBJID_WINDOW`, `CHILDID_SELF`), or the desktop's windows changed order. A menu, a mouse capture, a hide or a
/// control inside a window never makes it look.
fn relevant(event: u32, object: i32, child: i32, top_level: bool, desktop: bool) -> bool {
    match event {
        EVENT_SYSTEM_FOREGROUND | EVENT_SYSTEM_MOVESIZEEND => true,
        EVENT_OBJECT_SHOW => object == OBJID_WINDOW.0 && child == CHILDID_SELF as i32 && top_level,
        EVENT_OBJECT_REORDER => desktop,
        _ => false,
    }
}

/// Whether two window rectangles share any pixel.
fn overlaps(a: &RECT, b: &RECT) -> bool {
    a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom
}

/// R40: a window covering the pill, `covering`, puts it back on top, unless that same window made it do so less than
/// `cooldown` ago, or `limit` windows already did: `recent` holds each window that did and how long ago. So the pill
/// and windows that also keep themselves on top, one or several taking turns, never trade places without end, while
/// a window newly covering it puts it back at once.
fn may_raise(
    covering: Option<isize>,
    recent: &[(isize, std::time::Duration)],
    cooldown: std::time::Duration,
    limit: usize,
) -> bool {
    covering.is_some_and(|window| {
        let live: Vec<isize> = recent
            .iter()
            .filter(|(_, since)| *since < cooldown)
            .map(|(before, _)| *before)
            .collect();
        live.len() < limit && !live.contains(&window)
    })
}

/// R40: the system commands another program can send the pill, which never minimize, maximize or close it.
fn refused(command: u32) -> bool {
    matches!(command & 0xFFF0, SC_MINIMIZE | SC_MAXIMIZE | SC_CLOSE)
}

/// What sits in the open capsule, from its top: the mascot, a dot, the clock or a button.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Part {
    Mascot,
    Dot,
    Clock,
    Button(Command),
    /// The card's own background, beside the capsule.
    Card,
    /// The card's newest live line.
    Line,
    /// A source's row in the card: its name and state, and its level.
    Source(usize),
    /// A warning's text in the card.
    Warning(usize),
}

/// What the card shows: the newest live line, or a meeting's prompt, each source's row (its name and state, its
/// level, whether it records), each warning's text, and its wide button: Open note while recording, Record for a
/// meeting.
#[derive(Clone, Debug, PartialEq)]
struct Card {
    line: Option<String>,
    sources: Vec<(String, f32, bool)>,
    warnings: Vec<String>,
    button: Command,
}

/// The card's rows, measured in pixels: the live line's block (0 with none), each source row and each warning.
#[derive(Clone, Debug, Default, PartialEq)]
struct CardSizes {
    line: f32,
    sources: Vec<f32>,
    warnings: Vec<f32>,
}

/// The layout with the card beside the capsule: the window reaches `cardWidthDip` and a gap further left, and grows
/// to the card's height when it is the taller; the card is centred on the capsule's height, its rows top down, then
/// its wide `button`. A card taller than the work area's `work_height` leaves out its last warnings, then its live
/// line, so the button stays on the screen.
fn with_card(
    base: Layout,
    sizes: &CardSizes,
    button: Command,
    scale: f32,
    size: &Size,
    work_height: i32,
) -> Layout {
    let (width, pad, row_gap) = (
        size.card_width_dip * scale,
        size.card_padding_dip * scale,
        size.card_row_gap_dip * scale,
    );
    let gap = 2.0 * size.gap_dip * scale;
    let zone = size.zone_dip * scale;
    let button_height = size.button_dip * scale;
    let card_height = |rows: &[(Part, f32)]| {
        2.0 * pad + rows.iter().map(|(_, h)| h).sum::<f32>() + row_gap * (rows.len() - 1) as f32
    };
    let mut warnings = sizes.warnings.len();
    let mut line = sizes.line > 0.0;
    let rows = loop {
        let mut rows: Vec<(Part, f32)> = Vec::new();
        if line {
            rows.push((Part::Line, sizes.line));
        }
        rows.extend(
            sizes
                .sources
                .iter()
                .enumerate()
                .map(|(i, &h)| (Part::Source(i), h)),
        );
        rows.extend(
            sizes
                .warnings
                .iter()
                .take(warnings)
                .enumerate()
                .map(|(i, &h)| (Part::Warning(i), h)),
        );
        rows.push((Part::Button(button), button_height));
        if card_height(&rows) + 2.0 * zone <= work_height as f32 || (warnings == 0 && !line) {
            break rows;
        }
        if warnings > 0 {
            warnings -= 1;
        } else {
            line = false;
        }
    };
    let height = card_height(&rows);
    let shift_x = (width + gap).round() as i32;
    let base_height = base.window.bottom - base.window.top;
    let window_height = base_height.max((height + 2.0 * zone).ceil() as i32);
    let shift_y = (window_height - base_height) / 2;
    let window = RECT {
        left: base.window.left - shift_x,
        top: base.window.top - shift_y,
        right: base.window.right,
        bottom: base.window.top - shift_y + window_height,
    };
    let (dx, dy) = (shift_x as f32, shift_y as f32);
    let moved = |r: D2D_RECT_F| D2D_RECT_F {
        left: r.left + dx,
        top: r.top + dy,
        right: r.right + dx,
        bottom: r.bottom + dy,
    };
    let top = (window_height as f32 - height) / 2.0;
    let card = D2D_RECT_F {
        left: zone,
        top,
        right: zone + width,
        bottom: top + height,
    };
    let mut parts = vec![(Part::Card, card)];
    let mut y = top + pad;
    for (part, h) in rows {
        parts.push((
            part,
            D2D_RECT_F {
                left: card.left + pad,
                top: y,
                right: card.right - pad,
                bottom: y + h,
            },
        ));
        y += h + row_gap;
    }
    parts.extend(base.parts.into_iter().map(|(part, at)| (part, moved(at))));
    Layout {
        window,
        capsule: moved(base.capsule),
        parts,
    }
}

/// A block of the card's text, `px` tall, wrapping at `width`, at most `lines` lines with an ellipsis after.
fn card_text(
    text: &str,
    width: f32,
    px: f32,
    lines: u32,
) -> windows::core::Result<IDWriteTextLayout> {
    let font = message_font(96)?;
    let text: Vec<u16> = text.encode_utf16().collect();
    // SAFETY: plain factory and layout calls; the face name is NUL-terminated and outlives the call.
    unsafe {
        let write: IDWriteFactory = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED)?;
        let format = write.CreateTextFormat(
            PCWSTR(font.lfFaceName.as_ptr()),
            None,
            DWRITE_FONT_WEIGHT_NORMAL,
            DWRITE_FONT_STYLE_NORMAL,
            DWRITE_FONT_STRETCH_NORMAL,
            px,
            &HSTRING::from(s::app_language()),
        )?;
        format.SetWordWrapping(DWRITE_WORD_WRAPPING_WRAP)?;
        let sign = write.CreateEllipsisTrimmingSign(&format)?;
        format.SetTrimming(
            &DWRITE_TRIMMING {
                granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER,
                delimiter: 0,
                delimiterCount: 0,
            },
            &sign,
        )?;
        let layout = write.CreateTextLayout(&text, &format, width, f32::MAX)?;
        // One line's height, from the whole block's, which keeps every line the same height in one font.
        let mut metrics = DWRITE_TEXT_METRICS::default();
        layout.GetMetrics(&mut metrics)?;
        let line = metrics.height / metrics.lineCount.max(1) as f32;
        layout.SetMaxHeight(line * lines.max(1) as f32)?;
        Ok(layout)
    }
}

/// The text of one draw: the clock's, and the card's.
struct Texts<'a> {
    clock: Option<&'a IDWriteTextLayout>,
    card: Option<&'a CardTexts>,
}

/// The card's text, made for one draw: the live line or the prompt, each source's name and state, each warning, and
/// its button's label.
struct CardTexts {
    line: Option<IDWriteTextLayout>,
    sources: Vec<IDWriteTextLayout>,
    warnings: Vec<IDWriteTextLayout>,
    button: IDWriteTextLayout,
}

/// The height a text block takes, its lines up to its maximum.
fn text_height(text: &IDWriteTextLayout) -> windows::core::Result<f32> {
    let mut metrics = DWRITE_TEXT_METRICS::default();
    // SAFETY: the metrics are an out value of the size DirectWrite writes.
    unsafe { text.GetMetrics(&mut metrics)? };
    // SAFETY: a plain query.
    Ok(metrics.height.min(unsafe { text.GetMaxHeight() }))
}

/// The card's text and its rows' heights.
fn card_texts(
    card: &Card,
    scale: f32,
    size: &Size,
) -> windows::core::Result<(CardTexts, CardSizes)> {
    let width = (size.card_width_dip - 2.0 * size.card_padding_dip) * scale;
    let px = size.card_text_dip * scale;
    let block = |text: &str, lines| card_text(text, width, px, lines);
    let line = card
        .line
        .as_deref()
        .map(|line| block(line, size.card_live_lines))
        .transpose()?;
    let sources = card
        .sources
        .iter()
        .map(|(name, _, _)| block(name, 1))
        .collect::<windows::core::Result<Vec<_>>>()?;
    let warnings = card
        .warnings
        .iter()
        .map(|warning| block(warning, 2))
        .collect::<windows::core::Result<Vec<_>>>()?;
    let button = card_text(
        &button_name(card.button),
        width - size.button_dip * scale,
        px,
        1,
    )?;
    let level_row = (size.card_row_gap_dip / 2.0 + size.card_level_dip) * scale;
    let sizes = CardSizes {
        line: line.as_ref().map(text_height).transpose()?.unwrap_or(0.0),
        sources: sources
            .iter()
            .map(|text| text_height(text).map(|h| h + level_row))
            .collect::<windows::core::Result<_>>()?,
        warnings: warnings
            .iter()
            .map(text_height)
            .collect::<windows::core::Result<_>>()?,
    };
    Ok((
        CardTexts {
            line,
            sources,
            warnings,
            button,
        },
        sizes,
    ))
}

/// The parts of a look, from the top.
fn parts(look: Look, paused: bool) -> Vec<Part> {
    match look {
        Look::Rest => Vec::new(),
        Look::Open => vec![
            Part::Mascot,
            Part::Button(Command::Record),
            Part::Button(Command::Open),
        ],
        Look::Ready => vec![Part::Mascot, Part::Button(Command::LastNote)],
        Look::Prompt => vec![Part::Mascot, Part::Button(Command::NotNow)],
        Look::Recording => vec![
            Part::Mascot,
            Part::Dot,
            Part::Clock,
            Part::Button(toggle(paused)),
            Part::Button(Command::Stop),
        ],
    }
}

/// The space between the open capsule's side and a button, which the clock keeps too, in pixels at `scale`.
fn inset(scale: f32, size: &Size) -> f32 {
    (size.open_thickness_dip - size.button_dip) / 2.0 * scale
}

/// The capsule's thickness in pixels at `scale`: the bar's at rest, else the open capsule's, made wider when the
/// clock's longest word, `word` pixels wide, would not fit between the insets, so the clock is never clipped.
fn thickness(look: Look, scale: f32, size: &Size, word: f32) -> f32 {
    match look {
        Look::Rest => size.rest_thickness_dip * scale,
        Look::Open | Look::Ready | Look::Prompt => size.open_thickness_dip * scale,
        Look::Recording => (size.open_thickness_dip * scale).max(word + 2.0 * inset(scale, size)),
    }
}

/// Where everything is: the window in virtual-screen pixels, and the capsule and its parts in the window's pixels.
#[derive(Clone, Debug, PartialEq)]
struct Layout {
    window: RECT,
    capsule: D2D_RECT_F,
    parts: Vec<(Part, D2D_RECT_F)>,
}

/// The look's layout on the work area `work` at `dpi`. The capsule and its window end `edgeDip` before the work
/// area's right edge, so a maximized window's scroll bar there keeps its clicks, centred on its height, so a taskbar
/// on the right is left free; the window reaches `zoneDip` beyond the capsule on the other three sides, the zone in
/// which the pointer counts as over the pill. In the open capsule the parts
/// follow one another `gapDip` apart, the first and the last centred in its round ends. The clock is `text_height`
/// pixels tall, its lines as wide as the capsule's insets leave, and its longest word `word` pixels wide.
fn layout(
    look: Look,
    paused: bool,
    work: RECT,
    dpi: u32,
    size: &Size,
    word: f32,
    text_height: f32,
) -> Layout {
    let scale = dpi as f32 / 96.0;
    let thickness = thickness(look, scale, size, word);
    let parts = parts(look, paused);
    let along = |part: Part| match part {
        Part::Mascot => size.mascot_dip * scale,
        Part::Dot => size.dot_dip * scale,
        Part::Clock => text_height,
        Part::Button(Command::Stop) => size.stop_dip * scale,
        Part::Button(_) => size.button_dip * scale,
        // Never in the capsule: `with_card` places the card's parts.
        Part::Card | Part::Line | Part::Source(_) | Part::Warning(_) => 0.0,
    };
    let across = |part: Part| match part {
        Part::Clock => thickness - 2.0 * inset(scale, size),
        other => along(other),
    };
    let gap = size.gap_dip * scale;
    let (lead, length) = match (parts.first(), parts.last()) {
        (Some(&first), Some(&last)) => {
            let lead = (thickness - along(first)) / 2.0;
            let inner: f32 =
                parts.iter().map(|&part| along(part)).sum::<f32>() + gap * (parts.len() - 1) as f32;
            (lead, lead + inner + (thickness - along(last)) / 2.0)
        }
        _ => (0.0, size.rest_length_dip * scale),
    };
    let zone = size.zone_dip * scale;
    let window_right = work.right - (size.edge_dip * scale).ceil() as i32;
    let right = zone + thickness;
    let width = right.ceil() as i32;
    let height = (length + 2.0 * zone).round() as i32;
    let top = work.top + (work.bottom - work.top - height) / 2;
    let capsule_top = (height as f32 - length) / 2.0;
    let capsule = D2D_RECT_F {
        left: right - thickness,
        top: capsule_top,
        right,
        bottom: capsule_top + length,
    };
    let centre = (capsule.left + capsule.right) / 2.0;
    let mut y = capsule.top + lead;
    let parts = parts
        .into_iter()
        .map(|part| {
            let (along, across) = (along(part), across(part));
            let rect = D2D_RECT_F {
                left: centre - across / 2.0,
                top: y,
                right: centre + across / 2.0,
                bottom: y + along,
            };
            y += along + gap;
            (part, rect)
        })
        .collect();
    Layout {
        window: RECT {
            left: window_right - width,
            top,
            right: window_right,
            bottom: top + height,
        },
        capsule,
        parts,
    }
}

/// The button under a point in the window's pixels, if any.
fn hit(layout: &Layout, x: f32, y: f32) -> Option<Command> {
    layout.parts.iter().find_map(|(part, at)| match part {
        Part::Button(command) if x >= at.left && x < at.right && y >= at.top && y < at.bottom => {
            Some(*command)
        }
        _ => None,
    })
}

/// The buttons of a layout, from the top.
fn buttons(layout: &Layout) -> Vec<Command> {
    layout
        .parts
        .iter()
        .filter_map(|(part, _)| match part {
            Part::Button(command) => Some(*command),
            _ => None,
        })
        .collect()
}

/// A brand colour token of dark mode (`shared/brand/tokens/delia-colours.json`), as 0xRRGGBB: the pill is always
/// dark, as the Mac's island is.
fn colour(token: &str) -> u32 {
    token_in("dark", token)
}

/// A token of a group of `shared/brand/tokens/delia-colours.json`, `dark` or `brand`, as 0xRRGGBB.
fn token_in(group: &str, token: &str) -> u32 {
    static TOKENS: OnceLock<serde_json::Value> = OnceLock::new();
    let tokens = TOKENS.get_or_init(|| {
        serde_json::from_str(include_str!(
            "../../../../shared/brand/tokens/delia-colours.json"
        ))
        .expect("the brand colour tokens; a test reads them")
    });
    let hex = tokens["tokens"][group][token]
        .as_str()
        .expect("a brand colour token; a test reads each one the pill uses");
    hex_colour(hex).expect("#RRGGBB")
}

/// `#RRGGBB` as 0xRRGGBB.
fn hex_colour(hex: &str) -> Option<u32> {
    let digits = hex.strip_prefix('#').filter(|d| d.len() == 6)?;
    u32::from_str_radix(digits, 16).ok()
}

/// The mascot's three brand files, bundled at build time and read once, as the Mac's `MascotArt` reads them
/// (docs/brand/identity.md).
fn art() -> &'static ArtSet {
    static ART: OnceLock<ArtSet> = OnceLock::new();
    ART.get_or_init(|| {
        let read =
            |svg: &str| MascotArt::parse(svg).expect("a mascot file; a test reads all three");
        ArtSet {
            base: read(include_str!(
                "../../../../shared/brand/mascot/delia-base.svg"
            )),
            recording: read(include_str!(
                "../../../../shared/brand/mascot/delia-recording.svg"
            )),
            ready: read(include_str!(
                "../../../../shared/brand/mascot/delia-ready.svg"
            )),
        }
    })
}

/// Her pose in a look: still at rest's open capsule, listening while recording, her wave at `level`, paused while
/// paused.
fn pose(look: Look, paused: bool, level: f32, ready: (f64, bool)) -> Pose {
    match look {
        Look::Recording if paused => Pose::Paused,
        Look::Recording => Pose::Listening(f64::from(level)),
        Look::Ready => Pose::Ready {
            turn: ready.0,
            check: ready.1,
        },
        Look::Rest | Look::Open | Look::Prompt => Pose::Idle,
    }
}

/// Her ready turn `ms` after notes ready showed: a turn over `readySpinMs`, and the check from `readyCheckMs`. With
/// the effects off nothing turns and the check shows at once, as under the Mac's Reduce Motion.
fn ready_turn(ms: u128, motion: bool, timings: &Timings) -> (f64, bool) {
    if !motion {
        return (0.0, true);
    }
    let turn = (ms as f64 / f64::from(timings.ready_spin_ms.max(1))).min(1.0);
    (turn, ms >= u128::from(timings.ready_check_ms))
}

/// Whether a Windows contrast theme is on: `HCF_HIGHCONTRASTON` in the flags `SPI_GETHIGHCONTRAST` gives. Flags that
/// cannot be read are no contrast theme.
fn contrast(flags: Option<u32>) -> bool {
    flags.is_some_and(|flags| flags & HCF_HIGHCONTRASTON.0 != 0)
}

fn contrast_is_on() -> bool {
    let mut value = HIGHCONTRASTW {
        cbSize: size_of::<HIGHCONTRASTW>() as u32,
        ..Default::default()
    };
    // SAFETY: the buffer is a HIGHCONTRASTW of the size it says.
    let read = unsafe {
        SystemParametersInfoW(
            SPI_GETHIGHCONTRAST,
            value.cbSize,
            Some((&raw mut value).cast()),
            SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0),
        )
    };
    contrast(read.ok().map(|()| value.dwFlags.0))
}

/// Where a part takes its colour: black, white, a dark-mode brand token, or one of Windows' system colours.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Paint {
    Black,
    White,
    Token(&'static str),
    System(SYS_COLOR_INDEX),
    /// 0xRRGGBB.
    Rgb(u32),
}

/// A paint at an opacity.
#[derive(Clone, Copy, Debug, PartialEq)]
struct Tint {
    paint: Paint,
    alpha: f32,
}

/// The colours of the capsule, its outline, the icons and the clock, a button under the pointer or pressed, the icon
/// on such a button, the Stop button's own disc, the dot and a held button's icon.
#[derive(Clone, Copy, Debug, PartialEq)]
struct Palette {
    fill: Tint,
    outline: Tint,
    ink: Tint,
    hover: Tint,
    pressed: Tint,
    active_ink: Tint,
    stop: Tint,
    dot: Tint,
    held: Tint,
}

/// The pill's colours: black and white at `presence.json`'s alphas with the dark tokens, or in a contrast theme its
/// system colours, opaque: the window colour behind, the window-text colour for the outline, icons and clock, the
/// highlight colour under a button with the highlight-text colour on it, and the dot in the highlight colour while
/// recording or the disabled-text colour while paused.
fn palette(contrast: bool, look: Look, paused: bool, size: &Size) -> Palette {
    let tint = |paint, alpha| Tint { paint, alpha };
    let opaque = |index| tint(Paint::System(index), 1.0);
    if contrast {
        return Palette {
            fill: opaque(COLOR_WINDOW),
            outline: opaque(COLOR_WINDOWTEXT),
            ink: opaque(COLOR_WINDOWTEXT),
            hover: opaque(COLOR_HIGHLIGHT),
            pressed: opaque(COLOR_HIGHLIGHT),
            active_ink: opaque(COLOR_HIGHLIGHTTEXT),
            stop: opaque(COLOR_WINDOW),
            dot: opaque(if paused {
                COLOR_GRAYTEXT
            } else {
                COLOR_HIGHLIGHT
            }),
            held: opaque(COLOR_GRAYTEXT),
        };
    }
    let rest = look == Look::Rest;
    let text = tint(Paint::Token("text"), 1.0);
    Palette {
        fill: tint(
            Paint::Black,
            if rest {
                size.rest_alpha
            } else {
                size.open_alpha
            },
        ),
        outline: tint(
            Paint::White,
            if rest {
                size.rest_outline_alpha
            } else {
                size.open_outline_alpha
            },
        ),
        ink: text,
        hover: tint(Paint::White, size.hover_alpha),
        pressed: tint(Paint::White, size.pressed_alpha),
        active_ink: text,
        stop: tint(Paint::White, size.stop_alpha),
        dot: tint(Paint::Token(dot(paused)), 1.0),
        held: tint(Paint::Token("muted"), 1.0),
    }
}

/// A tint as Direct2D's colour: the system colours as Windows has them now.
fn d2d_colour(tint: Tint) -> D2D1_COLOR_F {
    let rgb = match tint.paint {
        Paint::Black => 0,
        Paint::White => 0xFF_FF_FF,
        Paint::Token(token) => colour(token),
        Paint::Rgb(rgb) => rgb,
        // SAFETY: a plain read of a system colour, GDI's 0x00BBGGRR.
        Paint::System(index) => {
            let bgr = unsafe { GetSysColor(index) };
            ((bgr & 0xFF) << 16) | (bgr & 0xFF00) | ((bgr >> 16) & 0xFF)
        }
    };
    let channel = |shift: u32| ((rgb >> shift) & 0xFF) as f32 / 255.0;
    D2D1_COLOR_F {
        r: channel(16),
        g: channel(8),
        b: channel(0),
        a: tint.alpha,
    }
}

/// What a draw takes: the look, the recording, the button under the pointer and the one pressed, whether a contrast
/// theme is on, and the work area and DPI of the primary monitor.
#[derive(Clone, Debug)]
struct Scene {
    look: Look,
    model: Option<Model>,
    hot: Option<Command>,
    pressed: Option<Command>,
    contrast: bool,
    work: RECT,
    dpi: u32,
    /// Her eyes are closed for a blink.
    blinking: bool,
    /// Her wave's level, while she listens.
    level: f32,
    /// The layout the spring comes from, as it was drawn, and how far it is, past 1 near its end; `None` when it
    /// does not move.
    spring: Option<(Layout, f32)>,
    /// Her ready turn and whether the check shows, in notes ready.
    ready: (f64, bool),
    /// The card, while the recording pill is open under the pointer or expanded.
    card: Option<Card>,
}

/// A drawn look: premultiplied 32-bit pixels, top-down, in a DIB selected into a memory DC. Dropping it releases both.
struct Pixels {
    dc: HDC,
    bitmap: HBITMAP,
    previous: HGDIOBJ,
    /// The DIB's memory, which the rendering test reads.
    #[cfg(test)]
    bits: *const u8,
    width: i32,
    height: i32,
}

impl Drop for Pixels {
    fn drop(&mut self) {
        // SAFETY: the DC and the bitmap were made for this one and nothing else holds them; the bitmap is deselected
        // before both are deleted.
        unsafe {
            SelectObject(self.dc, self.previous);
            let _ = DeleteObject(self.bitmap.into());
            let _ = DeleteDC(self.dc);
        }
    }
}

impl Pixels {
    fn new(width: i32, height: i32) -> windows::core::Result<Pixels> {
        let info = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: width,
                // Negative: top-down rows, as Direct2D and UpdateLayeredWindow take them.
                biHeight: -height,
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB.0,
                ..Default::default()
            },
            ..Default::default()
        };
        let mut bits = std::ptr::null_mut();
        // SAFETY: a memory DC compatible with the screen, and a DIB of the size the header says, selected into it;
        // each is released on the error paths and by Drop.
        unsafe {
            let dc = CreateCompatibleDC(None);
            if dc.is_invalid() {
                return Err(windows::core::Error::from_thread());
            }
            let bitmap = match CreateDIBSection(Some(dc), &info, DIB_RGB_COLORS, &mut bits, None, 0)
            {
                Ok(bitmap) => bitmap,
                Err(e) => {
                    let _ = DeleteDC(dc);
                    return Err(e);
                }
            };
            let previous = SelectObject(dc, bitmap.into());
            Ok(Pixels {
                dc,
                bitmap,
                previous,
                #[cfg(test)]
                bits: bits.cast_const().cast(),
                width,
                height,
            })
        }
    }

    /// The pixels, B, G, R and premultiplied A, row by row from the top.
    #[cfg(test)]
    fn bytes(&self) -> &[u8] {
        // SAFETY: GDI has finished drawing; the DIB holds width x height 32-bit pixels for as long as self lives.
        unsafe {
            let _ = GdiFlush();
            std::slice::from_raw_parts(self.bits, (self.width * self.height * 4) as usize)
        }
    }
}

/// Windows' message font at `dpi`, whose face the clock takes.
fn message_font(dpi: u32) -> windows::core::Result<windows::Win32::Graphics::Gdi::LOGFONTW> {
    let mut metrics = NONCLIENTMETRICSW {
        cbSize: size_of::<NONCLIENTMETRICSW>() as u32,
        ..Default::default()
    };
    // SAFETY: the buffer is a NONCLIENTMETRICSW of the size it says.
    unsafe {
        SystemParametersInfoForDpi(
            SPI_GETNONCLIENTMETRICS.0,
            metrics.cbSize,
            Some((&raw mut metrics).cast()),
            0,
            dpi,
        )?;
    }
    Ok(metrics.lfMessageFont)
}

/// The clock laid out by DirectWrite, centred, semibold, with tabular figures, in the message font's face at
/// `clockDip`, wrapping between words.
fn clock_text(text: &str, scale: f32, size: &Size) -> windows::core::Result<IDWriteTextLayout> {
    let font = message_font(96)?;
    let text: Vec<u16> = text.encode_utf16().collect();
    // SAFETY: plain factory and layout calls; the face name is NUL-terminated and outlives the call.
    unsafe {
        let write: IDWriteFactory = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED)?;
        let format = write.CreateTextFormat(
            PCWSTR(font.lfFaceName.as_ptr()),
            None,
            DWRITE_FONT_WEIGHT_SEMI_BOLD,
            DWRITE_FONT_STYLE_NORMAL,
            DWRITE_FONT_STRETCH_NORMAL,
            size.clock_dip * scale,
            &HSTRING::from(s::app_language()),
        )?;
        format.SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER)?;
        format.SetWordWrapping(DWRITE_WORD_WRAPPING_WRAP)?;
        let layout = write.CreateTextLayout(&text, &format, f32::MAX, f32::MAX)?;
        let typography = write.CreateTypography()?;
        typography.AddFontFeature(DWRITE_FONT_FEATURE {
            nameTag: DWRITE_FONT_FEATURE_TAG_TABULAR_FIGURES,
            parameter: 1,
        })?;
        layout.SetTypography(
            &typography,
            DWRITE_TEXT_RANGE {
                startPosition: 0,
                length: text.len() as u32,
            },
        )?;
        Ok(layout)
    }
}

/// Draws a scene with `factory`: the clock measured first, as its longest word can widen the capsule and its lines
/// lengthen it, then the layout, then the pixels. Every other Direct2D and DirectWrite object is made for this draw
/// and released after it.
fn render(
    scene: &Scene,
    size: &Size,
    factory: &ID2D1Factory,
) -> windows::core::Result<(Layout, Pixels)> {
    let scale = scene.dpi as f32 / 96.0;
    let model = scene
        .model
        .as_ref()
        .filter(|_| scene.look == Look::Recording);
    let text = model
        .map(|model| clock_text(&label(model), scale, size))
        .transpose()?;
    let (mut word, mut text_height) = (0.0, 0.0);
    if let Some(text) = &text {
        // SAFETY: plain layout calls; the metrics are an out value of the size DirectWrite writes.
        unsafe {
            word = text.DetermineMinWidth()?;
            let width = thickness(scene.look, scale, size, word) - 2.0 * inset(scale, size);
            text.SetMaxWidth(width)?;
            let mut metrics = DWRITE_TEXT_METRICS::default();
            text.GetMetrics(&mut metrics)?;
            text_height = metrics.height;
        }
    }
    let paused = model.is_some_and(|model| model.paused);
    let mut layout = layout(
        scene.look,
        paused,
        scene.work,
        scene.dpi,
        size,
        word,
        text_height,
    );
    let card = scene
        .card
        .as_ref()
        .filter(|_| matches!(scene.look, Look::Recording | Look::Prompt) && scene.spring.is_none())
        .map(|card| card_texts(card, scale, size).map(|(texts, sizes)| (texts, sizes, card.button)))
        .transpose()?;
    if let Some((_, sizes, button)) = &card {
        layout = with_card(
            layout,
            sizes,
            *button,
            scale,
            size,
            scene.work.bottom - scene.work.top,
        );
    }
    if let Some((from, e)) = &scene.spring {
        layout = springing(from, &layout, *e);
    }
    let pixels = Pixels::new(
        layout.window.right - layout.window.left,
        layout.window.bottom - layout.window.top,
    )?;
    draw(
        &pixels,
        scene,
        &layout,
        palette(scene.contrast, scene.look, paused, size),
        Texts {
            clock: text.as_ref(),
            card: card.as_ref().map(|(texts, _, _)| texts),
        },
        size,
        factory,
    )?;
    Ok((layout, pixels))
}

/// Draws the layout into the pixels: the zone at alpha 1, which shows nothing but takes the pointer, the capsule and
/// its outline, and the parts.
fn draw(
    pixels: &Pixels,
    scene: &Scene,
    layout: &Layout,
    palette: Palette,
    texts: Texts,
    size: &Size,
    factory: &ID2D1Factory,
) -> windows::core::Result<()> {
    let Texts { clock: text, card } = texts;
    let scale = scene.dpi as f32 / 96.0;
    // SAFETY: plain Direct2D calls on objects made here; every brush, stroke style and geometry is made before
    // BeginDraw, so every BeginDraw reaches its EndDraw.
    unsafe {
        // The software target at 96 DPI: the layout is in pixels already. A hardware target's Direct3D device costs
        // tens of megabytes for a few thousand pixels (docs/platforms/windows.md).
        let target: ID2D1DCRenderTarget =
            factory.CreateDCRenderTarget(&D2D1_RENDER_TARGET_PROPERTIES {
                r#type: D2D1_RENDER_TARGET_TYPE_SOFTWARE,
                pixelFormat: D2D1_PIXEL_FORMAT {
                    format: DXGI_FORMAT_B8G8R8A8_UNORM,
                    alphaMode: D2D1_ALPHA_MODE_PREMULTIPLIED,
                },
                dpiX: 96.0,
                dpiY: 96.0,
                ..Default::default()
            })?;
        // ClearType needs an opaque background; the pill's is see-through.
        target.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
        target.BindDC(
            pixels.dc,
            &RECT {
                left: 0,
                top: 0,
                right: pixels.width,
                bottom: pixels.height,
            },
        )?;
        let round: ID2D1StrokeStyle = factory.CreateStrokeStyle(
            &D2D1_STROKE_STYLE_PROPERTIES {
                startCap: D2D1_CAP_STYLE_ROUND,
                endCap: D2D1_CAP_STYLE_ROUND,
                dashCap: D2D1_CAP_STYLE_ROUND,
                lineJoin: D2D1_LINE_JOIN_ROUND,
                miterLimit: 10.0,
                dashStyle: D2D1_DASH_STYLE_SOLID,
                dashOffset: 0.0,
            },
            None,
        )?;
        let brush = |tint: Tint| -> windows::core::Result<ID2D1SolidColorBrush> {
            target.CreateSolidColorBrush(&d2d_colour(tint), None)
        };
        let fill = brush(palette.fill)?;
        let outline = brush(palette.outline)?;
        let ink = brush(palette.ink)?;
        let active_ink = brush(palette.active_ink)?;
        let hover = brush(palette.hover)?;
        let pressed = brush(palette.pressed)?;
        let stop = brush(palette.stop)?;
        let dot = brush(palette.dot)?;
        let held_ink = brush(palette.held)?;
        let unit = size.icon_dip * scale / 24.0;
        let triangle = layout
            .parts
            .iter()
            .find(|(part, _)| *part == Part::Button(Command::Resume))
            .map(|(_, at)| play(factory, at, unit))
            .transpose()?;
        let paused = scene.model.as_ref().is_some_and(|model| model.paused);
        let mascot = layout
            .parts
            .iter()
            .find(|(part, _)| *part == Part::Mascot)
            .map(|(_, at)| {
                Mascot::new(
                    factory,
                    &target,
                    at,
                    pose(scene.look, paused, scene.level, scene.ready),
                    scene.blinking,
                    scene.contrast,
                    palette.dot,
                )
            })
            .transpose()?;
        let outline_width = if scene.look == Look::Rest {
            size.rest_outline_dip
        } else {
            size.open_outline_dip
        } * scale;
        let capsule = layout.capsule;
        let radius = (capsule.right - capsule.left) / 2.0;
        let stroke = size.stroke_dip * scale;

        target.BeginDraw();
        target.Clear(Some(&D2D1_COLOR_F {
            r: 0.0,
            g: 0.0,
            b: 0.0,
            a: 1.0 / 255.0,
        }));
        target.FillRoundedRectangle(&rounded(capsule, radius), &fill);
        // The outline inside the capsule's edge, as the original's inset shadow.
        let half = outline_width / 2.0;
        target.DrawRoundedRectangle(
            &rounded(
                D2D_RECT_F {
                    left: capsule.left + half,
                    top: capsule.top + half,
                    right: capsule.right - half,
                    bottom: capsule.bottom - half,
                },
                radius - half,
            ),
            &outline,
            outline_width,
            &round,
        );
        for &(part, at) in &layout.parts {
            match part {
                Part::Mascot => {
                    if let Some(mascot) = &mascot {
                        mascot.draw(&target, &round);
                    }
                }
                Part::Dot => {
                    target.FillRoundedRectangle(&rounded(at, (at.right - at.left) / 2.0), &dot)
                }
                Part::Card => {
                    let radius = size.card_padding_dip * scale;
                    target.FillRoundedRectangle(&rounded(at, radius), &fill);
                    let half = outline_width / 2.0;
                    target.DrawRoundedRectangle(
                        &rounded(
                            D2D_RECT_F {
                                left: at.left + half,
                                top: at.top + half,
                                right: at.right - half,
                                bottom: at.bottom - half,
                            },
                            radius - half,
                        ),
                        &outline,
                        outline_width,
                        &round,
                    );
                }
                Part::Line => {
                    if let Some(line) = card.and_then(|card| card.line.as_ref()) {
                        let corner = Vector2 {
                            x: at.left,
                            y: at.top,
                        };
                        target.DrawTextLayout(corner, line, &ink, D2D1_DRAW_TEXT_OPTIONS_CLIP);
                    }
                }
                Part::Warning(i) => {
                    if let Some(warning) = card.and_then(|card| card.warnings.get(i)) {
                        let corner = Vector2 {
                            x: at.left,
                            y: at.top,
                        };
                        target.DrawTextLayout(corner, warning, &ink, D2D1_DRAW_TEXT_OPTIONS_CLIP);
                    }
                }
                Part::Source(i) => {
                    if let (Some(name), Some((_, level, recording))) = (
                        card.and_then(|card| card.sources.get(i)),
                        scene.card.as_ref().and_then(|card| card.sources.get(i)),
                    ) {
                        let corner = Vector2 {
                            x: at.left,
                            y: at.top,
                        };
                        target.DrawTextLayout(corner, name, &ink, D2D1_DRAW_TEXT_OPTIONS_CLIP);
                        // The level, as the window's meter shows it: its fraction of the row's width.
                        let bar = size.card_level_dip * scale;
                        let track = D2D_RECT_F {
                            left: at.left,
                            top: at.bottom - bar,
                            right: at.right,
                            bottom: at.bottom,
                        };
                        target.FillRoundedRectangle(&rounded(track, bar / 2.0), &hover);
                        if *recording && *level > 0.0 {
                            let filled = D2D_RECT_F {
                                right: at.left + (at.right - at.left) * level.min(1.0),
                                ..track
                            };
                            target.FillRoundedRectangle(&rounded(filled, bar / 2.0), &dot);
                        }
                    }
                }
                Part::Clock => {
                    if let Some(text) = text {
                        target.DrawTextLayout(
                            Vector2 {
                                x: at.left,
                                y: at.top,
                            },
                            text,
                            &ink,
                            D2D1_DRAW_TEXT_OPTIONS_NONE,
                        );
                    }
                }
                Part::Button(command) => {
                    // A round button's disc, or the card's wide button's rounded ends.
                    let disc = rounded(at, (at.right - at.left).min(at.bottom - at.top) / 2.0);
                    if command == Command::Stop {
                        target.FillRoundedRectangle(&disc, &stop);
                    }
                    let held = held(scene.model.as_ref(), command);
                    let active = if held {
                        false
                    } else if scene.pressed == Some(command) {
                        target.FillRoundedRectangle(&disc, &pressed);
                        true
                    } else if scene.hot == Some(command) {
                        target.FillRoundedRectangle(&disc, &hover);
                        true
                    } else {
                        false
                    };
                    let ink = if held {
                        &held_ink
                    } else if active {
                        &active_ink
                    } else {
                        &ink
                    };
                    let tall = at.bottom - at.top;
                    let wide = at.right - at.left > 1.5 * tall;
                    let centre = Vector2 {
                        x: if wide {
                            at.left + tall / 2.0
                        } else {
                            (at.left + at.right) / 2.0
                        },
                        y: (at.top + at.bottom) / 2.0,
                    };
                    if wide && let Some(label) = card.map(|card| &card.button) {
                        let height = text_height(label)?;
                        let corner = Vector2 {
                            x: at.left + tall,
                            y: centre.y - height / 2.0,
                        };
                        target.DrawTextLayout(corner, label, ink, D2D1_DRAW_TEXT_OPTIONS_CLIP);
                    }
                    // The icons are drawn on a 24-unit grid, `iconDip` across, centred on the button.
                    let p = |x: f32, y: f32| Vector2 {
                        x: centre.x + (x - 12.0) * unit,
                        y: centre.y + (y - 12.0) * unit,
                    };
                    match command {
                        Command::Record | Command::RecordMeeting => {
                            for r in [8.5, 3.0] {
                                target.DrawEllipse(
                                    &D2D1_ELLIPSE {
                                        point: centre,
                                        radiusX: r * unit,
                                        radiusY: r * unit,
                                    },
                                    ink,
                                    stroke,
                                    &round,
                                );
                            }
                        }
                        Command::Open => {
                            let (a, b) = (p(3.5, 5.0), p(20.5, 19.0));
                            target.DrawRectangle(
                                &D2D_RECT_F {
                                    left: a.x,
                                    top: a.y,
                                    right: b.x,
                                    bottom: b.y,
                                },
                                ink,
                                stroke,
                                &round,
                            );
                            target.DrawLine(p(3.5, 9.0), p(20.5, 9.0), ink, stroke, &round);
                        }
                        Command::Pause => {
                            for x in [9.0, 15.0] {
                                target.DrawLine(p(x, 6.0), p(x, 18.0), ink, stroke, &round);
                            }
                        }
                        Command::Resume => {
                            if let Some(triangle) = &triangle {
                                target.DrawGeometry(triangle, ink, stroke, &round);
                            }
                        }
                        Command::Stop => {
                            let half = size.stop_square_dip * scale / 2.0;
                            target.FillRoundedRectangle(
                                &rounded(
                                    D2D_RECT_F {
                                        left: centre.x - half,
                                        top: centre.y - half,
                                        right: centre.x + half,
                                        bottom: centre.y + half,
                                    },
                                    size.stop_corner_dip * scale,
                                ),
                                ink,
                            );
                        }
                        Command::LastNote => {
                            let (a, b) = (p(5.5, 3.5), p(18.5, 20.5));
                            target.DrawRoundedRectangle(
                                &rounded(
                                    D2D_RECT_F {
                                        left: a.x,
                                        top: a.y,
                                        right: b.x,
                                        bottom: b.y,
                                    },
                                    2.0 * unit,
                                ),
                                ink,
                                stroke,
                                &round,
                            );
                            for y in [8.5, 12.0, 15.5] {
                                target.DrawLine(p(8.5, y), p(15.5, y), ink, stroke, &round);
                            }
                        }
                        Command::NotNow => {
                            target.DrawLine(p(7.0, 7.0), p(17.0, 17.0), ink, stroke, &round);
                            target.DrawLine(p(17.0, 7.0), p(7.0, 17.0), ink, stroke, &round);
                        }
                        Command::Quit => {}
                    }
                }
            }
        }
        target.EndDraw(None, None)
    }
}

/// The mascot for one draw, in the window's pixels: her body, its brush, her eyes and her light, made before
/// `BeginDraw`.
struct Mascot {
    body: ID2D1PathGeometry,
    skin: ID2D1Brush,
    eyes: Vec<Eye>,
    eye: ID2D1SolidColorBrush,
    lights: Vec<(D2D1_ELLIPSE, ID2D1SolidColorBrush)>,
    /// Notes ready's check, its stroke width and brush.
    check: Option<(ID2D1PathGeometry, f32, ID2D1SolidColorBrush)>,
}

impl Mascot {
    /// Her frame fitted in `at`, as the Mac's island draws her (docs/brand/motion.md): the base file's gradient corner
    /// to corner of her body, the brand's `eyes`, and the light in the dot's colour, `recording` or `muted`, at each
    /// circle's own opacity. In a contrast theme her body takes the window-text colour and her eyes the window colour,
    /// so she reads as the theme's text does.
    fn new(
        factory: &ID2D1Factory,
        target: &ID2D1DCRenderTarget,
        at: &D2D_RECT_F,
        pose: Pose,
        blinking: bool,
        contrast: bool,
        dot: Tint,
    ) -> windows::core::Result<Mascot> {
        let frame = mascot::frame(
            art(),
            pose,
            blinking,
            f64::from(at.right - at.left),
            f64::from(at.bottom - at.top),
        );
        let (dx, dy) = (f64::from(at.left), f64::from(at.top));
        let shift = |p: mascot::Point| mascot::Point {
            x: p.x + dx,
            y: p.y + dy,
        };
        let solid = |tint: Tint| -> windows::core::Result<ID2D1SolidColorBrush> {
            // SAFETY: a plain brush of this target.
            unsafe { target.CreateSolidColorBrush(&d2d_colour(tint), None) }
        };
        let opaque = |index| Tint {
            paint: Paint::System(index),
            alpha: 1.0,
        };
        let skin: ID2D1Brush = if contrast {
            solid(opaque(COLOR_WINDOWTEXT))?.cast()?
        } else {
            let stops: Vec<D2D1_GRADIENT_STOP> = frame
                .stops
                .iter()
                .map(|stop| D2D1_GRADIENT_STOP {
                    position: stop.offset as f32,
                    color: d2d_colour(Tint {
                        paint: Paint::Rgb(hex_colour(&stop.color).unwrap_or_default()),
                        alpha: 1.0,
                    }),
                })
                .collect();
            let (start, end) = (shift(frame.gradient.0), shift(frame.gradient.1));
            // SAFETY: plain resource calls of this target; the stops outlive the call.
            unsafe {
                let collection = target.CreateGradientStopCollection(
                    &stops,
                    D2D1_GAMMA_2_2,
                    D2D1_EXTEND_MODE_CLAMP,
                )?;
                target
                    .CreateLinearGradientBrush(
                        &D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES {
                            startPoint: vector(start),
                            endPoint: vector(end),
                        },
                        None,
                        &collection,
                    )?
                    .cast()?
            }
        };
        let eye = if contrast {
            solid(opaque(COLOR_WINDOW))?
        } else {
            solid(Tint {
                paint: Paint::Rgb(token_in("brand", "eyes")),
                alpha: 1.0,
            })?
        };
        let lights = frame
            .lights
            .iter()
            .map(|light| {
                let brush = solid(Tint {
                    paint: dot.paint,
                    alpha: light.opacity as f32,
                })?;
                let radius = light.radius as f32;
                Ok((
                    D2D1_ELLIPSE {
                        point: vector(shift(light.center)),
                        radiusX: radius,
                        radiusY: radius,
                    },
                    brush,
                ))
            })
            .collect::<windows::core::Result<_>>()?;
        let eyes = frame
            .eyes
            .iter()
            .map(|eye| match *eye {
                Eye::Open { center, radius } => Eye::Open {
                    center: shift(center),
                    radius,
                },
                Eye::Closed { from, to, width } => Eye::Closed {
                    from: shift(from),
                    to: shift(to),
                    width,
                },
            })
            .collect();
        // The check in the dark mode's `success`, as the Mac draws it whatever the appearance; the window-text colour
        // in a contrast theme.
        let check = frame
            .check
            .as_ref()
            .map(|(commands, width)| -> windows::core::Result<_> {
                let brush = if contrast {
                    solid(opaque(COLOR_WINDOWTEXT))?
                } else {
                    solid(Tint {
                        paint: Paint::Rgb(colour("success")),
                        alpha: 1.0,
                    })?
                };
                Ok((path(factory, commands, shift)?, *width as f32, brush))
            })
            .transpose()?;
        Ok(Mascot {
            body: path(factory, &frame.body, shift)?,
            skin,
            eyes,
            eye,
            lights,
            check,
        })
    }

    fn draw(&self, target: &ID2D1DCRenderTarget, round: &ID2D1StrokeStyle) {
        // SAFETY: between BeginDraw and EndDraw, with objects of this target and factory.
        unsafe {
            target.FillGeometry(&self.body, &self.skin, None);
            for eye in &self.eyes {
                match *eye {
                    Eye::Open { center, radius } => target.FillEllipse(
                        &D2D1_ELLIPSE {
                            point: vector(center),
                            radiusX: radius as f32,
                            radiusY: radius as f32,
                        },
                        &self.eye,
                    ),
                    Eye::Closed { from, to, width } => {
                        target.DrawLine(vector(from), vector(to), &self.eye, width as f32, round)
                    }
                }
            }
            for (light, brush) in &self.lights {
                target.FillEllipse(light, brush);
            }
            if let Some((check, width, brush)) = &self.check {
                target.DrawGeometry(check, brush, *width, round);
            }
        }
    }
}

fn vector(p: mascot::Point) -> Vector2 {
    Vector2 {
        x: p.x as f32,
        y: p.y as f32,
    }
}

/// A path of the mascot as a Direct2D geometry, each point moved by `shift`.
fn path(
    factory: &ID2D1Factory,
    commands: &[PathCommand],
    shift: impl Fn(mascot::Point) -> mascot::Point,
) -> windows::core::Result<ID2D1PathGeometry> {
    let at = |p| vector(shift(p));
    // SAFETY: plain geometry calls on objects made here; every figure begun is ended, and the sink is closed before
    // the geometry is used.
    unsafe {
        let geometry = factory.CreatePathGeometry()?;
        let sink = geometry.Open()?;
        let mut open = false;
        for command in commands {
            match *command {
                PathCommand::Move(p) => {
                    if open {
                        sink.EndFigure(D2D1_FIGURE_END_OPEN);
                    }
                    sink.BeginFigure(at(p), D2D1_FIGURE_BEGIN_FILLED);
                    open = true;
                }
                PathCommand::Line(p) => sink.AddLine(at(p)),
                PathCommand::Quad { control, to } => {
                    sink.AddQuadraticBezier(&D2D1_QUADRATIC_BEZIER_SEGMENT {
                        point1: at(control),
                        point2: at(to),
                    })
                }
                PathCommand::Cubic {
                    control1,
                    control2,
                    to,
                } => sink.AddBezier(&D2D1_BEZIER_SEGMENT {
                    point1: at(control1),
                    point2: at(control2),
                    point3: at(to),
                }),
                PathCommand::Close => {
                    if open {
                        sink.EndFigure(D2D1_FIGURE_END_CLOSED);
                        open = false;
                    }
                }
            }
        }
        if open {
            sink.EndFigure(D2D1_FIGURE_END_OPEN);
        }
        sink.Close()?;
        Ok(geometry)
    }
}

fn rounded(rect: D2D_RECT_F, radius: f32) -> D2D1_ROUNDED_RECT {
    D2D1_ROUNDED_RECT {
        rect,
        radiusX: radius,
        radiusY: radius,
    }
}

/// Resume's triangle, pointing right, on the icon grid of the button at `at`.
fn play(
    factory: &ID2D1Factory,
    at: &D2D_RECT_F,
    unit: f32,
) -> windows::core::Result<ID2D1PathGeometry> {
    let (cx, cy) = ((at.left + at.right) / 2.0, (at.top + at.bottom) / 2.0);
    let p = |x: f32, y: f32| Vector2 {
        x: cx + (x - 12.0) * unit,
        y: cy + (y - 12.0) * unit,
    };
    // SAFETY: plain geometry calls on objects made here; the sink is closed before the geometry is used.
    unsafe {
        let geometry = factory.CreatePathGeometry()?;
        let sink = geometry.Open()?;
        sink.BeginFigure(p(8.0, 5.5), D2D1_FIGURE_BEGIN_HOLLOW);
        sink.AddLine(p(18.5, 12.0));
        sink.AddLine(p(8.0, 18.5));
        sink.EndFigure(D2D1_FIGURE_END_CLOSED);
        sink.Close()?;
        Ok(geometry)
    }
}

/// The pill's window, as `Island` drives it; dropping it releases the window and everything it holds.
trait Surface {
    fn update(&mut self, model: Option<&Model>);
    /// Notes ready, for the note `id`.
    fn ready(&mut self, id: &str);
    /// An offer to record (detection R4, calendar R12), or a meeting app's taken away.
    fn prompt(&mut self, offer: Option<&Offer>);
    fn closing(&self) -> bool {
        false
    }
}

/// What the pill offers to record: a meeting app on the microphone (detection R4) or a calendar event about to start
/// (calendar R12); or a recording that stopped by itself, which it tells as a prompt (note R25).
#[derive(Clone, Debug, PartialEq)]
pub(crate) enum Offer {
    Meeting(String),
    /// The ids of the events starting soon, by start, and the line that names them.
    Event {
        ids: Vec<String>,
        line: String,
    },
    /// The note and the line that says why its recording stopped.
    Stopped {
        note: String,
        line: String,
    },
}

impl Offer {
    fn line(&self) -> String {
        match self {
            Offer::Meeting(app) => s::detection_prompt(app),
            Offer::Event { line, .. } | Offer::Stopped { line, .. } => line.clone(),
        }
    }

    /// How long the offer shows.
    fn shown_ms(&self) -> u32 {
        match self {
            Offer::Meeting(_) | Offer::Stopped { .. } => crate::detection::prompt_ms(),
            Offer::Event { .. } => crate::calendar::heads_up_ms(),
        }
    }
}

/// The pill on the main thread. Calls mode owns a surface only for a temporary offer.
struct Island<S> {
    surface: Option<S>,
    model: Option<Model>,
    mode: PillMode,
}

impl<S: Surface> Island<S> {
    /// In Calls/Hidden, recording is indicated by the tray, never by a lasting pill.
    fn report(&mut self, model: Option<Model>, open: impl FnOnce(Option<&Model>) -> Option<S>) {
        self.model = model;
        if self.mode != PillMode::Always {
            if self.model.is_some() {
                self.surface = None;
            }
            return;
        }
        match &mut self.surface {
            Some(surface) => surface.update(self.model.as_ref()),
            None => self.surface = open(self.model.as_ref()),
        }
    }

    /// Notes ready stays on the normal pill only; the separate notification is unchanged.
    fn ready(&mut self, id: &str) {
        if self.mode == PillMode::Always
            && self.model.is_none()
            && let Some(surface) = &mut self.surface
        {
            surface.ready(id);
        }
    }

    /// New detector/calendar offers in Calls mode open directly into a temporary prompt.
    /// The detector/calendar own episode deduplication; a visibility change never replays an old offer.
    fn prompt(&mut self, offer: Option<&Offer>, open: impl FnOnce(&Offer) -> Option<S>) {
        if self.mode == PillMode::Always {
            if let Some(surface) = &mut self.surface {
                surface.prompt(offer);
            }
            return;
        }
        if self.mode != PillMode::Calls || self.model.is_some() {
            return;
        }
        if self.surface.as_ref().is_some_and(Surface::closing) {
            self.surface = None;
        }
        match (&mut self.surface, offer) {
            (Some(surface), next) => surface.prompt(next),
            (None, Some(next @ (Offer::Meeting(_) | Offer::Event { .. }))) => {
                self.surface = open(next);
            }
            _ => {}
        }
    }

    /// Switching mode clears the current presentation; it does not change detection or recording.
    fn switch(&mut self, mode: PillMode, open: impl FnOnce(Option<&Model>) -> Option<S>) {
        if self.mode != mode {
            self.surface = None;
        }
        self.mode = mode;
        if mode == PillMode::Always && self.surface.is_none() {
            self.surface = open(self.model.as_ref());
        }
    }
}

/// What the main thread has not taken yet: newest recorder report and presentation choice.
#[derive(Default)]
struct Pending {
    report: Option<Option<Model>>,
    mode: Option<PillMode>,
    ready: Option<String>,
    prompt: Option<Option<Offer>>,
}

static PENDING: Mutex<Pending> = Mutex::new(Pending {
    report: None,
    mode: None,
    ready: None,
    prompt: None,
});

thread_local! {
    static ISLAND: RefCell<Island<Window>> = const {
        RefCell::new(Island { surface: None, model: None, mode: PillMode::Hidden })
    };
}

/// Takes what is pending on the main thread.
fn follow(app: &AppHandle) {
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || {
        ISLAND.with(|island| {
            let Ok(mut island) = island.try_borrow_mut() else {
                return;
            };
            loop {
                let pending = std::mem::take(&mut *PENDING.lock().unwrap());
                if pending.report.is_none()
                    && pending.mode.is_none()
                    && pending.ready.is_none()
                    && pending.prompt.is_none()
                {
                    break;
                }
                if let Some(mode) = pending.mode {
                    island.switch(mode, |model| Window::open(&handle, model, None));
                }
                if let Some(model) = pending.report {
                    island.report(model, |model| Window::open(&handle, model, None));
                }
                if let Some(id) = pending.ready {
                    island.ready(&id);
                }
                if let Some(offer) = pending.prompt {
                    if island.mode != PillMode::Always
                        && matches!(&offer, Some(Offer::Stopped { .. }))
                    {
                        if let Some(offer) = offer {
                            notify(&handle, offer);
                        }
                    } else {
                        island.prompt(offer.as_ref(), |offer| {
                            Window::open(&handle, None, Some(offer))
                        });
                    }
                }
            }
        });
    });
}

/// Notes processing now, by the runner's progress: a later change that finds one ready is notes ready.
static PROCESSING: Mutex<Vec<String>> = Mutex::new(Vec::new());

/// The runner reported progress on a note.
pub(crate) fn note_processing(id: &str) {
    let mut processing = PROCESSING.lock().unwrap();
    if !processing.iter().any(|known| known == id) {
        processing.push(id.to_string());
    }
}

/// A note changed: one whose run ended ready shows notes ready, unless a recording shows (R40).
pub(crate) fn note_changed(app: &AppHandle, id: &str) {
    let mut processing = PROCESSING.lock().unwrap();
    let Some(at) = processing.iter().position(|known| known == id) else {
        return;
    };
    let now = app
        .try_state::<NotesState>()
        .and_then(|notes| notes.notes.note_status(id));
    if now == Some(NoteStatus::Processing) {
        return;
    }
    processing.remove(at);
    drop(processing);
    if became_ready(true, now) {
        PENDING.lock().unwrap().ready = Some(id.to_string());
        follow(app);
    }
}

/// The recorder's newest report, which the card reads when it shows.
static LATEST: Mutex<RecorderStatus> = Mutex::new(RecorderStatus {
    seq: 0,
    recording: None,
    elapsed_ms: 0,
    paused: false,
    paused_once: false,
    others_lines: 0,
    others_quiet: None,
    resuming: false,
    saving: false,
    sources: Vec::new(),
});

/// Whether the recorder's newest report has a recording, paused or not, never waiting for the recorder: the ready
/// notification follows the pill's rule (R44).
pub(crate) fn recording() -> bool {
    LATEST.lock().unwrap().recording.is_some()
}

/// The card's content from a report and the newest live line: each source's name, with its state when it does not
/// record, its level, and each warning in the note's words.
fn card(status: &RecorderStatus, line: Option<String>) -> Card {
    let name = |kind: SourceKind| match kind {
        SourceKind::Microphone => s::record_source_microphone(),
        SourceKind::System => s::record_source_system(),
    };
    let sources = status
        .sources
        .iter()
        .map(|source| {
            let name = name(source.kind);
            // A pause closes the devices on purpose: paused, not unplugged, as the tray and the window say.
            let text = if status.paused {
                s::tray_source(&name, &s::record_paused())
            } else if source.connected {
                name
            } else {
                s::tray_source(&name, &s::record_source_off())
            };
            (text, source.level, source.connected && !status.paused)
        })
        .collect();
    let warnings = status
        .sources
        .iter()
        .flat_map(|source| {
            let name = name(source.kind);
            source.warnings.iter().map(move |warning| match warning {
                CaptureWarning::Interrupted => s::notes_warning_interrupted(&name),
                CaptureWarning::Disconnected => s::notes_warning_disconnected(&name),
                CaptureWarning::Unavailable => s::notes_warning_unavailable(&name),
                CaptureWarning::Overrun => s::notes_warning_overrun(&name),
                CaptureWarning::WriteFailed => s::notes_warning_write_failed(&name),
            })
        })
        .collect();
    Card {
        line,
        sources,
        warnings,
        button: Command::LastNote,
    }
}

/// The card's text for screen readers, one line each: the live line, each source and each warning; the levels are
/// what the eye reads.
fn card_description(card: &Card) -> String {
    card.line
        .iter()
        .cloned()
        .chain(card.sources.iter().map(|(name, _, _)| name.clone()))
        .chain(card.warnings.iter().cloned())
        .collect::<Vec<_>>()
        .join("\n")
}

/// A recorder report (R40): the pill follows it on the main thread.
pub(crate) fn recorder(app: &AppHandle, status: &RecorderStatus) {
    *LATEST.lock().unwrap() = status.clone();
    PENDING.lock().unwrap().report = Some(model(status));
    follow(app);
}

/// Detection R4, calendar R12: an offer to record, or `None` to take a meeting app's away; a calendar event's stays
/// until its time is up or a click.
pub(crate) fn prompt(app: &AppHandle, offer: Option<Offer>) {
    let kept_out = queue(&mut PENDING.lock().unwrap(), offer);
    if let Some(offer) = kept_out {
        notify(app, offer);
    }
    follow(app);
}

/// Note R25: a recording that stopped by itself: its line on the pill, as a prompt shows, unless the pill is off or
/// shows a calendar heads-up, which keeps its place; a notification tells it then.
pub(crate) fn stopped(app: &AppHandle, note: String, line: String) {
    let offer = Offer::Stopped { note, line };
    let state = app.state::<NotesState>();
    let pill = state.settings.lock().unwrap().show_pill;
    // The pill shows a recording first, as the one a continuation started (detection R5): a notification tells it then.
    if pill && state.notes.status().recording.is_none() {
        prompt(app, Some(offer));
    } else {
        notify(app, offer);
    }
}

/// Note R25: a stop the pill does not show is told by a notification instead.
fn notify(app: &AppHandle, offer: Offer) {
    if let Offer::Stopped { note, line } = offer {
        let app = app.clone();
        tauri::async_runtime::spawn_blocking(move || crate::toast::stopped(&app, &note, &line));
    }
}

/// Queues `offer` for the main thread; a meeting app's end and a stop leave a heads-up still queued in place, as they
/// leave a shown one (`keeps`). Gives back the stop it did not queue, or the queued one it displaced, so a notification
/// tells it (note R25).
fn queue(pending: &mut Pending, offer: Option<Offer>) -> Option<Offer> {
    if keeps(
        pending.prompt.as_ref().and_then(Option::as_ref),
        offer.as_ref(),
    ) {
        return offer;
    }
    match pending.prompt.replace(offer) {
        Some(Some(displaced @ Offer::Stopped { .. })) => Some(displaced),
        _ => None,
    }
}

/// The prompt's card: "Meeting detected · Zoom", or a calendar event's line, and Record; a stop's line and Open note.
/// A heads-up naming several events, which the card's one button cannot tell apart, opens Delia on Home, where each
/// has its Record (calendar R11, R12).
fn prompt_card(offer: &Offer) -> Card {
    Card {
        line: Some(offer.line()),
        sources: Vec::new(),
        warnings: Vec::new(),
        button: match offer {
            Offer::Stopped { .. } => Command::LastNote,
            Offer::Event { ids, .. } if ids.len() > 1 => Command::Open,
            Offer::Meeting(_) | Offer::Event { .. } => Command::RecordMeeting,
        },
    }
}

/// Launch takes the saved presentation choice; no earlier offer is replayed.
pub(crate) fn start(app: &AppHandle) {
    let mode = app
        .state::<NotesState>()
        .settings
        .lock()
        .unwrap()
        .pill_mode();
    PENDING.lock().unwrap().mode = Some(mode);
    follow(app);
}

pub(crate) fn quit() {
    ISLAND.with(|island| {
        if let Ok(mut island) = island.try_borrow_mut() {
            island.switch(PillMode::Hidden, |_| None);
        }
    });
}

/// Legacy Settings bridge: off still means hidden, preserving earlier explicit choices.
#[tauri::command(async)]
pub fn pill_get(state: tauri::State<NotesState>) -> bool {
    state.settings.lock().unwrap().show_pill
}

#[tauri::command(async)]
pub fn pill_set(app: AppHandle, on: bool) -> Result<(), String> {
    set_mode(
        &app,
        if on {
            PillMode::Always
        } else {
            PillMode::Hidden
        },
    )
}

#[tauri::command(async)]
pub fn pill_mode_get(state: tauri::State<NotesState>) -> PillMode {
    state.settings.lock().unwrap().pill_mode()
}

#[tauri::command(async)]
pub fn pill_mode_set(app: AppHandle, mode: PillMode) -> Result<(), String> {
    set_mode(&app, mode)
}

/// Save the presentation only, before taking it. A failed save leaves tray and pill unchanged.
pub(crate) fn set_mode(app: &AppHandle, mode: PillMode) -> Result<(), String> {
    let state = app.state::<NotesState>();
    let mut settings = state.settings.lock().unwrap();
    if settings.pill_mode() == mode {
        return Ok(());
    }
    let mut changed = settings.clone();
    changed.set_pill_mode(mode);
    save_settings(&state.data_dir, &changed).map_err(|e| s::settings_error_save(&e.to_string()))?;
    *settings = changed;
    let displaced = {
        let mut pending = PENDING.lock().unwrap();
        pending.mode = Some(mode);
        // An explicit mode change dismisses an already queued offer; no old offer is replayed.
        pending.prompt.take().flatten()
    };
    drop(settings);
    if let Some(displaced) = displaced {
        // A displaced stop notice still uses the existing notification fallback.
        notify(app, displaced);
    }
    follow(app);
    tray::retell(app);
    let _ = app.emit("pill-mode-changed", ());
    Ok(())
}

const CLASS: PCWSTR = w!("DeliaPill");
/// The one-shot timer of the close grace, which exists only from the pointer leaving until it ends or comes back.
const GRACE: usize = 1;
/// The spring's frames, `waveFps` a second while it moves.
const FRAME: usize = 2;
/// One blink: the wait before it, then how long the eyes stay closed.
const BLINK: usize = 3;
/// The level's look, every `levelIntervalMs` while she listens.
const LEVEL: usize = 4;
/// Notes ready's end, `readyHideMs` after it showed.
const READY: usize = 5;
/// The prompt's one-shot timer of `promptSeconds` (detection R4).
// Timer IDs and prompt action credentials share a process-unique generation (never reused).
// Values below 100 are reserved for the other window timers.
fn next_prompt_token() -> Option<usize> {
    use std::sync::atomic::{AtomicUsize, Ordering};
    static NEXT: AtomicUsize = AtomicUsize::new(100);
    NEXT.try_update(Ordering::Relaxed, Ordering::Relaxed, |value| {
        value
            .checked_add(1)
            .filter(|next| *next <= isize::MAX as usize)
    })
    .ok()
}

fn current_prompt_token(prompt: &Option<(Offer, bool)>, generation: usize) -> usize {
    if prompt.is_some() { generation } else { 0 }
}

fn prompt_action_matches(current: usize, drawn: usize, action: usize) -> bool {
    current == drawn && drawn == action
}

fn prompt_timer_matches(current: usize, timer: usize) -> bool {
    timer != 0 && current == timer
}

/// Consume only the exact offer the action was issued for.
fn take_current_offer(
    prompt: &mut Option<(Offer, bool)>,
    generation: usize,
    drawn: usize,
    action: usize,
) -> Option<(Offer, bool)> {
    if !prompt_action_matches(current_prompt_token(prompt, generation), drawn, action) {
        return None;
    }
    prompt.take()
}
/// The message Explorer sends the pill as an appbar, for a full-screen app on its monitor.
const APPBAR: u32 = WM_APP + 1;
/// The pill's own message that runs a button's command, its index in `Command::ALL` in `wParam`.
const RUN: u32 = WM_APP + 2;
/// Posted after a forced minimize, to show the pill again above every window.
const RAISE: u32 = WM_APP + 3;
/// Release a finished transient prompt after its window callback returns.
const REAP: u32 = WM_APP + 4;

/// What the window holds, behind its `GWLP_USERDATA` from `create` until `WM_NCDESTROY`.
struct State {
    app: AppHandle,
    model: Option<Model>,
    /// The pointer is over the pill, or left it less than `closeGraceMs` ago.
    hovered: bool,
    /// UI Automation's Expand opened it; the pointer leaving or Collapse closes it.
    expanded: bool,
    hot: Option<Command>,
    pressed: Option<Command>,
    pressed_token: usize,
    prompt_token: usize,
    layout_token: usize,
    /// `TrackMouseEvent` will send `WM_MOUSELEAVE`.
    tracking: bool,
    /// The close grace's timer runs.
    grace: bool,
    /// Delia destroys the window: its own hide goes through.
    leaving: bool,
    transient: bool,
    contrast: bool,
    work: RECT,
    dpi: u32,
    /// The layout last drawn, which clicks and UI Automation read.
    layout: Option<Layout>,
    name: String,
    /// Registered as an appbar, for `ABN_FULLSCREENAPP`.
    appbar: bool,
    /// Hear another window coming to the front or showing, to stay above it.
    hooks: Vec<HWINEVENTHOOK>,
    /// The UI Automation root, made at the first `WM_GETOBJECT` that asks for it.
    root: Option<IRawElementProviderSimple>,
    /// Kept while the pill is open or recording, where it draws up to once a second: a factory made for each draw
    /// costs milliseconds of the software rasterizer's setup. Released at rest, where the pill draws seldom and the
    /// factory's memory would stay with it (docs/platforms/windows.md).
    factory: Option<ID2D1Factory>,
    /// Windows' animation effects are on.
    motion: bool,
    /// The look last drawn whole, which a spring starts from.
    drawn: Option<Look>,
    /// The spring under way: the layout drawn when it started, its look to come, and when it started.
    spring: Option<(Layout, Look, Instant)>,
    blinking: bool,
    /// A blink's timer runs: its wait or its closed eyes.
    blink_timer: bool,
    level_timer: bool,
    frame_timer: bool,
    level: f32,
    seed: u64,
    /// Notes ready: the note, and when it showed.
    ready: Option<(String, Instant)>,
    /// The frame drawn last had the ready check: her turn's frames stop once it has.
    check_drawn: bool,
    /// The card's newest live line, and the recording it is from, kept while the notes are busy.
    line: Option<(String, String)>,
    /// The card's text for screen readers, the pill's full description while the card shows.
    description: String,
    /// What UI Automation was last told: the pill shows more than its bar, the card while recording.
    shows_more: bool,
    /// The buttons drawn last, each with whether the recording held it (R40), as UI Automation was told.
    held: Vec<(Command, bool)>,
    /// An offer to record, and whether its time is up, so it goes once the pointer leaves.
    prompt: Option<(Offer, bool)>,
}

impl State {
    fn current_token(&self) -> usize {
        current_prompt_token(&self.prompt, self.prompt_token)
    }

    fn open(&self) -> bool {
        self.hovered || self.expanded
    }

    fn look(&self) -> Look {
        look(
            self.model.is_some(),
            self.prompt.is_some(),
            self.open(),
            self.ready.is_some(),
        )
    }

    fn scene(&self) -> Scene {
        let look = self.look();
        let spring = self.spring.as_ref().and_then(|(from, to, started)| {
            let t = started.elapsed().as_secs_f32() * 1000.0 / size().open_ms.max(1) as f32;
            (*to == look && t < 1.0).then(|| (from.clone(), spring(t)))
        });
        Scene {
            look,
            model: self.model.clone(),
            hot: self.hot,
            pressed: self
                .pressed
                .filter(|_| self.pressed_token == self.current_token()),
            contrast: self.contrast,
            work: self.work,
            dpi: self.dpi,
            blinking: self.blinking,
            level: self.level,
            spring,
            ready: self.ready.as_ref().map_or((0.0, false), |(_, shown)| {
                ready_turn(shown.elapsed().as_millis(), self.motion, timings())
            }),
            card: match (look, &self.prompt) {
                (Look::Recording, _) if self.open() => {
                    let status = LATEST.lock().unwrap().clone();
                    Some(card(
                        &status,
                        self.line.as_ref().map(|(_, line)| line.clone()),
                    ))
                }
                (Look::Prompt, Some((offer, _))) => Some(prompt_card(offer)),
                _ => None,
            },
        }
    }

    /// The card's newest live line before a draw, while it shows: a busy read keeps the line it had for the same
    /// recording, so the card neither loses it nor moves Open note under the pointer.
    fn read_line(&mut self) {
        let recording = LATEST.lock().unwrap().recording.clone();
        let (Some(id), true) = (recording, self.model.is_some() && self.open()) else {
            return;
        };
        let read = self
            .app
            .try_state::<NotesState>()
            .and_then(|notes| notes.notes.newest_line(&id));
        match read {
            Some(fresh) => self.line = fresh.map(|line| (id, line)),
            None if self.line.as_ref().is_some_and(|(of, _)| *of != id) => self.line = None,
            None => {}
        }
    }

    /// Moves the spring on before a draw: a new look while motion is on starts one from the layout drawn last, a
    /// spring's own frame too; one that has run its time lands. With the effects off, a blink in progress
    /// and the wave drop before the draw, so the still frame has her eyes open.
    fn step_spring(&mut self) {
        let target = self.look();
        if !self.motion {
            self.blinking = false;
            self.level = 0.0;
        }
        let (Some(drawn), Some(from)) = (self.drawn.filter(|_| self.motion), self.layout.clone())
        else {
            self.drawn = Some(target);
            self.spring = None;
            return;
        };
        let under_way = self.spring.as_ref().map(|(_, to, started)| {
            (
                *to,
                started.elapsed().as_millis() >= u128::from(size().open_ms),
            )
        });
        match spring_step(drawn, under_way, target) {
            SpringStep::Still | SpringStep::Keep => {}
            SpringStep::Land => {
                self.drawn = Some(target);
                self.spring = None;
            }
            SpringStep::Start => self.spring = Some((from, target, Instant::now())),
        }
    }
}

/// The pill's window; dropping it destroys the window, and with its state what it holds.
struct Window {
    hwnd: HWND,
}

impl Drop for Window {
    fn drop(&mut self) {
        if let Some(state) = state_of(self.hwnd)
            && let Ok(mut state) = state.try_borrow_mut()
        {
            state.leaving = true;
        }
        // SAFETY: the window is this one's, made on this thread; WM_DESTROY and WM_NCDESTROY release what it holds.
        unsafe {
            let _ = DestroyWindow(self.hwnd);
        }
    }
}

impl Window {
    /// The pill for the recorder's newest report; `None`, logged, when Windows refuses it.
    fn open(app: &AppHandle, model: Option<&Model>, offer: Option<&Offer>) -> Option<Window> {
        Window::create(app, model, offer)
            .inspect_err(|e| {
                log(
                    "could not show the pill",
                    &[("hresult", &(e.code().0 as u32))],
                )
            })
            .ok()
    }

    fn create(
        app: &AppHandle,
        model: Option<&Model>,
        offer: Option<&Offer>,
    ) -> windows::core::Result<Window> {
        // SAFETY: no module name asks for this program's own module.
        let instance: HINSTANCE = unsafe { GetModuleHandleW(None)? }.into();
        let (work, dpi) = primary_work_area()?;
        // UI Automation calls the provider through COM on this thread's apartment (`ProviderOptions_UseComThreading`),
        // so the main thread is a single-threaded one, as tao and WebView2 make it too. Already so is S_FALSE, kept
        // for the process's life, as tao keeps its own.
        // Temporary call offers can create many windows; keep one COM initialization per owning thread.
        thread_local! {
            static APARTMENT: std::cell::OnceCell<windows::core::HRESULT> = const { std::cell::OnceCell::new() };
        }
        // SAFETY: a plain call on this thread, retained for the thread's lifetime as before.
        let apartment = APARTMENT.with(|value| {
            *value.get_or_init(|| unsafe { CoInitializeEx(None, COINIT_APARTMENTTHREADED) })
        });
        if apartment.is_err() {
            log(
                "the pill's buttons are not reachable by screen readers: no single-threaded apartment",
                &[("hresult", &(apartment.0 as u32))],
            );
        }
        let token = match offer {
            Some(_) => next_prompt_token().ok_or_else(windows::core::Error::empty)?,
            None => 0,
        };
        let hwnd = make_window(instance, &name(model))?;
        // From here on, an error destroys the window.
        let window = Window { hwnd };
        let state = Box::new(RefCell::new(State {
            app: app.clone(),
            model: model.cloned(),
            hovered: false,
            expanded: false,
            hot: None,
            pressed: None,
            pressed_token: 0,
            prompt_token: token,
            layout_token: 0,
            tracking: false,
            grace: false,
            leaving: false,
            transient: offer.is_some(),
            contrast: contrast_is_on(),
            work,
            dpi,
            layout: None,
            name: name(model),
            appbar: false,
            hooks: Vec::new(),
            root: None,
            factory: None,
            motion: motion_is_on(),
            drawn: None,
            spring: None,
            blinking: false,
            blink_timer: false,
            level_timer: false,
            frame_timer: false,
            level: 0.0,
            // Any start will do: it only spreads the blinks.
            ready: None,
            check_drawn: false,
            line: None,
            description: String::new(),
            shows_more: false,
            held: Vec::new(),
            prompt: offer.map(|value| (value.clone(), false)),
            seed: std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map_or(1, |since| since.as_nanos() as u64),
        }));
        // SAFETY: the window is alive; WM_NCDESTROY takes the box back.
        unsafe { SetWindowLongPtrW(hwnd, GWLP_USERDATA, Box::into_raw(state) as isize) };
        // An appbar that reserves no space, only to hear of a full-screen app: no ABM_SETPOS is ever sent.
        let mut bar = appbar(hwnd);
        // SAFETY: the data is an APPBARDATA of its own size, naming this window.
        let registered = unsafe { SHAppBarMessage(ABM_NEW, &mut bar) } != 0;
        if registered {
            if let Some(state) = state_of(hwnd) {
                state.borrow_mut().appbar = true;
            }
        } else {
            log(
                "the pill will not hear of a full-screen app: no appbar",
                &[],
            );
        }
        // Out of context, so they cost nothing until a window comes to the front or shows; this process's own are
        // left out.
        for (event, last) in [
            (EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_MOVESIZEEND),
            (EVENT_OBJECT_SHOW, EVENT_OBJECT_REORDER),
        ] {
            // SAFETY: the callback lives as long as the program; the hook is removed when the window goes.
            let hook = unsafe {
                SetWinEventHook(
                    event,
                    last,
                    None,
                    Some(elsewhere),
                    0,
                    0,
                    WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS,
                )
            };
            if hook.is_invalid() {
                log(
                    "the pill will not come back above another window: no hook",
                    &[("event", &event)],
                );
            } else if let Some(state) = state_of(hwnd) {
                state.borrow_mut().hooks.push(hook);
            }
        }
        PILL.with(|pill| pill.set(Some(hwnd.0 as isize)));
        if let Some(offer) = offer {
            // SAFETY: a timer of this live window, on its owning thread.
            if unsafe { SetTimer(Some(hwnd), token, offer.shown_ms(), None) } == 0 {
                return Err(windows::core::Error::from_thread());
            }
        }
        redraw(hwnd);
        Ok(window)
    }
}

impl Surface for Window {
    fn update(&mut self, model: Option<&Model>) {
        let Some(state) = state_of(self.hwnd) else {
            return;
        };
        match state.try_borrow_mut() {
            Ok(mut state) => {
                // A recording comes first: notes ready from before it is gone, and a meeting's prompt.
                if model.is_some() {
                    state.ready = None;
                    if state.prompt.take().is_some() {
                        // SAFETY: a timer of this live window, on its thread.
                        unsafe {
                            let _ = KillTimer(Some(self.hwnd), state.prompt_token);
                        }
                    }
                }
                state.model = model.cloned();
            }
            Err(_) => return,
        }
        redraw(self.hwnd);
    }

    fn prompt(&mut self, offer: Option<&Offer>) {
        self.show_prompt(offer);
    }

    fn closing(&self) -> bool {
        state_of(self.hwnd)
            .and_then(|cell| cell.try_borrow().ok())
            .is_none_or(|state| state.leaving)
    }

    fn ready(&mut self, id: &str) {
        let Some(state) = state_of(self.hwnd) else {
            return;
        };
        match state.try_borrow_mut() {
            Ok(mut state) => {
                state.ready = Some((id.to_string(), Instant::now()));
                state.check_drawn = false;
            }
            Err(_) => return,
        }
        // SAFETY: a timer of this live window, on its thread; a later notes ready starts it again.
        unsafe { SetTimer(Some(self.hwnd), READY, timings().ready_hide_ms, None) };
        redraw(self.hwnd);
    }
}

impl Window {
    /// Shows `offer`, or takes a meeting app's away; a calendar event's stays until its time is up or a click.
    fn show_prompt(&mut self, offer: Option<&Offer>) {
        let Some(state) = state_of(self.hwnd) else {
            return;
        };
        let shown_ms = match state.try_borrow_mut() {
            Ok(mut state) => {
                // Detection offers each call once, so the same app again is its next call, with its own time.
                if state.transient
                    && !matches!(offer, Some(Offer::Meeting(_)))
                    && state.prompt.as_ref().map(|(shown, _)| shown) == offer
                {
                    return;
                }
                if keeps(state.prompt.as_ref().map(|(shown, _)| shown), offer) {
                    let app = state.app.clone();
                    drop(state);
                    if let Some(offer) = offer {
                        notify(&app, offer.clone());
                    }
                    return;
                }
                let old = state.current_token();
                // Cancel this exact previous timer before installing a new generation.
                if old != 0 {
                    unsafe {
                        let _ = KillTimer(Some(self.hwnd), old);
                    }
                }
                let fresh = offer.and_then(|offer| next_prompt_token().map(|token| (offer, token)));
                if old != 0 || fresh.is_some() {
                    state.pressed = None;
                }
                state.prompt = fresh.map(|(offer, _)| (offer.clone(), false));
                state.prompt_token = fresh.map_or(0, |(_, token)| token);
                fresh.map(|(offer, token)| (token, offer.shown_ms()))
            }
            Err(_) => return,
        };
        // SAFETY: a timer of this live window, on its thread; a later prompt starts it again.
        unsafe {
            if let Some((token, ms)) = shown_ms
                && SetTimer(Some(self.hwnd), token, ms, None) == 0
                && let Ok(mut state) = state.try_borrow_mut()
                && state.current_token() == token
            {
                state.prompt = None;
            }
        }
        redraw(self.hwnd);
    }
}

/// Note R25: the note of the stop the pill shows, taken away with its prompt; none while a recording shows, as its
/// card's Open note is the recording's.
fn take_stopped(recording: bool, prompt: &mut Option<(Offer, bool)>) -> Option<String> {
    if recording {
        return None;
    }
    match prompt.take() {
        Some((Offer::Stopped { note, .. }, _)) => Some(note),
        other => {
            *prompt = other;
            None
        }
    }
}

/// Calendar R12, note R25: a calendar event's heads-up stays in place when a meeting app's prompt goes (`None`), and
/// when a recording's stop is told, which a notification tells instead.
fn keeps(shown: Option<&Offer>, offer: Option<&Offer>) -> bool {
    matches!(shown, Some(Offer::Event { .. }))
        && matches!(offer, None | Some(Offer::Stopped { .. }))
}

/// The prompt's time is up: it goes, or, with the pointer over the pill or UI Automation's Expand, once they leave.
fn prompt_ended(hwnd: HWND, token: usize) {
    let Some(cell) = state_of(hwnd) else {
        return;
    };
    let Ok(mut state) = cell.try_borrow_mut() else {
        return;
    };
    // A stale queued WM_TIMER for the former prompt cannot expire the current one.
    if !prompt_timer_matches(state.current_token(), token) {
        return;
    }
    // SAFETY: the active generation belongs to this live window.
    unsafe {
        let _ = KillTimer(Some(hwnd), token);
    }
    let open = state.open();
    match &mut state.prompt {
        Some((_, due)) if open => *due = true,
        _ => state.prompt = None,
    }
    drop(state);
    redraw(hwnd);
}

/// A prompt whose time is up goes once nothing holds the pill open.
fn drop_due_prompt(state: &mut State) {
    if !state.open() && state.prompt.as_ref().is_some_and(|(_, due)| *due) {
        state.prompt = None;
    }
}

/// Notes ready's time is up: the pill goes back to rest, or stays open under the pointer.
fn ready_ended(hwnd: HWND) {
    // SAFETY: a timer of this live window, on its thread.
    unsafe {
        let _ = KillTimer(Some(hwnd), READY);
    }
    if let Some(cell) = state_of(hwnd)
        && let Ok(mut state) = cell.try_borrow_mut()
    {
        state.ready = None;
    }
    redraw(hwnd);
}

/// The pill's window, hidden until its first draw shows it without activation, with its place and size, and left out
/// of screen capture and sharing (R40).
fn make_window(instance: HINSTANCE, title: &str) -> windows::core::Result<HWND> {
    register(instance)?;
    // SAFETY: the class is registered, and the strings outlive the call.
    let hwnd = unsafe {
        CreateWindowExW(
            WS_EX_LAYERED | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST,
            CLASS,
            &HSTRING::from(title),
            WS_POPUP,
            0,
            0,
            0,
            0,
            None,
            None,
            Some(instance),
            None,
        )?
    };
    // A top-level window of this process, as the call requires. It fails without desktop composition; the pill still
    // shows then, and the log says so.
    // SAFETY: the window was just made on this thread.
    if let Err(e) = unsafe { SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE) } {
        log(
            "the pill could not be left out of screen capture",
            &[("hresult", &(e.code().0 as u32))],
        );
    }
    Ok(hwnd)
}

fn appbar(hwnd: HWND) -> APPBARDATA {
    APPBARDATA {
        cbSize: size_of::<APPBARDATA>() as u32,
        hWnd: hwnd,
        uCallbackMessage: APPBAR,
        ..Default::default()
    }
}

/// Registers the pill's window class, once per process.
fn register(instance: HINSTANCE) -> windows::core::Result<()> {
    let class = WNDCLASSEXW {
        cbSize: size_of::<WNDCLASSEXW>() as u32,
        lpfnWndProc: Some(window_proc),
        hInstance: instance,
        // SAFETY: a system cursor, which needs no module.
        hCursor: unsafe { LoadCursorW(None, IDC_ARROW)? },
        lpszClassName: CLASS,
        ..Default::default()
    };
    // SAFETY: the class describes a procedure of this module and a static name.
    if unsafe { RegisterClassExW(&class) } == 0 {
        let error = windows::core::Error::from_thread();
        if error.code() != HRESULT::from(ERROR_CLASS_ALREADY_EXISTS) {
            return Err(error);
        }
    }
    Ok(())
}

/// The primary monitor's work area, in virtual-screen pixels, and its DPI.
fn primary_work_area() -> windows::core::Result<(RECT, u32)> {
    let mut info = MONITORINFO {
        cbSize: size_of::<MONITORINFO>() as u32,
        ..Default::default()
    };
    let (mut dpi, mut dpi_y) = (0, 0);
    // SAFETY: (0, 0) is always on the primary monitor, and every out pointer is valid.
    unsafe {
        let monitor = MonitorFromPoint(POINT::default(), MONITOR_DEFAULTTOPRIMARY);
        GetMonitorInfoW(monitor, &mut info).ok()?;
        GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &mut dpi, &mut dpi_y)?;
    }
    Ok((info.rcWork, dpi))
}

/// The state `create` gave the window; `None` before it does and after `WM_NCDESTROY`.
fn state_of<'a>(hwnd: HWND) -> Option<&'a RefCell<State>> {
    // SAFETY: the value is 0 or the box `create` leaked, which lives until WM_NCDESTROY on this thread.
    unsafe { (GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *const RefCell<State>).as_ref() }
}

/// Draws the pill as its state says and shows it: its place and size come with the image. Then the window's name,
/// whether it shows, and UI Automation's events follow what changed.
fn redraw(hwnd: HWND) {
    let Some(cell) = state_of(hwnd) else {
        return;
    };
    if let Ok(mut state) = cell.try_borrow_mut() {
        if state.transient && state.prompt.is_none() {
            state.leaving = true;
            drop(state);
            // No rest drawing and no activation. Release this exact window outside its callback.
            // SAFETY: this is the live, owning-thread HWND, and leaving permits the explicit hide.
            unsafe {
                let _ = ShowWindow(hwnd, SW_HIDE);
                let _ = PostMessageW(Some(hwnd), REAP, WPARAM(0), LPARAM(0));
            }
            return;
        }
        state.step_spring();
        state.read_line();
    }
    draw_now(hwnd, cell);
    follow_timers(hwnd);
}

/// Starts and stops the pill's timers as `motion_timers` says, so none runs while nothing moves and she does not show.
fn follow_timers(hwnd: HWND) {
    let Some(cell) = state_of(hwnd) else {
        return;
    };
    let Ok(mut state) = cell.try_borrow_mut() else {
        return;
    };
    let look = state.look();
    // Her ready turn draws frames until a frame with the check is drawn.
    let turning = state.motion && state.ready.is_some() && !state.check_drawn;
    let paused = state.model.as_ref().is_some_and(|model| model.paused);
    let (frames, blink, level) = motion_timers(
        look,
        paused,
        state.motion,
        state.spring.is_some() || turning,
    );
    let t = timings();
    // SAFETY: timers of this live window, on its thread.
    unsafe {
        if frames != state.frame_timer {
            state.frame_timer = frames;
            if frames {
                SetTimer(Some(hwnd), FRAME, 1000 / t.wave_fps.max(1), None);
            } else {
                let _ = KillTimer(Some(hwnd), FRAME);
            }
        }
        if blink && !state.blink_timer {
            let (wait, seed) = blink_wait(state.seed, t);
            state.seed = seed;
            state.blink_timer = true;
            SetTimer(Some(hwnd), BLINK, wait, None);
        } else if !blink && state.blink_timer {
            state.blink_timer = false;
            state.blinking = false;
            let _ = KillTimer(Some(hwnd), BLINK);
        }
        if level != state.level_timer {
            state.level_timer = level;
            if level {
                SetTimer(Some(hwnd), LEVEL, t.level_interval_ms, None);
            } else {
                state.level = 0.0;
                let _ = KillTimer(Some(hwnd), LEVEL);
            }
        }
    }
}

/// A blink's timer: the eyes close for `blinkMs`, then open, and the next wait starts.
fn blink_tick(hwnd: HWND) {
    let Some(cell) = state_of(hwnd) else {
        return;
    };
    {
        let Ok(mut state) = cell.try_borrow_mut() else {
            return;
        };
        // SAFETY: a timer of this live window, on its thread.
        unsafe {
            let _ = KillTimer(Some(hwnd), BLINK);
            // A tick queued before the timer was cancelled, as when the effects went off or the window hid: nothing.
            if !state.blink_timer {
                return;
            }
            if state.blinking {
                state.blinking = false;
                state.blink_timer = false;
            } else {
                state.blinking = true;
                SetTimer(Some(hwnd), BLINK, timings().blink_ms, None);
            }
        }
    }
    redraw(hwnd);
}

/// The level's timer: the louder source's level, drawn when it moved a step.
fn level_tick(hwnd: HWND) {
    let Some(app) = state_of(hwnd)
        .and_then(|cell| cell.try_borrow().ok())
        .map(|state| state.app.clone())
    else {
        return;
    };
    // A busy recorder keeps the wave where it was: the window's thread never waits for it.
    let Some(louder) = app
        .try_state::<NotesState>()
        .and_then(|notes| notes.notes.louder_level())
    else {
        return;
    };
    let step = wave_step(louder);
    let moved = state_of(hwnd)
        .and_then(|cell| cell.try_borrow_mut().ok())
        .is_some_and(|mut state| std::mem::replace(&mut state.level, step) != step);
    if moved {
        redraw(hwnd);
    }
}

/// Draws the pill as its state says and shows it.
fn draw_now(hwnd: HWND, cell: &RefCell<State>) {
    let Ok((scene, kept, token)) = cell
        .try_borrow()
        .map(|state| (state.scene(), state.factory.clone(), state.current_token()))
    else {
        return;
    };
    // SAFETY: a plain factory call.
    let factory = match kept.map_or_else(
        || unsafe { D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None) },
        Ok,
    ) {
        Ok(factory) => factory,
        Err(e) => {
            log(
                "could not draw the pill",
                &[("hresult", &(e.code().0 as u32))],
            );
            return;
        }
    };
    let (layout, pixels) = match render(&scene, size(), &factory) {
        Ok(drawn) => drawn,
        Err(e) => {
            log(
                "could not draw the pill",
                &[("hresult", &(e.code().0 as u32))],
            );
            return;
        }
    };
    let at = layout.window;
    // SAFETY: the window is alive on this thread, and the DC holds a DIB of the size given, drawn and flushed.
    let shown_image = unsafe {
        let _ = GdiFlush();
        UpdateLayeredWindow(
            hwnd,
            None,
            Some(&POINT {
                x: at.left,
                y: at.top,
            }),
            Some(&SIZE {
                cx: at.right - at.left,
                cy: at.bottom - at.top,
            }),
            Some(pixels.dc),
            Some(&POINT::default()),
            COLORREF(0),
            Some(&BLENDFUNCTION {
                BlendOp: AC_SRC_OVER as u8,
                BlendFlags: 0,
                SourceConstantAlpha: 255,
                AlphaFormat: AC_SRC_ALPHA as u8,
            }),
            ULW_ALPHA,
        )
    };
    drop(pixels);
    if let Err(e) = shown_image {
        log(
            "could not show the pill's image",
            &[("hresult", &(e.code().0 as u32))],
        );
    }
    let new_name = match scene.look {
        Look::Ready => s::island_notes_ready(),
        // The prompt's own words, "Meeting detected · Zoom" (detection R8).
        Look::Prompt => scene
            .card
            .as_ref()
            .and_then(|card| card.line.clone())
            .unwrap_or_default(),
        _ => name(scene.model.as_ref()),
    };
    let Ok(mut state) = cell.try_borrow_mut() else {
        return;
    };
    let children =
        state.layout_token != token || state.layout.as_ref().map(buttons) != Some(buttons(&layout));
    // Expanded: more than the bar, and while recording, the card.
    let expanded = match scene.look {
        Look::Rest => false,
        Look::Recording => scene.card.is_some(),
        Look::Open | Look::Ready | Look::Prompt => true,
    };
    let was_expanded = std::mem::replace(&mut state.shows_more, expanded);
    let description = scene
        .card
        .as_ref()
        .map(card_description)
        .unwrap_or_default();
    let old_description = std::mem::replace(&mut state.description, description.clone());
    let old_name = std::mem::replace(&mut state.name, new_name.clone());
    let holds: Vec<(Command, bool)> = buttons(&layout)
        .into_iter()
        .map(|command| (command, held(scene.model.as_ref(), command)))
        .collect();
    let enabled = enabled_changes(&std::mem::replace(&mut state.held, holds.clone()), &holds);
    state.layout = Some(layout);
    state.layout_token = token;
    state.check_drawn = scene.look == Look::Ready && scene.ready.1;
    // Kept while the pill draws often, the recording too, card or not.
    state.factory = (scene.look != Look::Rest).then_some(factory);
    let root = state.root.clone();
    drop(state);
    // SAFETY: the window is alive on this thread; these send it messages, which borrow its state afresh.
    unsafe {
        if old_name != new_name {
            let _ = SetWindowTextW(hwnd, &HSTRING::from(new_name.as_str()));
        }
        // The first draw shows it; Delia never hides it again (R40).
        if !IsWindowVisible(hwnd).as_bool() {
            let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        }
    }
    // Only for a client that listens: while recording the name changes every second.
    if let Some(root) = root
        // SAFETY: a plain query.
        && unsafe { UiaClientsAreListening() }.as_bool()
    {
        // SAFETY: the provider is this window's root; the values outlive the calls.
        unsafe {
            if children {
                let _ = UiaRaiseStructureChangedEvent(
                    &root,
                    StructureChangeType_ChildrenInvalidated,
                    std::ptr::null_mut(),
                    0,
                );
            }
            if old_name != new_name {
                let _ = UiaRaiseAutomationPropertyChangedEvent(
                    &root,
                    UIA_NamePropertyId,
                    &VARIANT::from(old_name.as_str()),
                    &VARIANT::from(new_name.as_str()),
                );
                // A prompt that comes is said aloud, as the pill never takes the focus (detection R8).
                if scene.look == Look::Prompt {
                    let _ = UiaRaiseNotificationEvent(
                        &root,
                        NotificationKind_Other,
                        NotificationProcessing_ImportantMostRecent,
                        &BSTR::from(new_name.as_str()),
                        &BSTR::from("detection.prompt"),
                    );
                }
            }
            if old_description != description {
                let _ = UiaRaiseAutomationPropertyChangedEvent(
                    &root,
                    UIA_FullDescriptionPropertyId,
                    &VARIANT::from(old_description.as_str()),
                    &VARIANT::from(description.as_str()),
                );
            }
            for (command, now) in enabled {
                let element: IRawElementProviderSimple = Button {
                    hwnd: hwnd.0 as isize,
                    command,
                    token,
                }
                .into();
                let _ = UiaRaiseAutomationPropertyChangedEvent(
                    &element,
                    UIA_IsEnabledPropertyId,
                    &VARIANT::from(!now),
                    &VARIANT::from(now),
                );
            }
            if was_expanded != expanded {
                let state = |open: bool| VARIANT::from(expand_state(open).0);
                let _ = UiaRaiseAutomationPropertyChangedEvent(
                    &root,
                    UIA_ExpandCollapseExpandCollapseStatePropertyId,
                    &state(was_expanded),
                    &state(expanded),
                );
            }
        }
    }
}

fn expand_state(open: bool) -> ExpandCollapseState {
    if open {
        ExpandCollapseState_Expanded
    } else {
        ExpandCollapseState_Collapsed
    }
}

/// Places the pill again on the primary monitor and reads the contrast theme again, after a display, scale, work
/// area or theme change, and draws it for that.
fn place_again(hwnd: HWND) {
    let Ok((work, dpi)) = primary_work_area() else {
        return;
    };
    let contrast = contrast_is_on();
    let motion = motion_is_on();
    if let Some(state) = state_of(hwnd)
        && let Ok(mut state) = state.try_borrow_mut()
    {
        state.work = work;
        state.dpi = dpi;
        state.contrast = contrast;
        state.motion = motion;
    }
    redraw(hwnd);
}

/// A point of a mouse message, in the window's pixels.
fn point(lparam: LPARAM) -> (f32, f32) {
    let x = (lparam.0 & 0xFFFF) as u16 as i16;
    let y = ((lparam.0 >> 16) & 0xFFFF) as u16 as i16;
    (f32::from(x), f32::from(y))
}

/// Runs a button's command as the tray menu runs it (R36, R37), once the message or call in progress has returned:
/// it posts the pill `RUN`. Open makes the main window, which runs messages while WebView2 starts, and UI Automation's
/// Invoke must return at once.
fn run(hwnd: HWND, command: Command, token: usize) {
    // SAFETY: a plain post to this thread's own window.
    if let Err(e) = unsafe {
        PostMessageW(
            Some(hwnd),
            RUN,
            WPARAM(index(command)),
            LPARAM(token as isize),
        )
    } {
        log(
            "could not run the pill's command",
            &[("hresult", &(e.code().0 as u32))],
        );
    }
}

/// A command's place in `Command::ALL`, which `RUN` carries.
fn index(command: Command) -> usize {
    Command::ALL
        .iter()
        .position(|c| *c == command)
        .expect("every command is in Command::ALL")
}

/// The pointer moved over the pill: it opens, the leave is watched, a close grace in progress ends, and the button
/// under the pointer shows it.
fn moved(hwnd: HWND, x: f32, y: f32) {
    let Some(cell) = state_of(hwnd) else {
        return;
    };
    let Ok(mut state) = cell.try_borrow_mut() else {
        return;
    };
    let arm = !std::mem::replace(&mut state.tracking, true);
    let grace = std::mem::take(&mut state.grace);
    let hot = state
        .layout
        .as_ref()
        .and_then(|layout| hit(layout, x, y))
        .filter(|&command| !held(state.model.as_ref(), command));
    let changed = !state.hovered || hot != state.hot;
    state.hovered = true;
    state.hot = hot;
    drop(state);
    // SAFETY: the window is alive on this thread; the structure is a TRACKMOUSEEVENT of its own size.
    unsafe {
        if arm {
            let _ = TrackMouseEvent(&mut TRACKMOUSEEVENT {
                cbSize: size_of::<TRACKMOUSEEVENT>() as u32,
                dwFlags: TME_LEAVE,
                hwndTrack: hwnd,
                dwHoverTime: 0,
            });
        }
        if grace {
            let _ = KillTimer(Some(hwnd), GRACE);
        }
    }
    if changed {
        redraw(hwnd);
    }
}

/// The pointer left the pill: no button shows it, and the pill closes once the grace has passed with the pointer
/// still away.
fn left(hwnd: HWND) {
    let Some(cell) = state_of(hwnd) else {
        return;
    };
    let Ok(mut state) = cell.try_borrow_mut() else {
        return;
    };
    state.tracking = false;
    state.grace = true;
    let changed = state.hot.take().is_some();
    drop(state);
    // SAFETY: the window is alive on this thread.
    unsafe { SetTimer(Some(hwnd), GRACE, size().close_grace_ms, None) };
    if changed {
        redraw(hwnd);
    }
}

/// The close grace has passed with the pointer away: the pill closes, unless a recording keeps it open.
fn grace_ended(hwnd: HWND) {
    // SAFETY: the window is alive on this thread; the timer is one-shot.
    unsafe {
        let _ = KillTimer(Some(hwnd), GRACE);
    }
    let Some(cell) = state_of(hwnd) else {
        return;
    };
    if let Ok(mut state) = cell.try_borrow_mut() {
        state.grace = false;
        state.hovered = false;
        state.expanded = false;
        drop_due_prompt(&mut state);
    }
    redraw(hwnd);
}

/// The left button went down on the pill: a button under it shows pressed, with the mouse captured until it goes up.
fn pressed(hwnd: HWND, x: f32, y: f32) {
    let Some(cell) = state_of(hwnd) else {
        return;
    };
    let Ok(mut state) = cell.try_borrow_mut() else {
        return;
    };
    let Some(command) = state
        .layout
        .as_ref()
        .and_then(|layout| hit(layout, x, y))
        .filter(|&command| !held(state.model.as_ref(), command))
    else {
        return;
    };
    if !prompt_action_matches(
        state.current_token(),
        state.layout_token,
        state.layout_token,
    ) {
        return;
    }
    state.pressed = Some(command);
    state.pressed_token = state.layout_token;
    drop(state);
    // SAFETY: the window is alive on this thread. Capture never activates it.
    unsafe { SetCapture(hwnd) };
    redraw(hwnd);
}

/// The left button went up: released over the button it pressed, that button acts.
fn released(hwnd: HWND, x: f32, y: f32) {
    let Some(cell) = state_of(hwnd) else {
        return;
    };
    let Ok(mut state) = cell.try_borrow_mut() else {
        return;
    };
    let pressed = state.pressed.take();
    let token = state.pressed_token;
    let over = state.layout.as_ref().and_then(|layout| hit(layout, x, y));
    let same = prompt_action_matches(state.current_token(), state.layout_token, token);
    drop(state);
    // SAFETY: plain call on this thread; WM_CAPTURECHANGED finds nothing pressed any more.
    unsafe {
        let _ = ReleaseCapture();
    }
    if let Some(command) = pressed {
        if same && over == Some(command) {
            run(hwnd, command, token);
        }
        redraw(hwnd);
    }
}

/// The capture went elsewhere before the button came up: nothing is pressed any more.
fn capture_lost(hwnd: HWND) {
    let released = state_of(hwnd)
        .and_then(|cell| cell.try_borrow_mut().ok())
        .is_some_and(|mut state| state.pressed.take().is_some());
    if released {
        redraw(hwnd);
    }
}

/// R40: the pill goes back above every other window, without activation, restored if another program minimized it;
/// at a window coming to the front, a full-screen app opening or a minimize, never on a timer.
fn raise(hwnd: HWND) {
    if state_of(hwnd)
        .and_then(|cell| cell.try_borrow().ok())
        .is_some_and(|state| state.leaving)
    {
        return;
    }
    // SAFETY: the window is alive on this thread.
    unsafe {
        if IsIconic(hwnd).as_bool() {
            let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        }
        let _ = SetWindowPos(
            hwnd,
            Some(HWND_TOPMOST),
            0,
            0,
            0,
            0,
            SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOOWNERZORDER,
        );
    }
}

thread_local! {
    /// The pill's window, for the hooks, which get no context; the pill lives on the main thread.
    static PILL: std::cell::Cell<Option<isize>> = const { std::cell::Cell::new(None) };
    /// The windows hooks put the pill back above within the last `raiseCooldownMs`, and when.
    static RAISED: std::cell::RefCell<Vec<(isize, std::time::Instant)>> = const { std::cell::RefCell::new(Vec::new()) };
}

/// The nearest shown window above the pill in the order that shares a pixel with it.
fn covered(pill: HWND) -> Option<isize> {
    let mut mine = RECT::default();
    // SAFETY: plain queries of live window handles; a handle gone meanwhile ends the walk or reads as nothing.
    unsafe {
        if GetWindowRect(pill, &mut mine).is_err() {
            return None;
        }
        let mut above = GetWindow(pill, GW_HWNDPREV);
        while let Ok(window) = above {
            let mut theirs = RECT::default();
            if IsWindowVisible(window).as_bool()
                && GetWindowRect(window, &mut theirs).is_ok()
                && overlaps(&mine, &theirs)
            {
                return Some(window.0 as isize);
            }
            above = GetWindow(window, GW_HWNDPREV);
        }
    }
    None
}

/// Another program's window came to the front, showed, hid, moved in the order, as one made always on top, or shown
/// so, without coming to the front, does, or was moved or sized by the user: when a window now covers the pill, the
/// pill goes back above it (R40).
unsafe extern "system" fn elsewhere(
    _hook: HWINEVENTHOOK,
    event: u32,
    hwnd: HWND,
    object: i32,
    child: i32,
    _thread: u32,
    _time: u32,
) {
    let Some(pill) = PILL.with(std::cell::Cell::get) else {
        return;
    };
    // SAFETY: plain queries of the handle the event names; one gone meanwhile reads as no window.
    let (top_level, desktop) = match event {
        EVENT_OBJECT_SHOW => (unsafe { GetAncestor(hwnd, GA_ROOT) } == hwnd, false),
        EVENT_OBJECT_REORDER => (
            false,
            hwnd.is_invalid() || hwnd == unsafe { GetDesktopWindow() },
        ),
        _ => (false, false),
    };
    if !relevant(event, object, child, top_level, desktop) {
        return;
    }
    let pill = HWND(pill as *mut _);
    let cooldown = std::time::Duration::from_millis(size().raise_cooldown_ms.into());
    let limit = size().raise_limit as usize;
    let covering = covered(pill);
    RAISED.with_borrow_mut(|raised| {
        raised.retain(|(_, at)| at.elapsed() < cooldown);
        let recent: Vec<_> = raised
            .iter()
            .map(|(window, at)| (*window, at.elapsed()))
            .collect();
        if may_raise(covering, &recent, cooldown, limit)
            && let Some(window) = covering
        {
            raise(pill);
            raised.push((window, std::time::Instant::now()));
        }
    });
}

/// Explorer started again: the old registration is removed, the pill registers again, and any full-screen app is
/// forgotten, as Explorer tells of the next one.
fn appbar_again(hwnd: HWND) {
    let Some(cell) = state_of(hwnd) else {
        return;
    };
    let Ok(mut state) = cell.try_borrow_mut() else {
        return;
    };
    let mut bar = appbar(hwnd);
    // SAFETY: the data is an APPBARDATA of its own size, naming this window, alive on this thread.
    state.appbar = unsafe {
        if state.appbar {
            SHAppBarMessage(ABM_REMOVE, &mut bar);
        }
        SHAppBarMessage(ABM_NEW, &mut bar) != 0
    };
    if !state.appbar {
        log(
            "the pill will not hear of a full-screen app: no appbar",
            &[],
        );
    }
    drop(state);
    raise(hwnd);
    redraw(hwnd);
}

/// The UI Automation root, made at the first request.
fn root(hwnd: HWND) -> Option<IRawElementProviderSimple> {
    let cell = state_of(hwnd)?;
    let mut state = cell.try_borrow_mut().ok()?;
    Some(
        state
            .root
            .get_or_insert_with(|| {
                Root {
                    hwnd: hwnd.0 as isize,
                }
                .into()
            })
            .clone(),
    )
}

/// The window goes: the timer, the appbar and the UI Automation provider with it.
fn destroyed(hwnd: HWND) {
    let (registered, root, hooks, prompt_timer) = state_of(hwnd)
        .and_then(|cell| cell.try_borrow_mut().ok())
        .map_or((false, None, Vec::new(), 0), |mut state| {
            (
                std::mem::take(&mut state.appbar),
                state.root.take(),
                std::mem::take(&mut state.hooks),
                state.prompt_token,
            )
        });
    PILL.with(|pill| {
        if pill.get() == Some(hwnd.0 as isize) {
            pill.set(None);
        }
    });
    // SAFETY: the window is alive until WM_NCDESTROY, on this thread; the appbar data names it.
    unsafe {
        for timer in [GRACE, FRAME, BLINK, LEVEL, READY, prompt_timer] {
            if timer != 0 {
                let _ = KillTimer(Some(hwnd), timer);
            }
        }
        if registered {
            let mut bar = appbar(hwnd);
            SHAppBarMessage(ABM_REMOVE, &mut bar);
        }
        for hook in hooks {
            let _ = UnhookWinEvent(hook);
        }
        UiaReturnRawElementProvider(
            hwnd,
            WPARAM(0),
            LPARAM(0),
            None::<&IRawElementProviderSimple>,
        );
        if let Some(root) = root {
            let _ = UiaDisconnectProvider(&root);
        }
    }
}

unsafe extern "system" fn window_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    match message {
        // A click never activates the pill.
        WM_MOUSEACTIVATE => return LRESULT(MA_NOACTIVATE as isize),
        // Neither ever happens; the log says so if one does.
        WM_ACTIVATE if (wparam.0 & 0xFFFF) as u32 != WA_INACTIVE => {
            log("the pill was activated", &[]);
        }
        WM_SETFOCUS => log("the pill took the focus", &[]),
        WM_MOUSEMOVE => {
            let (x, y) = point(lparam);
            moved(hwnd, x, y);
            return LRESULT(0);
        }
        WM_MOUSELEAVE => {
            left(hwnd);
            return LRESULT(0);
        }
        WM_TIMER if wparam.0 == GRACE => {
            grace_ended(hwnd);
            return LRESULT(0);
        }
        WM_TIMER if wparam.0 == FRAME => {
            redraw(hwnd);
            return LRESULT(0);
        }
        WM_TIMER if wparam.0 == BLINK => {
            blink_tick(hwnd);
            return LRESULT(0);
        }
        WM_TIMER if wparam.0 == LEVEL => {
            level_tick(hwnd);
            return LRESULT(0);
        }
        WM_TIMER if wparam.0 >= 100 => {
            prompt_ended(hwnd, wparam.0);
            return LRESULT(0);
        }
        WM_TIMER if wparam.0 == READY => {
            ready_ended(hwnd);
            return LRESULT(0);
        }
        WM_LBUTTONDOWN | WM_LBUTTONDBLCLK => {
            let (x, y) = point(lparam);
            pressed(hwnd, x, y);
            return LRESULT(0);
        }
        WM_LBUTTONUP => {
            let (x, y) = point(lparam);
            released(hwnd, x, y);
            return LRESULT(0);
        }
        WM_CAPTURECHANGED => capture_lost(hwnd),
        WM_DISPLAYCHANGE | WM_SETTINGCHANGE => place_again(hwnd),
        // The pill places itself; Windows' suggested rectangle is for a window that scales its own contents.
        WM_DPICHANGED => {
            place_again(hwnd);
            return LRESULT(0);
        }
        // A full-screen app opened on the pill's monitor: the pill stays above it, at rest too (R40).
        APPBAR if wparam.0 as u32 == ABN_FULLSCREENAPP => {
            if lparam.0 != 0 {
                raise(hwnd);
            }
            return LRESULT(0);
        }
        WM_WINDOWPOSCHANGING => {
            let leaving = state_of(hwnd)
                .and_then(|cell| cell.try_borrow().ok())
                .is_some_and(|state| state.leaving);
            if !leaving && lparam.0 != 0 {
                // SAFETY: the message's WINDOWPOS, which Windows reads back after the call.
                kept_on_top(unsafe { &mut *(lparam.0 as *mut WINDOWPOS) });
            }
        }
        WM_SYSCOMMAND if refused(wparam.0 as u32) => return LRESULT(0),
        // Delia destroys the window itself; a close another program asks for is not taken.
        WM_CLOSE => return LRESULT(0),
        // A minimize another program forced: shown again once the minimize is done.
        WM_SIZE if wparam.0 as u32 == SIZE_MINIMIZED => {
            // SAFETY: a message to this live window.
            unsafe {
                let _ = PostMessageW(Some(hwnd), RAISE, WPARAM(0), LPARAM(0));
            }
        }
        RAISE => {
            raise(hwnd);
            return LRESULT(0);
        }
        REAP => {
            ISLAND.with(|cell| {
                if let Ok(mut island) = cell.try_borrow_mut() {
                    if island
                        .surface
                        .as_ref()
                        .is_some_and(|window| window.hwnd == hwnd && window.closing())
                    {
                        island.surface = None;
                    }
                } else {
                    // SAFETY: defer to the next message, outside the current Island update.
                    unsafe {
                        let _ = PostMessageW(Some(hwnd), REAP, WPARAM(0), LPARAM(0));
                    }
                }
            });
            return LRESULT(0);
        }
        RUN => {
            // R40: a button the recording holds does nothing, also when its click came before the hold.
            let app = state_of(hwnd)
                .and_then(|cell| cell.try_borrow().ok())
                .filter(|state| {
                    !state.leaving
                        && prompt_action_matches(
                            state.current_token(),
                            state.layout_token,
                            lparam.0 as usize,
                        )
                        && Command::ALL
                            .get(wparam.0)
                            .is_some_and(|&command| !held(state.model.as_ref(), command))
                })
                .map(|state| state.app.clone());
            if let (Some(app), Some(&command)) = (app, Command::ALL.get(wparam.0)) {
                // The prompt's own buttons: Record records its meeting or event, a heads-up's Open Delia shows its
                // events on Home, Not now takes it away (detection R4, R5, calendar R12).
                let heads_up = command == Command::Open
                    && state_of(hwnd)
                        .and_then(|cell| cell.try_borrow().ok())
                        .is_some_and(|state| {
                            matches!(state.prompt, Some((Offer::Event { .. }, _)))
                        });
                if heads_up || matches!(command, Command::RecordMeeting | Command::NotNow) {
                    let offer = state_of(hwnd)
                        .and_then(|cell| cell.try_borrow_mut().ok())
                        .and_then(|mut state| {
                            let generation = state.prompt_token;
                            let drawn = state.layout_token;
                            take_current_offer(
                                &mut state.prompt,
                                generation,
                                drawn,
                                lparam.0 as usize,
                            )
                        });
                    // SAFETY: a timer of this live window, on its thread.
                    unsafe {
                        let _ = KillTimer(Some(hwnd), lparam.0 as usize);
                    }
                    match (command, offer) {
                        (Command::RecordMeeting, Some((Offer::Meeting(meeting), _))) => {
                            crate::detection::record_prompted(&app, meeting);
                        }
                        (Command::RecordMeeting, Some((Offer::Event { ids, .. }, _))) => {
                            if let Some(id) = ids.into_iter().next() {
                                crate::calendar::record_event(&app, id);
                            }
                        }
                        (Command::Open, Some((Offer::Event { .. }, _))) => crate::show_home(&app),
                        _ => {}
                    }
                    redraw(hwnd);
                    return LRESULT(0);
                }
                // Note R25: a stop's Open note opens its note, and the stop's prompt goes.
                let stopped = (command == Command::LastNote)
                    .then(|| {
                        state_of(hwnd)
                            .and_then(|cell| cell.try_borrow_mut().ok())
                            .and_then(|mut state| {
                                let recording = state.model.is_some();
                                take_stopped(recording, &mut state.prompt)
                            })
                    })
                    .flatten();
                if let Some(note) = stopped {
                    // SAFETY: a timer of this live window, on its thread.
                    unsafe {
                        let _ = KillTimer(Some(hwnd), lparam.0 as usize);
                    }
                    crate::show_note(&app, &note);
                    redraw(hwnd);
                    return LRESULT(0);
                }
                let ready = (command == Command::LastNote)
                    .then(|| {
                        state_of(hwnd)
                            .and_then(|cell| cell.try_borrow_mut().ok())
                            .and_then(|mut state| state.ready.take())
                    })
                    .flatten();
                match ready {
                    // Notes ready's Open note: this note, and notes ready goes.
                    Some((id, _)) => {
                        crate::show_note(&app, &id);
                        redraw(hwnd);
                    }
                    None => tray::run(&app, command),
                }
            }
            return LRESULT(0);
        }
        // Explorer started again, as after a crash, and its appbars are gone.
        m if m == tray::taskbar_created() => {
            appbar_again(hwnd);
            return LRESULT(0);
        }
        // UI Automation asks for the provider with the object id in the low 32 bits.
        WM_GETOBJECT if lparam.0 as i32 == UiaRootObjectId => {
            if let Some(root) = root(hwnd) {
                // SAFETY: the arguments are the message's, the provider this window's.
                return unsafe { UiaReturnRawElementProvider(hwnd, wparam, lparam, &root) };
            }
        }
        WM_DESTROY => destroyed(hwnd),
        WM_NCDESTROY => {
            // SAFETY: the value is 0 or the box `create` leaked, taken back once.
            let state = unsafe { SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0) } as *mut RefCell<State>;
            if !state.is_null() {
                // SAFETY: as above; nothing else holds it now.
                drop(unsafe { Box::from_raw(state) });
            }
        }
        _ => {}
    }
    // SAFETY: the arguments are the ones this procedure was called with.
    unsafe { DefWindowProcW(hwnd, message, wparam, lparam) }
}

/// UI Automation's root: the pill as a pane with its name and ExpandCollapse, and its buttons as fragments.
#[implement(
    IRawElementProviderSimple,
    IRawElementProviderFragment,
    IRawElementProviderFragmentRoot,
    IExpandCollapseProvider
)]
struct Root {
    hwnd: isize,
}

/// One of the pill's buttons for UI Automation: a Button with its name and Invoke, named by its command.
#[implement(
    IRawElementProviderSimple,
    IRawElementProviderFragment,
    IInvokeProvider
)]
struct Button {
    hwnd: isize,
    command: Command,
    token: usize,
}

/// The element is gone: the window was destroyed, or the button is not in the pill's look any more.
fn gone() -> windows::core::Error {
    HRESULT(UIA_E_ELEMENTNOTAVAILABLE as i32).into()
}

/// Reads the window's state for UI Automation, which calls a provider returned for `WM_GETOBJECT` on the window's own
/// thread; any other thread, a destroyed window or a state in use is gone.
fn with_state<T>(hwnd: isize, read: impl FnOnce(&State) -> T) -> windows::core::Result<T> {
    let hwnd = HWND(hwnd as _);
    // SAFETY: plain queries; a destroyed window's thread is 0.
    let owner = unsafe { GetWindowThreadProcessId(hwnd, None) };
    if owner != unsafe { GetCurrentThreadId() } {
        return Err(gone());
    }
    let state = state_of(hwnd).ok_or_else(gone)?;
    let state = state.try_borrow().map_err(|_| gone())?;
    Ok(read(&state))
}

/// Changes the window's state for UI Automation, then draws it.
fn change(hwnd: isize, edit: impl FnOnce(&mut State)) -> windows::core::Result<()> {
    with_state(hwnd, |_| ())?;
    let window = HWND(hwnd as _);
    let state = state_of(window).ok_or_else(gone)?;
    edit(&mut *state.try_borrow_mut().map_err(|_| gone())?);
    redraw(window);
    Ok(())
}

/// A null interface with S_OK: the element has none.
fn none<T>() -> windows::core::Result<T> {
    Err(windows::core::Error::empty())
}

/// A rectangle in the window's pixels on the screen, for UI Automation.
fn screen_rect(hwnd: isize, at: &D2D_RECT_F) -> UiaRect {
    let mut window = RECT::default();
    // SAFETY: the window is alive on this thread; a failure leaves the origin at 0, 0.
    unsafe {
        let _ = GetWindowRect(HWND(hwnd as _), &mut window);
    }
    UiaRect {
        left: f64::from(window.left) + f64::from(at.left),
        top: f64::from(window.top) + f64::from(at.top),
        width: f64::from(at.right - at.left),
        height: f64::from(at.bottom - at.top),
    }
}

/// A runtime id for a button: window prefix, command and prompt generation (0 for persistent controls).
fn runtime_id(command: Command, token: usize) -> windows::core::Result<*mut SAFEARRAY> {
    let token = token as u64;
    let ids = [
        UiaAppendRuntimeId as i32,
        command as i32 + 1,
        token as i32,
        (token >> 32) as i32,
    ];
    // SAFETY: a vector of four 4-byte integers, filled in place; UI Automation frees it.
    unsafe {
        let array = SafeArrayCreateVector(VT_I4, 0, ids.len() as u32);
        if array.is_null() {
            return Err(windows::core::Error::from_thread());
        }
        for (index, id) in ids.iter().enumerate() {
            SafeArrayPutElement(array, &(index as i32), (id as *const i32).cast())?;
        }
        Ok(array)
    }
}

fn button(hwnd: isize, command: Command) -> IRawElementProviderFragment {
    let token = with_state(hwnd, |state| state.layout_token).unwrap_or(usize::MAX);
    Button {
        hwnd,
        command,
        token,
    }
    .into()
}

impl IRawElementProviderSimple_Impl for Root_Impl {
    fn ProviderOptions(&self) -> windows::core::Result<ProviderOptions> {
        Ok(ProviderOptions_ServerSideProvider | ProviderOptions_UseComThreading)
    }

    fn GetPatternProvider(
        &self,
        pattern: UIA_PATTERN_ID,
    ) -> windows::core::Result<windows::core::IUnknown> {
        if pattern == UIA_ExpandCollapsePatternId {
            Ok(self.to_interface::<IExpandCollapseProvider>().into())
        } else {
            none()
        }
    }

    fn GetPropertyValue(&self, property: UIA_PROPERTY_ID) -> windows::core::Result<VARIANT> {
        let (name, description) = with_state(self.hwnd, |state| {
            (state.name.clone(), state.description.clone())
        })?;
        Ok(if property == UIA_ControlTypePropertyId {
            VARIANT::from(UIA_PaneControlTypeId.0)
        } else if property == UIA_NamePropertyId {
            VARIANT::from(name.as_str())
        } else if property == UIA_FullDescriptionPropertyId && !description.is_empty() {
            VARIANT::from(description.as_str())
        } else if property == UIA_IsKeyboardFocusablePropertyId {
            VARIANT::from(false)
        } else {
            VARIANT::default()
        })
    }

    fn HostRawElementProvider(&self) -> windows::core::Result<IRawElementProviderSimple> {
        // SAFETY: the window this root was made for.
        unsafe { UiaHostProviderFromHwnd(HWND(self.hwnd as _)) }
    }
}

impl IRawElementProviderFragment_Impl for Root_Impl {
    fn Navigate(
        &self,
        direction: NavigateDirection,
    ) -> windows::core::Result<IRawElementProviderFragment> {
        let buttons = with_state(self.hwnd, |state| {
            state.layout.as_ref().map(buttons).unwrap_or_default()
        })?;
        let pick = if direction == NavigateDirection_FirstChild {
            buttons.first()
        } else if direction == NavigateDirection_LastChild {
            buttons.last()
        } else {
            None
        };
        pick.map_or_else(none, |&command| Ok(button(self.hwnd, command)))
    }

    fn GetRuntimeId(&self) -> windows::core::Result<*mut SAFEARRAY> {
        // The host provider gives the window's.
        Ok(std::ptr::null_mut())
    }

    fn BoundingRectangle(&self) -> windows::core::Result<UiaRect> {
        // The host provider gives the window's.
        Ok(UiaRect::default())
    }

    fn GetEmbeddedFragmentRoots(&self) -> windows::core::Result<*mut SAFEARRAY> {
        Ok(std::ptr::null_mut())
    }

    fn SetFocus(&self) -> windows::core::Result<()> {
        // The pill never takes the focus; the tray menu has its commands for the keyboard.
        Ok(())
    }

    fn FragmentRoot(&self) -> windows::core::Result<IRawElementProviderFragmentRoot> {
        Ok(self.to_interface())
    }
}

impl IRawElementProviderFragmentRoot_Impl for Root_Impl {
    fn ElementProviderFromPoint(
        &self,
        x: f64,
        y: f64,
    ) -> windows::core::Result<IRawElementProviderFragment> {
        let mut window = RECT::default();
        // SAFETY: the window is alive on this thread.
        unsafe { GetWindowRect(HWND(self.hwnd as _), &mut window)? };
        let (x, y) = (
            (x - f64::from(window.left)) as f32,
            (y - f64::from(window.top)) as f32,
        );
        let over = with_state(self.hwnd, |state| {
            state.layout.as_ref().and_then(|layout| hit(layout, x, y))
        })?;
        Ok(match over {
            Some(command) => button(self.hwnd, command),
            None => self.to_interface(),
        })
    }

    fn GetFocus(&self) -> windows::core::Result<IRawElementProviderFragment> {
        none()
    }
}

impl IExpandCollapseProvider_Impl for Root_Impl {
    fn Expand(&self) -> windows::core::Result<()> {
        change(self.hwnd, |state| state.expanded = true)
    }

    /// Closes the pill at rest, and the card while recording; the recording's capsule stays.
    fn Collapse(&self) -> windows::core::Result<()> {
        change(self.hwnd, |state| {
            state.expanded = false;
            state.hovered = false;
            drop_due_prompt(state);
        })
    }

    fn ExpandCollapseState(&self) -> windows::core::Result<ExpandCollapseState> {
        with_state(self.hwnd, |state| state.shows_more).map(expand_state)
    }
}

impl Button_Impl {
    /// The button's place in the pill's look now, or gone when the look has none.
    fn at(&self) -> windows::core::Result<(Vec<Command>, D2D_RECT_F)> {
        with_state(self.hwnd, |state| {
            if !prompt_action_matches(state.current_token(), state.layout_token, self.token) {
                return None;
            }
            let layout = state.layout.as_ref()?;
            let at = layout
                .parts
                .iter()
                .find_map(|&(part, at)| (part == Part::Button(self.command)).then_some(at))?;
            Some((buttons(layout), at))
        })?
        .ok_or_else(gone)
    }
}

impl IRawElementProviderSimple_Impl for Button_Impl {
    fn ProviderOptions(&self) -> windows::core::Result<ProviderOptions> {
        Ok(ProviderOptions_ServerSideProvider | ProviderOptions_UseComThreading)
    }

    fn GetPatternProvider(
        &self,
        pattern: UIA_PATTERN_ID,
    ) -> windows::core::Result<windows::core::IUnknown> {
        if pattern == UIA_InvokePatternId {
            Ok(self.to_interface::<IInvokeProvider>().into())
        } else {
            none()
        }
    }

    fn GetPropertyValue(&self, property: UIA_PROPERTY_ID) -> windows::core::Result<VARIANT> {
        self.at()?;
        Ok(if property == UIA_ControlTypePropertyId {
            VARIANT::from(UIA_ButtonControlTypeId.0)
        } else if property == UIA_NamePropertyId {
            VARIANT::from(button_name(self.command).as_str())
        } else if property == UIA_AutomationIdPropertyId {
            // The command's name, as the tray menu's item ids and the fixtures spell it.
            let id = serde_json::to_value(self.command).unwrap_or_default();
            VARIANT::from(id.as_str().unwrap_or_default())
        } else if property == UIA_IsKeyboardFocusablePropertyId {
            VARIANT::from(false)
        } else if property == UIA_IsEnabledPropertyId {
            VARIANT::from(!self.held())
        } else {
            VARIANT::default()
        })
    }

    fn HostRawElementProvider(&self) -> windows::core::Result<IRawElementProviderSimple> {
        none()
    }
}

impl Button_Impl {
    /// R40: whether the recording holds this button now.
    fn held(&self) -> bool {
        state_of(HWND(self.hwnd as _))
            .and_then(|cell| {
                cell.try_borrow()
                    .ok()
                    .map(|state| held(state.model.as_ref(), self.command))
            })
            .unwrap_or(false)
    }
}

impl IRawElementProviderFragment_Impl for Button_Impl {
    fn Navigate(
        &self,
        direction: NavigateDirection,
    ) -> windows::core::Result<IRawElementProviderFragment> {
        let (buttons, _) = self.at()?;
        if direction == NavigateDirection_Parent {
            return root(HWND(self.hwnd as _))
                .ok_or_else(gone)?
                .cast::<IRawElementProviderFragment>();
        }
        let index = buttons
            .iter()
            .position(|&c| c == self.command)
            .ok_or_else(gone)?;
        let next = if direction == NavigateDirection_NextSibling {
            buttons.get(index + 1)
        } else if direction == NavigateDirection_PreviousSibling {
            index.checked_sub(1).and_then(|i| buttons.get(i))
        } else {
            None
        };
        next.map_or_else(none, |&command| Ok(button(self.hwnd, command)))
    }

    fn GetRuntimeId(&self) -> windows::core::Result<*mut SAFEARRAY> {
        self.at()?;
        runtime_id(self.command, self.token)
    }

    fn BoundingRectangle(&self) -> windows::core::Result<UiaRect> {
        let (_, at) = self.at()?;
        Ok(screen_rect(self.hwnd, &at))
    }

    fn GetEmbeddedFragmentRoots(&self) -> windows::core::Result<*mut SAFEARRAY> {
        Ok(std::ptr::null_mut())
    }

    fn SetFocus(&self) -> windows::core::Result<()> {
        Ok(())
    }

    fn FragmentRoot(&self) -> windows::core::Result<IRawElementProviderFragmentRoot> {
        root(HWND(self.hwnd as _))
            .ok_or_else(gone)?
            .cast::<IRawElementProviderFragmentRoot>()
    }
}

impl IInvokeProvider_Impl for Button_Impl {
    /// The same command as a click, run after this call returns.
    fn Invoke(&self) -> windows::core::Result<()> {
        self.at()?;
        if self.held() {
            return Err(HRESULT(UIA_E_ELEMENTNOTENABLED as i32).into());
        }
        run(HWND(self.hwnd as _), self.command, self.token);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::{
        Command, Island, Layout, Look, Model, Paint, Part, Scene, Size, Surface, Tint, blink_wait,
        clock, colour, contrast, d2d_colour, dot, enabled_changes, held, hit, index, label, layout,
        look, make_window, model, motion_timers, name, palette, render, size, spring, springing,
        timings, toggle, wave_step,
    };
    use super::{HWND, HWND_TOPMOST, WPARAM, kept_on_top, may_raise, overlaps, relevant};
    use super::{Offer, Pending, keeps, prompt_card, queue, take_stopped};
    use crate::strings::s;
    use delia_audio::TrackStatus;
    use delia_core::note::{CaptureWarning, SourceKind};
    use delia_notes::RecorderStatus;
    use delia_store::settings::PillMode;
    use serde::Deserialize;
    use std::cell::RefCell;
    use std::path::{Path, PathBuf};
    use std::rc::Rc;
    use windows::Win32::Foundation::RECT;
    use windows::Win32::Graphics::Direct2D::Common::D2D_RECT_F;
    use windows::Win32::Graphics::Gdi::{
        COLOR_GRAYTEXT, COLOR_HIGHLIGHT, COLOR_HIGHLIGHTTEXT, COLOR_WINDOW, COLOR_WINDOWTEXT,
    };
    use windows::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows::Win32::UI::WindowsAndMessaging::SET_WINDOW_POS_FLAGS;
    use windows::Win32::UI::WindowsAndMessaging::{
        DestroyWindow, GWL_EXSTYLE, GetWindowDisplayAffinity, GetWindowLongPtrW,
        WDA_EXCLUDEFROMCAPTURE, WS_EX_LAYERED, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST,
    };

    /// `shared/fixtures/recording/island.json`, read strictly: an unknown key or a missing one fails.
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct Fixture {
        rules: Vec<String>,
        pill: Size,
        looks: Vec<LookCase>,
        placements: Vec<Placement>,
        hits: Vec<Hit>,
        models: Vec<ModelCase>,
        contrasts: Vec<Contrast>,
        colours: Vec<Colours>,
        cards: Vec<CardCase>,
        card_rows: Vec<CardRows>,
        card_descriptions: Vec<CardDescription>,
    }

    /// The card's layout: a recording's inputs, the card's rows' heights, and what it gives.
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct CardCase {
        name: String,
        /// `recording`, with Open note, or `prompt`, with Record for the meeting (detection R4).
        look: Look,
        paused: bool,
        work_area: [i32; 4],
        dpi: u32,
        word: f32,
        text_height: f32,
        line: f32,
        sources: Vec<f32>,
        warnings: Vec<f32>,
        window: [i32; 4],
        capsule: [f32; 4],
        parts: Vec<PartCase>,
        hits: Vec<CardHit>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CardHit {
        point: [f32; 2],
        button: Option<String>,
    }

    /// What the card's rows say for a report: each source's state (`paused`, `off` or none) and level.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CardRows {
        name: String,
        paused: bool,
        sources: Vec<CardSource>,
        rows: Vec<CardRow>,
        warnings: Vec<CardWarning>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CardSource {
        kind: String,
        connected: bool,
        level: f32,
        warnings: Vec<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CardRow {
        source: String,
        state: Option<String>,
        level: f32,
        recording: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CardWarning {
        source: String,
        warning: String,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct CardDescription {
        name: String,
        line: Option<String>,
        sources: Vec<String>,
        warnings: Vec<String>,
        description: String,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct LookCase {
        name: String,
        recording: bool,
        prompt: bool,
        open: bool,
        ready: bool,
        look: Look,
    }

    /// The layout's inputs and what it gives. Rects are `[left, top, right, bottom]`, the window's in virtual-screen
    /// pixels, the capsule's and the parts' in the window's.
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct Placement {
        name: String,
        look: Look,
        paused: bool,
        work_area: [i32; 4],
        dpi: u32,
        word: f32,
        text_height: f32,
        window: [i32; 4],
        capsule: [f32; 4],
        parts: Vec<PartCase>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct PartCase {
        part: String,
        rect: [f32; 4],
    }

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct Hit {
        name: String,
        look: Look,
        paused: bool,
        work_area: [i32; 4],
        dpi: u32,
        word: f32,
        text_height: f32,
        point: [f32; 2],
        button: Option<String>,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct ModelCase {
        name: String,
        status: Status,
        pill: Option<Shown>,
    }

    /// A recorder report, in the shape of `tray-menu.json`.
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct Status {
        recording: Option<String>,
        elapsed_ms: u64,
        paused: bool,
        sources: Vec<Source>,
        #[serde(default)]
        resuming: bool,
        #[serde(default)]
        saving: bool,
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Source {
        kind: String,
        connected: bool,
        device: String,
    }

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct Shown {
        paused: bool,
        elapsed_ms: u64,
        clock: String,
        dot: String,
        toggle: String,
        #[serde(default)]
        saving: bool,
        #[serde(default)]
        held: Vec<String>,
    }

    /// `flags` is `SPI_GETHIGHCONTRAST`'s `dwFlags`, `null` when they cannot be read.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Contrast {
        name: String,
        flags: Option<u32>,
        on: bool,
    }

    /// Each part's colour: `black`, `white`, a dark-mode brand token's name or a `GetSysColor` index's name, with its
    /// opacity.
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct Colours {
        name: String,
        contrast: bool,
        look: Look,
        paused: bool,
        fill: (String, f32),
        outline: (String, f32),
        ink: (String, f32),
        hover: (String, f32),
        pressed: (String, f32),
        active_ink: (String, f32),
        stop: (String, f32),
        dot: (String, f32),
        held: (String, f32),
    }

    fn tint_name(tint: Tint) -> (String, f32) {
        let system = [
            (COLOR_WINDOW, "COLOR_WINDOW"),
            (COLOR_WINDOWTEXT, "COLOR_WINDOWTEXT"),
            (COLOR_HIGHLIGHT, "COLOR_HIGHLIGHT"),
            (COLOR_HIGHLIGHTTEXT, "COLOR_HIGHLIGHTTEXT"),
            (COLOR_GRAYTEXT, "COLOR_GRAYTEXT"),
        ];
        let name = match tint.paint {
            Paint::Black => "black".to_string(),
            Paint::White => "white".to_string(),
            Paint::Token(token) => token.to_string(),
            Paint::Rgb(rgb) => format!("#{rgb:06X}"),
            Paint::System(index) => system
                .iter()
                .find(|(known, _)| *known == index)
                .map_or_else(|| format!("{index:?}"), |(_, name)| name.to_string()),
        };
        (name, tint.alpha)
    }

    fn part_name(part: Part) -> String {
        match part {
            Part::Mascot => "mascot".into(),
            Part::Dot => "dot".into(),
            Part::Clock => "clock".into(),
            Part::Button(command) => command_name(command),
            Part::Card => "card".into(),
            Part::Line => "line".into(),
            Part::Source(i) => format!("source {i}"),
            Part::Warning(i) => format!("warning {i}"),
        }
    }

    fn command_name(command: Command) -> String {
        serde_json::to_value(command)
            .unwrap()
            .as_str()
            .unwrap()
            .to_string()
    }

    fn fixture() -> Fixture {
        let fixture: Fixture = serde_json::from_str(include_str!(
            "../../../../shared/fixtures/recording/island.json"
        ))
        .unwrap();
        assert_eq!(fixture.rules, ["R40"]);
        assert!(
            !fixture.looks.is_empty()
                && !fixture.placements.is_empty()
                && !fixture.hits.is_empty()
                && !fixture.models.is_empty()
                && !fixture.contrasts.is_empty()
                && !fixture.colours.is_empty()
                && !fixture.cards.is_empty()
                && !fixture.card_rows.is_empty()
                && !fixture.card_descriptions.is_empty(),
            "every kind of case has at least one"
        );
        fixture
    }

    fn rect([left, top, right, bottom]: [i32; 4]) -> RECT {
        RECT {
            left,
            top,
            right,
            bottom,
        }
    }

    fn close(found: D2D_RECT_F, [left, top, right, bottom]: [f32; 4]) -> bool {
        [
            found.left - left,
            found.top - top,
            found.right - right,
            found.bottom - bottom,
        ]
        .iter()
        .all(|d| d.abs() < 0.001)
    }

    fn recorder_status(status: &Status) -> RecorderStatus {
        RecorderStatus {
            seq: 0,
            recording: status.recording.clone(),
            elapsed_ms: status.elapsed_ms,
            paused: status.paused,
            paused_once: false,
            others_lines: 0,
            others_quiet: None,
            resuming: status.resuming,
            saving: status.saving,
            sources: status
                .sources
                .iter()
                .map(|source| TrackStatus {
                    kind: SourceKind::parse(&source.kind).unwrap(),
                    connected: source.connected,
                    device: source.device.clone(),
                    devices: Vec::new(),
                    level: 0.0,
                    received: true,
                    peak_seen: 0.0,
                    warnings: Vec::new(),
                    stand_in: None,
                })
                .collect(),
        }
    }

    // spec: recording R40
    #[test]
    fn a_recording_always_shows_and_otherwise_the_pointer_or_expand_opens_the_pill() {
        for case in &fixture().looks {
            assert_eq!(
                look(case.recording, case.prompt, case.open, case.ready),
                case.look,
                "{}",
                case.name
            );
        }
    }

    // spec: recording R40
    #[test]
    fn notes_ready_follows_a_run_that_ends_ready_and_turns_once() {
        use super::{became_ready, ready_turn, timings};
        use delia_core::note::NoteStatus;
        assert!(became_ready(true, Some(NoteStatus::Ready)));
        assert!(
            !became_ready(true, Some(NoteStatus::Failed)),
            "a failed run shows nothing"
        );
        assert!(!became_ready(true, None), "a deleted note shows nothing");
        assert!(
            !became_ready(false, Some(NoteStatus::Ready)),
            "an edit of a ready note is no run"
        );
        let t = timings();
        assert_eq!(ready_turn(0, true, t), (0.0, false));
        let half = u128::from(t.ready_spin_ms / 2);
        assert!((ready_turn(half, true, t).0 - 0.5).abs() < 0.01);
        assert_eq!(ready_turn(u128::from(t.ready_spin_ms), true, t).0, 1.0);
        assert!(!ready_turn(u128::from(t.ready_check_ms) - 1, true, t).1);
        assert!(
            ready_turn(u128::from(t.ready_check_ms), true, t).1,
            "the check at readyCheckMs"
        );
        assert_eq!(
            ready_turn(0, false, t),
            (0.0, true),
            "effects off: no turn, the check at once"
        );
    }

    // spec: recording R40
    #[test]
    fn nothing_but_delia_hides_the_pill_or_takes_it_off_the_top() {
        use windows::Win32::UI::WindowsAndMessaging::{
            HWND_BOTTOM, HWND_NOTOPMOST, SWP_HIDEWINDOW, SWP_NOMOVE, SWP_NOSIZE, SWP_NOZORDER,
            SWP_SHOWWINDOW, WINDOWPOS,
        };
        let pos = |after, flags| WINDOWPOS {
            hwndInsertAfter: after,
            flags,
            ..Default::default()
        };
        for (name, mut asked, (after, flags)) in [
            (
                "hidden by another program: stays shown",
                pos(
                    HWND::default(),
                    SWP_HIDEWINDOW | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER,
                ),
                (HWND::default(), SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER),
            ),
            (
                "taken off the top: put back on top",
                pos(HWND_NOTOPMOST, SWP_NOMOVE | SWP_NOSIZE),
                (HWND_TOPMOST, SWP_NOMOVE | SWP_NOSIZE),
            ),
            (
                "sent to the bottom and hidden: on top and shown",
                pos(HWND_BOTTOM, SWP_HIDEWINDOW),
                (HWND_TOPMOST, SET_WINDOW_POS_FLAGS(0)),
            ),
            (
                "Delia's own draw, which keeps the order: untouched",
                pos(HWND::default(), SWP_NOZORDER | SWP_SHOWWINDOW),
                (HWND::default(), SWP_NOZORDER | SWP_SHOWWINDOW),
            ),
        ] {
            kept_on_top(&mut asked);
            assert_eq!(
                (asked.hwndInsertAfter, asked.flags),
                (after, flags),
                "{name}"
            );
        }
    }

    // spec: recording R40
    #[test]
    fn a_window_covering_the_pill_puts_it_back_on_top_but_never_trades_places_without_end() {
        use std::time::Duration;
        let pill = RECT {
            left: 1890,
            top: 470,
            right: 1920,
            bottom: 560,
        };
        let beside = RECT {
            left: 0,
            top: 0,
            right: 1890,
            bottom: 1040,
        };
        let over = RECT {
            left: 1500,
            top: 500,
            right: 1900,
            bottom: 900,
        };
        assert!(!overlaps(&pill, &beside), "edges that touch share no pixel");
        assert!(overlaps(&pill, &over));
        let cooldown = Duration::from_millis(1000);
        let (a, b, c) = (1, 2, 3);
        let ago = |window, ms| (window, Duration::from_millis(ms));
        assert!(may_raise(Some(a), &[], cooldown, 2), "the first time");
        assert!(
            may_raise(Some(a), &[ago(a, 5000)], cooldown, 2),
            "long after"
        );
        assert!(
            !may_raise(Some(a), &[ago(a, 200)], cooldown, 2),
            "the same window fighting"
        );
        assert!(
            may_raise(Some(b), &[ago(a, 200)], cooldown, 2),
            "another window right after"
        );
        assert!(
            !may_raise(Some(a), &[ago(b, 100), ago(a, 200)], cooldown, 2),
            "two windows taking turns keep their pause"
        );
        assert!(
            !may_raise(Some(c), &[ago(b, 100), ago(a, 200)], cooldown, 2),
            "never more than the limit within the pause"
        );
        assert!(!may_raise(None, &[], cooldown, 2), "nothing covers it");
    }

    // spec: recording R40
    #[test]
    fn only_a_window_that_can_newly_cover_the_pill_makes_it_look() {
        use windows::Win32::UI::WindowsAndMessaging::{
            EVENT_OBJECT_HIDE, EVENT_OBJECT_REORDER, EVENT_OBJECT_SHOW, EVENT_SYSTEM_CAPTURESTART,
            EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_MENUSTART, EVENT_SYSTEM_MOVESIZEEND,
        };
        // (event, object, child, top-level, the desktop) -> look
        for ((event, object, child, top_level, desktop), want) in [
            ((EVENT_SYSTEM_FOREGROUND, 0, 0, true, false), true),
            ((EVENT_SYSTEM_MOVESIZEEND, 0, 0, true, false), true),
            ((EVENT_SYSTEM_MENUSTART, 0, 0, true, false), false),
            ((EVENT_SYSTEM_CAPTURESTART, 0, 0, true, false), false),
            ((EVENT_OBJECT_SHOW, 0, 0, true, false), true),
            ((EVENT_OBJECT_SHOW, 0, 0, false, false), false),
            ((EVENT_OBJECT_SHOW, -8, 0, true, false), false),
            ((EVENT_OBJECT_SHOW, 0, 4, true, false), false),
            ((EVENT_OBJECT_HIDE, 0, 0, true, false), false),
            ((EVENT_OBJECT_REORDER, -4, 0, false, true), true),
            ((EVENT_OBJECT_REORDER, -4, 0, true, false), false),
        ] {
            assert_eq!(
                relevant(event, object, child, top_level, desktop),
                want,
                "event {event:#x} object {object} child {child} top-level {top_level} desktop {desktop}"
            );
        }
    }

    // spec: recording R40
    #[test]
    fn another_program_cannot_close_minimize_or_maximize_the_pill() {
        use windows::Win32::UI::WindowsAndMessaging::{
            HWND_NOTOPMOST, IsIconic, IsWindow, SC_CLOSE, SC_MAXIMIZE, SC_MINIMIZE, SWP_NOACTIVATE,
            SWP_NOMOVE, SWP_NOSIZE, SendMessageW, SetWindowPos, WM_CLOSE, WM_SYSCOMMAND,
        };
        // SAFETY: plain calls on a window this test makes, never shows and destroys.
        unsafe {
            let instance = GetModuleHandleW(None).unwrap().into();
            let hwnd = make_window(instance, "pill test").unwrap();
            for command in [SC_MINIMIZE, SC_MAXIMIZE, SC_CLOSE] {
                SendMessageW(hwnd, WM_SYSCOMMAND, Some(WPARAM(command as usize)), None);
            }
            SendMessageW(hwnd, WM_CLOSE, None, None);
            let alive = IsWindow(Some(hwnd)).as_bool();
            let minimized = IsIconic(hwnd).as_bool();
            let moved = SetWindowPos(
                hwnd,
                Some(HWND_NOTOPMOST),
                0,
                0,
                0,
                0,
                SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE,
            );
            let styles = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
            DestroyWindow(hwnd).unwrap();
            moved.unwrap();
            assert!(alive, "a close from outside leaves it");
            assert!(!minimized, "a minimize from outside leaves it");
            assert_ne!(styles & WS_EX_TOPMOST.0, 0, "it stays on top");
        }
    }

    // spec: recording R40
    #[test]
    fn the_pill_rests_on_the_right_edge_of_the_work_area_with_its_parts_in_order() {
        let fixture = fixture();
        for case in &fixture.placements {
            let found = layout(
                case.look,
                case.paused,
                rect(case.work_area),
                case.dpi,
                &fixture.pill,
                case.word,
                case.text_height,
            );
            assert_eq!(found.window, rect(case.window), "{}: window", case.name);
            assert!(
                close(found.capsule, case.capsule),
                "{}: capsule {:?}",
                case.name,
                found.capsule
            );
            assert_eq!(
                found
                    .parts
                    .iter()
                    .map(|&(part, _)| part_name(part))
                    .collect::<Vec<_>>(),
                case.parts
                    .iter()
                    .map(|part| part.part.clone())
                    .collect::<Vec<_>>(),
                "{}: parts",
                case.name
            );
            for ((part, at), expected) in found.parts.iter().zip(&case.parts) {
                assert!(
                    close(*at, expected.rect),
                    "{}: {} {at:?}",
                    case.name,
                    part_name(*part)
                );
            }
        }
    }

    // spec: recording R40
    // spec: detection R4
    #[test]
    fn the_card_reaches_left_of_the_capsule_and_fits_the_work_area() {
        use super::{CardSizes, with_card};
        let fixture = fixture();
        for case in &fixture.cards {
            let work = rect(case.work_area);
            let button = match case.look {
                Look::Recording => Command::LastNote,
                Look::Prompt => Command::RecordMeeting,
                other => panic!("{}: no card for {other:?}", case.name),
            };
            let base = layout(
                case.look,
                case.paused,
                work,
                case.dpi,
                &fixture.pill,
                case.word,
                case.text_height,
            );
            let sizes = CardSizes {
                line: case.line,
                sources: case.sources.clone(),
                warnings: case.warnings.clone(),
            };
            let found = with_card(
                base,
                &sizes,
                button,
                case.dpi as f32 / 96.0,
                &fixture.pill,
                work.bottom - work.top,
            );
            assert_eq!(found.window, rect(case.window), "{}: window", case.name);
            assert!(close(found.capsule, case.capsule), "{}: capsule", case.name);
            assert_eq!(
                found
                    .parts
                    .iter()
                    .map(|&(part, _)| part_name(part))
                    .collect::<Vec<_>>(),
                case.parts
                    .iter()
                    .map(|part| part.part.clone())
                    .collect::<Vec<_>>(),
                "{}: parts",
                case.name
            );
            for ((part, at), expected) in found.parts.iter().zip(&case.parts) {
                assert!(
                    close(*at, expected.rect),
                    "{}: {} {at:?}",
                    case.name,
                    part_name(*part)
                );
            }
            for point in &case.hits {
                assert_eq!(
                    hit(&found, point.point[0], point.point[1]).map(command_name),
                    point.button,
                    "{}: {:?}",
                    case.name,
                    point.point
                );
            }
        }
    }

    // spec: recording R40
    #[test]
    fn the_card_names_each_source_its_state_and_its_warnings() {
        use super::card;
        use delia_notes::RecorderStatus;
        let name = |kind: &str| match kind {
            "microphone" => s::record_source_microphone(),
            "system" => s::record_source_system(),
            other => panic!("no source {other}"),
        };
        for case in &fixture().card_rows {
            let status = RecorderStatus {
                seq: 0,
                recording: Some("n".into()),
                elapsed_ms: 1000,
                paused: case.paused,
                paused_once: false,
                others_lines: 0,
                others_quiet: None,
                resuming: false,
                saving: false,
                sources: case
                    .sources
                    .iter()
                    .map(|source| TrackStatus {
                        kind: SourceKind::parse(&source.kind).unwrap(),
                        connected: source.connected,
                        device: "a device".into(),
                        devices: Vec::new(),
                        level: source.level,
                        received: true,
                        peak_seen: source.level,
                        warnings: source
                            .warnings
                            .iter()
                            .map(|warning| CaptureWarning::parse(warning).unwrap())
                            .collect(),
                        stand_in: None,
                    })
                    .collect(),
            };
            let shown = card(&status, None);
            let rows: Vec<(String, f32, bool)> = case
                .rows
                .iter()
                .map(|row| {
                    let source = name(&row.source);
                    let text = match row.state.as_deref() {
                        None => source,
                        Some("paused") => s::tray_source(&source, &s::record_paused()),
                        Some("off") => s::tray_source(&source, &s::record_source_off()),
                        Some(other) => panic!("no state {other}"),
                    };
                    (text, row.level, row.recording)
                })
                .collect();
            assert_eq!(shown.sources, rows, "{}", case.name);
            let warnings: Vec<String> = case
                .warnings
                .iter()
                .map(|warning| {
                    let source = name(&warning.source);
                    match CaptureWarning::parse(&warning.warning).unwrap() {
                        CaptureWarning::Interrupted => s::notes_warning_interrupted(&source),
                        CaptureWarning::Disconnected => s::notes_warning_disconnected(&source),
                        CaptureWarning::Unavailable => s::notes_warning_unavailable(&source),
                        CaptureWarning::Overrun => s::notes_warning_overrun(&source),
                        CaptureWarning::WriteFailed => s::notes_warning_write_failed(&source),
                    }
                })
                .collect();
            assert_eq!(shown.warnings, warnings, "{}", case.name);
        }
    }

    // spec: recording R40
    #[test]
    fn a_screen_reader_reads_the_card_line_by_line() {
        use super::{Card, card_description};
        for case in &fixture().card_descriptions {
            let card = Card {
                line: case.line.clone(),
                sources: case
                    .sources
                    .iter()
                    .map(|source| (source.clone(), 0.0, true))
                    .collect(),
                warnings: case.warnings.clone(),
                button: Command::LastNote,
            };
            assert_eq!(card_description(&card), case.description, "{}", case.name);
        }
    }

    // spec: recording R40
    #[test]
    fn a_point_hits_the_button_it_is_on_and_nothing_else() {
        let fixture = fixture();
        for case in &fixture.hits {
            let found = layout(
                case.look,
                case.paused,
                rect(case.work_area),
                case.dpi,
                &fixture.pill,
                case.word,
                case.text_height,
            );
            assert_eq!(
                hit(&found, case.point[0], case.point[1]).map(command_name),
                case.button,
                "{}",
                case.name
            );
        }
    }

    // spec: recording R40
    #[test]
    fn the_open_window_covers_the_resting_one_so_opening_never_makes_the_pointer_leave() {
        let size = size();
        for dpi in [96, 108, 120, 132, 144, 168, 192, 240, 288, 384] {
            for work in [
                rect([0, 0, 1920, 1040]),
                rect([0, 0, 1920, 1041]),
                rect([-2560, -300, 0, 1139]),
            ] {
                let rest = layout(Look::Rest, false, work, dpi, size, 0.0, 0.0).window;
                let open = layout(Look::Open, false, work, dpi, size, 0.0, 0.0).window;
                assert!(
                    open.left <= rest.left
                        && open.top <= rest.top
                        && open.right >= rest.right
                        && open.bottom >= rest.bottom,
                    "{dpi} {work:?}: {open:?} around {rest:?}"
                );
            }
        }
    }

    // spec: recording R40
    #[test]
    fn a_button_that_stays_tells_ui_automation_when_its_hold_changes() {
        let held = [(Command::Pause, true), (Command::Stop, true)];
        let free = [(Command::Pause, false), (Command::Stop, false)];
        assert_eq!(
            enabled_changes(&held, &free),
            vec![(Command::Pause, true), (Command::Stop, true)]
        );
        assert_eq!(
            enabled_changes(&free, &[(Command::Pause, true), (Command::Stop, false)]),
            vec![(Command::Pause, false)]
        );
        assert!(enabled_changes(&free, &free).is_empty());
        // A button new to the pill is told by the structure's change.
        assert!(enabled_changes(&[(Command::Resume, true)], &[(Command::Pause, false)]).is_empty());
    }

    // spec: recording R40
    #[test]
    fn the_pill_shows_the_recording_paused_or_not() {
        for case in &fixture().models {
            let found = model(&recorder_status(&case.status));
            let (Some(shown), Some(found)) = (&case.pill, &found) else {
                assert!(
                    case.pill.is_none() && found.is_none(),
                    "{}: {found:?}",
                    case.name
                );
                assert_eq!(name(None), s::pill_name(), "{}", case.name);
                continue;
            };
            assert_eq!(
                (found.paused, found.elapsed_ms, found.saving),
                (shown.paused, shown.elapsed_ms, shown.saving),
                "{}",
                case.name
            );
            // Of the recording's two buttons, those it holds.
            let held: Vec<String> = [Command::Stop, toggle(found.paused)]
                .into_iter()
                .filter(|&command| held(Some(found), command))
                .map(command_name)
                .collect();
            assert_eq!(held, shown.held, "{}", case.name);
            assert_eq!(clock(found.elapsed_ms), shown.clock, "{}", case.name);
            assert_eq!(dot(found.paused), shown.dot, "{}", case.name);
            assert_eq!(
                command_name(toggle(found.paused)),
                shown.toggle,
                "{}",
                case.name
            );
            // The texts are the app's: the clock, with the catalog's words around it.
            let (text, window) = if found.saving {
                let saving = s::record_saving_elapsed(&shown.clock);
                (saving.clone(), saving)
            } else if found.paused {
                let paused = s::tray_paused(&shown.clock);
                (paused.clone(), paused)
            } else {
                (shown.clock.clone(), s::tray_recording(&shown.clock))
            };
            assert_eq!(label(found), text, "{}", case.name);
            assert_eq!(name(Some(found)), window, "{}", case.name);
        }
    }

    // spec: recording R40
    #[test]
    fn a_contrast_theme_is_on_only_when_windows_says_so() {
        for case in &fixture().contrasts {
            assert_eq!(contrast(case.flags), case.on, "{}", case.name);
        }
    }

    // spec: recording R40
    #[test]
    fn the_pill_is_always_dark_and_a_contrast_theme_gives_it_windows_colours() {
        let fixture = fixture();
        for case in &fixture.colours {
            let found = palette(case.contrast, case.look, case.paused, &fixture.pill);
            assert_eq!(
                [
                    found.fill,
                    found.outline,
                    found.ink,
                    found.hover,
                    found.pressed,
                    found.active_ink,
                    found.stop,
                    found.dot,
                    found.held
                ]
                .map(tint_name),
                [
                    &case.fill,
                    &case.outline,
                    &case.ink,
                    &case.hover,
                    &case.pressed,
                    &case.active_ink,
                    &case.stop,
                    &case.dot,
                    &case.held
                ]
                .map(Clone::clone),
                "{}",
                case.name
            );
        }
    }

    // spec: recording R40
    #[test]
    fn the_pill_size_comes_from_shared_config() {
        // Reading it fails the test when shared/config/presence.json does not hold pill, with every key.
        let size = size();
        // A button, the dot and the Stop disc fit in the open capsule, the bar is thinner than it, and every opacity
        // is one.
        assert!(size.button_dip < size.open_thickness_dip);
        assert!(size.dot_dip < size.open_thickness_dip && size.stop_dip <= size.button_dip);
        assert!(size.icon_dip < size.button_dip && size.stop_square_dip < size.stop_dip);
        assert!(size.rest_thickness_dip < size.open_thickness_dip);
        assert!(size.rest_length_dip > size.rest_thickness_dip);
        for alpha in [
            size.rest_alpha,
            size.rest_outline_alpha,
            size.open_alpha,
            size.open_outline_alpha,
            size.hover_alpha,
            size.pressed_alpha,
            size.stop_alpha,
        ] {
            assert!((0.0..=1.0).contains(&alpha), "{alpha}");
        }
        assert!(size.close_grace_ms > 0 && size.zone_dip > 0.0);
        // The scroll bar of a maximized window, 17 DIPs, stays clear.
        assert!(size.edge_dip > 17.0);
        assert!(size.raise_cooldown_ms > 0 && size.raise_limit > 0);
    }

    // spec: recording R40. docs/brand/colours.md: the pill's ink and dots are dark-mode brand tokens.
    #[test]
    fn the_pill_draws_in_the_dark_brand_colours() {
        assert_eq!(colour("text"), 0xF7F3EE);
        assert_eq!(colour("recording"), 0xFF4D5E);
        assert_eq!(colour("muted"), 0xA6A1B8);
    }

    fn at(paused: bool, elapsed_ms: u64) -> Model {
        Model {
            paused,
            elapsed_ms,
            resuming: false,
            saving: false,
        }
    }

    /// A surface that counts what the pill does with it; dropping it counts as releasing the window.
    struct Fake {
        log: Rc<RefCell<Vec<String>>>,
    }

    impl Surface for Fake {
        fn update(&mut self, model: Option<&Model>) {
            self.log.borrow_mut().push(match model {
                Some(model) => format!("update {} {}", model.paused, model.elapsed_ms),
                None => "update rest".into(),
            });
        }

        fn ready(&mut self, id: &str) {
            self.log.borrow_mut().push(format!("ready {id}"));
        }

        fn prompt(&mut self, offer: Option<&Offer>) {
            let name = match offer {
                Some(Offer::Meeting(app)) => app.clone(),
                Some(Offer::Event { ids, .. }) => ids.join(","),
                Some(Offer::Stopped { note, .. }) => note.clone(),
                None => "none".into(),
            };
            self.log.borrow_mut().push(format!("prompt {name}"));
        }
    }

    impl Drop for Fake {
        fn drop(&mut self) {
            self.log.borrow_mut().push("release".into());
        }
    }

    // spec: recording R40
    // spec: detection R4
    #[test]
    fn replacement_rejects_the_previous_press_invoke_and_timer() {
        use super::{
            current_prompt_token, next_prompt_token, prompt_action_matches, prompt_timer_matches,
            take_current_offer,
        };
        let zoom = Some((Offer::Meeting("Zoom".into()), false));
        let event = Some((
            Offer::Event {
                ids: vec!["later".into()],
                line: "Later".into(),
            },
            false,
        ));
        let a = next_prompt_token().unwrap();
        let b = next_prompt_token().unwrap();
        assert_ne!(a, b);
        // Press/Invoke for A may run only while A is current and drawn.
        assert!(prompt_action_matches(current_prompt_token(&zoom, a), a, a));
        for command in [
            Command::RecordMeeting,
            Command::NotNow,
            Command::Open,
            Command::LastNote,
        ] {
            // B replaced A before redraw, before release, or after a queued RUN.
            assert!(
                !prompt_action_matches(current_prompt_token(&event, b), a, a),
                "{command:?}"
            );
            assert!(
                !prompt_action_matches(current_prompt_token(&event, b), b, a),
                "{command:?}"
            );
            assert!(
                prompt_action_matches(current_prompt_token(&event, b), b, b),
                "{command:?}"
            );
        }
        let mut replacement = event.clone();
        assert_eq!(take_current_offer(&mut replacement, b, b, a), None);
        assert_eq!(
            replacement, event,
            "stale Record or Dismiss cannot consume B"
        );
        assert_eq!(take_current_offer(&mut replacement, b, a, a), None);
        assert_eq!(replacement, event, "A's still-drawn UI cannot act on B");
        assert_eq!(take_current_offer(&mut replacement, b, b, b), event);
        assert_eq!(replacement, None);
        assert!(!prompt_timer_matches(current_prompt_token(&event, b), a));
        assert!(prompt_timer_matches(current_prompt_token(&event, b), b));
        // Dismiss B, then a new episode of the same app gets its own generation.
        assert!(!prompt_action_matches(current_prompt_token(&None, b), b, b));
        assert!(!prompt_timer_matches(current_prompt_token(&None, b), b));
        let c = next_prompt_token().unwrap();
        assert_ne!(a, c);
        assert!(!prompt_action_matches(current_prompt_token(&zoom, c), c, a));
        assert!(prompt_action_matches(current_prompt_token(&zoom, c), c, c));
        assert!(
            prompt_action_matches(0, 0, 0),
            "ordinary recording controls remain available"
        );
        assert!(!prompt_timer_matches(0, 0));
    }

    // spec: recording R40
    #[test]
    fn hidden_calls_mode_has_no_rest_surface_and_never_lingers_into_recording() {
        let log = Rc::new(RefCell::new(Vec::new()));
        let mut island = Island {
            surface: None,
            model: None,
            mode: PillMode::Hidden,
        };
        let open = |_: Option<&Model>| {
            log.borrow_mut().push("open rest".into());
            Some(Fake {
                log: Rc::clone(&log),
            })
        };
        let offer_open = |offer: &Offer| {
            log.borrow_mut()
                .push(format!("open offer {}", offer.line()));
            Some(Fake {
                log: Rc::clone(&log),
            })
        };
        island.switch(PillMode::Calls, open);
        island.report(None, open);
        assert!(island.surface.is_none());
        island.prompt(Some(&Offer::Meeting("Zoom".into())), offer_open);
        assert!(island.surface.is_some());
        island.ready("unused");
        island.report(Some(at(false, 0)), open);
        assert!(island.surface.is_none());
        island.prompt(Some(&Offer::Meeting("Teams".into())), offer_open);
        assert!(island.surface.is_none());
        island.report(None, open);
        assert!(island.surface.is_none());
        island.switch(PillMode::Hidden, open);
        island.prompt(Some(&Offer::Meeting("Meet".into())), offer_open);
        assert!(island.surface.is_none());
        island.switch(PillMode::Always, open);
        assert!(island.surface.is_some());
        assert!(
            log.borrow()
                .iter()
                .any(|line| line.starts_with("open offer"))
        );
        assert_eq!(
            log.borrow()
                .iter()
                .filter(|line| line.as_str() == "open rest")
                .count(),
            1
        );
    }

    // spec: recording R40
    #[test]
    fn the_switch_makes_and_releases_the_pill_and_reports_update_it() {
        let log = Rc::new(RefCell::new(Vec::new()));
        let mut island = Island {
            surface: None,
            model: None,
            mode: PillMode::Hidden,
        };
        let open = |model: Option<&Model>| {
            log.borrow_mut().push(match model {
                Some(model) => format!("open {} {}", model.paused, model.elapsed_ms),
                None => "open rest".into(),
            });
            Some(Fake {
                log: Rc::clone(&log),
            })
        };
        // The launch with the switch on.
        island.switch(PillMode::Always, open);
        island.report(Some(at(false, 0)), open);
        island.report(Some(at(true, 1000)), open);
        island.report(None, open);
        // Off releases it at once; a recording meanwhile makes nothing.
        island.switch(PillMode::Hidden, open);
        island.report(Some(at(false, 0)), open);
        island.report(Some(at(false, 1000)), open);
        // On during the recording shows it at once; Quit releases it.
        island.switch(PillMode::Always, open);
        island.switch(PillMode::Hidden, open);
        assert_eq!(
            *log.borrow(),
            [
                "open rest",
                "update false 0",
                "update true 1000",
                "update rest",
                "release",
                "open false 1000",
                "release"
            ]
        );
        assert!(island.surface.is_none(), "nothing is held once off");
    }

    // spec: recording R40
    #[test]
    fn a_window_that_could_not_be_made_is_tried_again_at_the_next_report() {
        let opened = Rc::new(RefCell::new(0));
        let mut island = Island::<Fake> {
            surface: None,
            model: None,
            mode: PillMode::Hidden,
        };
        let failing = |_: Option<&Model>| {
            *opened.borrow_mut() += 1;
            None
        };
        island.switch(PillMode::Always, failing);
        island.report(Some(at(false, 0)), failing);
        island.report(None, failing);
        assert_eq!(*opened.borrow(), 3);
        assert!(island.surface.is_none());
    }

    // spec: recording R40
    #[test]
    fn timers_run_only_while_something_moves_or_she_shows() {
        use Look::{Open, Recording, Rest};
        // (look, paused, motion, springing) -> (frames, blink, level)
        let cases = [
            ((Rest, false, true, false), (false, false, false)),
            ((Rest, false, true, true), (true, false, false)),
            ((Open, false, true, false), (false, true, false)),
            ((Open, false, true, true), (true, false, false)),
            ((Recording, false, true, false), (false, true, true)),
            ((Recording, true, true, false), (false, true, false)),
            ((Recording, false, false, false), (false, false, false)),
            ((Open, false, false, true), (false, false, false)),
        ];
        for ((look, paused, motion, springing), want) in cases {
            assert_eq!(
                motion_timers(look, paused, motion, springing),
                want,
                "{look:?} paused {paused} motion {motion} springing {springing}"
            );
        }
    }

    // spec: recording R40
    #[test]
    fn a_spring_starts_lands_and_turns_back_from_where_it_is() {
        use super::{SpringStep, spring_step};
        use Look::{Open, Recording, Rest};
        assert_eq!(spring_step(Rest, None, Rest), SpringStep::Still);
        assert_eq!(
            spring_step(Rest, None, Open),
            SpringStep::Start,
            "the pointer comes"
        );
        assert_eq!(
            spring_step(Rest, Some((Open, false)), Open),
            SpringStep::Keep
        );
        assert_eq!(
            spring_step(Rest, Some((Open, true)), Open),
            SpringStep::Land
        );
        assert_eq!(
            spring_step(Open, None, Rest),
            SpringStep::Start,
            "the pointer goes"
        );
        // The pointer comes back while the pill closes: the open look is still the one drawn whole, but the capsule
        // is part way to the bar, so a new spring starts from there instead of the pill snapping open.
        assert_eq!(
            spring_step(Open, Some((Rest, false)), Open),
            SpringStep::Start
        );
        assert_eq!(
            spring_step(Open, Some((Rest, false)), Recording),
            SpringStep::Start,
            "Record while it closes"
        );
    }

    // spec: recording R40
    #[test]
    fn the_spring_overshoots_a_little_and_lands() {
        assert!(spring(0.0).abs() < 1e-6);
        assert!((spring(1.0) - 1.0).abs() < 1e-6);
        let peak = (0..=100)
            .map(|i| spring(i as f32 / 100.0))
            .fold(0.0, f32::max);
        assert!(peak > 1.05 && peak < 1.15, "{peak}");
        let at = |look| layout(look, false, rect([0, 0, 1920, 1040]), 96, size(), 0.0, 0.0);
        let (rest, open) = (at(Look::Rest), at(Look::Open));
        assert_eq!(springing(&rest, &open, 0.0).window, rest.window);
        assert_eq!(springing(&rest, &open, 1.0).window, open.window);
        let landed = springing(&rest, &open, 1.0).capsule;
        for (got, want) in [
            (landed.left, open.capsule.left),
            (landed.top, open.capsule.top),
            (landed.right, open.capsule.right),
            (landed.bottom, open.capsule.bottom),
        ] {
            assert!((got - want).abs() < 1e-3, "{got} {want}");
        }
        assert!(
            springing(&rest, &open, 0.5).parts.is_empty(),
            "the parts come at the end"
        );
        // The window keeps its right edge, off the scroll bar.
        assert_eq!(springing(&rest, &open, 1.1).window.right, open.window.right);
    }

    // spec: recording R40
    #[test]
    fn the_wave_moves_in_steps_and_a_blink_waits_its_range() {
        assert_eq!(wave_step(0.0), 0.0);
        assert_eq!(wave_step(0.52), 0.5);
        assert_eq!(wave_step(0.53), 0.55);
        assert_eq!(wave_step(3.0), 1.0);
        let t = timings();
        let (mut seed, mut waits) = (7, Vec::new());
        for _ in 0..200 {
            let (wait, next) = blink_wait(seed, t);
            assert!((t.blink_min_ms..=t.blink_max_ms).contains(&wait), "{wait}");
            waits.push(wait);
            seed = next;
        }
        waits.sort_unstable();
        waits.dedup();
        assert!(waits.len() > 50, "the waits spread");
    }

    // spec: recording R40
    #[test]
    fn every_command_a_button_posts_comes_back_from_its_index() {
        for command in Command::ALL {
            assert_eq!(Command::ALL.get(index(command)), Some(&command));
        }
    }

    // spec: recording R40
    #[test]
    fn the_window_is_layered_never_activated_and_left_out_of_screen_capture() {
        // SAFETY: plain calls on a window this test makes, never shows and destroys.
        unsafe {
            let instance = GetModuleHandleW(None).unwrap().into();
            let hwnd = make_window(instance, "pill test").unwrap();
            let styles = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
            let mut affinity = 0;
            let read = GetWindowDisplayAffinity(hwnd, &mut affinity);
            DestroyWindow(hwnd).unwrap();
            read.unwrap();
            for style in [
                WS_EX_LAYERED,
                WS_EX_NOACTIVATE,
                WS_EX_TOOLWINDOW,
                WS_EX_TOPMOST,
            ] {
                assert_ne!(styles & style.0, 0, "{style:?}");
            }
            assert_eq!(affinity, WDA_EXCLUDEFROMCAPTURE.0);
        }
    }

    /// The cargo target folder: `CARGO_TARGET_DIR`, else the one this test runs from.
    fn target_dir() -> PathBuf {
        std::env::var_os("CARGO_TARGET_DIR").map_or_else(
            || {
                let exe = std::env::current_exe().unwrap();
                // Cargo marks the folder; how deep a test lies in it changes with Cargo's version.
                let marked = |folder: &&Path| folder.join("CACHEDIR.TAG").is_file();
                exe.ancestors().find(marked).unwrap().to_path_buf()
            },
            PathBuf::from,
        )
    }

    /// The pixel at a point of the window, as B, G, R and premultiplied A.
    fn pixel(bytes: &[u8], width: i32, x: f32, y: f32) -> [u8; 4] {
        let at = ((y as i32 * width + x as i32) * 4) as usize;
        bytes[at..at + 4].try_into().unwrap()
    }

    fn centre(at: D2D_RECT_F) -> (f32, f32) {
        ((at.left + at.right) / 2.0, (at.top + at.bottom) / 2.0)
    }

    fn part(layout: &Layout, wanted: Part) -> D2D_RECT_F {
        layout
            .parts
            .iter()
            .find(|(part, _)| *part == wanted)
            .unwrap()
            .1
    }

    // spec: recording R40
    #[test]
    fn each_look_draws_into_pixels_without_a_window() {
        let folder = target_dir().join("pill-looks");
        std::fs::create_dir_all(&folder).unwrap();
        let scene = |look, model: Option<Model>, hot, contrast, dpi| Scene {
            look,
            model,
            hot,
            pressed: None,
            contrast,
            work: rect([0, 0, 1920, 1040]),
            dpi,
            blinking: false,
            level: 0.0,
            spring: None,
            ready: (0.0, true),
            card: None,
        };
        let looks = [
            ("rest", scene(Look::Rest, None, None, false, 192)),
            ("open", scene(Look::Open, None, None, false, 192)),
            (
                "open-record-hovered",
                scene(Look::Open, None, Some(Command::Record), false, 192),
            ),
            (
                "recording",
                scene(Look::Recording, Some(at(false, 61_000)), None, false, 192),
            ),
            (
                "recording-hours",
                scene(
                    Look::Recording,
                    Some(at(false, 3_725_000)),
                    None,
                    false,
                    192,
                ),
            ),
            (
                "paused-resume-hovered",
                scene(
                    Look::Recording,
                    Some(at(true, 61_000)),
                    Some(Command::Resume),
                    false,
                    192,
                ),
            ),
            ("contrast-rest", scene(Look::Rest, None, None, true, 192)),
            (
                "contrast-open-hovered",
                scene(Look::Open, None, Some(Command::Open), true, 192),
            ),
            (
                "contrast-recording",
                scene(Look::Recording, Some(at(false, 61_000)), None, true, 192),
            ),
            ("open-100", scene(Look::Open, None, None, false, 96)),
            (
                "recording-card",
                Scene {
                    card: Some(super::Card {
                        line: Some(
                            "so the plan for next week is to ship the pill and then the card"
                                .into(),
                        ),
                        sources: vec![
                            (s::record_source_microphone(), 0.4, true),
                            (
                                s::tray_source(&s::record_source_system(), &s::record_source_off()),
                                0.0,
                                false,
                            ),
                        ],
                        warnings: vec![
                            s::notes_warning_interrupted(&s::record_source_microphone()),
                        ],
                        button: Command::LastNote,
                    }),
                    ..scene(Look::Recording, Some(at(false, 61_000)), None, false, 192)
                },
            ),
            (
                "prompt",
                Scene {
                    card: Some(super::prompt_card(&super::Offer::Meeting("Zoom".into()))),
                    ..scene(Look::Prompt, None, None, false, 192)
                },
            ),
            (
                "contrast-prompt",
                Scene {
                    card: Some(super::prompt_card(&super::Offer::Meeting(
                        "Microsoft Teams".into(),
                    ))),
                    ..scene(Look::Prompt, None, Some(Command::RecordMeeting), true, 192)
                },
            ),
            ("ready", scene(Look::Ready, None, None, false, 192)),
            ("contrast-ready", scene(Look::Ready, None, None, true, 192)),
        ];
        // SAFETY: a plain factory call.
        let factory =
            unsafe { super::D2D1CreateFactory(super::D2D1_FACTORY_TYPE_SINGLE_THREADED, None) }
                .unwrap();
        for (file, scene) in &looks {
            let (layout, pixels) = render(scene, size(), &factory).unwrap();
            let bytes = pixels.bytes();
            let width = pixels.width;
            assert_eq!(
                (width, pixels.height),
                (
                    layout.window.right - layout.window.left,
                    layout.window.bottom - layout.window.top
                ),
                "{file}"
            );
            // The zone takes the pointer and shows nothing: alpha 1, no colour.
            assert_eq!(pixel(bytes, width, 0.0, 0.0), [0, 0, 0, 1], "{file}: zone");
            let (x, y) = centre(layout.capsule);
            let inside = pixel(bytes, width, x, y);
            if scene.contrast {
                assert_eq!(inside[3], 255, "{file}: a contrast theme's pill is opaque");
            } else if scene.look == Look::Rest {
                let expected = (size().rest_alpha * 255.0).round() as i32;
                assert!(
                    (i32::from(inside[3]) - expected).abs() <= 1,
                    "{file}: {inside:?}"
                );
            }
            if let Some(model) = &scene.model {
                // The dot's middle is the brand's dark recording or muted colour, or the theme's.
                let (x, y) = centre(part(&layout, Part::Dot));
                let [b, g, r, a] = pixel(bytes, width, x, y);
                assert_eq!(a, 255, "{file}: dot");
                if !scene.contrast {
                    let rgb = (u32::from(r) << 16) | (u32::from(g) << 8) | u32::from(b);
                    assert_eq!(rgb, colour(dot(model.paused)), "{file}: dot");
                }
                // The clock lies inside its capsule.
                let text = part(&layout, Part::Clock);
                assert!(
                    text.left >= layout.capsule.left && text.right <= layout.capsule.right,
                    "{file}: clock"
                );
            }
            // The mascot's body below her eyes is opaque: her gradient's warm colour, or the theme's text colour.
            if let Some(&(_, at)) = layout.parts.iter().find(|(part, _)| *part == Part::Mascot) {
                let (x, _) = centre(at);
                let [b, g, r, a] = pixel(bytes, width, x, at.top + (at.bottom - at.top) * 0.75);
                assert_eq!(a, 255, "{file}: mascot");
                if scene.contrast {
                    let text = d2d_colour(Tint {
                        paint: Paint::System(COLOR_WINDOWTEXT),
                        alpha: 1.0,
                    });
                    let channel = |c: f32| (c * 255.0).round() as u8;
                    assert_eq!(
                        [r, g, b],
                        [channel(text.r), channel(text.g), channel(text.b)],
                        "{file}: mascot"
                    );
                } else {
                    assert!(r > g && g > b, "{file}: mascot {r} {g} {b}");
                }
            } else {
                assert_eq!(
                    scene.look,
                    Look::Rest,
                    "{file}: the open capsule shows the mascot"
                );
            }
            // A button under the pointer shows a fill inside its disc, beside its icon.
            for &(part, at) in &layout.parts {
                if let Part::Button(command) = part
                    && !scene.contrast
                    && command != Command::Stop
                {
                    let (x, _) = centre(at);
                    let [b, g, r, _] = pixel(bytes, width, x, at.top + (at.bottom - at.top) * 0.1);
                    let lit = b > 0 || g > 0 || r > 0;
                    assert_eq!(lit, scene.hot == Some(command), "{file}: {command:?}");
                }
            }
            png(
                &folder.join(format!("{file}.png")),
                width,
                pixels.height,
                bytes,
            );
        }
    }

    /// Writes premultiplied B, G, R, A pixels as an uncompressed PNG, which needs no encoder, laid over a light top
    /// half and a dark bottom half, as wallpapers would show the see-through pill.
    fn png(path: &Path, width: i32, height: i32, bgra: &[u8]) {
        let mut raw = Vec::new();
        for (y, row) in bgra.chunks(width as usize * 4).enumerate() {
            raw.push(0); // no filter
            let back: u32 = if (y as i32) < height / 2 { 0xF0 } else { 0x30 };
            for px in row.chunks(4) {
                let over =
                    |c: u8| (u32::from(c) + back * (255 - u32::from(px[3])) / 255).min(255) as u8;
                raw.extend([over(px[2]), over(px[1]), over(px[0])]);
            }
        }
        let mut zlib = vec![0x78, 0x01];
        let mut blocks = raw.chunks(65_535).peekable();
        while let Some(block) = blocks.next() {
            zlib.push(u8::from(blocks.peek().is_none()));
            let length = block.len() as u16;
            zlib.extend(length.to_le_bytes());
            zlib.extend((!length).to_le_bytes());
            zlib.extend(block);
        }
        let (mut a, mut b) = (1u32, 0u32);
        for &byte in &raw {
            a = (a + u32::from(byte)) % 65_521;
            b = (b + a) % 65_521;
        }
        zlib.extend(((b << 16) | a).to_be_bytes());
        let mut out = b"\x89PNG\r\n\x1a\n".to_vec();
        let mut chunk = |kind: &[u8], data: &[u8]| {
            out.extend((data.len() as u32).to_be_bytes());
            let mut body = kind.to_vec();
            body.extend(data);
            out.extend(&body);
            out.extend(crc32(&body).to_be_bytes());
        };
        let mut header = (width as u32).to_be_bytes().to_vec();
        header.extend((height as u32).to_be_bytes());
        header.extend([8, 2, 0, 0, 0]); // 8-bit RGB
        chunk(b"IHDR", &header);
        chunk(b"IDAT", &zlib);
        chunk(b"IEND", &[]);
        std::fs::write(path, out).unwrap();
    }

    fn crc32(data: &[u8]) -> u32 {
        let mut crc = !0u32;
        for &byte in data {
            crc ^= u32::from(byte);
            for _ in 0..8 {
                crc = if crc & 1 != 0 {
                    (crc >> 1) ^ 0xEDB8_8320
                } else {
                    crc >> 1
                };
            }
        }
        !crc
    }

    // spec: calendar R12
    #[test]
    fn a_meeting_apps_end_takes_its_own_prompt_away_and_leaves_a_heads_up() {
        let meeting = Offer::Meeting("Zoom".into());
        let event = Offer::Event {
            ids: vec!["e1".into()],
            line: "Starting soon · Sync".into(),
        };
        assert!(keeps(Some(&event), None));
        assert!(!keeps(Some(&meeting), None));
        assert!(!keeps(None, None));
        assert!(
            !keeps(Some(&event), Some(&meeting)),
            "a new offer replaces it"
        );

        // The same while both wait for the main thread.
        let mut pending = Pending::default();
        queue(&mut pending, Some(event.clone()));
        queue(&mut pending, None);
        assert_eq!(pending.prompt, Some(Some(event.clone())));
        queue(&mut pending, Some(meeting.clone()));
        queue(&mut pending, None);
        assert_eq!(pending.prompt, Some(None));
    }

    // spec: note R25 calendar R12
    #[test]
    fn a_stop_shows_on_the_pill_but_never_over_a_heads_up_which_a_notification_tells_instead() {
        let meeting = Offer::Meeting("Zoom".into());
        let event = Offer::Event {
            ids: vec!["e1".into()],
            line: "Starting soon · Sync".into(),
        };
        let stop = Offer::Stopped {
            note: "n1".into(),
            line: "Stopped by itself: the call ended at 11:42.".into(),
        };
        assert!(keeps(Some(&event), Some(&stop)), "the heads-up stays");
        assert!(
            !keeps(Some(&meeting), Some(&stop)),
            "a meeting's prompt gives way"
        );
        assert!(!keeps(None, Some(&stop)));

        // While they wait for the main thread, in either order: the heads-up stays queued and the stop is given back,
        // for a notification.
        let mut pending = Pending::default();
        queue(&mut pending, Some(event.clone()));
        assert_eq!(queue(&mut pending, Some(stop.clone())), Some(stop.clone()));
        assert_eq!(pending.prompt, Some(Some(event.clone())));
        let mut pending = Pending::default();
        assert_eq!(queue(&mut pending, Some(stop.clone())), None);
        assert_eq!(
            queue(&mut pending, Some(event.clone())),
            Some(stop.clone()),
            "the heads-up displaces the queued stop, which a notification tells"
        );
        assert_eq!(pending.prompt, Some(Some(event.clone())));
        // Any other offer, or a meeting app's end, that displaces a queued stop gives it back too.
        for other in [Some(meeting.clone()), None] {
            let mut pending = Pending::default();
            queue(&mut pending, Some(stop.clone()));
            assert_eq!(queue(&mut pending, other.clone()), Some(stop.clone()));
            assert_eq!(pending.prompt, Some(other));
        }
        let mut pending = Pending::default();
        queue(&mut pending, Some(meeting));
        assert_eq!(queue(&mut pending, Some(stop.clone())), None);
        assert_eq!(pending.prompt, Some(Some(stop.clone())));
        assert_eq!(
            prompt_card(&stop).button,
            Command::LastNote,
            "its card opens the note"
        );
        assert_eq!(prompt_card(&event).button, Command::RecordMeeting);
    }

    // spec: calendar R12
    #[test]
    fn a_heads_up_of_meetings_starting_together_opens_delia_on_their_list() {
        let together = Offer::Event {
            ids: vec!["e1".into(), "e2".into()],
            line: "Starting soon · Sync, Review".into(),
        };
        let card = prompt_card(&together);
        assert_eq!(card.line.as_deref(), Some("Starting soon · Sync, Review"));
        assert_eq!(
            card.button,
            Command::Open,
            "Home has Record for each of them"
        );
    }

    // spec: note R25
    #[test]
    fn open_note_takes_the_stops_line_away_with_its_note_only_when_it_shows() {
        let stop = || {
            Some((
                Offer::Stopped {
                    note: "n1".into(),
                    line: "Stopped by itself: the call ended at 11:42.".into(),
                },
                false,
            ))
        };
        let mut prompt = stop();
        assert_eq!(take_stopped(false, &mut prompt), Some("n1".into()));
        assert_eq!(prompt, None, "the line goes");
        let mut prompt = stop();
        assert_eq!(
            take_stopped(true, &mut prompt),
            None,
            "a recording's card is shown"
        );
        assert_eq!(prompt, stop());
        let meeting = Some((Offer::Meeting("Zoom".into()), false));
        let mut prompt = meeting.clone();
        assert_eq!(take_stopped(false, &mut prompt), None);
        assert_eq!(prompt, meeting, "another prompt stays");
    }
}
