// Spec: docs/specs/recording.md
//! The island (recording R40): a small pill at the top centre of one monitor while a recording runs, paused or not,
//! with a red dot, or "Paused", the elapsed time, and Pause or Resume and Stop. It is a borderless, topmost tool window
//! that never activates. Direct2D draws its background, dot and clock; the two buttons are real Win32 BUTTON windows,
//! which screen readers reach by name through their MSAA and UI Automation proxies. The window and everything it
//! draws with are made at the first report of a recording and destroyed at the report at rest, so at rest nothing of
//! it exists. It changes only at the recorder's reports, every `monitorIntervalMs`, and runs no timer of its own.

use crate::strings::s;
use crate::tray::{self, Command};
use delia_core::log::log;
use delia_core::markdown::clock;
use delia_notes::RecorderStatus;
use serde::Deserialize;
use std::cell::RefCell;
use std::io;
use std::sync::{Mutex, OnceLock};
use tauri::AppHandle;
use windows::Win32::Foundation::{
    COLORREF, D2DERR_RECREATE_TARGET, ERROR_CLASS_ALREADY_EXISTS, HINSTANCE, HWND, LPARAM, LRESULT,
    POINT, RECT, WPARAM,
};
use windows::Win32::Graphics::Direct2D::Common::{
    D2D_RECT_F, D2D1_ALPHA_MODE_IGNORE, D2D1_COLOR_F, D2D1_PIXEL_FORMAT,
};
use windows::Win32::Graphics::Direct2D::{
    D2D1_DRAW_TEXT_OPTIONS_CLIP, D2D1_FACTORY_TYPE_SINGLE_THREADED, D2D1_RENDER_TARGET_PROPERTIES,
    D2D1_RENDER_TARGET_TYPE_SOFTWARE, D2D1_ROUNDED_RECT, D2D1CreateFactory, ID2D1DCRenderTarget,
    ID2D1Factory,
};
use windows::Win32::Graphics::DirectWrite::{
    DWRITE_FACTORY_TYPE_SHARED, DWRITE_FONT_STRETCH_NORMAL, DWRITE_FONT_STYLE_NORMAL,
    DWRITE_FONT_WEIGHT_SEMI_BOLD, DWRITE_MEASURING_MODE_NATURAL, DWRITE_PARAGRAPH_ALIGNMENT_CENTER,
    DWRITE_WORD_WRAPPING_NO_WRAP, DWriteCreateFactory, IDWriteFactory, IDWriteTextFormat,
};
use windows::Win32::Graphics::Dwm::{
    DWMWA_WINDOW_CORNER_PREFERENCE, DWMWCP_ROUND, DwmSetWindowAttribute,
};
use windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_B8G8R8A8_UNORM;
use windows::Win32::Graphics::Gdi::{
    BeginPaint, COLOR_GRAYTEXT, COLOR_HIGHLIGHT, COLOR_WINDOW, COLOR_WINDOWTEXT,
    CreateFontIndirectW, CreateSolidBrush, DeleteObject, EndPaint, FillRect, GetMonitorInfoW,
    GetSysColor, HBRUSH, HDC, HFONT, HMONITOR, InvalidateRect, LOGFONTW, MONITOR_DEFAULTTONEAREST,
    MONITOR_DEFAULTTOPRIMARY, MONITORINFO, MonitorFromPoint, MonitorFromWindow, PAINTSTRUCT,
    PtInRect, SYS_COLOR_INDEX,
};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::Accessibility::{HCF_HIGHCONTRASTON, HIGHCONTRASTW};
use windows::Win32::UI::Controls::SetWindowTheme;
use windows::Win32::UI::HiDpi::{
    GetDpiForMonitor, GetDpiForWindow, MDT_EFFECTIVE_DPI, SystemParametersInfoForDpi,
};
use windows::Win32::UI::Input::KeyboardAndMouse::{GetCapture, ReleaseCapture, SetCapture};
use windows::Win32::UI::Shell::{DefSubclassProc, RemoveWindowSubclass, SetWindowSubclass};
use windows::Win32::UI::WindowsAndMessaging::{
    BM_CLICK, BM_SETSTATE, BN_CLICKED, BS_PUSHBUTTON, CreateWindowExW, DefWindowProcW,
    DestroyWindow, GWLP_USERDATA, GetClientRect, GetCursorPos, GetParent, GetWindowLongPtrW, HMENU,
    HWND_TOPMOST, IDC_ARROW, LoadCursorW, MA_NOACTIVATE, NONCLIENTMETRICSW, RegisterClassExW,
    SPI_GETHIGHCONTRAST, SPI_GETNONCLIENTMETRICS, SW_SHOWNOACTIVATE, SWP_NOACTIVATE, SWP_NOZORDER,
    SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS, SendMessageW, SetWindowLongPtrW, SetWindowPos,
    SetWindowTextW, ShowWindow, SystemParametersInfoW, WA_INACTIVE, WINDOW_EX_STYLE, WINDOW_STYLE,
    WM_ACTIVATE, WM_CAPTURECHANGED, WM_COMMAND, WM_CTLCOLORBTN, WM_DISPLAYCHANGE, WM_DPICHANGED,
    WM_ERASEBKGND, WM_LBUTTONDBLCLK, WM_LBUTTONDOWN, WM_LBUTTONUP, WM_MOUSEACTIVATE, WM_NCDESTROY,
    WM_PAINT, WM_PRINTCLIENT, WM_SETFOCUS, WM_SETFONT, WM_SETTINGCHANGE, WNDCLASSEXW, WS_CHILD,
    WS_CLIPCHILDREN, WS_EX_NOACTIVATE, WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_POPUP, WS_VISIBLE,
};
use windows::core::{HRESULT, HSTRING, PCWSTR, w};
use windows_sys::Win32::System::Registry::HKEY_CURRENT_USER;

