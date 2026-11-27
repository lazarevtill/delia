// Spec: docs/specs/calendar.md
//! The calendar's pure rules (R1 to R4, R8, R10, R12): reading an event's time and writing a read's, the event a
//! recording takes, which events get a heads-up, and when a recording takes the event's title.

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
    /// Where its call may be, as read: its conference links and its location (R1, R2).
    pub links: Vec<String>,
}

/// What a recording knows of its call (R2): the hosts of its meeting app's links (`linkHosts` of
/// `shared/config/detection.json`) and the titles of the app's windows, both empty when no meeting app is known, and
/// how long after its end a meeting those windows name still counts (`overrunMinutes`).
#[derive(Clone, Copy, Debug, Default)]
pub struct Call<'a> {
    pub hosts: &'a [String],
    pub titles: &'a [String],
    pub overrun_ms: i64,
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

/// R2: the event a recording at `now_ms` of `call` takes: one under way or starting within `lead_ms`,
/// `start − lead ≤ now < end`, or one that ended less than the call's `overrun_ms` ago that a window of the call
/// names, as its call goes on; one a window names first, by a Meet code in its link, then by its title, then one with
/// a link on the call's hosts, then one with a conference link, then the start closest to now, then the earlier
/// start.
pub fn choose<'a>(
    events: &'a [Event],
    now_ms: i64,
    lead_ms: i64,
    call: &Call,
) -> Option<&'a Event> {
    events
        .iter()
        .filter(|e| {
            (e.start_ms - lead_ms <= now_ms && now_ms < e.end_ms)
                || (e.end_ms <= now_ms
                    && now_ms < e.end_ms + call.overrun_ms
                    && named_by(e, call.titles) < 2)
        })
        .min_by_key(|e| {
            (
                named_by(e, call.titles),
                !e.links.iter().any(|link| on_hosts(link, call.hosts)),
                !e.conference,
                (e.start_ms - now_ms).abs(),
                e.start_ms,
            )
        })
}

/// R2: how the windows' `titles` name `event`: 0 by a Meet code its link holds, 1 by its title, 2 not at all.
fn named_by(event: &Event, titles: &[String]) -> u8 {
    let coded = titles
        .iter()
        .flat_map(|title| meet_codes(title))
        .any(|code| event.links.iter().any(|link| link.contains(code)));
    if coded {
        0
    } else if titles.iter().any(|title| in_words(title, &event.title)) {
        1
    } else {
        2
    }
}

/// R2: the Meet codes in `text`, three, four and three lowercase letters joined by `-`, each a whole word.
fn meet_codes(text: &str) -> impl Iterator<Item = &str> {
    const SHAPE: &[u8] = b"aaa-aaaa-aaa";
    let b = text.as_bytes();
    let edge = |at: Option<&u8>| !at.is_some_and(u8::is_ascii_alphanumeric);
    (0..(b.len() + 1).saturating_sub(SHAPE.len())).filter_map(move |i| {
        let fits = b[i..i + SHAPE.len()].iter().zip(SHAPE).all(|(c, s)| {
            if *s == b'-' {
                *c == b'-'
            } else {
                c.is_ascii_lowercase()
            }
        });
        // Every byte of a code is ASCII, so both of its ends are character boundaries.
        (fits && edge(i.checked_sub(1).and_then(|j| b.get(j))) && edge(b.get(i + SHAPE.len())))
            .then(|| &text[i..i + SHAPE.len()])
    })
}

/// R2: whether `words` stand in `text` as whole words, in any case.
fn in_words(text: &str, words: &str) -> bool {
    let (text, words) = (text.to_lowercase(), words.to_lowercase());
    !words.is_empty()
        && text.match_indices(&words).any(|(at, _)| {
            !text[..at]
                .chars()
                .next_back()
                .is_some_and(char::is_alphanumeric)
                && !text[at + words.len()..]
                    .chars()
                    .next()
                    .is_some_and(char::is_alphanumeric)
        })
}

/// R2: whether a word of `link` is an address on one of `hosts` or under one, as `us02web.zoom.us` is under `zoom.us`.
fn on_hosts(link: &str, hosts: &[String]) -> bool {
    link.split_whitespace().any(|word| {
        let rest = word.split_once("://").map_or(word, |(_, rest)| rest);
        let host = rest
            .split(|c: char| !(c.is_ascii_alphanumeric() || c == '.' || c == '-'))
            .next()
            .unwrap_or_default()
            .to_ascii_lowercase();
        hosts.iter().any(|h| {
            host == *h
                || host
                    .strip_suffix(h.as_str())
                    .is_some_and(|under| under.ends_with('.'))
        })
    })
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

/// R10: the event a recording takes: the one `named`, while it is among `events`; with none named, the one R2 chooses
/// for its `call`.
pub fn taken<'a>(
    events: &'a [Event],
    named: Option<&str>,
    now_ms: i64,
    lead_ms: i64,
    call: &Call,
) -> Option<&'a Event> {
    match named {
        Some(id) => events.iter().find(|e| e.id == id),
        None => choose(events, now_ms, lead_ms, call),
    }
}

/// R12: the heads-up due at `now_ms`, which names every event starting within `ahead_ms`, by start, those warned of
/// already too, so meetings starting close together come as one; none while no event is due by R3. Every event due is
/// spent into `warned`.
pub fn heads_up_together<'a>(
    events: &'a [Event],
    now_ms: i64,
    ahead_ms: i64,
    warned: &mut Vec<String>,
) -> Vec<&'a Event> {
    match spend_heads_up(events, now_ms, ahead_ms, warned) {
        Some(_) => heads_up(events, now_ms, ahead_ms, &[]),
        None => Vec::new(),
    }
}

/// R4: the title a recording takes from its event: the event's, only while the recording still has the title Record
/// gave it (`given`); a title the user typed, before or while the event was looked up, stays.
pub fn titled<'a>(current: &str, given: &str, event_title: &'a str) -> Option<&'a str> {
    (current == given).then_some(event_title)
}
