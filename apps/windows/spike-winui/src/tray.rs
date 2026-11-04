//! Everything windows-reactor 0.100.0 does not offer, in raw Win32: the tray icon and its menu, a hidden start, and
//! closing the window into the tray. Reactor never hands out its window's HWND, so a thread-local CBT hook catches
//! the WinUI window as it is created and subclasses it.

use std::cell::{Cell, RefCell};
use std::ptr::null_mut;
use windows_sys::Win32::Foundation::{GetLastError, HWND, LPARAM, LRESULT, POINT, WPARAM};
use windows_sys::Win32::Graphics::Gdi::{
    GetMonitorInfoW, MONITOR_DEFAULTTOPRIMARY, MONITORINFO, MonitorFromPoint,
};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::System::Threading::GetCurrentThreadId;
use windows_sys::Win32::UI::HiDpi::GetDpiForWindow;
use windows_sys::Win32::UI::Input::KeyboardAndMouse::{
    MOD_ALT, MOD_CONTROL, MOD_NOREPEAT, MOD_SHIFT, RegisterHotKey, UnregisterHotKey, VK_F11,
};
use windows_sys::Win32::UI::Shell::{
    DefSubclassProc, NIF_ICON, NIF_MESSAGE, NIF_TIP, NIM_ADD, NIM_DELETE, NOTIFYICONDATAW,
    SetWindowSubclass, Shell_NotifyIconW,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    AppendMenuW, CBT_CREATEWNDW, CallNextHookEx, CreateIconFromResourceEx, CreatePopupMenu,
    CreateWindowExW, DefWindowProcW, DestroyMenu, GWL_EXSTYLE, GWL_STYLE, GetClassNameW,
    GetCursorPos, GetSystemMetrics, GetWindowLongPtrW, HCBT_ACTIVATE, HCBT_CREATEWND, HWND_TOPMOST,
    LR_DEFAULTCOLOR, MA_NOACTIVATE, MF_STRING, RegisterClassW, SM_CXSMICON, SW_HIDE, SW_SHOW,
    SW_SHOWNOACTIVATE, SWP_FRAMECHANGED, SWP_NOACTIVATE, SWP_NOMOVE, SWP_NOSIZE, SWP_SHOWWINDOW,
    SetForegroundWindow, SetWindowLongPtrW, SetWindowPos, SetWindowsHookExW, ShowWindow,
    TPM_RETURNCMD, TPM_RIGHTBUTTON, TrackPopupMenu, WA_INACTIVE, WH_CBT, WINDOWPOS, WM_ACTIVATE,
    WM_APP, WM_CLOSE, WM_CONTEXTMENU, WM_HOTKEY, WM_LBUTTONUP, WM_MOUSEACTIVATE, WM_RBUTTONUP,
    WM_SETFOCUS, WM_WINDOWPOSCHANGING, WNDCLASSW, WS_CAPTION, WS_EX_APPWINDOW, WS_EX_NOACTIVATE,
    WS_EX_TOOLWINDOW, WS_EX_TOPMOST, WS_MAXIMIZEBOX, WS_MINIMIZEBOX, WS_POPUP, WS_SYSMENU,
    WS_THICKFRAME,
};
use windows_sys::core::w;

/// The tray icon's callback message.
const WM_TRAY: u32 = WM_APP + 1;
/// App-defined messages the spike's driver posts to the tray window: the same handlers as the tray menu's items.
/// They are window messages to Delia's own window, not keyboard or mouse input.
pub const WM_SPIKE_OPEN: u32 = WM_APP + 2;
pub const WM_SPIKE_QUIT: u32 = WM_APP + 3;
/// Shows and hides the island, as the recorder or the detector would.
pub const WM_SPIKE_ISLAND_SHOW: u32 = WM_APP + 4;
pub const WM_SPIKE_ISLAND_HIDE: u32 = WM_APP + 5;
const MENU_OPEN: usize = 1;
const MENU_QUIT: usize = 2;

/// shortcut: one 32 px art scaled to the small-icon size, never inverted for a dark taskbar; the shell's DPI and theme
/// table (tray.rs) would come along in a real port.
const ICON_PNG: &[u8] = include_bytes!("../../../../shared/brand/tray/delia-tray-solid-32.png");

/// What the tray asks of the app; the app decides what Quit means.
pub enum Command {
    Open,
    Quit,
    Island(bool),
}

