// Spec: docs/specs/calendar.md
//! The calendar's pure rules (R1 to R4, R8, R10): reading an event's time and writing a read's, the event a recording
//! takes, which events get a heads-up, and when a recording takes the event's title.

/// A timed event the user goes to, as read from a calendar (R1).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Event {
    pub id: String,
    pub title: String,
    pub start_ms: i64,
    pub end_ms: i64,
    /// Whether it has a conference link.
    pub conference: bool,
    pub attendees: Vec<String>,
    pub agenda: String,
}

/// How a calendar's events are read (`shared/config/calendar.json`): R1 for Google's answer, R15 for a link's.
pub struct EventLimits<'a> {
    /// A link to one of these hosts, or a host under one, is a conference link.
    pub conference_hosts: &'a [String],
    pub max_attendees: usize,
    pub max_agenda_chars: usize,
}

/// R1: an RFC 3339 date and time with its offset, as `2026-11-18T10:00:00+01:00` or `…Z`, with an optional fraction,
/// in milliseconds since 1970; none for a date alone, a time without an offset, or a value out of range.
pub fn parse_time(text: &str) -> Option<i64> {
    let b = text.as_bytes();
    let digits = |from: usize, len: usize| -> Option<i64> {
        let part = b.get(from..from + len)?;
        part.iter()
            .all(u8::is_ascii_digit)
            .then(|| part.iter().fold(0, |n, d| n * 10 + i64::from(d - b'0')))
    };
    if b.len() < 20
        || b[4] != b'-'
        || b[7] != b'-'
        || !matches!(b[10], b'T' | b't')
        || b[13] != b':'
        || b[16] != b':'
    {
        return None;
    }
    let (year, month, day) = (digits(0, 4)?, digits(5, 2)?, digits(8, 2)?);
    let (hour, minute, second) = (digits(11, 2)?, digits(14, 2)?, digits(17, 2)?);
    let mut at = 19;
    let mut millis = 0;
    if b[at] == b'.' {
        let start = at + 1;
        at = start;
        while b.get(at).is_some_and(u8::is_ascii_digit) {
            at += 1;
        }
        if at == start {
            return None;
        }
        // The first three digits are milliseconds; finer ones are dropped.
        millis = (start..start + 3).fold(0, |n, i| {
            n * 10
                + b.get(i)
                    .filter(|_| i < at)
                    .map_or(0, |d| i64::from(d - b'0'))
        });
    }
    let offset = match b.get(at..)? {
        [b'Z' | b'z'] => 0,
        [sign @ (b'+' | b'-'), _, _, b':', _, _] => {
            let (h, m) = (digits(at + 1, 2)?, digits(at + 4, 2)?);
            if h > 23 || m > 59 {
                return None;
            }
            (h * 60 + m) * if *sign == b'-' { -1 } else { 1 }
        }
        _ => return None,
    };
    if !(1..=12).contains(&month) || day < 1 || day > days_in_month(year, month) {
        return None;
    }
    if hour > 23 || minute > 59 || second > 60 {
        return None;
    }
    let seconds = days_from_civil(year, month, day) * 86_400 + hour * 3_600 + minute * 60 + second
        - offset * 60;
    Some(seconds * 1_000 + millis)
}

/// The days of `month` (1 to 12) of `year` in the proleptic Gregorian calendar.
pub(crate) fn days_in_month(year: i64, month: i64) -> i64 {
    let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;
    match month {
        2 if leap => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        _ => 31,
    }
}

/// Days since 1970-01-01 of a proleptic Gregorian date (Howard Hinnant's `days_from_civil`).
pub(crate) fn days_from_civil(year: i64, month: i64, day: i64) -> i64 {
    let y = if month <= 2 { year - 1 } else { year };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let mp = (month + 9) % 12;
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// R8: the RFC 3339 UTC time of `ms`, to the second it falls in, as `2026-11-18T09:00:00Z`.
pub fn utc_time(ms: i64) -> String {
    let seconds = ms.div_euclid(1_000);
    let (days, rest) = (seconds.div_euclid(86_400), seconds.rem_euclid(86_400));
    let (year, month, day) = civil_from_days(days);
    format!(
        "{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}Z",
        rest / 3_600,
        rest % 3_600 / 60,
        rest % 60
    )
}

/// The year, month and day of `days` since 1970-01-01 (Howard Hinnant's `civil_from_days`, the inverse of
/// `days_from_civil`).
pub(crate) fn civil_from_days(days: i64) -> (i64, i64, i64) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    (yoe + era * 400 + i64::from(month <= 2), month, day)
}

/// R2: the event a recording at `now_ms` takes: one under way or starting within `lead_ms`, `start − lead ≤ now < end`;
/// one with a conference link first, then the start closest to now, then the earlier start.
pub fn choose(events: &[Event], now_ms: i64, lead_ms: i64) -> Option<&Event> {
    events
        .iter()
        .filter(|e| e.start_ms - lead_ms <= now_ms && now_ms < e.end_ms)
        .min_by_key(|e| (!e.conference, (e.start_ms - now_ms).abs(), e.start_ms))
}

/// R3: the events that get a heads-up at `now_ms`: those starting within `ahead_ms`, `start − ahead ≤ now < start`, not
/// warned of already, by start.
pub fn heads_up<'a>(
    events: &'a [Event],
    now_ms: i64,
    ahead_ms: i64,
    warned: &[String],
) -> Vec<&'a Event> {
    let mut due: Vec<&Event> = events
        .iter()
        .filter(|e| e.start_ms - ahead_ms <= now_ms && now_ms < e.start_ms)
        .filter(|e| !warned.contains(&e.id))
        .collect();
    due.sort_by_key(|e| e.start_ms);
    due
}

/// R12: the heads-up due at `now_ms`: the soonest of the events R3 gives, every one of them spent into `warned`, so
/// none comes twice.
pub fn spend_heads_up<'a>(
    events: &'a [Event],
    now_ms: i64,
    ahead_ms: i64,
    warned: &mut Vec<String>,
) -> Option<&'a Event> {
    let due = heads_up(events, now_ms, ahead_ms, warned);
    warned.extend(due.iter().map(|e| e.id.clone()));
    due.first().copied()
}

/// R12: when the next heads-up is due after `now_ms`: the earliest `start − ahead` after it of an event not warned of.
pub fn next_heads_up(
    events: &[Event],
    now_ms: i64,
    ahead_ms: i64,
    warned: &[String],
) -> Option<i64> {
    events
        .iter()
        .filter(|e| !warned.contains(&e.id))
        .map(|e| e.start_ms - ahead_ms)
        .filter(|at| *at > now_ms)
        .min()
}

/// R10: the event a recording takes: the one `named`, while it is among `events`; with none named, the one R2 chooses.
pub fn taken<'a>(
    events: &'a [Event],
    named: Option<&str>,
    now_ms: i64,
    lead_ms: i64,
) -> Option<&'a Event> {
    match named {
        Some(id) => events.iter().find(|e| e.id == id),
        None => choose(events, now_ms, lead_ms),
    }
}

/// R4: the title a recording takes from its event: the event's, only while the recording still has the title Record
/// gave it (`given`); a title the user typed, before or while the event was looked up, stays.
pub fn titled<'a>(current: &str, given: &str, event_title: &'a str) -> Option<&'a str> {
    (current == given).then_some(event_title)
}