/// The island's size in DIPs, `island` in `shared/config/presence.json`.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Size {
    width_dip: u32,
    height_dip: u32,
    top_dip: u32,
    button_width_dip: u32,
    button_height_dip: u32,
    dot_dip: u32,
}

fn size() -> &'static Size {
    #[derive(Deserialize)]
    struct Presence {
        island: Size,
    }
    static SIZE: OnceLock<Size> = OnceLock::new();
    SIZE.get_or_init(|| {
        serde_json::from_str::<Presence>(include_str!("../../../../shared/config/presence.json"))
            .expect("shared/config/presence.json holds island; a test reads it")
            .island
    })
}

/// What the island shows: it exists only while a recording runs, paused or not.
#[derive(Clone, Debug, PartialEq)]
struct Model {
    paused: bool,
    elapsed_ms: u64,
}

fn model(status: &RecorderStatus) -> Option<Model> {
    status.recording.as_ref().map(|_| Model {
        paused: status.paused,
        elapsed_ms: status.elapsed_ms,
    })
}

/// The command of the first button: Pause while recording, Resume while paused.
fn toggle(model: &Model) -> Command {
    if model.paused {
        Command::Resume
    } else {
        Command::Pause
    }
}

/// The first button's text, which is its name for a screen reader.
fn toggle_text(model: &Model) -> String {
    if model.paused {
        s::record_resume()
    } else {
        s::record_pause()
    }
}

/// The dot's brand colour token: `recording` while recording, `muted` while paused.
fn dot(model: &Model) -> &'static str {
    if model.paused { "muted" } else { "recording" }
}

/// The text beside the dot: the elapsed time, after "Paused" while paused.
fn label(model: &Model) -> String {
    if model.paused {
        s::tray_paused(&clock(model.elapsed_ms))
    } else {
        clock(model.elapsed_ms)
    }
}

/// The window's name, which a screen reader reads: "Recording 1:01" or "Paused 1:01", as the tray menu says it.
fn name(model: &Model) -> String {
    if model.paused {
        s::tray_paused(&clock(model.elapsed_ms))
    } else {
        s::tray_recording(&clock(model.elapsed_ms))
    }
}

/// DIPs in physical pixels at `dpi`, rounded to the nearest.
fn px(dip: u32, dpi: u32) -> i32 {
    ((dip * dpi + 48) / 96) as i32
}

/// The island's rectangle in physical pixels: `size` at `dpi`, centred at the top of the work area `work`.
fn place(work: RECT, dpi: u32, size: &Size) -> RECT {
    let (width, height) = (px(size.width_dip, dpi), px(size.height_dip, dpi));
    let left = work.left + (work.right - work.left - width) / 2;
    let top = work.top + px(size.top_dip, dpi);
    RECT {
        left,
        top,
        right: left + width,
        bottom: top + height,
    }
}

/// The two buttons' rectangles in the island's client pixels at `dpi`: Pause or Resume, then Stop, at the right end,
/// with the margin above and below them also between them and at the end.
fn buttons(dpi: u32, size: &Size) -> [RECT; 2] {
    let (width, height) = (px(size.width_dip, dpi), px(size.height_dip, dpi));
    let (button_width, button_height) = (
        px(size.button_width_dip, dpi),
        px(size.button_height_dip, dpi),
    );
    let margin = (height - button_height) / 2;
    let at = |right: i32| RECT {
        left: right - button_width,
        top: margin,
        right,
        bottom: margin + button_height,
    };
    let stop = at(width - margin);
    [at(stop.left - margin), stop]
}

/// A brand colour token of the light or dark mode (`shared/brand/tokens/delia-colours.json`), as 0xRRGGBB.
fn colour(light: bool, token: &str) -> u32 {
    static TOKENS: OnceLock<serde_json::Value> = OnceLock::new();
    let tokens = TOKENS.get_or_init(|| {
        serde_json::from_str(include_str!(
            "../../../../shared/brand/tokens/delia-colours.json"
        ))
        .expect("the brand colour tokens; a test reads them")
    });
    let hex = tokens["tokens"][if light { "light" } else { "dark" }][token]
        .as_str()
        .expect("a brand colour token; a test reads each one the island uses");
    u32::from_str_radix(hex.trim_start_matches('#'), 16).expect("#RRGGBB")
}

fn d2d_colour(rgb: u32) -> D2D1_COLOR_F {
    let channel = |shift: u32| ((rgb >> shift) & 0xFF) as f32 / 255.0;
    D2D1_COLOR_F {
        r: channel(16),
        g: channel(8),
        b: channel(0),
        a: 1.0,
    }
}

/// GDI's 0x00BBGGRR.
fn colorref(rgb: u32) -> COLORREF {
    COLORREF(((rgb & 0xFF) << 16) | (rgb & 0xFF00) | ((rgb >> 16) & 0xFF))
}

/// Whether Windows' app mode is light: `AppsUseLightTheme` under `HKCU\...\Themes\Personalize`, the mode Delia's
/// window follows. A value that cannot be read is light, Windows' own default.
fn light(value: io::Result<Option<(u32, Vec<u8>)>>) -> bool {
    match value {
        Ok(Some((_, bytes))) => bytes.iter().any(|&byte| byte != 0),
        _ => true,
    }
}