thread_local! {
    static MAIN: Cell<HWND> = const { Cell::new(null_mut()) };
    static ISLAND: Cell<HWND> = const { Cell::new(null_mut()) };
    /// The island stays hidden until it is styled and asked to show.
    static ISLAND_HIDDEN: Cell<bool> = const { Cell::new(true) };
    static ISLAND_BLOCKED: Cell<u32> = const { Cell::new(0) };
    static TRAY: Cell<HWND> = const { Cell::new(null_mut()) };
    /// While set, the WinUI window is kept from showing: Reactor activates it on mount.
    static HIDDEN: Cell<bool> = const { Cell::new(true) };
    /// Set by Quit, so a close really closes.
    static QUITTING: Cell<bool> = const { Cell::new(false) };
    static ON_COMMAND: RefCell<Option<Box<dyn Fn(Command)>>> = const { RefCell::new(None) };
    static LABELS: RefCell<(Vec<u16>, Vec<u16>)> = const { RefCell::new((Vec::new(), Vec::new())) };
}

fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain([0]).collect()
}

/// Installs the hook that catches the WinUI window, on the thread that will run WinUI. `start_hidden` keeps it hidden
/// until Open.
pub fn watch_main_window(start_hidden: bool) {
    HIDDEN.set(start_hidden);
    // SAFETY: a thread-local hook on this thread, with a procedure that lives for the whole program.
    unsafe { SetWindowsHookExW(WH_CBT, Some(cbt), null_mut(), GetCurrentThreadId()) };
}

/// The hook stays for the whole run: the first WinUI window is the main window, the next one the island, and the
/// island must never be activated (Reactor calls Activate on every window it mounts).
unsafe extern "system" fn cbt(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HCBT_ACTIVATE as i32 && !ISLAND.get().is_null() && wparam as HWND == ISLAND.get() {
        ISLAND_BLOCKED.set(ISLAND_BLOCKED.get() + 1);
        return 1; // prevents the activation
    }
    if code == HCBT_CREATEWND as i32 && (MAIN.get().is_null() || ISLAND.get().is_null()) {
        let hwnd = wparam as HWND;
        let mut class = [0u16; 64];
        // SAFETY: `class` is a writable buffer of the length passed.
        let len = unsafe { GetClassNameW(hwnd, class.as_mut_ptr(), class.len() as i32) };
        let create = lparam as *const CBT_CREATEWNDW;
        // SAFETY: for HCBT_CREATEWND, lparam points at a CBT_CREATEWNDW with a valid CREATESTRUCTW.
        let top_level = unsafe { (*(*create).lpcs).hwndParent.is_null() };
        if top_level && String::from_utf16_lossy(&class[..len as usize]) == "WinUIDesktopWin32WindowClass" {
            if MAIN.get().is_null() {
                MAIN.set(hwnd);
                // SAFETY: the subclass procedure lives for the whole program; the window is ours.
                unsafe { SetWindowSubclass(hwnd, Some(main_proc), 1, 0) };
            } else {
                ISLAND.set(hwnd);
                // SAFETY: as above.
                unsafe { SetWindowSubclass(hwnd, Some(island_proc), 2, 0) };
            }
            return 0;
        }
    }
    // SAFETY: passes the hook on unchanged.
    unsafe { CallNextHookEx(null_mut(), code, wparam, lparam) }
}

/// Keeps the island from showing until it is styled, and from ever taking activation or focus.
unsafe extern "system" fn island_proc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    _id: usize,
    _data: usize,
) -> LRESULT {
    match msg {
        WM_MOUSEACTIVATE => return MA_NOACTIVATE as LRESULT,
        WM_WINDOWPOSCHANGING => {
            // SAFETY: for WM_WINDOWPOSCHANGING, lparam points at a writable WINDOWPOS.
            let pos = unsafe { &mut *(lparam as *mut WINDOWPOS) };
            pos.flags |= SWP_NOACTIVATE;
            if ISLAND_HIDDEN.get() {
                pos.flags &= !SWP_SHOWWINDOW;
            }
        }
        WM_ACTIVATE if (wparam & 0xffff) as u32 != WA_INACTIVE => {
            eprintln!("island: WM_ACTIVATE {wparam:#x} (it was activated)");
        }
        WM_SETFOCUS => eprintln!("island: WM_SETFOCUS (it took focus)"),
        _ => {}
    }
    // SAFETY: the next procedure in the chain, WinUI's own.
    unsafe { DefSubclassProc(hwnd, msg, wparam, lparam) }
}

