//! Everything windows-reactor 0.100.0 does not offer, in raw Win32: the tray icon and its menu, a hidden start, and
//! closing the window into the tray. Reactor never hands out its window's HWND, so a thread-local CBT hook catches
//! the WinUI window as it is created and subclasses it.

use std::cell::{Cell, RefCell};
use std::ptr::null_mut;
use windows_sys::Win32::Foundation::{HWND, LPARAM, LRESULT, POINT, WPARAM};
use windows_sys::Win32::System::LibraryLoader::GetModuleHandleW;
use windows_sys::Win32::System::Threading::GetCurrentThreadId;
use windows_sys::Win32::UI::Shell::{
    DefSubclassProc, NIF_ICON, NIF_MESSAGE, NIF_TIP, NIM_ADD, NIM_DELETE, NOTIFYICONDATAW,
    SetWindowSubclass, Shell_NotifyIconW,
};
use windows_sys::Win32::UI::WindowsAndMessaging::{
    AppendMenuW, CBT_CREATEWNDW, CallNextHookEx, CreateIconFromResourceEx, CreatePopupMenu,
    CreateWindowExW, DefWindowProcW, DestroyMenu, GetClassNameW, GetCursorPos, GetSystemMetrics,
    HCBT_CREATEWND, HHOOK, LR_DEFAULTCOLOR, MF_STRING, RegisterClassW, SM_CXSMICON,
    SW_HIDE, SW_SHOW, SWP_SHOWWINDOW, SetForegroundWindow, SetWindowsHookExW, ShowWindow,
    TPM_RETURNCMD, TPM_RIGHTBUTTON, TrackPopupMenu, UnhookWindowsHookEx, WH_CBT, WINDOWPOS,
    WM_APP, WM_CLOSE, WM_CONTEXTMENU, WM_LBUTTONUP, WM_RBUTTONUP, WM_WINDOWPOSCHANGING,
    WNDCLASSW, WS_POPUP,
};
use windows_sys::core::w;

/// The tray icon's callback message.
const WM_TRAY: u32 = WM_APP + 1;
/// App-defined messages the spike's driver posts to the tray window: the same handlers as the tray menu's items.
/// They are window messages to Delia's own window, not keyboard or mouse input.
pub const WM_SPIKE_OPEN: u32 = WM_APP + 2;
pub const WM_SPIKE_QUIT: u32 = WM_APP + 3;
const MENU_OPEN: usize = 1;
const MENU_QUIT: usize = 2;

/// shortcut: one 32 px art scaled to the small-icon size, never inverted for a dark taskbar; the shell's DPI and theme
/// table (tray.rs) would come along in a real port.
const ICON_PNG: &[u8] = include_bytes!("../../../../shared/brand/tray/delia-tray-solid-32.png");

/// What the tray asks of the app; the app decides what Quit means.
pub enum Command {
    Open,
    Quit,
}

thread_local! {
    static HOOK: Cell<HHOOK> = const { Cell::new(null_mut()) };
    static MAIN: Cell<HWND> = const { Cell::new(null_mut()) };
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
    let hook = unsafe { SetWindowsHookExW(WH_CBT, Some(cbt), null_mut(), GetCurrentThreadId()) };
    HOOK.set(hook);
}

unsafe extern "system" fn cbt(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
    if code == HCBT_CREATEWND as i32 && MAIN.get().is_null() {
        let hwnd = wparam as HWND;
        let mut class = [0u16; 64];
        // SAFETY: `class` is a writable buffer of the length passed.
        let len = unsafe { GetClassNameW(hwnd, class.as_mut_ptr(), class.len() as i32) };
        let create = lparam as *const CBT_CREATEWNDW;
        // SAFETY: for HCBT_CREATEWND, lparam points at a CBT_CREATEWNDW with a valid CREATESTRUCTW.
        let top_level = unsafe { (*(*create).lpcs).hwndParent.is_null() };
        if top_level && String::from_utf16_lossy(&class[..len as usize]) == "WinUIDesktopWin32WindowClass" {
            MAIN.set(hwnd);
            // SAFETY: the subclass procedure lives for the whole program; the window is ours.
            unsafe { SetWindowSubclass(hwnd, Some(main_proc), 1, 0) };
            // SAFETY: the hook handle came from SetWindowsHookExW on this thread.
            unsafe { UnhookWindowsHookEx(HOOK.replace(null_mut())) };
            return 0;
        }
    }
    // SAFETY: passes the hook on unchanged.
    unsafe { CallNextHookEx(null_mut(), code, wparam, lparam) }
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