fn app_mode_is_light() -> bool {
    light(crate::system::read(
        HKEY_CURRENT_USER,
        r"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
        "AppsUseLightTheme",
    ))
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

/// Where a part of the island takes its colour: a brand token of the app mode, or one of Windows' system colours.
enum Paint {
    Token(&'static str),
    System(SYS_COLOR_INDEX),
}

/// The colours of the island's background, clock and dot.
struct Palette {
    background: Paint,
    text: Paint,
    dot: Paint,
}

/// The island's colours: the brand tokens, or in a contrast theme its window and text colours, with the dot in its
/// highlight colour while recording and its disabled-text colour while paused.
fn palette(contrast: bool, model: &Model) -> Palette {
    if contrast {
        Palette {
            background: Paint::System(COLOR_WINDOW),
            text: Paint::System(COLOR_WINDOWTEXT),
            dot: Paint::System(if model.paused {
                COLOR_GRAYTEXT
            } else {
                COLOR_HIGHLIGHT
            }),
        }
    } else {
        Palette {
            background: Paint::Token("bg"),
            text: Paint::Token("text"),
            dot: Paint::Token(dot(model)),
        }
    }
}

/// Whether the buttons take Explorer's dark visual style, `DarkMode_Explorer`: in dark mode, but never in a contrast
/// theme, where Windows' own style draws them in the theme's colours. The dark style is undocumented and made for dark
/// mode.
fn dark_buttons(contrast: bool, light: bool) -> bool {
    !contrast && !light
}

/// A paint as 0xRRGGBB: a token of the light or dark mode, or the system colour as Windows has it now.
fn rgb(paint: Paint, light: bool) -> u32 {
    match paint {
        Paint::Token(token) => colour(light, token),
        // SAFETY: a plain read of a system colour. GDI's 0x00BBGGRR, swapped back as `colorref` swaps, is 0xRRGGBB.
        Paint::System(index) => colorref(unsafe { GetSysColor(index) }).0,
    }
}

/// The island's window, as `Island` drives it; dropping it releases the window and everything it draws with.
trait Surface {
    fn update(&mut self, model: &Model);
}

/// The island's one window, made when a recording starts and released when it ends.
struct Island<S> {
    surface: Option<S>,
}

impl<S: Surface> Island<S> {
    /// Follows a recorder report: `open` makes the window for the first report of a recording, later reports update
    /// it, and the report at rest drops it. A window that could not be made is tried again at the next report.
    fn follow(&mut self, model: Option<&Model>, open: impl FnOnce(&Model) -> Option<S>) {
        match (model, &mut self.surface) {
            (None, surface) => *surface = None,
            (Some(model), Some(surface)) => surface.update(model),
            (Some(model), surface @ None) => *surface = open(model),
        }
    }
}

/// The newest report not yet shown: `Some(None)` is a report at rest.
static PENDING: Mutex<Option<Option<Model>>> = Mutex::new(None);

thread_local! {
    /// The island, on the main thread, which owns its window and runs its messages.
    static ISLAND: RefCell<Island<Window>> = const { RefCell::new(Island { surface: None }) };
}

/// A recorder report (R40): the island follows it on the main thread.
pub(crate) fn recorder(app: &AppHandle, status: &RecorderStatus) {
    *PENDING.lock().unwrap() = Some(model(status));
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || {
        ISLAND.with(|island| {
            // A render already running on this thread takes the newest report in its own loop.
            let Ok(mut island) = island.try_borrow_mut() else {
                return;
            };
            loop {
                let Some(model) = PENDING.lock().unwrap().take() else {
                    break;
                };
                island.follow(model.as_ref(), |model| Window::open(&handle, model));
            }
        });
    });
}

/// The control ids of the two buttons, which their clicks carry.
const TOGGLE: usize = 1;
const STOP: usize = 2;
const CLASS: PCWSTR = w!("DeliaIsland");

/// What the window holds, behind its `GWLP_USERDATA` from `create` until `WM_NCDESTROY`.
struct State {
    app: AppHandle,
    model: Model,
    light: bool,
    /// Whether a Windows contrast theme is on, read with the app mode.
    contrast: bool,
    buttons: [HWND; 2],
    /// The buttons' font, Windows' message font at the window's DPI.
    font: HFONT,
    /// The background colour for GDI: behind the buttons' rounded corners.
    background: HBRUSH,
    /// Made at the first paint and dropped when the size, scale or device changes.
    graphics: Option<Graphics>,
}

impl Drop for State {
    fn drop(&mut self) {
        // SAFETY: both handles were made for this state and nothing else uses them; a null one is refused harmlessly.
        unsafe {
            let _ = DeleteObject(self.font.into());
            let _ = DeleteObject(self.background.into());
        }
    }
}

/// The Direct2D render target and the clock's text format. The target is Direct2D's software one, drawing into the
/// window's paint DC: the island is a few hundred pixels drawn once a second, and a hardware target's Direct3D device
/// costs tens of megabytes (docs/platforms/windows.md).
struct Graphics {
    target: ID2D1DCRenderTarget,
    text: IDWriteTextFormat,
}

/// The island's window; dropping it destroys the window and its buttons, and with its state what it draws with.
struct Window {
    hwnd: HWND,
}

impl Drop for Window {
    fn drop(&mut self) {
        // SAFETY: the window is this one's, made on this thread; WM_NCDESTROY frees its state.
        unsafe {
            let _ = DestroyWindow(self.hwnd);
        }
    }
}

impl Window {
    /// The island for `model`, shown without activation on the monitor under the pointer; `None`, logged, when
    /// Windows refuses it.
    fn open(app: &AppHandle, model: &Model) -> Option<Window> {
        Window::create(app, model)
            .inspect_err(|e| {
                log(
                    "could not show the island",
                    &[("hresult", &(e.code().0 as u32))],
                )
            })
            .ok()
    }

    fn create(app: &AppHandle, model: &Model) -> windows::core::Result<Window> {
        // SAFETY: no module name asks for this program's own module.
        let instance: HINSTANCE = unsafe { GetModuleHandleW(None)? }.into();
        register(instance)?;
        let (work, dpi) = work_area(pointer_monitor())?;
        let at = place(work, dpi, size());
        // SAFETY: the class is registered, and the strings outlive the call. No WS_VISIBLE: it shows below, without
        // activation.
        let hwnd = unsafe {
            CreateWindowExW(
                WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW | WS_EX_TOPMOST,
                CLASS,
                &HSTRING::from(name(model)),
                WS_POPUP | WS_CLIPCHILDREN,
                at.left,
                at.top,
                at.right - at.left,
                at.bottom - at.top,
                None,
                None,
                Some(instance),
                None,
            )?
        };
        // From here on, an error destroys the window with its buttons.
        let window = Window { hwnd };
        let mut handles = [HWND::default(); 2];
        for (id, text) in [(TOGGLE, toggle_text(model)), (STOP, s::record_stop())] {
            // SAFETY: the parent is the window just made; the id goes in the menu handle, as a child's id does.
            let button = unsafe {
                CreateWindowExW(
                    WINDOW_EX_STYLE::default(),
                    w!("BUTTON"),
                    &HSTRING::from(text),
                    WS_CHILD | WS_VISIBLE | WINDOW_STYLE(BS_PUSHBUTTON as u32),
                    0,
                    0,
                    0,
                    0,
                    Some(hwnd),
                    Some(HMENU(id as _)),
                    Some(instance),
                    None,
                )?
            };
            // SAFETY: the button is alive and on this thread; the procedure removes itself at WM_NCDESTROY.
            if !unsafe { SetWindowSubclass(button, Some(button_proc), id, 0) }.as_bool() {
                return Err(windows::core::Error::from_thread());
            }
            handles[id - 1] = button;
        }
        let (light, contrast) = (app_mode_is_light(), contrast_is_on());
        let background = rgb(palette(contrast, model).background, light);
        let state = Box::new(RefCell::new(State {
            app: app.clone(),
            model: model.clone(),
            light,
            contrast,
            buttons: handles,
            font: HFONT::default(),
            // SAFETY: a plain solid brush, deleted with the state.
            background: unsafe { CreateSolidBrush(colorref(background)) },
            graphics: None,
        }));
        // SAFETY: the window is alive; WM_NCDESTROY takes the box back.
        unsafe { SetWindowLongPtrW(hwnd, GWLP_USERDATA, Box::into_raw(state) as isize) };
        layout(hwnd)?;
        let round = DWMWCP_ROUND;
        // SAFETY: the attribute is a DWM_WINDOW_CORNER_PREFERENCE of its own size. A window DWM refuses it for
        // stays square, which is still the island.
        unsafe {
            let _ = DwmSetWindowAttribute(
                hwnd,
                DWMWA_WINDOW_CORNER_PREFERENCE,
                (&raw const round).cast(),
                size_of_val(&round) as u32,
            );
            let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        }
        Ok(window)
    }
}

impl Surface for Window {
    fn update(&mut self, model: &Model) {
        let Some(state) = state(self.hwnd) else {
            return;
        };
        let (toggle_button, before) = {
            let Ok(mut state) = state.try_borrow_mut() else {
                return;
            };
            let before = std::mem::replace(&mut state.model, model.clone());
            (state.buttons[0], before)
        };
        // SAFETY: both windows are this island's, alive and on this thread.
        unsafe {
            if before.paused != model.paused {
                let _ = SetWindowTextW(toggle_button, &HSTRING::from(toggle_text(model)));
            }
            let _ = SetWindowTextW(self.hwnd, &HSTRING::from(name(model)));
            let _ = InvalidateRect(Some(self.hwnd), None, false);
        }
    }
}

/// Registers the island's window class, once per process.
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

/// The monitor under the pointer; the primary one when Windows gives no pointer position, as on another desktop.
fn pointer_monitor() -> HMONITOR {
    let mut point = POINT::default();
    // SAFETY: `point` is a valid out pointer. (0, 0) is always on the primary monitor.
    unsafe {
        if GetCursorPos(&mut point).is_err() {
            point = POINT::default();
        }
        MonitorFromPoint(point, MONITOR_DEFAULTTOPRIMARY)
    }
}

/// A monitor's work area, in virtual-screen pixels, and its DPI.
fn work_area(monitor: HMONITOR) -> windows::core::Result<(RECT, u32)> {
    let mut info = MONITORINFO {
        cbSize: size_of::<MONITORINFO>() as u32,
        ..Default::default()
    };
    let (mut dpi, mut dpi_y) = (0, 0);
    // SAFETY: the monitor came from Windows just now, and every out pointer is valid.
    unsafe {
        GetMonitorInfoW(monitor, &mut info).ok()?;
        GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &mut dpi, &mut dpi_y)?;
    }
    Ok((info.rcWork, dpi))
}

