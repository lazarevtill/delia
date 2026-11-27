// Spec: docs/specs/calendar.md
//! R15: the meetings of an iCalendar file (RFC 5545), a calendar link's answer, in a read's window: its events with
//! their repeats, excluded dates and moved occurrences, at their UTC times by the file's own time zones, else by the
//! zone the caller names.

use crate::calendar::{Event, EventLimits, civil_from_days, days_from_civil, days_in_month};
use std::cell::Cell;
use std::collections::{BinaryHeap, HashMap, HashSet};

const DAY: i64 = 86_400;

#[cfg(test)]
thread_local! {
    /// The meetings this thread's reads built, each a copy of an event's words.
    static BUILT: Cell<usize> = const { Cell::new(0) };
    /// The times this thread's reads looked for an occurrence among its event's exceptions.
    static LOOKED: Cell<usize> = const { Cell::new(0) };
    /// The parts of a zone this thread's reads looked at.
    static VISITED: Cell<usize> = const { Cell::new(0) };
    /// The values of a rule this thread's reads compared a day with.
    static COMPARED: Cell<usize> = const { Cell::new(0) };
}

/// A wall-clock date and time as a calendar file writes it, in no zone yet.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Civil {
    pub year: i64,
    pub month: i64,
    pub day: i64,
    pub hour: i64,
    pub minute: i64,
    pub second: i64,
}

impl Civil {
    fn of(wall: i64) -> Civil {
        let (year, month, day) = civil_from_days(wall.div_euclid(DAY));
        let rest = wall.rem_euclid(DAY);
        Civil {
            year,
            month,
            day,
            hour: rest / 3_600,
            minute: rest % 3_600 / 60,
            second: rest % 60,
        }
    }
}

/// R15: what a read takes: its window, `from_ms` to `to_ms`, the first `max` meetings by start, R1's limits, how many
/// characters of a value it reads, how many steps it may spend in all, and `zone`, the UTC time in ms of a wall-clock time in a zone the file does not define,
/// by its IANA or Windows name, or with none in the computer's zone; none for a zone it does not know.
pub struct Read<'a> {
    pub from_ms: i64,
    pub to_ms: i64,
    pub max: usize,
    pub limits: &'a EventLimits<'a>,
    pub max_value_chars: usize,
    pub max_steps: u64,
    pub zone: &'a dyn Fn(Option<&str>, Civil) -> Option<i64>,
}

/// R15: why a file gave no meetings.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Unread {
    /// It has no `VCALENDAR`.
    NotCalendar,
    /// Reading it needs more than the read's steps.
    TooComplex,
}

impl Unread {
    /// The code the log and the window word it by.
    pub fn code(self) -> &'static str {
        match self {
            Unread::NotCalendar => "invalid",
            Unread::TooComplex => "tooComplex",
        }
    }
}

/// R15: the meetings of `file` that end after `from_ms` and start before `to_ms`, by start, then by id, the first
/// `max`; or why there are none: it is no calendar, or it needs more steps than the read has.
pub fn meetings(file: &[u8], read: &Read) -> Result<Vec<Event>, Unread> {
    let text = unfold(file);
    let days = (
        read.from_ms.div_euclid(1_000 * DAY),
        read.to_ms.div_euclid(1_000 * DAY),
    );
    let calendar = components(&text, days, read.max_value_chars)
        .into_iter()
        .find(|c| c.name == "VCALENDAR")
        .ok_or(Unread::NotCalendar)?;
    // Google names a primary calendar by its owner's address.
    let user = calendar
        .first("X-WR-CALNAME")
        .map(|l| l.value.trim().to_ascii_lowercase())
        .filter(|name| name.contains('@') && !name.contains(char::is_whitespace));
    let zones = Zones {
        file: calendar
            .children
            .iter()
            .filter(|c| c.name == "VTIMEZONE")
            .filter_map(zone)
            .collect(),
        os: read.zone,
        budget: Budget {
            left: Cell::new(read.max_steps),
            over: Cell::new(false),
        },
    };
    let events: Vec<&Component> = calendar
        .children
        .iter()
        .filter(|c| c.name == "VEVENT")
        .collect();
    // The occurrences an event with a RECURRENCE-ID replaces, by UID, as UTC seconds.
    let mut moved: HashMap<&str, HashSet<i64>> = HashMap::new();
    for e in &events {
        if zones.budget.over.get() {
            break;
        }
        if let (Some(uid), Some(at)) = (uid(e), e.first("RECURRENCE-ID").and_then(when)) {
            moved
                .entry(uid)
                .or_default()
                .extend(zones.instant(at, None));
        }
    }
    let (from, to) = (read.from_ms.div_euclid(1_000), read.to_ms.div_euclid(1_000));
    // The earliest `max` occurrences by start, then id, with the event each shows; only those kept at the end get a
    // copy of its words.
    let mut kept: BinaryHeap<(i64, String, i64, usize)> = BinaryHeap::new();
    // The ids `kept` holds: an occurrence a file gives twice, as two events with one UID, takes one place.
    let mut ids: HashSet<String> = HashSet::new();
    let mut shown: Vec<Meeting> = Vec::new();
    for e in &events {
        if zones.budget.over.get() {
            break;
        }
        let Some(uid) = uid(e) else { continue };
        let Some(meeting) = meeting(e, user.as_deref(), read.limits, &zones.budget) else {
            continue;
        };
        let Some((start, first, length)) = times(e, &zones) else {
            continue;
        };
        let (When::Utc(wall) | When::Wall(wall, _)) = start else {
            continue;
        };
        let zone = match start {
            When::Wall(_, zone) => Some(zone),
            _ => None,
        };
        let utc = |wall: i64| match zone {
            Some(zone) => zones.utc(wall, zone),
            None => Some(wall),
        };
        // Each occurrence's start, and the start it is known by: a moved one by the start it was moved from.
        let starts: Vec<(i64, i64)> = match e.first("RECURRENCE-ID") {
            Some(moved_from) => {
                let known = when(moved_from).and_then(|at| zones.instant(at, None));
                vec![(first, known.unwrap_or(first))]
            }
            None => {
                let occurrences: Vec<(i64, i64)> =
                    match e.first("RRULE").and_then(|l| rule(&l.value)) {
                        // Wide by the meeting's length and a day each side, so any offset is inside.
                        Some(rule) => expand(
                            &rule,
                            wall,
                            from.saturating_sub(length).saturating_sub(DAY),
                            to + DAY,
                            &utc,
                            &zones.budget,
                        )
                        .into_iter()
                        .filter_map(|wall| Some((wall, utc(wall)?)))
                        .collect(),
                        None => vec![(wall, first)],
                    };
                // The excluded days and times, and the moved ones, each looked up once for each occurrence.
                let (mut days, mut times) = (HashSet::new(), HashSet::new());
                for line in e.all("EXDATE") {
                    for value in line.value.split(',') {
                        match parse_when(value.trim(), line.param("TZID")) {
                            Some(When::Date(day)) => {
                                days.insert(day);
                            }
                            // A UTC meeting's exception that names no zone is in UTC too.
                            Some(When::Wall(at, None)) if zone.is_none() => {
                                times.insert(at);
                            }
                            Some(at) => times.extend(zones.instant(at, zone)),
                            None => {}
                        }
                    }
                }
                let gone = moved.get(uid);
                occurrences
                    .into_iter()
                    .filter(|(wall, at)| {
                        #[cfg(test)]
                        LOOKED.with(|n| n.set(n.get() + 1));
                        !days.contains(&wall.div_euclid(DAY))
                            && !times.contains(at)
                            && gone.is_none_or(|gone| !gone.contains(at))
                    })
                    .map(|(_, at)| (at, at))
                    .collect()
            }
        };
        let index = shown.len();
        let mut any = false;
        for (at, known) in starts {
            let times = at.checked_mul(1_000).zip(
                at.checked_add(length)
                    .and_then(|end| end.checked_mul(1_000)),
            );
            let (Some((start_ms, end_ms)), Some(known_ms)) = (times, known.checked_mul(1_000))
            else {
                continue;
            };
            let later = kept.len() >= read.max && kept.peek().is_none_or(|last| start_ms > last.0);
            if end_ms <= read.from_ms || start_ms >= read.to_ms || later {
                continue;
            }
            let id = format!("{uid}:{known_ms}");
            if !ids.insert(id.clone()) {
                continue;
            }
            kept.push((start_ms, id, end_ms, index));
            if kept.len() > read.max
                && let Some((_, last, _, _)) = kept.pop()
            {
                ids.remove(&last);
            }
            any = true;
        }
        if any {
            shown.push(meeting);
        }
    }
    // A read cut short could have left out meetings, so it gives none.
    if zones.budget.over.get() {
        return Err(Unread::TooComplex);
    }
    let found = kept
        .into_sorted_vec()
        .into_iter()
        .map(|(start_ms, id, end_ms, index)| {
            let meeting = &shown[index];
            #[cfg(test)]
            BUILT.with(|n| n.set(n.get() + 1));
            Event {
                id,
                title: meeting.title.clone(),
                start_ms,
                end_ms,
                conference: meeting.conference,
                attendees: meeting.people.clone(),
                agenda: meeting.agenda.clone(),
                links: meeting.links.clone(),
            }
        });
    Ok(found.collect())
}

