// Spec: docs/specs/calendar.md
//! A calendar's private link (R13, R14): the address as it is kept and the host Settings shows, and its read, one GET
//! over https that follows a redirect only to the link's own host or one the config allows, bounded in time and size.

use crate::download::{capped, max_redirects};
use crate::summary::UrlError;
use crate::{Http, next_hop};
use std::time::{Duration, Instant};
use ureq::http::Uri;

/// R13: the link as it is kept, trimmed, `webcal` read as `https` and the scheme in lower case, its path and query as
/// typed; or why it is refused: no URL with a host (`invalid`), a user name or password (`userinfo`), a fragment
/// (`query`), `http` (`insecure`) or any other scheme (`scheme`).
pub fn link_url(text: &str) -> Result<String, UrlError> {
    let text = text.trim();
    if text.contains('#') {
        return Err(UrlError::Query);
    }
    let uri: Uri = text.parse().map_err(|_| UrlError::Invalid)?;
    let scheme = uri
        .scheme_str()
        .ok_or(UrlError::Invalid)?
        .to_ascii_lowercase();
    let authority = uri.authority().ok_or(UrlError::Invalid)?;
    if authority.as_str().contains('@') {
        return Err(UrlError::Userinfo);
    }
    if authority.host().is_empty() {
        return Err(UrlError::Invalid);
    }
    match scheme.as_str() {
        "https" | "webcal" => {}
        "http" => return Err(UrlError::Insecure),
        _ => return Err(UrlError::Scheme),
    }
    let path_and_query = uri.path_and_query().map_or("", |p| p.as_str());
    Ok(format!("https://{}{path_and_query}", authority.as_str()))
}

/// R13: the host of a link `link_url` takes, in lower case: what Settings shows, and what the link is saved for.
pub fn link_host(url: &str) -> Option<String> {
    let uri: Uri = link_url(url).ok()?.parse().ok()?;
    uri.host().map(str::to_ascii_lowercase)
}

/// R14: why a read of the link gave no calendar. It never holds the link.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LinkError {
    /// An answer that is not a 2xx, nor a 304 to a conditional read.
    Status(u16),
    /// A redirect to a host that is neither the link's nor allowed, or more than `maxRedirects` of them.
    Redirect,
    /// An answer that is no iCalendar file.
    Invalid,
    /// An answer whose repeats need more than `link.maxRepeatSteps` steps (R15).
    TooComplex,
    /// The answer did not come within `link.requestTimeoutSeconds`.
    Timeout,
    /// The answer was longer than `link.maxResponseBytes`.
    TooLarge,
    /// No connection, or it broke.
    Network,
}

impl LinkError {
    /// The code the log and the window word the failure by.
    pub fn code(self) -> &'static str {
        match self {
            LinkError::Status(_) => "status",
            LinkError::Redirect => "redirect",
            LinkError::Invalid => "invalid",
            LinkError::TooComplex => "tooComplex",
            LinkError::Timeout => "timeout",
            LinkError::TooLarge => "tooLarge",
            LinkError::Network => "network",
        }
    }
}

/// R14: what a server gave with its answer to make the next read conditional, its `ETag` and its `Last-Modified`, as
/// they came; kept in memory only.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Validators {
    pub etag: Option<String>,
    pub modified: Option<String>,
}

/// R14: a read's answer.
#[derive(Debug, PartialEq, Eq)]
pub enum Answer {
    /// A 2xx: its body, and what makes the next read conditional.
    Fresh {
        body: Vec<u8>,
        validators: Validators,
    },
    /// A 304 to a conditional read: the body read last is the calendar still.
    Same,
}