/// Windows' message font at `dpi`, which dialogs and their buttons use.
fn message_font(dpi: u32) -> windows::core::Result<LOGFONTW> {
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

/// The state `create` gave the window; `None` before it does and after `WM_NCDESTROY`.
fn state<'a>(hwnd: HWND) -> Option<&'a RefCell<State>> {
    // SAFETY: the value is 0 or the box `create` leaked, which lives until WM_NCDESTROY on this thread.
    unsafe { (GetWindowLongPtrW(hwnd, GWLP_USERDATA) as *const RefCell<State>).as_ref() }
}

/// The buttons' font, place and theme for the window's DPI, the app mode and a contrast theme.
fn layout(hwnd: HWND) -> windows::core::Result<()> {
    // SAFETY: the window is alive on this thread.
    let dpi = unsafe { GetDpiForWindow(hwnd) };
    // SAFETY: a font from Windows' own metrics; the state deletes it.
    let font = unsafe { CreateFontIndirectW(&message_font(dpi)?) };
    let Some(state) = state(hwnd) else {
        return Ok(());
    };
    let (handles, dark, before) = {
        let mut state = state.borrow_mut();
        let before = std::mem::replace(&mut state.font, font);
        (
            state.buttons,
            dark_buttons(state.contrast, state.light),
            before,
        )
    };
    for (button, at) in handles.into_iter().zip(buttons(dpi, size())) {
        // SAFETY: the buttons are this island's, alive and on this thread; the font outlives them, as the state
        // deletes it after they are destroyed.
        unsafe {
            SendMessageW(button, WM_SETFONT, Some(WPARAM(font.0 as usize)), None);
            let _ = SetWindowTheme(
                button,
                if dark {
                    w!("DarkMode_Explorer")
                } else {
                    PCWSTR::null()
                },
                PCWSTR::null(),
            );
            SetWindowPos(
                button,
                None,
                at.left,
                at.top,
                at.right - at.left,
                at.bottom - at.top,
                SWP_NOZORDER | SWP_NOACTIVATE,
            )?;
        }
    }
    // SAFETY: the buttons hold the new font now.
    unsafe {
        let _ = DeleteObject(before.into());
    }
    Ok(())
}

/// Places the island again at the top centre of the monitor it is on, after a display, scale, work area or theme
/// change, and draws it again for that.
fn place_again(hwnd: HWND) {
    // SAFETY: the window is alive on this thread.
    let monitor = unsafe { MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) };
    let Ok((work, dpi)) = work_area(monitor) else {
        return;
    };
    let at = place(work, dpi, size());
    let (light, contrast) = (app_mode_is_light(), contrast_is_on());
    if let Some(state) = state(hwnd)
        && let Ok(mut state) = state.try_borrow_mut()
    {
        state.light = light;
        state.contrast = contrast;
        // Made again even when neither changed: another contrast theme changes only the system colours.
        let background = rgb(palette(contrast, &state.model).background, light);
        // SAFETY: a plain solid brush; the one it replaces is no longer used.
        unsafe {
            let before = std::mem::replace(
                &mut state.background,
                CreateSolidBrush(colorref(background)),
            );
            let _ = DeleteObject(before.into());
        }
        // Made again at the next paint, at the new size and scale.
        state.graphics = None;
    }
    // SAFETY: the window is alive on this thread; it moves without activation. A new scale sends WM_DPICHANGED
    // during the move, which places it again the same way.
    unsafe {
        let _ = SetWindowPos(
            hwnd,
            Some(HWND_TOPMOST),
            at.left,
            at.top,
            at.right - at.left,
            at.bottom - at.top,
            SWP_NOACTIVATE,
        );
    }
    if let Err(e) = layout(hwnd) {
        log(
            "could not lay out the island",
            &[("hresult", &(e.code().0 as u32))],
        );
    }
    // SAFETY: as above.
    unsafe {
        let _ = InvalidateRect(Some(hwnd), None, true);
    }
}

