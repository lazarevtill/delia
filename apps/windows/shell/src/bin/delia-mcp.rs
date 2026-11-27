// Spec: docs/specs/mcp.md
//! The local MCP server's program (R2): an AI app starts it and talks to it over standard input and output, one
//! JSON-RPC message per line. It blocks on its input, so it uses no CPU while it waits, and exits when the input ends.
//! A console program, unlike `delia.exe`: it never starts the window, the tray or the single-instance hand-over.

use delia_mcp::{Labels, Library, Server};
use delia_strings::s;
use std::io::{BufRead, Write};

fn main() {
    // Without an absolute LOCALAPPDATA there is no data folder, and the switch reads as off (R2): never the folder
    // the app started this program in.
    let library = match delia_store::DataDir::system_path() {
        Ok(root) if root.is_absolute() => {
            // R10: the export's words in the language Delia shows (setup R24), as Export as Markdown writes them.
            s::choose(delia_store::settings::saved_language(&root).as_deref());
            Library::new(root)
        }
        _ => Library::none(),
    };
    let labels = Labels {
        transcript: s::export_transcript(),
        minutes: s::export_minutes(),
        my_notes: s::export_my_notes(),
        summary: s::export_summary(),
    };
    let mut server = Server::new(library, env!("CARGO_PKG_VERSION"), labels);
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
