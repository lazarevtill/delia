//! The data folder's small JSON files, `setup-state.json` and `settings.json`: one way to read them and one rule for
//! a bad file (setup R7, recording R28).

use crate::atomic::{retrying, write_atomic};
use serde::Serialize;
use std::fs;
use std::io;
use std::path::Path;

/// What the file at `path` gives through `parse`: `None` when it is missing or not valid. A file that was read but is
/// not valid is renamed to `<name>.bad`, replacing an earlier one, so the defaults apply and the next save starts
/// fresh. A file another program holds for a moment is waited out like a write's rename; one that still can't be read
/// is an error and left where it is, since it may hold what the defaults would lose.
pub(crate) fn read_or_set_aside<T>(
    path: &Path,
    parse: impl FnOnce(&[u8]) -> Option<T>,
) -> io::Result<Option<T>> {
    let bytes = match retrying(|| fs::read(path)) {
        Ok(bytes) => bytes,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e),
    };
    let parsed = parse(&bytes);
    if parsed.is_none() {
        let mut bad = path.as_os_str().to_os_string();
        bad.push(".bad");
        // If even this fails, the next save overwrites the file anyway.
        let _ = fs::rename(path, bad);
    }
    Ok(parsed)
}

/// Writes `value` as indented JSON with a final newline, whole (`write_atomic`).
pub(crate) fn write_json(path: &Path, value: &impl Serialize) -> io::Result<()> {
    let mut text = serde_json::to_string_pretty(value)?;
    text.push('\n');
    write_atomic(path, text.as_bytes())
}