/// R15: an event's start, its UTC second and its length, its `DTEND` less its `DTSTART` or its `DURATION`; none for an
/// all-day event, whose start is a date, or one with no length.
fn times<'a>(e: &'a Component, zones: &Zones) -> Option<(When<'a>, i64, i64)> {
    let start = when(e.first("DTSTART")?)?;
    let first = zones.instant(start, None)?;
    let length = match e.first("DTEND") {
        Some(end) => zones.instant(when(end)?, None)? - first,
        None => duration(e.first("DURATION")?.value.trim())?,
    };
    // An end that is no time in milliseconds is no meeting.
    first.checked_add(length)?.checked_mul(1_000)?;
    (length > 0).then_some((start, first, length))
}

/// R15: a `DURATION` in seconds, as `PT45M`, `P1DT2H` or `P1W`, a day as 24 hours; none for a negative one or one that
/// does not read.
fn duration(text: &str) -> Option<i64> {
    let text = text.to_ascii_uppercase();
    let rest = text.strip_prefix('+').unwrap_or(&text).strip_prefix('P')?;
    let (mut seconds, mut number, mut time, mut read) = (0i64, String::new(), false, false);
    for c in rest.chars() {
        match c {
            '0'..='9' => number.push(c),
            'T' if number.is_empty() && !time => {
                time = true;
                read = false;
            }
            unit => {
                let size = match (unit, time) {
                    ('W', false) => 7 * DAY,
                    ('D', false) => DAY,
                    ('H', true) => 3_600,
                    ('M', true) => 60,
                    ('S', true) => 1,
                    _ => return None,
                };
                let n: i64 = number.parse().ok()?;
                seconds = seconds.checked_add(n.checked_mul(size)?)?;
                number.clear();
                read = true;
            }
        }
    }
    (read && number.is_empty()).then_some(seconds)
}

/// R15: `file` with each line break and the one space or tab after it removed, as bytes, so a character a line was
/// folded inside of comes back whole; then read as UTF-8.
fn unfold(file: &[u8]) -> String {
    let mut out = Vec::with_capacity(file.len());
    let mut i = 0;
    while i < file.len() {
        match &file[i..] {
            [b'\r', b'\n', b' ' | b'\t', ..] => i += 3,
            [b'\n', b' ' | b'\t', ..] => i += 2,
            [b, ..] => {
                out.push(*b);
                i += 1;
            }
            [] => break,
        }
    }
    let text = String::from_utf8_lossy(&out);
    text.strip_prefix('\u{feff}').unwrap_or(&text).to_string()
}

/// A content line: its name and its parameters' names in upper case, the parameters' values unquoted, and its value.
struct Line {
    name: String,
    params: Vec<(String, String)>,
    value: String,
}

impl Line {
    fn param(&self, name: &str) -> Option<&str> {
        self.params
            .iter()
            .find(|(n, _)| n == name)
            .map(|(_, v)| v.as_str())
    }
}

/// The first `cap` characters of `text`.
fn cut(text: &str, cap: usize) -> &str {
    text.char_indices()
        .nth(cap)
        .map_or(text, |(at, _)| &text[..at])
}

/// `name *(";" param) ":" value`, a parameter's value quoted or not, each value its first `cap` characters; none for a
/// line that is not one.
fn line(text: &str, cap: usize) -> Option<Line> {
    let end = text.find([';', ':'])?;
    let name = text[..end].trim().to_ascii_uppercase();
    let mut rest = &text[end..];
    let mut params = Vec::new();
    while let Some(after) = rest.strip_prefix(';') {
        let eq = after.find('=')?;
        let mut value = String::new();
        let mut at = eq + 1;
        loop {
            if after[at..].starts_with('"') {
                let close = at + 1 + after[at + 1..].find('"')?;
                value.push_str(&after[at + 1..close]);
                at = close + 1;
            } else {
                let stop = after[at..]
                    .find([',', ';', ':'])
                    .map_or(after.len(), |n| at + n);
                value.push_str(&after[at..stop]);
                at = stop;
            }
            if !after[at..].starts_with(',') {
                break;
            }
            value.push(',');
            at += 1;
        }
        params.push((
            after[..eq].trim().to_ascii_uppercase(),
            cut(&value, cap).to_string(),
        ));
        rest = &after[at..];
    }
    Some(Line {
        name,
        params,
        value: cut(rest.strip_prefix(':')?, cap).to_string(),
    })
}

/// A component, the lines R15 reads in it and the components inside it.
#[derive(Default)]
struct Component {
    name: String,
    lines: Vec<Line>,
    children: Vec<Component>,
}

impl Component {
    fn first(&self, name: &str) -> Option<&Line> {
        self.lines.iter().find(|l| l.name == name)
    }

    fn all<'a>(&'a self, name: &'a str) -> impl Iterator<Item = &'a Line> {
        self.lines.iter().filter(move |l| l.name == name)
    }
}

/// The lines R15 reads; the others are not kept.
const READ: [&str; 19] = [
    "UID",
    "DTSTART",
    "DTEND",
    "RRULE",
    "EXDATE",
    "RECURRENCE-ID",
    "STATUS",
    "SUMMARY",
    "DESCRIPTION",
    "LOCATION",
    "URL",
    "X-GOOGLE-CONFERENCE",
    "ORGANIZER",
    "ATTENDEE",
    "TZID",
    "TZOFFSETFROM",
    "TZOFFSETTO",
    "X-WR-CALNAME",
    "DURATION",
];

/// The deepest component R15 reads: `VCALENDAR` › `VTIMEZONE` › `STANDARD`.
const DEPTH: usize = 3;

/// The file's components, each with those inside it, at most `DEPTH` deep: one deeper is counted to its `END` and never
/// kept, so no nesting can hold memory or the stack. An event that neither repeats nor moves an occurrence, and whose
/// dates are all more than a day from the window's `days` (first, last), is dropped as it ends, so a calendar's years
/// of past events are never held. A moved occurrence is always kept: the one it replaces may last into the window.
fn components(text: &str, days: (i64, i64), cap: usize) -> Vec<Component> {
    let mut open = vec![Component::default()];
    let mut deeper = 0usize;
    let close = |open: &mut Vec<Component>| {
        if let Some(done) = open.pop() {
            // The day a line's date or time falls on, as written.
            let near = |name: &str| match parse_when(done.first(name)?.value.trim().get(..8)?, None)
            {
                Some(When::Date(day)) => Some(day),
                _ => None,
            };
            let start = near("DTSTART");
            // A `DURATION` in place of `DTEND` ends that much after the start.
            let end = near("DTEND").or_else(|| {
                let length = duration(done.first("DURATION")?.value.trim())?;
                Some(start? + length.div_euclid(DAY) + 1)
            });
            let keep = done.name != "VEVENT"
                || done.first("RRULE").is_some()
                || start.is_none()
                || done.first("RECURRENCE-ID").is_some()
                || (start.is_some_and(|day| day <= days.1 + 2)
                    && end.or(start).is_some_and(|day| day >= days.0 - 2));
            if let (true, Some(parent)) = (keep, open.last_mut()) {
                parent.children.push(done);
            }
        }
    };
    for text in text.split('\n') {
        let Some(line) = line(text.strip_suffix('\r').unwrap_or(text), cap) else {
            continue;
        };
        match line.name.as_str() {
            "BEGIN" if deeper > 0 || open.len() > DEPTH => deeper += 1,
            "BEGIN" => open.push(Component {
                name: line.value.trim().to_ascii_uppercase(),
                ..Component::default()
            }),
            "END" if deeper > 0 => deeper -= 1,
            "END" if open.len() > 1 => close(&mut open),
            _ if deeper > 0 => {}
            _ if READ.contains(&line.name.as_str()) => {
                if let Some(component) = open.last_mut() {
                    component.lines.push(line);
                }
            }
            _ => {}
        }
    }
    while open.len() > 1 {
        close(&mut open);
    }
    open.pop().map(|root| root.children).unwrap_or_default()
}

