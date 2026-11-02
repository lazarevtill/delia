// A tray app never opens a console window, in debug builds too.
#![windows_subsystem = "windows"]

fn main() {
    delia_lib::run()
}