impl Graphics {
    fn new(hwnd: HWND) -> windows::core::Result<Graphics> {
        // SAFETY: the window is alive on this thread.
        let dpi = unsafe { GetDpiForWindow(hwnd) } as f32;
        // The clock in the message font, at its size in DIPs: its height in pixels at 96 DPI.
        let font = message_font(96)?;
        // SAFETY: plain factory and resource calls; the face name is NUL-terminated and outlives the call.
        unsafe {
            let factory: ID2D1Factory = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, None)?;
            // At the window's DPI, so everything below is drawn in DIPs.
            let target = factory.CreateDCRenderTarget(&D2D1_RENDER_TARGET_PROPERTIES {
                r#type: D2D1_RENDER_TARGET_TYPE_SOFTWARE,
                pixelFormat: D2D1_PIXEL_FORMAT {
                    format: DXGI_FORMAT_B8G8R8A8_UNORM,
                    alphaMode: D2D1_ALPHA_MODE_IGNORE,
                },
                dpiX: dpi,
                dpiY: dpi,
                ..Default::default()
            })?;
            let write: IDWriteFactory = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED)?;
            let text = write.CreateTextFormat(
                PCWSTR(font.lfFaceName.as_ptr()),
                None,
                DWRITE_FONT_WEIGHT_SEMI_BOLD,
                DWRITE_FONT_STYLE_NORMAL,
                DWRITE_FONT_STRETCH_NORMAL,
                font.lfHeight.unsigned_abs() as f32,
                &HSTRING::from(s::app_language()),
            )?;
            text.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER)?;
            text.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP)?;
            Ok(Graphics { target, text })
        }
    }
}

/// Draws the background, the dot and the clock into `dc`, the window's client area. The buttons draw themselves: the
/// window clips them out.
fn draw(hwnd: HWND, dc: HDC, state: &mut State) -> windows::core::Result<()> {
    if state.graphics.is_none() {
        state.graphics = Some(Graphics::new(hwnd)?);
    }
    let Some(graphics) = &state.graphics else {
        return Ok(());
    };
    let size = size();
    let height = size.height_dip as f32;
    let (centre, radius) = (height / 2.0, size.dot_dip as f32 / 2.0);
    let palette = palette(state.contrast, &state.model);
    // At 96 DPI pixels are DIPs; the clock ends a margin before the first button.
    let first = buttons(96, size)[0];
    let text: Vec<u16> = label(&state.model).encode_utf16().collect();
    let target = &graphics.target;
    let mut client = RECT::default();
    // SAFETY: the window, the DC, the target and the text format are alive; the brushes are made before BeginDraw, so
    // every BeginDraw reaches its EndDraw.
    unsafe {
        GetClientRect(hwnd, &mut client)?;
        target.BindDC(dc, &client)?;
        let dot = target.CreateSolidColorBrush(&d2d_colour(rgb(palette.dot, state.light)), None)?;
        let ink =
            target.CreateSolidColorBrush(&d2d_colour(rgb(palette.text, state.light)), None)?;
        target.BeginDraw();
        target.Clear(Some(&d2d_colour(rgb(palette.background, state.light))));
        target.FillRoundedRectangle(
            &D2D1_ROUNDED_RECT {
                rect: D2D_RECT_F {
                    left: centre - radius,
                    top: centre - radius,
                    right: centre + radius,
                    bottom: centre + radius,
                },
                radiusX: radius,
                radiusY: radius,
            },
            &dot,
        );
        target.DrawText(
            &text,
            &graphics.text,
            &D2D_RECT_F {
                left: centre + radius + size.dot_dip as f32,
                top: 0.0,
                right: (first.left - first.top) as f32,
                bottom: height,
            },
            &ink,
            D2D1_DRAW_TEXT_OPTIONS_CLIP,
            DWRITE_MEASURING_MODE_NATURAL,
        );
        target.EndDraw(None, None)
    }
}

