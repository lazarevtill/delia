//! The data folder's small JSON files, `setup-state.json` and `settings.json`: one way to read them and one rule for
//! a bad file (setup R7, recording R28).

use crate::atomic::write_atomic;
use serde::Serialize;
use std::fs;
use std::io;
use std::path::Path;

/// What the file at `path` gives through `parse`. `None` when it is missing, can't be read now, or is not valid. A
/// file that was read but is not valid is renamed to `<name>.bad`, replacing an earlier one, so the defaults apply
/// and the next save starts fresh. A file that can't be read now, as while another program holds it, is left
/// where it is.
pub(crate) fn read_or_set_aside<T>(
    path: &Path,
    parse: impl FnOnce(&[u8]) -> Option<T>,
) -> Option<T> {
    let bytes = fs::read(path).ok()?;
    let parsed = parse(&bytes);
    if parsed.is_none() {
        let mut bad = path.as_os_str().to_os_string();
        bad.push(".bad");
        // If even this fails, the next save overwrites the file anyway.
        let _ = fs::rename(path, bad);
    }
    parsed
}

/// Writes `value` as indented JSON with a final newline, whole (`write_atomic`).
pub(crate) fn write_json(path: &Path, value: &impl Serialize) -> io::Result<()> {
    let mut text = serde_json::to_string_pretty(value)?;
    text.push('\n');
    write_atomic(path, text.as_bytes())
}
