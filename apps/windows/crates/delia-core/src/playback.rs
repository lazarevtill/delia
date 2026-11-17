// Spec: docs/specs/playback.md
//! The bytes a request for a call's audio asks for (R1): an HTTP `Range` of one part, or the whole.

/// R1: the bytes `[start, end]` to answer with, and whether the answer is a part (206) or the whole (200); `None` is
/// a range that cannot be served (416). An open range ends at most `max_part` bytes after its start.
pub fn byte_range(header: Option<&str>, total: u64, max_part: u64) -> Option<(u64, u64, bool)> {
    let Some(header) = header else {
        return (total > 0).then(|| (0, total - 1, false));
    };
    let spec = header.trim().strip_prefix("bytes=")?;
    if spec.contains(',') || total == 0 {
        return None;
    }
    let (first, last) = spec.split_once('-')?;
    let number = |text: &str| -> Option<u64> {
        (!text.is_empty() && text.bytes().all(|b| b.is_ascii_digit()))
            .then(|| text.parse().ok())
            .flatten()
    };
    let (start, end) = match (first.trim(), last.trim()) {
        ("", suffix) => {
            let n = number(suffix).filter(|&n| n > 0)?;
            (total.saturating_sub(n), total - 1)
        }
        (from, "") => {
            let from = number(from)?;
            (
                from,
                from.saturating_add(max_part.max(1) - 1).min(total - 1),
            )
        }
        (from, to) => {
            let (from, to) = (number(from)?, number(to)?);
            (from <= to).then_some(())?;
            (from, to.min(total - 1))
        }
    };
    (start < total).then_some((start, end, true))
}