/// A time as a file writes it: a date (days since 1970), a UTC time, or a wall-clock time (seconds since 1970 read
/// as UTC) in the zone its `TZID` names, or floating with none.
#[derive(Clone, Copy)]
enum When<'a> {
    Date(i64),
    Utc(i64),
    Wall(i64, Option<&'a str>),
}

fn when(line: &Line) -> Option<When<'_>> {
    parse_when(line.value.trim(), line.param("TZID"))
}

/// `YYYYMMDD`, `YYYYMMDDTHHMMSS` or `YYYYMMDDTHHMMSSZ`.
fn parse_when<'a>(value: &str, zone: Option<&'a str>) -> Option<When<'a>> {
    let b = value.as_bytes();
    let number = |from: usize, len: usize| -> Option<i64> {
        let part = b.get(from..from + len)?;
        part.iter()
            .all(u8::is_ascii_digit)
            .then(|| part.iter().fold(0, |n, d| n * 10 + i64::from(d - b'0')))
    };
    let (year, month, day) = (number(0, 4)?, number(4, 2)?, number(6, 2)?);
    if !(1..=12).contains(&month) || day < 1 || day > days_in_month(year, month) {
        return None;
    }
    let date = days_from_civil(year, month, day);
    if b.len() == 8 {
        return Some(When::Date(date));
    }
    let (hour, minute, second) = (number(9, 2)?, number(11, 2)?, number(13, 2)?);
    if !matches!(b[8], b'T' | b't') || hour > 23 || minute > 59 || second > 60 {
        return None;
    }
    let wall = date * DAY + hour * 3_600 + minute * 60 + second;
    match &b[15..] {
        [] => Some(When::Wall(wall, zone)),
        [b'Z' | b'z'] => Some(When::Utc(wall)),
        _ => None,
    }
}

/// A part of a `VTIMEZONE`, `STANDARD` or `DAYLIGHT`: where it starts, in the wall-clock time before it, its repeat,
/// and the offsets in seconds before and after it starts.
struct Part {
    start: i64,
    rule: Option<Rule>,
    from: i64,
    to: i64,
}

/// A zone of the file: its parts, and the offset before every one of them, the earliest part's `TZOFFSETFROM`, worked
/// out once.
struct Zone {
    parts: Vec<Part>,
    before: i64,
}

impl Zone {
    fn new(parts: Vec<Part>) -> Zone {
        let before = parts.iter().min_by_key(|p| p.start).map_or(0, |p| p.from);
        Zone { parts, before }
    }
}

/// A `VTIMEZONE`'s id and zone; none without an id or a part.
fn zone(component: &Component) -> Option<(&str, Zone)> {
    let id = component.first("TZID")?.value.trim();
    let offset = |part: &Component, name: &str| -> Option<i64> {
        let value = part.first(name)?.value.trim().as_bytes();
        let (sign, digits) = match value.first()? {
            b'+' => (1, &value[1..]),
            b'-' => (-1, &value[1..]),
            _ => return None,
        };
        let digits = std::str::from_utf8(digits).ok()?;
        let at = |from: usize| digits.get(from..from + 2)?.parse::<i64>().ok();
        let seconds = if digits.len() == 6 { at(4)? } else { 0 };
        (digits.len() == 4 || digits.len() == 6)
            .then_some(sign * (at(0)? * 3_600 + at(2)? * 60 + seconds))
    };
    let parts: Vec<Part> = component
        .children
        .iter()
        .filter(|c| c.name == "STANDARD" || c.name == "DAYLIGHT")
        .filter_map(|part| {
            let When::Wall(start, _) = when(part.first("DTSTART")?)? else {
                return None;
            };
            Some(Part {
                start,
                rule: part.first("RRULE").and_then(|l| rule(&l.value)),
                from: offset(part, "TZOFFSETFROM")?,
                to: offset(part, "TZOFFSETTO")?,
            })
        })
        .collect();
    (!parts.is_empty()).then(|| (id, Zone::new(parts)))
}

/// R15: the steps a read may still spend: one per period and per day a repeat looks at, and one per time read in a
/// zone the file does not define. Once one is asked for with none left, the read is too much.
struct Budget {
    left: Cell<u64>,
    over: Cell<bool>,
}

impl Budget {
    /// Spends a step; false, and the read too much, when none is left.
    fn spend(&self) -> bool {
        match self.left.get().checked_sub(1) {
            Some(left) => {
                self.left.set(left);
                true
            }
            None => {
                self.over.set(true);
                false
            }
        }
    }
}

/// The file's zones by id, the caller's zone for the others, and the read's budget.
struct Zones<'a> {
    file: HashMap<&'a str, Zone>,
    os: &'a dyn Fn(Option<&str>, Civil) -> Option<i64>,
    budget: Budget,
}

