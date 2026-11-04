#![windows_subsystem = "windows"]
//! The floor: one windows-reactor window with one line of text, to set the spike's memory and size against.

use windows_reactor::*;

fn main() {
    App::run("Hello from windows-reactor".into()).unwrap();
}
