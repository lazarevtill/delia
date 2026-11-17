// Spec: docs/specs/mcp.md
//! The local MCP server's program (R2): an AI app starts it and talks to it over standard input and output, one
//! JSON-RPC message per line. It blocks on its input, so it uses no CPU while it waits, and exits when the input ends.
//! A console program, unlike `delia.exe`: it never starts the window, the tray or the single-instance hand-over.

use delia_mcp::{Labels, Library, Server};
use delia_strings::s;
use std::io::{BufRead, Write};

fn main() {
    // No LOCALAPPDATA: a data folder that is not there, which holds no calls (R2).
    let data_root = delia_store::DataDir::system_path().unwrap_or_default();
    let labels = Labels {
        transcript: s::export_transcript(),
        minutes: s::export_minutes(),
        my_notes: s::export_my_notes(),
        summary: s::export_summary(),
    };
    let mut server = Server::new(Library::new(data_root), env!("CARGO_PKG_VERSION"), labels);
    let mut input = std::io::stdin().lock();
    let mut output = std::io::stdout().lock();
    let mut line = Vec::new();
    loop {
        line.clear();
        match input.read_until(b'\n', &mut line) {
            Ok(0) | Err(_) => return,
            Ok(_) => {}
        }
        // A line that is not UTF-8 is not JSON either (R3).
        let reply = match std::str::from_utf8(&line) {
            Ok(text) => server.handle(text.trim_end_matches(['\r', '\n'])),
            Err(_) => Some(delia_mcp::parse_error()),
        };
        if let Some(reply) = reply
            && writeln!(output, "{reply}")
                .and_then(|()| output.flush())
                .is_err()
        {
            return; // the app stopped reading
        }
    }
}
