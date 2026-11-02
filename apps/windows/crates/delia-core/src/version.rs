//! The version check of docs/specs/setup.md (R11): dotted numbers, with missing parts read as 0.

/// `Some(true)` when `actual` is at least `min`, `Some(false)` when it is lower,
/// and `None` when either holds a part that is not a number.
pub fn version_at_least(actual: &str, min: &str) -> Option<bool> {
    let (a, b) = (parts(actual)?, parts(min)?);
    for i in 0..a.len().max(b.len()) {
        let (x, y) = (
            a.get(i).copied().unwrap_or(0),
            b.get(i).copied().unwrap_or(0),
        );
        if x != y {
            return Some(x > y);
        }
    }
    Some(true)
}

/// The numeric parts of a version; an empty part, a sign, any other character or a part above `u64::MAX` makes it `None`.
fn parts(version: &str) -> Option<Vec<u64>> {
    version
        .split('.')
        .map(|p| {
            if p.bytes().all(|b| b.is_ascii_digit()) {
                p.parse().ok()
            } else {
                None
            }
        })
        .collect()
}