/// Makes the island a borderless, topmost, non-activating tool window of `width` x `height` DIPs at the top centre of
/// the primary monitor's work area, `top` DIPs down. Reactor 0.100.0 has none of this, so it is Win32 on the HWND.
pub fn style_island(width: f64, height: f64, top: f64) -> bool {
    let hwnd = ISLAND.get();
    if hwnd.is_null() {
        return false;
    }
    // SAFETY: our own window; plain Win32 calls with valid out pointers.
    unsafe {
        let style = GetWindowLongPtrW(hwnd, GWL_STYLE) as u32;
        let style = (style & !(WS_CAPTION | WS_THICKFRAME | WS_SYSMENU | WS_MINIMIZEBOX | WS_MAXIMIZEBOX)) | WS_POPUP;
        SetWindowLongPtrW(hwnd, GWL_STYLE, style as isize);
        let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE) as u32;
        let ex = (ex & !WS_EX_APPWINDOW) | WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW;
        SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex as isize);
        let monitor = MonitorFromPoint(POINT { x: 0, y: 0 }, MONITOR_DEFAULTTOPRIMARY);
        let mut info: MONITORINFO = std::mem::zeroed();
        info.cbSize = size_of::<MONITORINFO>() as u32;
        GetMonitorInfoW(monitor, &mut info);
        let scale = f64::from(GetDpiForWindow(hwnd).max(96)) / 96.0;
        let (w, h) = ((width * scale).round() as i32, (height * scale).round() as i32);
        let area = info.rcWork;
        let x = area.left + (area.right - area.left - w) / 2;
        let y = area.top + (top * scale).round() as i32;
        SetWindowPos(hwnd, HWND_TOPMOST, x, y, w, h, SWP_NOACTIVATE | SWP_FRAMECHANGED);
    }
    true
}

pub fn show_island() {
    ISLAND_HIDDEN.set(false);
    // SAFETY: our own window.
    unsafe {
        ShowWindow(ISLAND.get(), SW_SHOWNOACTIVATE);
        SetWindowPos(ISLAND.get(), HWND_TOPMOST, 0, 0, 0, 0, SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE);
    }
}

pub fn hide_island() {
    ISLAND_HIDDEN.set(true);
    // SAFETY: our own window.
    unsafe { ShowWindow(ISLAND.get(), SW_HIDE) };
}

/// How many times the hook refused to activate the island.
pub fn island_activations_blocked() -> u32 {
    ISLAND_BLOCKED.get()
}

/// Registers and unregisters a test chord on the tray window, twice for the register, so the refusal of a chord
/// already taken shows too. Nothing presses it.
fn try_hotkey(hwnd: HWND) {
    let modifiers = MOD_CONTROL | MOD_ALT | MOD_SHIFT | MOD_NOREPEAT;
    // SAFETY: our own window; GetLastError right after each call.
    unsafe {
        let first = RegisterHotKey(hwnd, 1, modifiers, u32::from(VK_F11));
        let first_error = GetLastError();
        let second = RegisterHotKey(hwnd, 2, modifiers, u32::from(VK_F11));
        let second_error = GetLastError();
        let unregistered = UnregisterHotKey(hwnd, 1);
        eprintln!(
            "hotkey Ctrl+Alt+Shift+F11: register={first} (error {first_error}), again={second} (error {second_error}), unregister={unregistered}"
        );
    }
}

unsafe extern "system" fn main_proc(
    hwnd: HWND,
    msg: u32,
    wparam: WPARAM,
    lparam: LPARAM,
    _id: usize,
    _data: usize,
) -> LRESULT {
    match msg {
        WM_CLOSE if !QUITTING.get() => {
            // Closing the window only hides it; Delia stays in the tray.
            HIDDEN.set(true);
            // SAFETY: our own window.
            unsafe { ShowWindow(hwnd, SW_HIDE) };
            return 0;
        }
        WM_WINDOWPOSCHANGING if HIDDEN.get() => {
            // SAFETY: for WM_WINDOWPOSCHANGING, lparam points at a writable WINDOWPOS.
            let pos = unsafe { &mut *(lparam as *mut WINDOWPOS) };
            pos.flags &= !SWP_SHOWWINDOW;
        }
        _ => {}
    }
    // SAFETY: the next procedure in the chain, WinUI's own.
    unsafe { DefSubclassProc(hwnd, msg, wparam, lparam) }
}

/// Shows, and brings forward, the main window.
pub fn show_main() {
    let hwnd = MAIN.get();
    if hwnd.is_null() {
        return;
    }
    HIDDEN.set(false);
    // SAFETY: our own window.
    unsafe {
        ShowWindow(hwnd, SW_SHOW);
        SetForegroundWindow(hwnd);
    }
}