impl Zones<'_> {
    /// The UTC second of the wall-clock second `wall` in `zone`, or with none in the computer's; a zone neither the
    /// file nor the caller knows is read as the computer's. None once the budget is spent.
    fn utc(&self, wall: i64, zone: Option<&str>) -> Option<i64> {
        if self.budget.over.get() {
            return None;
        }
        if let Some(file_zone) = zone.and_then(|z| self.file.get(z)) {
            let offset = self.offset(file_zone, wall);
            return (!self.budget.over.get()).then_some(wall - offset);
        }
        let civil = Civil::of(wall);
        let ms = match self.budget.spend() {
            false => None,
            true => (self.os)(zone, civil),
        };
        let ms = match (ms, zone) {
            (None, Some(_)) if self.budget.spend() => (self.os)(None, civil),
            (ms, _) => ms,
        };
        ms.map(|ms| ms.div_euclid(1_000))
    }

    /// The UTC second of a time, a wall-clock one in its own zone or, without one, in `zone`; none for a date.
    fn instant(&self, when: When, zone: Option<Option<&str>>) -> Option<i64> {
        match when {
            When::Date(_) => None,
            When::Utc(at) => Some(at),
            When::Wall(wall, own) => self.utc(wall, own.or(zone.flatten())),
        }
    }

    /// R15: the offset at `wall` of a zone of the file: the `TZOFFSETTO` of the part with the latest start not after
    /// it, but its `TZOFFSETFROM` for a wall-clock time the change to it skips; else, before every start, the earliest
    /// part's `TZOFFSETFROM`. Each part looked at spends a step, and none is looked at once they are spent.
    fn offset(&self, zone: &Zone, wall: i64) -> i64 {
        let latest = zone
            .parts
            .iter()
            .take_while(|_| self.budget.spend())
            .filter_map(|part| {
                #[cfg(test)]
                VISITED.with(|n| n.set(n.get() + 1));
                // A yearly change happens once in any 400 days before `end`.
                let last = |end: i64| {
                    let rule = part.rule.as_ref()?;
                    let onsets = expand(
                        rule,
                        part.start,
                        end - 400 * DAY,
                        end,
                        &|w| Some(w - part.from),
                        &self.budget,
                    );
                    onsets.last().copied()
                };
                let onset = match &part.rule {
                    None => (part.start <= wall).then_some(part.start),
                    Some(rule) => last(wall).or_else(|| {
                        // A rule that has ended: its last change before its `UNTIL`.
                        let end = match rule.until? {
                            When::Utc(at) => at + part.from,
                            When::Date(day) => day * DAY + DAY - 1,
                            When::Wall(at, _) => at,
                        };
                        (end < wall).then(|| last(end)).flatten()
                    }),
                };
                onset.map(|onset| (onset, part.from, part.to))
            })
            .max_by_key(|(onset, _, _)| *onset);
        match latest {
            // A change forward skips the wall-clock times from its start to its new offset: RFC 5545 reads those with
            // the offset before it.
            Some((onset, from, to)) if to > from && wall < onset + (to - from) => from,
            Some((_, _, to)) => to,
            None => zone.before,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Freq {
    Daily,
    Weekly,
    Monthly,
    Yearly,
}

/// R15: a `RRULE` Delia repeats.
struct Rule {
    freq: Freq,
    interval: i64,
    count: Option<u64>,
    until: Option<When<'static>>,
    /// The ordinal, 0 for every one, and the weekday, 0 for Monday.
    by_day: Vec<(i64, i64)>,
    by_month_day: Vec<i64>,
    by_month: Vec<i64>,
    week_start: i64,
}

/// `MO` to `SU` as 0 to 6.
fn weekday_named(text: &str) -> Option<i64> {
    ["MO", "TU", "WE", "TH", "FR", "SA", "SU"]
        .iter()
        .position(|d| text.eq_ignore_ascii_case(d))
        .map(|n| n as i64)
}

/// The weekday of `day` since 1970-01-01, a Thursday, 0 for Monday.
fn weekday(day: i64) -> i64 {
    (day + 3).rem_euclid(7)
}

/// R15: the rule of a `RRULE` value; none for one Delia does not repeat, so its event has only its start.
fn rule(text: &str) -> Option<Rule> {
    let mut freq = None;
    let mut rule = Rule {
        freq: Freq::Daily,
        interval: 1,
        count: None,
        until: None,
        by_day: Vec::new(),
        by_month_day: Vec::new(),
        by_month: Vec::new(),
        week_start: 0,
    };
    let numbers = |value: &str, range: std::ops::RangeInclusive<i64>| -> Option<Vec<i64>> {
        value
            .split(',')
            .map(|n| {
                n.trim()
                    .parse()
                    .ok()
                    .filter(|n| *n != 0 && range.contains(n))
            })
            .collect()
    };
    for part in text.trim().split(';') {
        let (key, value) = part.split_once('=')?;
        let value = value.trim();
        match key.trim().to_ascii_uppercase().as_str() {
            "FREQ" => {
                freq = Some(match value.to_ascii_uppercase().as_str() {
                    "DAILY" => Freq::Daily,
                    "WEEKLY" => Freq::Weekly,
                    "MONTHLY" => Freq::Monthly,
                    "YEARLY" => Freq::Yearly,
                    _ => return None,
                })
            }
            // At most 65535, which keeps every period's date in range.
            "INTERVAL" => rule.interval = value.parse::<u16>().ok().filter(|n| *n > 0)?.into(),
            "COUNT" => rule.count = Some(value.parse().ok().filter(|n| *n > 0)?),
            "UNTIL" => rule.until = Some(parse_when(value, None)?),
            "BYDAY" => {
                for day in value.split(',') {
                    let day = day.trim();
                    let split = day.len().checked_sub(2)?;
                    let ordinal = match day.get(..split)? {
                        "" => 0,
                        n => n.parse().ok().filter(|n: &i64| *n != 0 && n.abs() <= 5)?,
                    };
                    rule.by_day
                        .push((ordinal, weekday_named(day.get(split..)?)?));
                }
            }
            "BYMONTHDAY" => rule.by_month_day = numbers(value, -31..=31)?,
            "BYMONTH" => rule.by_month = numbers(value, 1..=12)?,
            "WKST" => rule.week_start = weekday_named(value)?,
            "BYSETPOS" | "BYWEEKNO" | "BYYEARDAY" | "BYHOUR" | "BYMINUTE" | "BYSECOND" => {
                return None;
            }
            _ => {}
        }
    }
    rule.freq = freq?;
    // Each value once, so a rule that repeats one costs no more than one that names it.
    rule.by_day.sort_unstable();
    rule.by_day.dedup();
    rule.by_month_day.sort_unstable();
    rule.by_month_day.dedup();
    rule.by_month.sort_unstable();
    rule.by_month.dedup();
    // An ordinal weekday is read within a month only.
    let ordinal = rule.by_day.iter().any(|(n, _)| *n != 0);
    let month_less = match rule.freq {
        Freq::Daily | Freq::Weekly => true,
        Freq::Monthly => false,
        Freq::Yearly => rule.by_month.is_empty(),
    };
    (!(ordinal && month_less)).then_some(rule)
}

/// R15: the wall-clock seconds of `rule`'s occurrences from `start`, its first, that fall in `low..=high`, ascending.
/// `utc` gives an occurrence's UTC second, for an `UNTIL` in UTC. Each period, each month and each day looked at
/// spends a step of `budget`, each month before its days are worked out; with none left the repeat ends, and the read
/// is too much.
fn expand(
    rule: &Rule,
    start: i64,
    low: i64,
    high: i64,
    utc: &dyn Fn(i64) -> Option<i64>,
    budget: &Budget,
) -> Vec<i64> {
    let past = |wall: i64| match rule.until {
        None => false,
        Some(When::Date(day)) => wall.div_euclid(DAY) > day,
        Some(When::Wall(until, _)) => wall > until,
        Some(When::Utc(until)) => utc(wall).is_none_or(|at| at > until),
    };
    let mut found = Vec::new();
    if past(start) {
        return found;
    }
    if (low..=high).contains(&start) {
        found.push(start);
    }
    let (first_day, time) = (start.div_euclid(DAY), start.rem_euclid(DAY));
    let (year, month, day) = civil_from_days(first_day);
    let first_week = first_day - (weekday(first_day) - rule.week_start).rem_euclid(7);
    let first_month = year * 12 + month - 1;
    // Without a count, the periods before the window need not be looked at.
    let mut period = match rule.count {
        Some(_) => 0,
        None => {
            let low_day = low.div_euclid(DAY);
            let (low_year, low_month, _) = civil_from_days(low_day);
            let periods = match rule.freq {
                Freq::Daily => low_day - first_day,
                Freq::Weekly => (low_day - first_week).div_euclid(7),
                Freq::Monthly => low_year * 12 + low_month - 1 - first_month,
                Freq::Yearly => low_year - year,
            };
            (periods.div_euclid(rule.interval) - 1).max(0)
        }
    };
    let mut seen = 1;
    loop {
        if !budget.spend() {
            return found;
        }
        let n = period * rule.interval;
        let (begins, days) = match rule.freq {
            Freq::Daily => (first_day + n, vec![first_day + n]),
            Freq::Weekly => {
                let week = first_week + 7 * n;
                let weekdays = match rule.by_day.is_empty() {
                    true => vec![weekday(first_day)],
                    false => rule.by_day.iter().map(|(_, d)| *d).collect(),
                };
                let days = weekdays
                    .iter()
                    .map(|d| week + (d - rule.week_start).rem_euclid(7))
                    .collect();
                (week, days)
            }
            Freq::Monthly => {
                let (y, m) = (
                    (first_month + n).div_euclid(12),
                    (first_month + n).rem_euclid(12) + 1,
                );
                if !budget.spend() {
                    return found;
                }
                (days_from_civil(y, m, 1), month_days(rule, y, m, day))
            }
            Freq::Yearly => {
                let y = year + n;
                let months = match (
                    rule.by_month.is_empty(),
                    rule.by_month_day.is_empty() && rule.by_day.is_empty(),
                ) {
                    (false, _) => rule.by_month.clone(),
                    (true, false) => (1..=12).collect(),
                    (true, true) => vec![month],
                };
                let mut days = Vec::new();
                for m in months {
                    if !budget.spend() {
                        return found;
                    }
                    days.extend(month_days(rule, y, m, day));
                }
                (days_from_civil(y, 1, 1), days)
            }
        };
        if begins * DAY > high {
            return found;
        }
        let mut days: Vec<i64> = days
            .into_iter()
            .filter(|d| {
                let (y, m, dom) = civil_from_days(*d);
                let length = days_in_month(y, m);
                (rule.by_month.is_empty() || rule.by_month.contains(&m))
                    && (rule.freq != Freq::Daily
                        || ((rule.by_month_day.is_empty()
                            || rule
                                .by_month_day
                                .iter()
                                .any(|n| *n == dom || *n == dom - length - 1))
                            && (rule.by_day.is_empty()
                                || rule.by_day.iter().any(|(_, w)| *w == weekday(*d)))))
            })
            .collect();
        days.sort_unstable();
        days.dedup();
        for d in days {
            if !budget.spend() {
                return found;
            }
            let wall = d * DAY + time;
            if wall <= start {
                continue;
            }
            if wall > high || past(wall) || rule.count.is_some_and(|count| seen >= count) {
                return found;
            }
            seen += 1;
            if wall >= low {
                found.push(wall);
            }
        }
        period += 1;
    }
}

/// The days, since 1970, of `month` of `year` that `rule` takes: its `BYMONTHDAY`s (negative from the end), only on its
/// `BYDAY`s when it has both; else its `BYDAY`s, an ordinal the nth or nth-from-last of that weekday; else `day`,
/// when the month has it.
fn month_days(rule: &Rule, year: i64, month: i64, day: i64) -> Vec<i64> {
    let first = days_from_civil(year, month, 1);
    let length = days_in_month(year, month);
    let on_weekday = |d: i64| {
        rule.by_day.iter().any(|(ordinal, w)| {
            weekday(first + d - 1) == *w
                && (*ordinal == 0
                    || *ordinal == (d - 1) / 7 + 1
                    || *ordinal == -((length - d) / 7 + 1))
        })
    };
    let days: Vec<i64> = if !rule.by_month_day.is_empty() {
        (1..=length)
            .filter(|d| {
                rule.by_month_day.iter().any(|n| {
                    #[cfg(test)]
                    COMPARED.with(|c| c.set(c.get() + 1));
                    n == d || *n == d - length - 1
                })
            })
            .filter(|d| rule.by_day.is_empty() || on_weekday(*d))
            .collect()
    } else if !rule.by_day.is_empty() {
        (1..=length).filter(|d| on_weekday(*d)).collect()
    } else {
        (day <= length).then_some(day).into_iter().collect()
    };
    days.into_iter().map(|d| first + d - 1).collect()
}

/// The event's `UID`; none when it has none.
fn uid(e: &Component) -> Option<&str> {
    Some(e.first("UID")?.value.trim()).filter(|uid| !uid.is_empty())
}

/// What a meeting shows, the same for each of its occurrences.
struct Meeting {
    title: String,
    people: Vec<String>,
    conference: bool,
    agenda: String,
    links: Vec<String>,
}

/// A text value with its escapes read: `\n` (or `\N`) a line break, and `\,`, `\;` and `\\` the character.
fn text(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    let mut chars = value.chars();
    while let Some(c) = chars.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        match chars.next() {
            Some('n' | 'N') => out.push('\n'),
            Some(next) => out.push(next),
            None => out.push('\\'),
        }
    }
    out
}

/// The address of an `ORGANIZER` or `ATTENDEE` that is a `mailto:` one.
fn address(line: &Line) -> Option<&str> {
    let value = line.value.trim();
    value
        .get(..7)
        .filter(|scheme| scheme.eq_ignore_ascii_case("mailto:"))
        .map(|_| value[7..].trim())
}

/// R15: what an event shows as a meeting; none when it is cancelled, has no title or the user declined it. Each
/// attendee spends a step of `budget`, and names are taken only until there are `max_attendees`.
fn meeting(
    e: &Component,
    user: Option<&str>,
    limits: &EventLimits,
    budget: &Budget,
) -> Option<Meeting> {
    let cancelled = e
        .first("STATUS")
        .is_some_and(|l| l.value.trim().eq_ignore_ascii_case("CANCELLED"));
    let title: String = text(&e.first("SUMMARY")?.value)
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect();
    let title = title.trim();
    if cancelled || title.is_empty() {
        return None;
    }
    let is_user = |a: Option<&str>| a.zip(user).is_some_and(|(a, u)| a.eq_ignore_ascii_case(u));
    let organizer = e.first("ORGANIZER");
    let organizer_address = organizer.and_then(address);
    let mut people: Vec<String> = Vec::new();
    let mut add = |person: &Line| {
        if people.len() >= limits.max_attendees {
            return;
        }
        let at = address(person);
        let name = person
            .param("CN")
            .map(str::trim)
            .filter(|n| !n.is_empty() && at.is_none_or(|a| !n.eq_ignore_ascii_case(a)))
            .or_else(|| {
                at?.split('@')
                    .next()
                    .map(str::trim)
                    .filter(|n| !n.is_empty())
            });
        if let Some(name) = name
            && !people
                .iter()
                .any(|p| p.to_lowercase() == name.to_lowercase())
        {
            people.push(name.to_string());
        }
    };
    if let Some(organizer) = organizer.filter(|_| !is_user(organizer_address)) {
        add(organizer);
    }
    for person in e.all("ATTENDEE") {
        if !budget.spend() {
            return None;
        }
        let at = address(person);
        if is_user(at) {
            if person
                .param("PARTSTAT")
                .is_some_and(|p| p.eq_ignore_ascii_case("DECLINED"))
            {
                return None;
            }
            continue;
        }
        let room = person
            .param("CUTYPE")
            .is_some_and(|t| t.eq_ignore_ascii_case("ROOM") || t.eq_ignore_ascii_case("RESOURCE"));
        let organizer_again = at
            .zip(organizer_address)
            .is_some_and(|(a, o)| a.eq_ignore_ascii_case(o));
        if !room && !organizer_again {
            add(person);
        }
    }
    // R2: where its call may be, for a recording to find it by.
    let links: Vec<String> = ["URL", "LOCATION", "DESCRIPTION", "X-GOOGLE-CONFERENCE"]
        .iter()
        .filter_map(|name| e.first(name))
        .map(|l| text(&l.value))
        .filter(|t| !t.trim().is_empty())
        .collect();
    let conference = links.iter().any(|t| links_to(t, limits.conference_hosts));
    let agenda = e
        .first("DESCRIPTION")
        .map(|l| {
            text(&l.value)
                .chars()
                .take(limits.max_agenda_chars)
                .collect()
        })
        .unwrap_or_default();
    Some(Meeting {
        title: title.to_string(),
        people,
        conference,
        agenda,
        links,
    })
}

/// Whether `text` holds an `http` or `https` link whose host is one of `hosts` or under one.
pub(crate) fn links_to(text: &str, hosts: &[String]) -> bool {
    let text = text.to_ascii_lowercase();
    text.match_indices("http").any(|(at, _)| {
        let rest = &text[at..];
        let Some(rest) = rest
            .strip_prefix("https://")
            .or_else(|| rest.strip_prefix("http://"))
        else {
            return false;
        };
        let authority = rest
            .split(|c: char| c.is_whitespace() || "/?#<>\"')],".contains(c))
            .next()
            .unwrap_or_default();
        let host = authority.rsplit('@').next().unwrap_or_default();
        let host = host.split(':').next().unwrap_or_default();
        hosts.iter().any(|h| {
            let h = h.to_ascii_lowercase();
            host == h
                || host
                    .strip_suffix(&h)
                    .is_some_and(|rest| rest.ends_with('.'))
        })
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn utc_zone(_: Option<&str>, at: Civil) -> Option<i64> {
        let days = days_from_civil(at.year, at.month, at.day);
        Some(((days * 24 + at.hour) * 60 + at.minute) * 60_000 + at.second * 1_000)
    }

    fn titles(file: &[u8], steps: u64) -> Result<Vec<(String, i64)>, Unread> {
        let hosts = vec!["video.example.com".to_string()];
        let limits = EventLimits {
            conference_hosts: &hosts,
            max_attendees: 30,
            max_agenda_chars: 2_000,
        };
        let read = Read {
            from_ms: 1_795_651_200_000, // 2026-11-26T00:00:00Z
            to_ms: 1_795_737_600_000,
            max: 50,
            limits: &limits,
            max_value_chars: 8_192,
            max_steps: steps,
            zone: &utc_zone,
        };
        meetings(file, &read)
            .map(|events| events.into_iter().map(|e| (e.title, e.start_ms)).collect())
    }

    const NOON: i64 = 1_795_694_400_000; // 2026-11-26T12:00:00Z

    fn zones(steps: u64) -> Zones<'static> {
        Zones {
            file: HashMap::new(),
            os: &utc_zone,
            budget: Budget {
                left: Cell::new(steps),
                over: Cell::new(false),
            },
        }
    }

    // spec: calendar R15
    #[test]
    fn a_character_folded_across_lines_comes_back_whole() {
        let mut file = b"BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:a\r\nDTSTART:20261126T120000Z\r\nDTEND:20261126T130000Z\r\nSUMMARY:Planificaci\xC3".to_vec();
        file.extend_from_slice(b"\r\n \xB3n\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n");
        assert_eq!(
            titles(&file, 1_000),
            Ok(vec![("Planificación".to_string(), NOON)])
        );
    }

    /// The ids of a file's meetings on 2026-11-26.
    fn ids(file: &str) -> Vec<String> {
        let hosts = Vec::new();
        let limits = EventLimits {
            conference_hosts: &hosts,
            max_attendees: 30,
            max_agenda_chars: 2_000,
        };
        let read = Read {
            from_ms: 1_795_651_200_000,
            to_ms: 1_795_737_600_000,
            max: 50,
            limits: &limits,
            max_value_chars: 8_192,
            max_steps: 1_000_000,
            zone: &utc_zone,
        };
        meetings(file.as_bytes(), &read)
            .unwrap()
            .into_iter()
            .map(|e| e.id)
            .collect()
    }

    // spec: calendar R15
    #[test]
    fn a_moved_occurrence_keeps_the_id_of_the_start_it_was_moved_from() {
        // Yesterday's noon meeting moved onto today's noon: two meetings at noon, each its own.
        let file = "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nDTSTART:20261120T120000Z\nDTEND:20261120T130000Z\nRRULE:FREQ=DAILY\nSUMMARY:Daily\nEND:VEVENT\nBEGIN:VEVENT\nUID:a\nRECURRENCE-ID:20261125T120000Z\nDTSTART:20261126T120000Z\nDTEND:20261126T130000Z\nSUMMARY:Moved\nEND:VEVENT\nEND:VCALENDAR\n";
        let mut found = ids(file);
        found.sort();
        assert_eq!(
            found,
            [format!("a:{}", NOON - 86_400_000), format!("a:{NOON}")]
        );
    }

    // spec: calendar R15
    #[test]
    fn excluded_dates_are_looked_up_once_for_each_occurrence() {
        // A daily meeting since 2000 that lasts a century, and 10,000 excluded times none of its occurrences have.
        let excluded: String = (0..10_000)
            .map(|day| {
                let (y, m, d) = civil_from_days(days_from_civil(2000, 1, 1) + day);
                format!("EXDATE:{y:04}{m:02}{d:02}T130000Z\n")
            })
            .collect();
        let file = format!(
            "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nDTSTART:20000101T120000Z\nDTEND:21000101T120000Z\nRRULE:FREQ=DAILY;UNTIL=21000101T000000Z\n{excluded}SUMMARY:Century\nEND:VEVENT\nEND:VCALENDAR\n"
        );
        LOOKED.with(|n| n.set(0));
        assert_eq!(
            titles(file.as_bytes(), 1_000_000).map(|found| found.len()),
            Ok(50)
        );
        let looked = LOOKED.with(Cell::get);
        assert!(
            looked < 100_000,
            "{looked} lookups: one for each occurrence, not one for each pair"
        );
    }

    // spec: calendar R15
    #[test]
    fn a_rule_that_gives_only_its_start_still_takes_its_exceptions() {
        let file = "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nDTSTART:20261126T120000Z\nDTEND:20261126T130000Z\nRRULE:FREQ=HOURLY\nEXDATE:20261126T120000Z\nSUMMARY:Excluded\nEND:VEVENT\nBEGIN:VEVENT\nUID:b\nDTSTART:20261126T120000Z\nDTEND:20261126T130000Z\nRRULE:FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1\nSUMMARY:Cancelled\nEND:VEVENT\nBEGIN:VEVENT\nUID:b\nRECURRENCE-ID:20261126T120000Z\nDTSTART:20261126T120000Z\nDTEND:20261126T130000Z\nSTATUS:CANCELLED\nSUMMARY:Cancelled\nEND:VEVENT\nBEGIN:VEVENT\nUID:c\nDTSTART:20261126T120000Z\nDTEND:20261126T130000Z\nRRULE:FREQ=HOURLY\nSUMMARY:Kept\nEND:VEVENT\nEND:VCALENDAR\n";
        assert_eq!(
            titles(file.as_bytes(), 1_000),
            Ok(vec![("Kept".to_string(), NOON)])
        );
    }

    // spec: calendar R15
    #[test]
    fn each_part_of_a_zone_looked_at_spends_a_step() {
        // A zone of 2,000 parts that do not repeat, and 20 meetings in it: 80,000 looks at a part.
        let parts: String = (0..2_000)
            .map(|n| {
                let (y, m, d) = civil_from_days(days_from_civil(1900, 1, 1) + n);
                format!("BEGIN:STANDARD\nDTSTART:{y:04}{m:02}{d:02}T000000\nTZOFFSETFROM:+0000\nTZOFFSETTO:+0000\nEND:STANDARD\n")
            })
            .collect();
        let events: String = (0..20)
            .map(|n| format!("BEGIN:VEVENT\nUID:{n}\nDTSTART;TZID=Z:20261126T120000\nDTEND;TZID=Z:20261126T130000\nSUMMARY:Zoned\nEND:VEVENT\n"))
            .collect();
        let file = format!(
            "BEGIN:VCALENDAR\nBEGIN:VTIMEZONE\nTZID:Z\n{parts}END:VTIMEZONE\n{events}END:VCALENDAR\n"
        );
        assert_eq!(
            titles(file.as_bytes(), 1_000_000).map(|found| found.len()),
            Ok(20)
        );
        assert_eq!(titles(file.as_bytes(), 10_000), Err(Unread::TooComplex));
    }

    // spec: calendar R15
    #[test]
    fn a_long_occurrence_moved_away_is_gone_from_the_window_it_overlapped() {
        // A week-long weekly meeting; the one from 22 November, under way on the 26th, moved to 5 December.
        let file = "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nDTSTART:20261101T120000Z\nDTEND:20261108T120000Z\nRRULE:FREQ=WEEKLY\nSUMMARY:Week\nEND:VEVENT\nBEGIN:VEVENT\nUID:a\nRECURRENCE-ID:20261122T120000Z\nDTSTART:20261205T120000Z\nDTEND:20261212T120000Z\nSUMMARY:Week\nEND:VEVENT\nEND:VCALENDAR\n";
        assert_eq!(titles(file.as_bytes(), 1_000), Ok(vec![]));
    }

    // spec: calendar R15
    #[test]
    fn copies_of_one_occurrence_never_hide_another_meeting() {
        // Fifty copies of one noon meeting fill the read's fifty places only once.
        let copy = "BEGIN:VEVENT\nUID:a\nDTSTART:20261126T120000Z\nDTEND:20261126T123000Z\nSUMMARY:Copied\nEND:VEVENT\n";
        let file = format!(
            "BEGIN:VCALENDAR\n{}BEGIN:VEVENT\nUID:b\nDTSTART:20261126T130000Z\nDTEND:20261126T133000Z\nSUMMARY:Later\nEND:VEVENT\nEND:VCALENDAR\n",
            copy.repeat(50)
        );
        assert_eq!(
            titles(file.as_bytes(), 1_000),
            Ok(vec![
                ("Copied".to_string(), NOON),
                ("Later".to_string(), NOON + 3_600_000)
            ])
        );
    }

    // spec: calendar R15
    #[test]
    fn a_rule_reads_each_of_its_values_once() {
        let rule = rule("FREQ=YEARLY;BYMONTH=1,1,3,1;BYMONTHDAY=31,31,-1;BYDAY=MO,MO,1TU").unwrap();
        assert_eq!(rule.by_month, [1, 3]);
        assert_eq!(rule.by_month_day, [-1, 31]);
        assert_eq!(rule.by_day, [(0, 0), (1, 1)]);
        // 2,000 Januaries and 1,300 31sts in one rule cost no more than one of each.
        let months = vec!["1"; 2_000].join(",");
        let days = vec!["31"; 1_300].join(",");
        let file = format!(
            "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nDTSTART:20200131T120000Z\nDTEND:20200131T130000Z\nRRULE:FREQ=YEARLY;COUNT=999999;BYMONTH={months};BYMONTHDAY={days}\nSUMMARY:Once a year\nEND:VEVENT\nEND:VCALENDAR\n"
        );
        COMPARED.with(|n| n.set(0));
        assert_eq!(titles(file.as_bytes(), 1_000_000), Ok(vec![]));
        let compared = COMPARED.with(Cell::get);
        assert!(compared < 10_000, "{compared} comparisons");
    }

    // spec: calendar R15
    #[test]
    fn a_spent_budget_stops_every_zone_scan() {
        let parts: String = (0..10_000)
            .map(|n| {
                let (y, m, d) = civil_from_days(days_from_civil(1900, 1, 1) + n);
                format!("BEGIN:STANDARD\nDTSTART:{y:04}{m:02}{d:02}T000000\nTZOFFSETFROM:+0000\nTZOFFSETTO:+0000\nEND:STANDARD\n")
            })
            .collect();
        let events: String = (0..200)
            .map(|n| format!("BEGIN:VEVENT\nUID:{n}\nDTSTART;TZID=Z:20261126T120000\nDTEND;TZID=Z:20261126T130000\nSUMMARY:Zoned\nEND:VEVENT\n"))
            .collect();
        let file = format!(
            "BEGIN:VCALENDAR\nBEGIN:VTIMEZONE\nTZID:Z\n{parts}END:VTIMEZONE\n{events}END:VCALENDAR\n"
        );
        VISITED.with(|n| n.set(0));
        assert_eq!(titles(file.as_bytes(), 1_000), Err(Unread::TooComplex));
        let visited = VISITED.with(Cell::get);
        assert!(
            visited <= 1_000,
            "{visited} parts looked at with 1,000 steps"
        );
    }

    // spec: calendar R15
    #[test]
    fn an_exception_with_no_zone_on_a_utc_meeting_is_in_utc() {
        let hosts = Vec::new();
        let limits = EventLimits {
            conference_hosts: &hosts,
            max_attendees: 30,
            max_agenda_chars: 2_000,
        };
        // The computer an hour ahead of UTC: a floating time on it is not the meeting's.
        let local = |zone: Option<&str>, at: Civil| Some(utc_zone(zone, at)? - 3_600_000);
        let read = Read {
            from_ms: 1_795_651_200_000,
            to_ms: 1_795_737_600_000,
            max: 50,
            limits: &limits,
            max_value_chars: 8_192,
            max_steps: 1_000,
            zone: &local,
        };
        let file = b"BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nDTSTART:20261120T120000Z\nDTEND:20261120T130000Z\nRRULE:FREQ=DAILY\nEXDATE:20261126T120000\nSUMMARY:Daily\nEND:VEVENT\nEND:VCALENDAR\n";
        assert_eq!(meetings(file, &read).map(|found| found.len()), Ok(0));
    }

    // spec: calendar R15
    #[test]
    fn only_the_meetings_a_read_keeps_get_a_copy_of_their_words() {
        // A daily meeting since 2000 that lasts a century: thousands of its occurrences are under way at once.
        let summary = "S".repeat(1_024);
        let file = format!(
            "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nDTSTART:20000101T120000Z\nDTEND:21000101T120000Z\nRRULE:FREQ=DAILY;UNTIL=21000101T000000Z\nSUMMARY:{summary}\nEND:VEVENT\nEND:VCALENDAR\n"
        );
        BUILT.with(|n| n.set(0));
        let found = titles(file.as_bytes(), 1_000_000).unwrap();
        assert_eq!(found.len(), 50);
        assert_eq!(
            BUILT.with(Cell::get),
            50,
            "one copy for each meeting kept, none for the others"
        );
    }

    // spec: calendar R15
    #[test]
    fn a_value_is_read_to_its_first_characters() {
        let summary = "é".repeat(1 << 20);
        let file = format!(
            "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nDTSTART:20261126T120000Z\nDTEND:20261126T130000Z\nSUMMARY:{summary}\nEND:VEVENT\nEND:VCALENDAR\n"
        );
        let found = titles(file.as_bytes(), 1_000).unwrap();
        assert_eq!(found[0].0, "é".repeat(8_192));
        let quoted = line("X;CN=\"abcdef\":ghijkl", 3).unwrap();
        assert_eq!(
            (quoted.param("CN"), quoted.value.as_str()),
            (Some("abc"), "ghi")
        );
    }

    // spec: calendar R15
    #[test]
    fn each_attendee_spends_a_step() {
        let people: String = (0..5_000)
            .map(|n| format!("ATTENDEE;CN=Person {n}:mailto:p{n}@example.com\n"))
            .collect();
        let file = format!(
            "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nDTSTART:20261126T120000Z\nDTEND:20261126T130000Z\nSUMMARY:Crowd\n{people}END:VEVENT\nEND:VCALENDAR\n"
        );
        assert_eq!(
            titles(file.as_bytes(), 1_000_000).map(|found| found.len()),
            Ok(1)
        );
        assert_eq!(titles(file.as_bytes(), 1_000), Err(Unread::TooComplex));
    }

    // spec: calendar R15
    #[test]
    fn a_duration_past_what_a_time_holds_gives_no_meeting() {
        for length in [
            "PT9223372036854775807S",
            "PT9223372036854775S",
            "P15250284452471W",
        ] {
            let file = format!(
                "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nDTSTART:20261126T120000Z\nDURATION:{length}\nSUMMARY:Forever\nEND:VEVENT\nBEGIN:VEVENT\nUID:b\nDTSTART:20261126T120000Z\nDURATION:PT1H\nSUMMARY:Hour\nEND:VEVENT\nEND:VCALENDAR\n"
            );
            assert_eq!(
                titles(file.as_bytes(), 1_000),
                Ok(vec![("Hour".to_string(), NOON)]),
                "{length}"
            );
        }
    }

    // spec: calendar R15
    #[test]
    fn nesting_past_the_deepest_part_read_is_counted_not_kept() {
        let deep = "BEGIN:X\n".repeat(100_000);
        let shut = "END:X\n".repeat(100_000);
        let event = "BEGIN:VEVENT\nUID:a\nDTSTART:20261126T120000Z\nDTEND:20261126T130000Z\nSUMMARY:After\nEND:VEVENT\n";
        let closed = format!("BEGIN:VCALENDAR\n{deep}{shut}{event}END:VCALENDAR\n");
        assert_eq!(
            titles(closed.as_bytes(), 1_000),
            Ok(vec![("After".to_string(), NOON)])
        );
        // Never closed: read to the end all the same.
        let open = format!("BEGIN:VCALENDAR\n{event}{deep}");
        assert_eq!(
            titles(open.as_bytes(), 1_000),
            Ok(vec![("After".to_string(), NOON)])
        );
    }

    // spec: calendar R15
    #[test]
    fn each_day_a_repeat_looks_at_spends_a_step() {
        // A yearly rule on every weekday since 1900: about 46,000 days in 127 periods.
        let file = b"BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nDTSTART:19000101T120000Z\nDTEND:19000101T130000Z\nRRULE:FREQ=YEARLY;COUNT=999999;BYDAY=MO,TU,WE,TH,FR,SA,SU\nSUMMARY:Every day\nEND:VEVENT\nEND:VCALENDAR\n";
        assert_eq!(
            titles(file, 1_000_000),
            Ok(vec![("Every day".to_string(), NOON)])
        );
        assert_eq!(titles(file, 10_000), Err(Unread::TooComplex));
    }

    // spec: calendar R15
    #[test]
    fn a_zone_whose_rules_all_ended_keeps_its_last_change() {
        // Summer time kept for good from 2011: both rules end, and nothing starts after them.
        let parts = vec![
            Part {
                start: days_from_civil(1970, 3, 29) * DAY + 2 * 3_600,
                rule: rule("FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU;UNTIL=20110326T230000Z"),
                from: 10_800,
                to: 14_400,
            },
            Part {
                start: days_from_civil(1970, 10, 25) * DAY + 3 * 3_600,
                rule: rule("FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU;UNTIL=20101030T230000Z"),
                from: 14_400,
                to: 10_800,
            },
        ];
        let (zones, parts) = (zones(1_000), Zone::new(parts));
        let at = |y: i64, m: i64, d: i64| zones.offset(&parts, days_from_civil(y, m, d) * DAY);
        assert_eq!(at(2010, 12, 1), 10_800, "winter time while the rules ran");
        assert_eq!(
            at(2026, 1, 15),
            14_400,
            "the last change, to summer time, holds"
        );
        assert_eq!(at(2026, 7, 1), 14_400);
    }

    // spec: calendar R15
    #[test]
    fn each_time_read_in_the_computers_zone_spends_a_step() {
        let events: String = (0..40)
            .map(|n| format!("BEGIN:VEVENT\nUID:{n}\nDTSTART:20261126T120000\nDTEND:20261126T130000\nSUMMARY:Floating\nEND:VEVENT\n"))
            .collect();
        let file = format!("BEGIN:VCALENDAR\n{events}END:VCALENDAR\n");
        assert_eq!(
            titles(file.as_bytes(), 1_000).map(|found| found.len()),
            Ok(40)
        );
        assert_eq!(titles(file.as_bytes(), 50), Err(Unread::TooComplex));
    }

    // spec: calendar R15
    #[test]
    fn a_byte_order_mark_and_missing_ends_are_read() {
        let file = b"\xEF\xBB\xBFBEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:a\r\nDTSTART:20261126T120000Z\r\nDTEND:20261126T130000Z\r\nSUMMARY:Cut off\r\n";
        assert_eq!(titles(file, 1_000), Ok(vec![("Cut off".to_string(), NOON)]));
        assert_eq!(titles(b"<html></html>", 1_000), Err(Unread::NotCalendar));
    }

    // spec: calendar R15
    #[test]
    fn a_duration_reads_weeks_days_and_times() {
        assert_eq!(duration("PT45M"), Some(2_700));
        assert_eq!(duration("P1DT2H"), Some(93_600));
        assert_eq!(duration("+P1W"), Some(604_800));
        assert_eq!(duration("pt1h30m15s"), Some(5_415));
        for refused in [
            "-PT1H",
            "P",
            "PT",
            "P1H",
            "PT1D",
            "P1DT",
            "P99999999999999999W",
        ] {
            assert_eq!(duration(refused), None, "{refused}");
        }
    }

    // spec: calendar R15
    #[test]
    fn a_repeat_ends_when_the_reads_steps_are_spent() {
        // Every day since 1900, counted from the start, so no period can be skipped.
        let file = b"BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nDTSTART:19000101T120000Z\nDTEND:19000101T130000Z\nRRULE:FREQ=DAILY;COUNT=999999\nSUMMARY:Daily\nEND:VEVENT\nEND:VCALENDAR\n";
        assert_eq!(
            titles(file, 1_000_000),
            Ok(vec![("Daily".to_string(), NOON)])
        );
        assert_eq!(titles(file, 1_000), Err(Unread::TooComplex));
        // A time in a zone of the file is no time once they are spent.
        let zoned = b"BEGIN:VCALENDAR
BEGIN:VTIMEZONE
TZID:Z
BEGIN:STANDARD
DTSTART:16010101T000000
RRULE:FREQ=YEARLY
TZOFFSETFROM:+0100
TZOFFSETTO:+0100
END:STANDARD
END:VTIMEZONE
BEGIN:VEVENT
UID:a
DTSTART;TZID=Z:20261126T130000
DTEND;TZID=Z:20261126T140000
SUMMARY:Zoned
END:VEVENT
END:VCALENDAR
";
        assert_eq!(titles(zoned, 1_000), Ok(vec![("Zoned".to_string(), NOON)]));
        assert_eq!(titles(zoned, 1), Err(Unread::TooComplex));
    }

    // spec: calendar R15
    #[test]
    fn a_rule_without_a_count_skips_the_periods_before_the_window() {
        let file = b"BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a\nDTSTART:19000101T120000Z\nDTEND:19000101T130000Z\nRRULE:FREQ=DAILY\nSUMMARY:Daily\nEND:VEVENT\nEND:VCALENDAR\n";
        assert_eq!(titles(file, 20), Ok(vec![("Daily".to_string(), NOON)]));
    }

    // spec: calendar R15
    #[test]
    fn text_escapes_and_quoted_parameters_are_read() {
        assert_eq!(text(r"a\,b\;c\\d\ne\Nf"), "a,b;c\\d\ne\nf");
        let line = line(
            r#"ATTENDEE;CN="Moss, Ari: PM";ROLE=REQ-PARTICIPANT:mailto:ari@example.com"#,
            100,
        )
        .unwrap();
        assert_eq!(line.param("CN"), Some("Moss, Ari: PM"));
        assert_eq!(line.param("ROLE"), Some("REQ-PARTICIPANT"));
        assert_eq!(address(&line), Some("ari@example.com"));
    }

    // spec: calendar R2 R15
    #[test]
    fn a_meetings_links_are_its_url_location_description_and_conference_values() {
        let file = [
            "BEGIN:VCALENDAR",
            "BEGIN:VEVENT",
            "UID:a",
            "DTSTART:20261126T120000Z",
            "DTEND:20261126T130000Z",
            "SUMMARY:Sync",
            r"LOCATION:Room 4\, https://eu1.video.example.com/j/1",
            "URL:https://example.com/e/1",
            "DESCRIPTION: ",
            "X-GOOGLE-CONFERENCE:https://meet.google.com/abc-defg-hij",
            "END:VEVENT",
            "END:VCALENDAR",
            "",
        ]
        .join("\r\n");
        let hosts = vec!["video.example.com".to_string()];
        let limits = EventLimits {
            conference_hosts: &hosts,
            max_attendees: 30,
            max_agenda_chars: 2_000,
        };
        let read = Read {
            from_ms: 1_795_651_200_000,
            to_ms: 1_795_737_600_000,
            max: 50,
            limits: &limits,
            max_value_chars: 8_192,
            max_steps: 1_000,
            zone: &utc_zone,
        };
        let events = meetings(file.as_bytes(), &read).unwrap();
        assert_eq!(
            events[0].links,
            [
                "https://example.com/e/1",
                "Room 4, https://eu1.video.example.com/j/1",
                "https://meet.google.com/abc-defg-hij",
            ],
            "a blank one is none"
        );
        assert!(events[0].conference);
    }

    // spec: calendar R15
    #[test]
    fn a_conference_link_is_a_link_to_a_listed_host_or_one_under_it() {
        let hosts = [
            "video.example.com".to_string(),
            "call.example.org".to_string(),
        ];
        assert!(links_to("Join https://eu1.video.example.com/j/1", &hosts));
        assert!(links_to("<https://call.example.org/abc>", &hosts));
        assert!(links_to("HTTP://user@Video.Example.COM:443/j/1", &hosts));
        assert!(!links_to("https://notvideo.example.com/j/1", &hosts));
        assert!(!links_to("video.example.com/j/1, call.example.org", &hosts));
        assert!(!links_to(
            "https://example.com/?u=https:/video.example.com",
            &hosts
        ));
    }

    // spec: calendar R15
    #[test]
    fn a_zone_of_the_file_takes_the_latest_change_before_the_time() {
        let parts = vec![
            Part {
                start: days_from_civil(1970, 3, 29) * DAY + 2 * 3_600,
                rule: rule("FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU"),
                from: 3_600,
                to: 7_200,
            },
            Part {
                start: days_from_civil(1970, 10, 25) * DAY + 3 * 3_600,
                rule: rule("FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU"),
                from: 7_200,
                to: 3_600,
            },
        ];
        let (zones, parts) = (zones(1_000), Zone::new(parts));
        let at = |y: i64, m: i64, d: i64, h: i64| {
            zones.offset(&parts, days_from_civil(y, m, d) * DAY + h * 3_600)
        };
        assert_eq!(
            at(2026, 3, 29, 1),
            3_600,
            "before the change to summer time"
        );
        assert_eq!(at(2026, 3, 29, 3), 7_200, "after it");
        let gap = days_from_civil(2026, 3, 29) * DAY + 2 * 3_600 + 30 * 60;
        assert_eq!(
            zones.offset(&parts, gap),
            3_600,
            "02:30 never comes that night, and is read with the offset before the change"
        );
        assert_eq!(
            at(2026, 10, 25, 2),
            7_200,
            "the hour that comes twice is read the first time"
        );
        assert_eq!(at(2026, 10, 25, 3), 3_600);
        assert_eq!(
            at(1960, 1, 1, 0),
            3_600,
            "before every change, the earliest part's offset before it"
        );
    }
}
