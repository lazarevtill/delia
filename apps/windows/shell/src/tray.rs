//! The tray icon (design 7.9, docs/brand/identity.md): the brand's solid tray art at the size for the primary
//! monitor's scale, made white on a dark taskbar. Its menu opens the window or quits; a left click opens the window.

use crate::strings::s;
use tauri::App;
use tauri::image::Image;
use tauri::menu::{Menu, MenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use windows_sys::Win32::System::Registry::{HKEY_CURRENT_USER, RRF_RT_REG_DWORD, RegGetValueW};
use windows_sys::core::w;

/// The display scale each tray asset is made for, its size in pixels and the PNG.
const ART: [(f64, u32, &[u8]); 7] = [
    (
        1.0,
        16,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-16.png"),
    ),
    (
        1.25,
        20,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-20.png"),
    ),
    (
        1.5,
        24,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-24.png"),
    ),
    (
        2.0,
        32,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-32.png"),
    ),
    (
        2.5,
        40,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-40.png"),
    ),
    (
        3.0,
        48,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-48.png"),
    ),
    (
        4.0,
        64,
        include_bytes!("../../../../shared/brand/tray/delia-tray-solid-64.png"),
    ),
];

/// The size of the first asset made for this scale or a larger one; above the largest, the largest.
fn tray_icon_px(scale: f64) -> u32 {
    ART.iter()
        .find(|a| scale <= a.0)
        .unwrap_or(&ART[ART.len() - 1])
        .1
}

/// Inverts the colour channels of RGBA pixels and keeps their alpha.
fn invert_rgb(rgba: &mut [u8]) {
    for pixel in rgba.as_chunks_mut::<4>().0 {
        for channel in &mut pixel[..3] {
            *channel = 255 - *channel;
        }
    }
}

/// `SystemUsesLightTheme` is 1 for a light taskbar; 0 or a missing value means a dark one.
fn light_taskbar() -> bool {
    let mut value = 0u32;
    let mut size = size_of::<u32>() as u32;
    // SAFETY: both strings are NUL-terminated literals, and `value` and `size` are valid out pointers
    // for the one DWORD that RRF_RT_REG_DWORD allows.
    let status = unsafe {
        RegGetValueW(
            HKEY_CURRENT_USER,
            w!("Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize"),
            w!("SystemUsesLightTheme"),
            RRF_RT_REG_DWORD,
            std::ptr::null_mut(),
            (&raw mut value).cast(),
            &mut size,
        )
    };
    status == 0 && value != 0
}

/// shortcut: a DPI or theme change shows after a restart; phase 6 owns the tray states
pub fn create(app: &App) -> tauri::Result<()> {
    let scale = app.primary_monitor()?.map_or(1.0, |m| m.scale_factor());
    let px = tray_icon_px(scale);
    let bytes = ART
        .iter()
        .find(|a| a.1 == px)
        .expect("tray_icon_px returns a size from ART")
        .2;
    let png = Image::from_bytes(bytes)?;
    let mut rgba = png.rgba().to_vec();
    if !light_taskbar() {
        invert_rgb(&mut rgba);
    }
    let icon = Image::new_owned(rgba, png.width(), png.height());
    let open = MenuItem::with_id(app, "open", s::tray_open(), true, None::<&str>)?;
    let quit = MenuItem::with_id(app, "quit", s::tray_quit(), true, None::<&str>)?;
    TrayIconBuilder::new()
        .icon(icon)
        .tooltip(s::app_name())
        .menu(&Menu::with_items(app, &[&open, &quit])?)
        .show_menu_on_left_click(false)
        .on_menu_event(|app, event| match event.id().as_ref() {
            "open" => crate::show_main(app),
            "quit" => crate::quit(app),
            _ => {}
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
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::{invert_rgb, tray_icon_px};

    #[test]
    fn tray_icon_px_follows_the_dpi_table() {
        for (scale, px) in [
            (1.0, 16),
            (1.25, 20),
            (1.75, 32),
            (2.0, 32),
            (0.5, 16),
            (5.0, 64),
        ] {
            assert_eq!(tray_icon_px(scale), px, "scale {scale}");
        }
    }

    #[test]
    fn invert_rgb_keeps_alpha() {
        let mut rgba = [0, 0, 0, 255, 0, 0, 0, 0];
        invert_rgb(&mut rgba);
        assert_eq!(rgba, [255, 255, 255, 255, 255, 255, 255, 0]);
    }
}