/// Draws into `dc`. A failure drops the graphics, made again at the next paint; a lost target asks for one now.
fn paint(hwnd: HWND, dc: HDC, state: &RefCell<State>) {
    if let Ok(mut state) = state.try_borrow_mut()
        && let Err(e) = draw(hwnd, dc, &mut state)
    {
        state.graphics = None;
        if e.code() == D2DERR_RECREATE_TARGET {
            // SAFETY: the window is alive on this thread.
            unsafe {
                let _ = InvalidateRect(Some(hwnd), None, false);
            }
        } else {
            log(
                "could not draw the island",
                &[("hresult", &(e.code().0 as u32))],
            );
        }
    }
}

/// A button was clicked: Pause, Resume or Stop, as the tray menu runs them (R36, R37).
fn clicked(hwnd: HWND, id: usize) {
    let Some((app, model)) = state(hwnd)
        .and_then(|state| state.try_borrow().ok())
        .map(|state| (state.app.clone(), state.model.clone()))
    else {
        return;
    };
    let command = match id {
        TOGGLE => toggle(&model),
        STOP => Command::Stop,
        _ => return,
    };
    tray::run(&app, command);
}

fn background(hwnd: HWND) -> Option<HBRUSH> {
    Some(state(hwnd)?.try_borrow().ok()?.background)
}

