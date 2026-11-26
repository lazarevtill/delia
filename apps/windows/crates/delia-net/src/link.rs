// Spec: docs/specs/calendar.md
//! A calendar's private link (R13, R14): the address as it is kept and the host Settings shows, and its read, one GET
//! over https that follows a redirect only to the link's own host or one the config allows, bounded in time and size.

use crate::download::{capped, max_redirects};
use crate::summary::UrlError;
use crate::{Http, next_hop};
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
    /// An answer that is not a 2xx.
    Status(u16),
    /// A redirect to a host that is neither the link's nor allowed, or more than `maxRedirects` of them.
    Redirect,
    /// An answer that is no iCalendar file.
    Invalid,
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
            LinkError::Timeout => "timeout",
            LinkError::TooLarge => "tooLarge",
            LinkError::Network => "network",
        }
    }
}

/// R14: the body of a 2xx answer to a GET of `url` with no header of its own, at most `max_bytes` of it, following at
/// most `maxRedirects` redirects, each only to a path on the same host or to an `https` address on the link's own
/// host or one of `redirect_hosts`.
pub fn fetch(
    http: &Http,
    url: &str,
    redirect_hosts: &[String],
    max_bytes: u64,
) -> Result<Vec<u8>, LinkError> {
    let own = url
        .parse::<Uri>()
        .ok()
        .and_then(|u| u.host().map(str::to_string));
    let allowed: Vec<String> = redirect_hosts.iter().cloned().chain(own).collect();
    let mut url = url.to_string();
    for _ in 0..=max_redirects() {
        let response = http.agent.get(url.as_str()).call().map_err(sent)?;
        let status = response.status();
        if !status.is_redirection() {
            let (status, body) = capped(response, max_bytes).map_err(sent)?;
            return match status {
                200..=299 => Ok(body),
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
    use std::sync::{Arc, Mutex};

    /// A loopback server that answers each request with `answer(path)` and keeps each request's head.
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
                let path = head.split(' ').nth(1).unwrap_or_default().to_string();
                kept.lock().unwrap().push(head);
                let _ = stream.write_all(&answer(&path));
            }
        });
        (url, heads)
    }

    fn reply(status: &str, headers: &str, body: &str) -> Vec<u8> {
        format!(
            "HTTP/1.1 {status}\r\n{headers}Content-Length: {}\r\nConnection: close\r\n\r\n{body}",
            body.len()
        )
        .into_bytes()
    }

    const CALENDAR: &str = "BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n";

    // spec: calendar R14
    #[test]
    fn a_read_gets_the_body_with_no_header_of_its_own() {
        let (url, heads) = serve(|_| reply("200 OK", "", CALENDAR));
        let got = fetch(
            &Http::loopback(),
            &format!("{url}/private-abc/basic.ics"),
            &[],
            1_000,
        );
        assert_eq!(got.as_deref(), Ok(CALENDAR.as_bytes()));
        let heads = heads.lock().unwrap();
        assert_eq!(heads.len(), 1);
        assert!(heads[0].starts_with("GET /private-abc/basic.ics HTTP/1.1\r\n"));
        let names: Vec<String> = heads[0]
            .lines()
            .skip(1)
            .filter_map(|l| l.split_once(':'))
            .map(|(name, _)| name.to_ascii_lowercase())
            .collect();
        assert!(
            !names.iter().any(|n| n == "authorization" || n == "cookie"),
            "{names:?}"
        );
    }

    // spec: calendar R14
    #[test]
    fn a_redirect_on_the_same_host_is_followed() {
        let (url, heads) = serve(|path| match path {
            "/old.ics" => reply("301 Moved Permanently", "Location: /new.ics\r\n", ""),
            _ => reply("200 OK", "", CALENDAR),
        });
        let got = fetch(&Http::loopback(), &format!("{url}/old.ics"), &[], 1_000);
        assert_eq!(got.as_deref(), Ok(CALENDAR.as_bytes()));
        assert_eq!(heads.lock().unwrap().len(), 2);
    }

    // spec: calendar R14
    #[test]
    fn a_redirect_to_another_host_is_not_followed() {
        let (url, heads) = serve(|_| {
            reply(
                "302 Found",
                "Location: https://elsewhere.example.com/x.ics\r\n",
                "",
            )
        });
        let got = fetch(&Http::loopback(), &format!("{url}/a.ics"), &[], 1_000);
        assert_eq!(got, Err(LinkError::Redirect));
        assert_eq!(heads.lock().unwrap().len(), 1);
        let allowed = ["elsewhere.example.com".to_string()];
        assert_eq!(
            next_hop(
                "https://cal.example.com/a.ics",
                "https://elsewhere.example.com/x.ics",
                &allowed
            )
            .ok()
            .as_deref(),
            Some("https://elsewhere.example.com/x.ics"),
            "a host of link.redirectHosts is followed"
        );
    }

    // spec: calendar R14
    #[test]
    fn redirects_past_the_limit_fail() {
        let (url, _) = serve(|_| reply("302 Found", "Location: /again.ics\r\n", ""));
        assert_eq!(
            fetch(&Http::loopback(), &format!("{url}/a.ics"), &[], 1_000),
            Err(LinkError::Redirect)
        );
    }

    // spec: calendar R14
    #[test]
    fn a_status_and_a_body_past_the_limit_fail() {
        let (url, _) = serve(|path| match path {
            "/gone.ics" => reply("404 Not Found", "", "no"),
            _ => reply("200 OK", "", CALENDAR),
        });
        let http = Http::loopback();
        assert_eq!(
            fetch(&http, &format!("{url}/gone.ics"), &[], 1_000),
            Err(LinkError::Status(404))
        );
        let size = CALENDAR.len() as u64;
        assert_eq!(
            fetch(&http, &format!("{url}/a.ics"), &[], size - 1),
            Err(LinkError::TooLarge)
        );
        assert!(fetch(&http, &format!("{url}/a.ics"), &[], size).is_ok());
    }

    // spec: calendar R14
    #[test]
    fn no_server_is_a_network_failure() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/a.ics", listener.local_addr().unwrap());
        drop(listener);
        assert_eq!(
            fetch(&Http::loopback(), &url, &[], 1_000),
            Err(LinkError::Network)
        );
    }
}