/// R14: a GET of `url` with no header of its own but, after an answer that gave them, `If-None-Match` and
/// `If-Modified-Since` with `last`'s values; the answer's body, at most `max_bytes` of it. It follows at most
/// `maxRedirects` redirects, each only to a path on the same host or to an `https` address on the link's own host or one
/// of `redirect_hosts`. The whole read, its redirects with it, is bounded by `limit`.
pub fn fetch(
    http: &Http,
    url: &str,
    redirect_hosts: &[String],
    max_bytes: u64,
    last: Option<&Validators>,
    limit: Duration,
) -> Result<Answer, LinkError> {
    let deadline = Instant::now() + limit;
    let own = url
        .parse::<Uri>()
        .ok()
        .and_then(|u| u.host().map(str::to_string));
    let allowed: Vec<String> = redirect_hosts.iter().cloned().chain(own).collect();
    let mut url = url.to_string();
    for _ in 0..=max_redirects() {
        // Each hop gets only what is left of the whole read's time.
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err(LinkError::Timeout);
        }
        let mut request = http
            .agent
            .get(url.as_str())
            .config()
            .timeout_global(Some(left))
            .build();
        if let Some(last) = last {
            if let Some(etag) = &last.etag {
                request = request.header("If-None-Match", etag);
            }
            if let Some(modified) = &last.modified {
                request = request.header("If-Modified-Since", modified);
            }
        }
        let response = request.call().map_err(sent)?;
        let status = response.status();
        if status.as_u16() == 304 && last.is_some() {
            return Ok(Answer::Same);
        }
        if !status.is_redirection() {
            let header = |name: &str| {
                let value = response.headers().get(name)?.to_str().ok()?;
                Some(value.to_string()).filter(|v| !v.is_empty())
            };
            let validators = Validators {
                etag: header("etag"),
                modified: header("last-modified"),
            };
            let (status, body) = capped(response, max_bytes).map_err(sent)?;
            return match status {
                200..=299 => Ok(Answer::Fresh { body, validators }),
                status => Err(LinkError::Status(status)),
            };
        }
        let location = response
            .headers()
            .get("location")
            .and_then(|v| v.to_str().ok())
            .ok_or(LinkError::Status(status.as_u16()))?;
        url = next_hop(&url, location, &allowed).map_err(|_| LinkError::Redirect)?;
    }
    Err(LinkError::Redirect)
}