/// Lets the next close through: Quit.
pub fn allow_close() {
    QUITTING.set(true);
}

/// Adds the tray icon with Open and Quit. `on_command` runs on this thread, from the message loop.
pub fn create(tooltip: &str, open: &str, quit: &str, on_command: impl Fn(Command) + 'static) {
    ON_COMMAND.set(Some(Box::new(on_command)));
    LABELS.set((wide(open), wide(quit)));
    let class = w!("DeliaSpikeTray");
    // SAFETY: the class and window use a procedure that lives for the whole program; the window is never shown.
    let hwnd = unsafe {
        let instance = GetModuleHandleW(null_mut());
        let mut wc: WNDCLASSW = std::mem::zeroed();
        wc.lpfnWndProc = Some(tray_proc);
        wc.hInstance = instance;
        wc.lpszClassName = class;
        RegisterClassW(&wc);
        CreateWindowExW(0, class, class, WS_POPUP, 0, 0, 0, 0, null_mut(), null_mut(), instance, null_mut())
    };
    TRAY.set(hwnd);
    try_hotkey(hwnd);
    let size = unsafe { GetSystemMetrics(SM_CXSMICON) };
    // SAFETY: CreateIconFromResourceEx reads a PNG resource of the length given (Vista and later).
    let icon = unsafe {
        CreateIconFromResourceEx(ICON_PNG.as_ptr(), ICON_PNG.len() as u32, 1, 0x0003_0000, size, size, LR_DEFAULTCOLOR)
    };
    // SAFETY: NOTIFYICONDATAW is plain data, sized and filled before use.
    unsafe {
        let mut data: NOTIFYICONDATAW = std::mem::zeroed();
        data.cbSize = size_of::<NOTIFYICONDATAW>() as u32;
        data.hWnd = hwnd;
        data.uID = 1;
        data.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
        data.uCallbackMessage = WM_TRAY;
        data.hIcon = icon;
        for (slot, unit) in data.szTip.iter_mut().zip(tooltip.encode_utf16().take(127)) {
            *slot = unit;
        }
        Shell_NotifyIconW(NIM_ADD, &data);
    }
}

/// Removes the tray icon, so it does not linger after Quit.
pub fn remove() {
    // SAFETY: as in `create`.
    unsafe {
        let mut data: NOTIFYICONDATAW = std::mem::zeroed();
        data.cbSize = size_of::<NOTIFYICONDATAW>() as u32;
        data.hWnd = TRAY.get();
        data.uID = 1;
        Shell_NotifyIconW(NIM_DELETE, &data);
    }
}

fn run(command: Command) {
    ON_COMMAND.with_borrow(|on_command| {
        if let Some(on_command) = on_command {
            on_command(command);
        }
    });
}

unsafe extern "system" fn tray_proc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    match msg {
        WM_TRAY => match (lparam & 0xffff) as u32 {
            WM_LBUTTONUP => run(Command::Open),
            WM_RBUTTONUP | WM_CONTEXTMENU => menu(hwnd),
            _ => {}
        },
        WM_SPIKE_OPEN => run(Command::Open),
        WM_SPIKE_QUIT => run(Command::Quit),
        WM_SPIKE_ISLAND_SHOW => run(Command::Island(true)),
        WM_SPIKE_ISLAND_HIDE => run(Command::Island(false)),
        WM_HOTKEY => eprintln!("hotkey: WM_HOTKEY {wparam} arrived"),
        _ => {}
    }
    // SAFETY: default handling for our own window.
    unsafe { DefWindowProcW(hwnd, msg, wparam, lparam) }
}

fn menu(hwnd: HWND) {
    let chosen = LABELS.with_borrow(|(open, quit)| {
        // SAFETY: the menu is created, shown modally and destroyed here; the labels outlive it.
        unsafe {
            let menu = CreatePopupMenu();
            AppendMenuW(menu, MF_STRING, MENU_OPEN, open.as_ptr());
            AppendMenuW(menu, MF_STRING, MENU_QUIT, quit.as_ptr());
            let mut at = POINT { x: 0, y: 0 };
            GetCursorPos(&mut at);
            // The menu closes on a click elsewhere only when its owner is in front.
            SetForegroundWindow(hwnd);
            let chosen = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, at.x, at.y, 0, hwnd, null_mut());
            DestroyMenu(menu);
            chosen as usize
        }
    });
    match chosen {
        MENU_OPEN => run(Command::Open),
        MENU_QUIT => run(Command::Quit),
        _ => {}
    }
}