unsafe extern "system" fn window_proc(
    hwnd: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    match message {
        // A click never activates the island, on it or on a button, which passes this up.
        WM_MOUSEACTIVATE => return LRESULT(MA_NOACTIVATE as isize),
        // Neither ever happens; the log says so if one does.
        WM_ACTIVATE if (wparam.0 & 0xFFFF) as u32 != WA_INACTIVE => {
            log("the island was activated", &[]);
        }
        WM_SETFOCUS => log("the island took the focus", &[]),
        WM_PAINT => {
            if let Some(state) = state(hwnd) {
                let mut ps = PAINTSTRUCT::default();
                // SAFETY: the window is alive on this thread; BeginPaint's WM_ERASEBKGND runs before the state is
                // borrowed, and EndPaint takes the PAINTSTRUCT BeginPaint filled.
                unsafe {
                    let dc = BeginPaint(hwnd, &mut ps);
                    paint(hwnd, dc, state);
                    let _ = EndPaint(hwnd, &ps);
                }
                return LRESULT(0);
            }
        }
        // The client area drawn into another DC, as PrintWindow asks for it.
        WM_PRINTCLIENT => {
            if let Some(state) = state(hwnd) {
                paint(hwnd, HDC(wparam.0 as _), state);
                return LRESULT(0);
            }
        }
        // The background under Direct2D's, and behind the buttons' rounded corners, which themed buttons ask their
        // parent to draw.
        WM_ERASEBKGND => {
            if let Some(background) = background(hwnd) {
                let mut client = RECT::default();
                // SAFETY: the DC is the one the message carries, the window is alive.
                unsafe {
                    let _ = GetClientRect(hwnd, &mut client);
                    FillRect(HDC(wparam.0 as _), &client, background);
                }
                return LRESULT(1);
            }
        }
        WM_CTLCOLORBTN => {
            if let Some(background) = background(hwnd) {
                return LRESULT(background.0 as isize);
            }
        }
        WM_COMMAND if (wparam.0 >> 16) & 0xFFFF == BN_CLICKED as usize => {
            clicked(hwnd, wparam.0 & 0xFFFF);
            return LRESULT(0);
        }
        WM_DISPLAYCHANGE | WM_DPICHANGED | WM_SETTINGCHANGE => place_again(hwnd),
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

/// Sends the parent the click of a button, as BUTTON does.
fn click(button: HWND, id: usize) {
    // SAFETY: the button and its parent are alive on this thread.
    unsafe {
        if let Ok(parent) = GetParent(button) {
            SendMessageW(
                parent,
                WM_COMMAND,
                Some(WPARAM(((BN_CLICKED as usize) << 16) | id)),
                Some(LPARAM(button.0 as isize)),
            );
        }
    }
}

/// BUTTON's own press calls SetFocus, which activates the island's window whatever its styles. This subclass presses
/// the button itself, with the mouse captured as BUTTON does, and clicks it on release inside it.
unsafe extern "system" fn button_proc(
    button: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    id: usize,
    _data: usize,
) -> LRESULT {
    // SAFETY: every call below is on this live button, on its own thread.
    unsafe {
        match message {
            WM_LBUTTONDOWN | WM_LBUTTONDBLCLK => {
                SetCapture(button);
                SendMessageW(button, BM_SETSTATE, Some(WPARAM(1)), None);
                return LRESULT(0);
            }
            WM_LBUTTONUP => {
                let pressed = GetCapture() == button;
                let _ = ReleaseCapture();
                let mut client = RECT::default();
                let _ = GetClientRect(button, &mut client);
                let point = POINT {
                    x: i32::from((lparam.0 & 0xFFFF) as u16 as i16),
                    y: i32::from(((lparam.0 >> 16) & 0xFFFF) as u16 as i16),
                };
                if pressed && PtInRect(&client, point).as_bool() {
                    click(button, id);
                }
                return LRESULT(0);
            }
            WM_CAPTURECHANGED => {
                SendMessageW(button, BM_SETSTATE, Some(WPARAM(0)), None);
            }
            // A screen reader's Invoke sends BM_CLICK: the same click.
            BM_CLICK => {
                click(button, id);
                return LRESULT(0);
            }
            WM_SETFOCUS => log("an island button took the focus", &[]),
            WM_NCDESTROY => {
                let _ = RemoveWindowSubclass(button, Some(button_proc), id);
            }
            _ => {}
        }
        DefSubclassProc(button, message, wparam, lparam)
    }
}

#[cfg(test)]
mod tests {
    use super::{
        Island, Model, Paint, Size, Surface, buttons, clock, colorref, colour, contrast,
        dark_buttons, dot, label, light, model, name, palette, place, size, toggle, toggle_text,
    };
    use crate::strings::s;
    use delia_audio::TrackStatus;
    use delia_core::note::SourceKind;
    use delia_notes::RecorderStatus;
    use serde::Deserialize;
    use std::cell::RefCell;
    use std::rc::Rc;
    use windows::Win32::Foundation::{COLORREF, RECT};
    use windows::Win32::Graphics::Gdi::{
        COLOR_GRAYTEXT, COLOR_HIGHLIGHT, COLOR_WINDOW, COLOR_WINDOWTEXT,
    };

    /// `shared/fixtures/recording/island.json`, read strictly: an unknown key or a missing one fails.
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct Fixture {
        rules: Vec<String>,
        island: Size,
        placements: Vec<Placement>,
        buttons: Vec<Buttons>,
        models: Vec<ModelCase>,
        app_modes: Vec<AppMode>,
        contrasts: Vec<Contrast>,
        colours: Vec<Colours>,
    }

    /// Rects are `[left, top, right, bottom]` in pixels.
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct Placement {
        name: String,
        work_area: [i32; 4],
        dpi: u32,
        window: [i32; 4],
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Buttons {
        name: String,
        dpi: u32,
        toggle: [i32; 4],
        stop: [i32; 4],
    }

    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct ModelCase {
        name: String,
        status: Status,
        island: Option<Shown>,
    }

    /// A recorder report, in the shape of `tray-menu.json`.
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct Status {
        recording: Option<String>,
        elapsed_ms: u64,
        paused: bool,
        sources: Vec<Source>,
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
    }

    /// `value` is the `AppsUseLightTheme` DWORD's bytes, `null` when there is none, or `"unreadable"`.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct AppMode {
        name: String,
        value: serde_json::Value,
        light: bool,
    }

    /// `flags` is `SPI_GETHIGHCONTRAST`'s `dwFlags`, `null` when they cannot be read.
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Contrast {
        name: String,
        flags: Option<u32>,
        on: bool,
    }

    /// Each part's colour is a brand token's name or a `GetSysColor` index's name.
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct Colours {
        name: String,
        contrast: bool,
        light: bool,
        paused: bool,
        background: String,
        text: String,
        dot: String,
        dark_buttons: bool,
    }

    fn paint_name(paint: Paint) -> String {
        let system = [
            (COLOR_WINDOW, "COLOR_WINDOW"),
            (COLOR_WINDOWTEXT, "COLOR_WINDOWTEXT"),
            (COLOR_HIGHLIGHT, "COLOR_HIGHLIGHT"),
            (COLOR_GRAYTEXT, "COLOR_GRAYTEXT"),
        ];
        match paint {
            Paint::Token(token) => token.to_string(),
            Paint::System(index) => system
                .iter()
                .find(|(known, _)| *known == index)
                .map_or_else(|| format!("{index:?}"), |(_, name)| name.to_string()),
        }
    }

    fn fixture() -> Fixture {
        let fixture: Fixture = serde_json::from_str(include_str!(
            "../../../../shared/fixtures/recording/island.json"
        ))
        .unwrap();
        assert_eq!(fixture.rules, ["R40"]);
        assert!(
            !fixture.placements.is_empty()
                && !fixture.buttons.is_empty()
                && !fixture.models.is_empty()
                && !fixture.app_modes.is_empty()
                && !fixture.contrasts.is_empty()
                && !fixture.colours.is_empty(),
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

    fn recorder_status(status: &Status) -> RecorderStatus {
        RecorderStatus {
            recording: status.recording.clone(),
            elapsed_ms: status.elapsed_ms,
            paused: status.paused,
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
                })
                .collect(),
        }
    }

    // spec: recording R40
    #[test]
    fn the_island_hangs_from_the_top_centre_of_the_work_area_at_its_scale() {
        let fixture = fixture();
        for case in &fixture.placements {
            assert_eq!(
                place(rect(case.work_area), case.dpi, &fixture.island),
                rect(case.window),
                "{}",
                case.name
            );
        }
    }

    // spec: recording R40
    #[test]
    fn the_buttons_sit_at_the_right_end_with_equal_margins() {
        let fixture = fixture();
        for case in &fixture.buttons {
            assert_eq!(
                buttons(case.dpi, &fixture.island),
                [rect(case.toggle), rect(case.stop)],
                "{}",
                case.name
            );
        }
    }

    // spec: recording R40
    #[test]
    fn the_island_shows_only_while_a_recording_runs_paused_or_not() {
        for case in &fixture().models {
            let found = model(&recorder_status(&case.status));
            let (Some(shown), Some(found)) = (&case.island, &found) else {
                assert!(
                    case.island.is_none() && found.is_none(),
                    "{}: {found:?}",
                    case.name
                );
                continue;
            };
            assert_eq!(
                *found,
                Model {
                    paused: shown.paused,
                    elapsed_ms: shown.elapsed_ms
                },
                "{}",
                case.name
            );
            assert_eq!(clock(found.elapsed_ms), shown.clock, "{}", case.name);
            assert_eq!(dot(found), shown.dot, "{}", case.name);
            assert_eq!(
                serde_json::to_value(toggle(found)).unwrap(),
                shown.toggle.as_str(),
                "{}",
                case.name
            );
            // The texts are the app's: the clock, with the catalog's words around it.
            let (text, window, button) = if found.paused {
                let paused = s::tray_paused(&shown.clock);
                (paused.clone(), paused, s::record_resume())
            } else {
                (
                    shown.clock.clone(),
                    s::tray_recording(&shown.clock),
                    s::record_pause(),
                )
            };
            assert_eq!(label(found), text, "{}", case.name);
            assert_eq!(name(found), window, "{}", case.name);
            assert_eq!(toggle_text(found), button, "{}", case.name);
        }
    }

    // spec: recording R40
    #[test]
    fn the_app_mode_is_light_unless_windows_says_dark() {
        for case in &fixture().app_modes {
            let read = match &case.value {
                serde_json::Value::Null => Ok(None),
                serde_json::Value::Array(bytes) => Ok(Some((
                    4, // REG_DWORD
                    bytes.iter().map(|b| b.as_u64().unwrap() as u8).collect(),
                ))),
                other if other == "unreadable" => Err(std::io::Error::other("unreadable")),
                other => panic!("{}: an unknown value {other}", case.name),
            };
            assert_eq!(light(read), case.light, "{}", case.name);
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
    fn a_contrast_theme_gives_the_island_windows_colours_and_buttons() {
        for case in &fixture().colours {
            let model = at(case.paused, 0);
            let found = palette(case.contrast, &model);
            assert_eq!(
                [found.background, found.text, found.dot].map(paint_name),
                [&case.background, &case.text, &case.dot].map(String::clone),
                "{}",
                case.name
            );
            assert_eq!(
                dark_buttons(case.contrast, case.light),
                case.dark_buttons,
                "{}",
                case.name
            );
        }
    }

    // spec: recording R40
    #[test]
    fn the_island_size_comes_from_shared_config() {
        // Reading it fails the test when shared/config/presence.json does not hold island, with every key.
        let size = size();
        // The buttons and the dot fit in the island, with room for the clock between them.
        assert!(size.button_height_dip < size.height_dip && size.dot_dip < size.height_dip);
        assert!(2 * size.button_width_dip + size.height_dip < size.width_dip);
    }

    // spec: recording R40. docs/brand/colours.md: the island's background, clock and dots are brand tokens.
    #[test]
    fn the_island_draws_in_the_brand_colours_of_the_app_mode() {
        for token in ["bg", "text", "muted", "recording"] {
            assert_ne!(colour(true, token), colour(false, token), "{token}");
        }
        assert_eq!(colour(false, "bg"), 0x14141A);
        assert_eq!(colour(true, "recording"), 0xBF263B);
        assert_eq!(colorref(0x14141A), COLORREF(0x1A1414));
        assert_eq!(colorref(0xBF263B), COLORREF(0x3B26BF));
    }

    fn at(paused: bool, elapsed_ms: u64) -> Model {
        Model { paused, elapsed_ms }
    }

    /// A surface that counts what the island does with it; dropping it counts as releasing the window.
    struct Fake {
        log: Rc<RefCell<Vec<String>>>,
    }

    impl Surface for Fake {
        fn update(&mut self, model: &Model) {
            self.log
                .borrow_mut()
                .push(format!("update {} {}", model.paused, model.elapsed_ms));
        }
    }

    impl Drop for Fake {
        fn drop(&mut self) {
            self.log.borrow_mut().push("release".into());
        }
    }

    // spec: recording R40
    #[test]
    fn the_island_is_made_at_record_updated_by_reports_and_released_at_stop() {
        let log = Rc::new(RefCell::new(Vec::new()));
        let mut island = Island { surface: None };
        let open = |model: &Model| {
            log.borrow_mut()
                .push(format!("open {} {}", model.paused, model.elapsed_ms));
            Some(Fake {
                log: Rc::clone(&log),
            })
        };
        island.follow(None, open);
        assert!(log.borrow().is_empty(), "at rest nothing is made");
        island.follow(Some(&at(false, 0)), open);
        island.follow(Some(&at(false, 1000)), open);
        island.follow(Some(&at(true, 2000)), open);
        island.follow(Some(&at(false, 3000)), open);
        island.follow(None, open);
        island.follow(None, open);
        assert_eq!(
            *log.borrow(),
            [
                "open false 0",
                "update false 1000",
                "update true 2000",
                "update false 3000",
                "release"
            ]
        );
        assert!(island.surface.is_none(), "nothing is held at rest");
        // The next recording makes a new window.
        island.follow(Some(&at(false, 0)), open);
        assert_eq!(log.borrow().last().unwrap(), "open false 0");
    }

    // spec: recording R40
    #[test]
    fn a_window_that_could_not_be_made_is_tried_again_at_the_next_report() {
        let opened = Rc::new(RefCell::new(0));
        let mut island = Island::<Fake> { surface: None };
        let failing = |_: &Model| {
            *opened.borrow_mut() += 1;
            None
        };
        island.follow(Some(&at(false, 0)), failing);
        island.follow(Some(&at(false, 1000)), failing);
        assert_eq!(*opened.borrow(), 2);
        assert!(island.surface.is_none());
    }
}