/// A request's failure as a code; ureq's own error may hold the link, so it is never kept.
fn sent(e: ureq::Error) -> LinkError {
    match e {
        ureq::Error::Timeout(_) => LinkError::Timeout,
        ureq::Error::BodyExceedsLimit(_) => LinkError::TooLarge,
        _ => LinkError::Network,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader, Write};
    use std::net::TcpListener;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::{Arc, Mutex};

    /// A loopback server that answers each request with `answer(head)`, its request line and headers, and keeps each
    /// head.
    fn serve(
        answer: impl Fn(&str) -> Vec<u8> + Send + 'static,
    ) -> (String, Arc<Mutex<Vec<String>>>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let heads = Arc::new(Mutex::new(Vec::new()));
        let kept = heads.clone();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut head = String::new();
                loop {
                    let mut line = String::new();
                    if reader.read_line(&mut line).unwrap_or(0) == 0 || line == "\r\n" {
                        break;
                    }
                    head.push_str(&line);
                }
                kept.lock().unwrap().push(head.clone());
                let _ = stream.write_all(&answer(&head));
            }
        });
        (url, heads)
    }

    /// The path of a request head's first line.
    fn path(head: &str) -> &str {
        head.split(' ').nth(1).unwrap_or_default()
    }

    /// A request head's header names, in lower case and sorted.
    fn names(head: &str) -> Vec<String> {
        let mut names: Vec<String> = head
            .lines()
            .skip(1)
            .filter_map(|l| l.split_once(':'))
            .map(|(name, _)| name.to_ascii_lowercase())
            .collect();
        names.sort();
        names
    }

    fn reply(status: &str, headers: &str, body: &str) -> Vec<u8> {
        format!(
            "HTTP/1.1 {status}\r\n{headers}Content-Length: {}\r\nConnection: close\r\n\r\n{body}",
            body.len()
        )
        .into_bytes()
    }

    const CALENDAR: &str = "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n";
    const LIMIT: Duration = Duration::from_secs(10);

    fn fresh(body: &str) -> Result<Answer, LinkError> {
        Ok(Answer::Fresh {
            body: body.as_bytes().to_vec(),
            validators: Validators::default(),
        })
    }

    // spec: calendar R14
    #[test]
    fn a_read_gets_the_body_with_no_header_of_its_own() {
        let (url, heads) = serve(|_| reply("200 OK", "", CALENDAR));
        let got = fetch(
            &Http::loopback(),
            &format!("{url}/private-abc/basic.ics"),
            &[],
            1_000,
            None,
            LIMIT,
        );
        assert_eq!(got, fresh(CALENDAR));
        let heads = heads.lock().unwrap();
        assert_eq!(heads.len(), 1);
        assert!(heads[0].starts_with("GET /private-abc/basic.ics HTTP/1.1\r\n"));
        // No Referer, no Authorization, no Cookie: only what every request has.
        assert_eq!(names(&heads[0]), ["accept", "host", "user-agent"]);
    }

    // spec: calendar R14
    #[test]
    fn a_read_after_an_answer_with_validators_is_conditional_and_a_304_keeps_the_last_body() {
        const ETAG: &str = "\"v1-abc\"";
        const MODIFIED: &str = "Thu, 26 Nov 2026 08:00:00 GMT";
        let (url, heads) = serve(|head| {
            let lower = head.to_ascii_lowercase();
            match lower.contains("if-none-match") {
                true => reply("304 Not Modified", "", ""),
                false => reply(
                    "200 OK",
                    &format!("ETag: {ETAG}\r\nLast-Modified: {MODIFIED}\r\n"),
                    CALENDAR,
                ),
            }
        });
        let http = Http::loopback();
        let url = format!("{url}/a.ics");
        let first = fetch(&http, &url, &[], 1_000, None, LIMIT).unwrap();
        let validators = Validators {
            etag: Some(ETAG.to_string()),
            modified: Some(MODIFIED.to_string()),
        };
        assert_eq!(
            first,
            Answer::Fresh {
                body: CALENDAR.as_bytes().to_vec(),
                validators: validators.clone(),
            }
        );
        assert_eq!(
            fetch(&http, &url, &[], 1_000, Some(&validators), LIMIT),
            Ok(Answer::Same)
        );
        let heads = heads.lock().unwrap();
        assert_eq!(names(&heads[0]), ["accept", "host", "user-agent"]);
        assert_eq!(
            names(&heads[1]),
            [
                "accept",
                "host",
                "if-modified-since",
                "if-none-match",
                "user-agent"
            ]
        );
        let second = heads[1].to_ascii_lowercase();
        assert!(
            second.contains(&format!("if-none-match: {ETAG}\r\n")),
            "{second}"
        );
        let modified = MODIFIED.to_ascii_lowercase();
        assert!(
            second.contains(&format!("if-modified-since: {modified}\r\n")),
            "{second}"
        );
    }

    // spec: calendar R14
    #[test]
    fn a_304_to_a_read_that_was_not_conditional_is_a_status() {
        let (url, _) = serve(|_| reply("304 Not Modified", "", ""));
        let got = fetch(
            &Http::loopback(),
            &format!("{url}/a.ics"),
            &[],
            1_000,
            None,
            LIMIT,
        );
        assert_eq!(got, Err(LinkError::Status(304)));
    }

    // spec: calendar R14
    #[test]
    fn a_redirect_on_the_same_host_is_followed() {
        let (url, heads) = serve(|head| match path(head) {
            "/old.ics" => reply("301 Moved Permanently", "Location: /new.ics\r\n", ""),
            _ => reply("200 OK", "", CALENDAR),
        });
        let got = fetch(
            &Http::loopback(),
            &format!("{url}/old.ics"),
            &[],
            1_000,
            None,
            LIMIT,
        );
        assert_eq!(got, fresh(CALENDAR));
        assert_eq!(heads.lock().unwrap().len(), 2);
    }

    /// The first server uses a numeric address. The name localhost gives the second server a distinct
    /// host for the allowlist check without requiring a second loopback interface.
    fn elsewhere() -> (u16, Arc<AtomicUsize>) {
        let listener = TcpListener::bind("localhost:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let count = Arc::new(AtomicUsize::new(0));
        let seen = count.clone();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                seen.fetch_add(1, Ordering::SeqCst);
                drop(stream);
            }
        });
        (port, count)
    }

    // spec: calendar R14
    #[test]
    fn a_redirect_is_followed_only_to_a_host_of_redirect_hosts() {
        let (port, reached) = elsewhere();
        let (url, _) = serve(move |_| {
            reply(
                "302 Found",
                &format!("Location: https://localhost:{port}/calendar.ics\r\n"),
                "",
            )
        });
        let http = Http::loopback();
        let url = format!("{url}/a.ics");
        assert_eq!(
            fetch(&http, &url, &[], 1_000, None, LIMIT),
            Err(LinkError::Redirect)
        );
        assert_eq!(
            reached.load(Ordering::SeqCst),
            0,
            "a host not allowed is never reached"
        );
        // Allowed, it is reached: over https, which the fake host cannot answer.
        let allowed = ["localhost".to_string()];
        assert_eq!(
            fetch(&http, &url, &allowed, 1_000, None, LIMIT),
            Err(LinkError::Network)
        );
        assert_eq!(reached.load(Ordering::SeqCst), 1);
    }

    // spec: calendar R14
    #[test]
    fn redirects_past_the_limit_fail() {
        let (url, _) = serve(|_| reply("302 Found", "Location: /again.ics\r\n", ""));
        assert_eq!(
            fetch(
                &Http::loopback(),
                &format!("{url}/a.ics"),
                &[],
                1_000,
                None,
                LIMIT
            ),
            Err(LinkError::Redirect)
        );
    }

    // spec: calendar R14
    #[test]
    fn a_status_and_a_body_past_the_limit_fail() {
        let (url, _) = serve(|head| match path(head) {
            "/gone.ics" => reply("404 Not Found", "", "no"),
            _ => reply("200 OK", "", CALENDAR),
        });
        let http = Http::loopback();
        assert_eq!(
            fetch(&http, &format!("{url}/gone.ics"), &[], 1_000, None, LIMIT),
            Err(LinkError::Status(404))
        );
        let size = CALENDAR.len() as u64;
        assert_eq!(
            fetch(&http, &format!("{url}/a.ics"), &[], size - 1, None, LIMIT),
            Err(LinkError::TooLarge)
        );
        assert!(fetch(&http, &format!("{url}/a.ics"), &[], size, None, LIMIT).is_ok());
    }

    // spec: calendar R14
    #[test]
    fn the_first_excess_byte_is_enough_even_when_the_server_stops_early() {
        let (url, _) = serve(|_| {
            b"HTTP/1.1 200 OK\r\nContent-Length: 5\r\nConnection: close\r\n\r\nabcd".to_vec()
        });
        assert_eq!(
            fetch(&Http::loopback(), &url, &[], 3, None, LIMIT),
            Err(LinkError::TooLarge)
        );
    }

    // spec: calendar R14
    #[test]
    fn an_answer_past_the_time_is_a_timeout() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/a.ics", listener.local_addr().unwrap());
        // Takes the connection and never answers.
        let held = std::thread::spawn(move || listener.accept().map(|(stream, _)| stream));
        let started = Instant::now();
        let got = fetch(
            &Http::loopback(),
            &url,
            &[],
            1_000,
            None,
            Duration::from_secs(1),
        );
        assert_eq!(got, Err(LinkError::Timeout));
        assert!(started.elapsed() < Duration::from_secs(5));
        drop(held.join());
    }

    // spec: calendar R14
    #[test]
    fn one_limit_bounds_the_whole_read_across_its_redirects() {
        // Each answer takes 0.7 s: under the limit alone, over it with the redirect before it.
        let (url, _) = serve(|head| {
            std::thread::sleep(Duration::from_millis(700));
            match path(head) {
                "/a.ics" => reply("302 Found", "Location: /b.ics\r\n", ""),
                _ => reply("200 OK", "", CALENDAR),
            }
        });
        let started = Instant::now();
        let got = fetch(
            &Http::loopback(),
            &format!("{url}/a.ics"),
            &[],
            1_000,
            None,
            Duration::from_secs(1),
        );
        assert_eq!(got, Err(LinkError::Timeout));
        assert!(started.elapsed() < Duration::from_millis(1_300));
    }

    // spec: calendar R14
    #[test]
    fn no_server_is_a_network_failure() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/a.ics", listener.local_addr().unwrap());
        drop(listener);
        assert_eq!(
            fetch(&Http::loopback(), &url, &[], 1_000, None, LIMIT),
            Err(LinkError::Network)
        );
    }
}
