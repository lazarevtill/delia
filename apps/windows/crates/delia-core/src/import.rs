// Spec: docs/specs/import.md
//! The title of a note made from an imported file (R2).

/// R2: the file's name without its last extension, trimmed: the text before its last `.` when that text is not blank,
/// else the whole name; none when the name is blank.
pub fn import_title(file_name: &str) -> Option<String> {
    let stem = file_name
        .rsplit_once('.')
        .map(|(stem, _)| stem.trim())
        .filter(|stem| !stem.is_empty())
        .unwrap_or_else(|| file_name.trim());
    (!stem.is_empty()).then(|| stem.to_string())
}
