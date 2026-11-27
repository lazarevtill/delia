// Spec: docs/specs/calendar.md
//! The Google calendar's wire (R5 to R8): the PKCE challenge, the sign-in address, the one redirect it takes and what a
//! token answer means; the sign-in on a loopback address, the token's refresh and revoke, and the read of the events.

use crate::Http;
use crate::calendar::{FIELDS, events};
use delia_core::calendar::{Event, EventLimits, utc_time};
use serde::Deserialize;
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::fmt;
use std::io::{self, Read, Write};
use std::net::{Ipv4Addr, Shutdown, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

/// R5: `bytes` as base64url without padding (RFC 4648 §5).
pub fn base64url(bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let n = chunk
            .iter()
            .enumerate()
            .fold(0u32, |n, (i, b)| n | u32::from(*b) << (16 - 8 * i));
        for i in 0..=chunk.len() {
            out.push(char::from(ALPHABET[(n >> (18 - 6 * i) & 63) as usize]));
        }
    }
    out
}

/// R5: the PKCE S256 challenge of `verifier` (RFC 7636 §4.2).
pub fn challenge(verifier: &str) -> String {
    base64url(&Sha256::digest(verifier.as_bytes()))
}

/// R5: `text` with every byte but the unreserved ones percent-encoded (RFC 3986 §2.3).
fn encode(text: &str) -> String {
    text.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' => {
                char::from(b).to_string()
            }
            _ => format!("%{b:02X}"),
        })
        .collect()
}

/// R5: the address the browser opens to sign in: a code with PKCE, a refresh token (`access_type=offline`,
/// `prompt=consent`), the loopback `redirect` and the sign-in's `state`.
pub fn auth_url(
    auth: &str,
    client_id: &str,
    redirect: &str,
    scope: &str,
    challenge: &str,
    state: &str,
) -> String {
    let params = query(&[
        ("client_id", client_id),
        ("redirect_uri", redirect),
        ("response_type", "code"),
        ("scope", scope),
        ("code_challenge", challenge),
        ("code_challenge_method", "S256"),
        ("access_type", "offline"),
        ("prompt", "consent"),
        ("state", state),
    ]);
    format!("{auth}?{params}")
}

/// `params` as `k=v&…`, each value percent-encoded but for the unreserved characters.
fn query(params: &[(&str, &str)]) -> String {
    params
        .iter()
        .map(|(k, v)| format!("{k}={}", encode(v)))
        .collect::<Vec<_>>()
        .join("&")
}

/// R5: why a request to the loopback address is not the sign-in's answer.
#[derive(Debug, PartialEq, Eq)]
pub enum RedirectError {
    /// Not a GET of the address with a code, as a browser's favicon request.
    NotRedirect,
    /// The user or Google refused the sign-in.
    Denied,
    /// Its `state` is not this sign-in's.
    State,
}

impl RedirectError {
    pub fn code(&self) -> &'static str {
        match self {
            RedirectError::NotRedirect => "notRedirect",
            RedirectError::Denied => "denied",
            RedirectError::State => "state",
        }
    }
}

/// `text` percent-decoded, `+` as a space, as a form's value is.
fn decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        match bytes[i] {
            b'+' => out.push(b' '),
            b'%' => {
                let hex = |at: usize| bytes.get(at).and_then(|b| char::from(*b).to_digit(16));
                match (hex(i + 1), hex(i + 2)) {
                    (Some(high), Some(low)) => {
                        out.push((high * 16 + low) as u8);
                        i += 2;
                    }
                    _ => out.push(b'%'),
                }
            }
            b => out.push(b),
        }
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// R5: the code of the redirect's first request line, `GET /?…code=…&state=… HTTP/1.1`, when its `state` is this
/// sign-in's; a refusal (`error`) with this sign-in's `state` is `Denied`.
pub fn read_redirect(request_line: &str, state: &str) -> Result<String, RedirectError> {
    let mut parts = request_line.split(' ');
    let (Some("GET"), Some(target)) = (parts.next(), parts.next()) else {
        return Err(RedirectError::NotRedirect);
    };
    let Some(query) = target.strip_prefix("/?") else {
        return Err(RedirectError::NotRedirect);
    };
    let params: Vec<(String, String)> = query
        .split('&')
        .filter_map(|pair| pair.split_once('='))
        .map(|(k, v)| (decode(k), decode(v)))
        .collect();
    let get = |key: &str| {
        params
            .iter()
            .find(|(k, _)| k == key)
            .map(|(_, v)| v.as_str())
    };
    // The state first: a refusal that is not this sign-in's must not end it.
    if get("state") != Some(state) {
        return Err(RedirectError::State);
    }
    if get("error").is_some() {
        return Err(RedirectError::Denied);
    }
    match get("code") {
        Some(code) if !code.is_empty() => Ok(code.to_string()),
        _ => Err(RedirectError::NotRedirect),
    }
}

/// R6: a token answer's access token, its life in seconds, and the refresh token a sign-in gives.
#[derive(PartialEq, Eq)]
pub struct Token {
    pub access: String,
    pub expires_in: u64,
    pub refresh: Option<String>,
}

/// Never the tokens themselves, so a formatted error or log cannot hold one.
impl fmt::Debug for Token {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Token")
            .field("expires_in", &self.expires_in)
            .field("refresh", &self.refresh.is_some())
            .finish_non_exhaustive()
    }
}

/// R6: why a token request gave no token.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TokenError {
    /// The refresh token is revoked or expired (`invalid_grant`), so the calendar is no longer connected.
    Revoked,
    /// Any other refusal or server error.
    Refused,
    /// A success without an access token.
    Invalid,
}

impl TokenError {
    pub fn code(&self) -> &'static str {
        match self {
            TokenError::Revoked => "revoked",
            TokenError::Refused => "refused",
            TokenError::Invalid => "invalid",
        }
    }
}

/// R6: what a token answer with `status` and `body` means.
pub fn token_answer(status: u16, body: &[u8]) -> Result<Token, TokenError> {
    let json: Option<Value> = serde_json::from_slice(body).ok();
    if !(200..300).contains(&status) {
        let revoked = status == 400 && json.as_ref().is_some_and(|v| v["error"] == "invalid_grant");
        return Err(if revoked {
            TokenError::Revoked
        } else {
            TokenError::Refused
        });
    }
    let json = json.ok_or(TokenError::Invalid)?;
    let access = json["access_token"]
        .as_str()
        .filter(|t| !t.is_empty())
        .ok_or(TokenError::Invalid)?;
    Ok(Token {
        access: access.to_string(),
        expires_in: json["expires_in"].as_u64().unwrap_or(0),
        refresh: json["refresh_token"]
            .as_str()
            .filter(|t| !t.is_empty())
            .map(str::to_string),
    })
}

/// Google's endpoints and the scope a sign-in asks for (`google` of `shared/config/calendar.json`).
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Endpoints {
    pub auth_url: String,
    pub token_url: String,
    pub revoke_url: String,
    pub events_url: String,
    pub scope: String,
}

/// The OAuth client the user made in Google Cloud. It holds the secret, so it has no `Debug`.
pub struct Client<'a> {
    pub id: &'a str,
    pub secret: &'a str,
}

/// R7, R8: what a sign-in waits for and what an answer may be (`shared/config/calendar.json`).
pub struct Limits {
    /// How long a sign-in waits for the browser's answer.
    pub sign_in: Duration,
    /// How often a waiting sign-in looks for a connection or a cancel.
    pub poll: Duration,
    /// How long one connection to the loopback address has to send its request.
    pub connection: Duration,
    /// The longest request head the loopback address reads.
    pub max_head_bytes: usize,
    /// The longest answer Google may give.
    pub max_answer_bytes: u64,
}

/// A calendar's client, endpoints and limits.
pub struct Google<'a> {
    pub http: &'a Http,
    pub endpoints: &'a Endpoints,
    pub client: Client<'a>,
    pub limits: &'a Limits,
}

/// R7: the texts the browser shows once the sign-in has its answer; nothing of the request goes into them.
pub struct Pages<'a> {
    pub done: &'a str,
    pub failed: &'a str,
}

/// R8: a read's events: those ending after `from_ms` and starting before `to_ms`, the first `max` by start, from at
/// most `max_pages` pages.
pub struct Window {
    pub from_ms: i64,
    pub to_ms: i64,
    pub max: u32,
    pub max_pages: u32,
}

/// Why a sign-in, a refresh, a revoke or a read failed (R7, R8).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FlowError {
    /// The user cancelled the sign-in.
    Cancelled,
    /// No answer came from the browser within the sign-in's wait.
    TimedOut,
    /// The user or Google refused the sign-in.
    Denied,
    /// The browser could not be opened.
    Browser,
    /// The loopback address could not be opened.
    Listen,
    /// A token request gave no token, or a sign-in's gave no refresh token (`Invalid`).
    Token(TokenError),
    /// A sign-in's answer had no refresh token, and the revoke of its access token failed: the grant may stay at
    /// Google.
    Unrevoked,
    /// A read whose access token Google no longer takes.
    Unauthorized,
    /// Any other status of a read or a revoke.
    Status(u16),
    /// A read's answer that is not JSON.
    Invalid,
    /// The answer did not come within `requestTimeoutSeconds`.
    Timeout,
    /// The answer was longer than `maxResponseBytes`.
    TooLarge,
    /// No connection, or it broke.
    Network,
}

impl FlowError {
    /// The code the window words the failure by.
    pub fn code(self) -> &'static str {
        match self {
            FlowError::Cancelled => "cancelled",
            FlowError::TimedOut => "timedOut",
            FlowError::Denied => "denied",
            FlowError::Browser => "browser",
            FlowError::Listen => "listen",
            FlowError::Token(e) => e.code(),
            FlowError::Unrevoked => "unrevoked",
            FlowError::Unauthorized => "unauthorized",
            FlowError::Status(_) => "status",
            FlowError::Invalid => "invalid",
            FlowError::Timeout => "timeout",
            FlowError::TooLarge => "tooLarge",
            FlowError::Network => "network",
        }
    }
}

/// R7: the form that exchanges a sign-in's code, with the same `redirect_uri` and the verifier of its challenge.
pub fn exchange_form(code: &str, client: &Client, redirect: &str, verifier: &str) -> String {
    query(&[
        ("code", code),
        ("client_id", client.id),
        ("client_secret", client.secret),
        ("redirect_uri", redirect),
        ("grant_type", "authorization_code"),
        ("code_verifier", verifier),
    ])
}

/// R8: the form that asks for a new access token with the refresh token.
pub fn refresh_form(client: &Client, refresh: &str) -> String {
    query(&[
        ("grant_type", "refresh_token"),
        ("refresh_token", refresh),
        ("client_id", client.id),
        ("client_secret", client.secret),
    ])
}

/// R8: the form that revokes a token; the token goes in the body, never in the address.
pub fn revoke_form(token: &str) -> String {
    query(&[("token", token)])
}

/// R8: the address of a read's `page`, the first without one: the window in UTC to the second, recurring events as
/// their occurrences by start, and only the fields `events` reads.
pub fn events_url(events: &str, window: &Window, page: Option<&str>) -> String {
    let (from, to, max) = (
        utc_time(window.from_ms),
        utc_time(window.to_ms),
        window.max.to_string(),
    );
    let mut params = vec![
        ("timeMin", from.as_str()),
        ("timeMax", to.as_str()),
        ("singleEvents", "true"),
        ("orderBy", "startTime"),
        ("maxResults", max.as_str()),
        ("fields", FIELDS),
    ];
    params.extend(page.map(|page| ("pageToken", page)));
    format!("{events}?{}", query(&params))
}

/// R7: signs in on the browser `open` shows the sign-in address in, and gives the token Google exchanged the code
/// for, with its refresh token. `random` is 48 bytes from the system: the verifier's 32 and the state's 16. The wait
/// ends at `limits.sign_in` or once `cancel` is set.
pub fn sign_in(
    google: &Google,
    random: &[u8; 48],
    cancel: &AtomicBool,
    pages: &Pages,
    open: impl FnOnce(&str) -> io::Result<()>,
) -> Result<Token, FlowError> {
    let verifier = base64url(&random[..32]);
    let state = base64url(&random[32..]);
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).map_err(|_| FlowError::Listen)?;
    listener
        .set_nonblocking(true)
        .map_err(|_| FlowError::Listen)?;
    let port = listener.local_addr().map_err(|_| FlowError::Listen)?.port();
    let redirect = format!("http://127.0.0.1:{port}");
    let address = auth_url(
        &google.endpoints.auth_url,
        google.client.id,
        &redirect,
        &google.endpoints.scope,
        &challenge(&verifier),
        &state,
    );
    open(&address).map_err(|_| FlowError::Browser)?;
    let code = wait(&listener, &state, google.limits, cancel, pages)?;
    drop(listener);
    let token = token(
        google,
        &exchange_form(&code, &google.client, &redirect, &verifier),
    )?;
    if token.refresh.is_none() {
        // A grant Delia cannot keep is ended at Google too; revoking its access token ends the grant.
        return Err(match revoke(google, &token.access) {
            Ok(()) => FlowError::Token(TokenError::Invalid),
            Err(_) => FlowError::Unrevoked,
        });
    }
    Ok(token)
}

/// R7: waits for the request that answers the sign-in, serving each connection in turn.
fn wait(
    listener: &TcpListener,
    state: &str,
    limits: &Limits,
    cancel: &AtomicBool,
    pages: &Pages,
) -> Result<String, FlowError> {
    let deadline = Instant::now() + limits.sign_in;
    loop {
        if cancel.load(Ordering::SeqCst) {
            return Err(FlowError::Cancelled);
        }
        if Instant::now() >= deadline {
            return Err(FlowError::TimedOut);
        }
        match listener.accept() {
            Ok((stream, _)) => {
                if let Some(answer) = serve(stream, state, limits, pages) {
                    return answer;
                }
            }
            // No connection yet, or one that broke before it was taken.
            Err(_) => std::thread::sleep(limits.poll),
        }
    }
}

/// R7: one connection to the loopback address: the sign-in's answer, or none to wait on. A request that is not the
/// answer gets a 404 with no body; one that sends no whole head in time or within the cap gets nothing.
fn serve(
    mut stream: TcpStream,
    state: &str,
    limits: &Limits,
    pages: &Pages,
) -> Option<Result<String, FlowError>> {
    // A connection a non-blocking listener accepts is non-blocking too on Windows.
    stream.set_nonblocking(false).ok()?;
    stream.set_write_timeout(Some(limits.connection)).ok()?;
    let line = request_line(&mut stream, limits)?;
    let (status, text, outcome) = match read_redirect(&line, state) {
        Ok(code) => ("200 OK", Some(pages.done), Some(Ok(code))),
        Err(RedirectError::Denied) => ("200 OK", Some(pages.failed), Some(Err(FlowError::Denied))),
        Err(_) => ("404 Not Found", None, None),
    };
    let body = text.map(page).unwrap_or_default();
    let head = format!(
        "HTTP/1.1 {status}\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: {}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n",
        body.len()
    );
    let _ = stream.write_all([head.as_bytes(), body.as_bytes()].concat().as_slice());
    let _ = stream.shutdown(Shutdown::Write);
    outcome
}

/// The first line of a request head that ends within `limits.max_head_bytes` and `limits.connection`, all of it
/// read so the connection closes cleanly.
fn request_line(stream: &mut TcpStream, limits: &Limits) -> Option<String> {
    let until = Instant::now() + limits.connection;
    let mut head = Vec::new();
    let mut buffer = [0; 1024];
    while !head.windows(4).any(|w| w == b"\r\n\r\n") {
        let left = until
            .checked_duration_since(Instant::now())
            .filter(|d| !d.is_zero())?;
        stream.set_read_timeout(Some(left)).ok()?;
        let read = stream.read(&mut buffer).ok().filter(|n| *n > 0)?;
        head.extend_from_slice(&buffer[..read]);
        if head.len() > limits.max_head_bytes {
            return None;
        }
    }
    let line = head.split(|b| *b == b'\n').next()?;
    Some(
        String::from_utf8_lossy(line)
            .trim_end_matches('\r')
            .to_string(),
    )
}

/// A page with `text` alone.
fn page(text: &str) -> String {
    let text = text
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;");
    format!(
        "<!doctype html><meta charset=\"utf-8\"><body style=\"font: 16px system-ui; margin: 3em\"><p>{text}</p>"
    )
}

fn form_headers() -> [(&'static str, String); 1] {
    [(
        "Content-Type",
        "application/x-www-form-urlencoded".to_string(),
    )]
}

/// R6: the token answer to `form` sent to the token endpoint.
fn token(google: &Google, form: &str) -> Result<Token, FlowError> {
    let (status, body) = google
        .http
        .post(
            &google.endpoints.token_url,
            &form_headers(),
            form.as_bytes(),
            google.limits.max_answer_bytes,
        )
        .map_err(sent)?;
    token_answer(status, &body).map_err(FlowError::Token)
}

/// R8: a new access token for the refresh token.
pub fn refresh(google: &Google, refresh: &str) -> Result<Token, FlowError> {
    token(google, &refresh_form(&google.client, refresh))
}

/// R8: revokes `token` at Google, so the calendar is no longer connected there either.
pub fn revoke(google: &Google, token: &str) -> Result<(), FlowError> {
    let (status, _) = google
        .http
        .post(
            &google.endpoints.revoke_url,
            &form_headers(),
            revoke_form(token).as_bytes(),
            google.limits.max_answer_bytes,
        )
        .map_err(sent)?;
    match status {
        200..=299 => Ok(()),
        status => Err(FlowError::Status(status)),
    }
}

/// R1, R8: the events of the window, read with the access token, which goes only in the `Authorization` header. A
/// page may hold fewer events than asked for and still name a next one, which is followed until the read has `max`
/// events, no page is left or it has read `max_pages`.
pub fn upcoming(
    google: &Google,
    access: &str,
    window: &Window,
    limits: &EventLimits,
) -> Result<Vec<Event>, FlowError> {
    let max = window.max as usize;
    let mut found = Vec::new();
    let mut page: Option<String> = None;
    for _ in 0..window.max_pages.max(1) {
        let (status, body) = google
            .http
            .get(
                &events_url(&google.endpoints.events_url, window, page.as_deref()),
                &[("Authorization", format!("Bearer {access}"))],
                google.limits.max_answer_bytes,
            )
            .map_err(sent)?;
        match status {
            200..=299 => {}
            401 => return Err(FlowError::Unauthorized),
            status => return Err(FlowError::Status(status)),
        }
        let answer: Value = serde_json::from_slice(&body).map_err(|_| FlowError::Invalid)?;
        found.extend(events(&answer, limits));
        page = answer["nextPageToken"]
            .as_str()
            .filter(|token| !token.is_empty())
            .map(str::to_string);
        if page.is_none() || found.len() >= max {
            break;
        }
    }
    found.truncate(max);
    Ok(found)
}

/// R8: a read's events, and the token it asked for when it needed a new access token.
pub struct Fetched {
    pub events: Vec<Event>,
    pub token: Option<Token>,
}

/// R8: reads the window with `access`; with none, or one Google refuses, asks for a new access token with
/// `refresh_token` and reads once more.
pub fn read(
    google: &Google,
    refresh_token: &str,
    access: Option<&str>,
    window: &Window,
    limits: &EventLimits,
) -> Result<Fetched, FlowError> {
    if let Some(access) = access {
        match upcoming(google, access, window, limits) {
            Err(FlowError::Unauthorized) => {}
            other => {
                return other.map(|events| Fetched {
                    events,
                    token: None,
                });
            }
        }
    }
    let token = refresh(google, refresh_token)?;
    let events = upcoming(google, &token.access, window, limits)?;
    Ok(Fetched {
        events,
        token: Some(token),
    })
}

fn sent(e: ureq::Error) -> FlowError {
    match e {
        ureq::Error::Timeout(_) => FlowError::Timeout,
        ureq::Error::BodyExceedsLimit(_) => FlowError::TooLarge,
        _ => FlowError::Network,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{BufRead, BufReader};
    use std::sync::mpsc::{Receiver, channel};
    use std::sync::{Arc, Mutex};

    /// A request the fake Google took: its method and target, its headers, and its body.
    #[derive(Clone, Debug)]
    struct Seen {
        method: String,
        target: String,
        headers: Vec<(String, String)>,
        body: String,
    }

    impl Seen {
        fn header(&self, name: &str) -> Option<&str> {
            self.headers
                .iter()
                .find(|(n, _)| n.eq_ignore_ascii_case(name))
                .map(|(_, v)| v.as_str())
        }
    }

    /// A fake Google on a loopback address: each request is kept and answered with `answer(path)`.
    fn fake_google(
        answer: impl Fn(&str) -> Vec<u8> + Send + 'static,
    ) -> (Endpoints, Arc<Mutex<Vec<Seen>>>) {
        fake_google_targets(move |target| answer(target.split('?').next().unwrap_or_default()))
    }

    /// `fake_google`, answering with `answer(target)`, the path with its query.
    fn fake_google_targets(
        answer: impl Fn(&str) -> Vec<u8> + Send + 'static,
    ) -> (Endpoints, Arc<Mutex<Vec<Seen>>>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        let seen = Arc::new(Mutex::new(Vec::new()));
        let kept = seen.clone();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let mut reader = BufReader::new(stream.try_clone().unwrap());
                let mut line = String::new();
                let _ = reader.read_line(&mut line);
                let mut parts = line.split(' ');
                let method = parts.next().unwrap_or_default().to_string();
                let target = parts.next().unwrap_or_default().to_string();
                let mut headers = Vec::new();
                loop {
                    let mut header = String::new();
                    if reader.read_line(&mut header).unwrap_or(0) == 0 || header == "\r\n" {
                        break;
                    }
                    if let Some((name, value)) = header.split_once(':') {
                        headers.push((name.trim().to_string(), value.trim().to_string()));
                    }
                }
                let length = headers
                    .iter()
                    .find(|(n, _)| n.eq_ignore_ascii_case("content-length"))
                    .and_then(|(_, v)| v.parse().ok())
                    .unwrap_or(0);
                let mut body = vec![0; length];
                let _ = reader.read_exact(&mut body);
                kept.lock().unwrap().push(Seen {
                    method,
                    target: target.clone(),
                    headers,
                    body: String::from_utf8_lossy(&body).into_owned(),
                });
                let _ = stream.write_all(&answer(&target));
            }
        });
        let endpoints = Endpoints {
            auth_url: format!("{base}/auth"),
            token_url: format!("{base}/token"),
            revoke_url: format!("{base}/revoke"),
            events_url: format!("{base}/events"),
            scope: "scope/events.readonly".to_string(),
        };
        (endpoints, seen)
    }

    fn reply(status: &str, body: &str) -> Vec<u8> {
        format!(
            "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
            body.len()
        )
        .into_bytes()
    }

    const SIGNED_IN: &str = r#"{"access_token":"ya29.tok","expires_in":3599,"refresh_token":"1//ref","token_type":"Bearer"}"#;
    const CLIENT: Client = Client {
        id: "id-1.apps.googleusercontent.com",
        secret: "not-a-secret",
    };
    const PAGES: Pages = Pages {
        done: "Connected <now>",
        failed: "Not connected",
    };

    fn limits(sign_in: Duration) -> Limits {
        Limits {
            sign_in,
            poll: Duration::from_millis(10),
            connection: Duration::from_millis(300),
            max_head_bytes: 8192,
            max_answer_bytes: 4096,
        }
    }

    /// The value of `key` in a query or a form.
    fn param(text: &str, key: &str) -> Option<String> {
        let query = text.split_once('?').map_or(text, |(_, q)| q);
        query
            .split('&')
            .filter_map(|pair| pair.split_once('='))
            .find(|(k, _)| *k == key)
            .map(|(_, v)| decode(v))
    }

    /// What the browser sends to the loopback address, in turn; `Silent` connects and sends nothing for a while.
    enum Visit {
        Silent,
        Get(String),
    }

    /// A browser on a thread of its own, as a real one is: it takes the sign-in address, then makes `visits` to the
    /// loopback address it names, with `{state}` replaced by the sign-in's. It gives the address and each answer.
    fn browser(visits: Vec<Visit>) -> (impl FnOnce(&str) -> io::Result<()>, Receiver<String>) {
        let (sender, answers) = channel();
        let open = move |address: &str| {
            let address = address.to_string();
            std::thread::spawn(move || {
                let redirect = param(&address, "redirect_uri").unwrap();
                let state = param(&address, "state").unwrap();
                let _ = sender.send(address);
                let host = redirect.trim_start_matches("http://").to_string();
                for visit in visits {
                    let Ok(mut stream) = TcpStream::connect(&host) else {
                        let _ = sender.send("refused".to_string());
                        continue;
                    };
                    match visit {
                        Visit::Silent => {
                            std::thread::sleep(Duration::from_millis(500));
                            let mut answer = String::new();
                            let _ = stream.read_to_string(&mut answer);
                            let _ = sender.send(format!("silent:{answer}"));
                        }
                        Visit::Get(target) => {
                            let target = target.replace("{state}", &state);
                            let _ = stream.write_all(
                                format!("GET {target} HTTP/1.1\r\nHost: {host}\r\n\r\n").as_bytes(),
                            );
                            let mut answer = String::new();
                            let _ = stream.read_to_string(&mut answer);
                            let _ = sender.send(answer);
                        }
                    }
                }
            });
            Ok(())
        };
        (open, answers)
    }

    const RANDOM: [u8; 48] = {
        let mut bytes = [0; 48];
        let mut i = 0;
        while i < 48 {
            bytes[i] = i as u8;
            i += 1;
        }
        bytes
    };

    // spec: calendar R7
    #[test]
    fn a_sign_in_waits_past_other_requests_and_exchanges_the_code_of_its_own() {
        let (endpoints, seen) = fake_google(|path| match path {
            "/token" => reply("200 OK", SIGNED_IN),
            _ => reply("404 Not Found", ""),
        });
        let http = Http::loopback();
        let limits = limits(Duration::from_secs(10));
        let google = Google {
            http: &http,
            endpoints: &endpoints,
            client: CLIENT,
            limits: &limits,
        };
        let (open, answers) = browser(vec![
            Visit::Silent,
            Visit::Get("/favicon.ico".into()),
            Visit::Get("/?code=c0&state=other".into()),
            Visit::Get("/?error=access_denied&state=other".into()),
            Visit::Get("/?code=4%2F0c1&state={state}".into()),
        ]);
        let token = sign_in(&google, &RANDOM, &AtomicBool::new(false), &PAGES, open).unwrap();
        assert_eq!(token.access, "ya29.tok");
        assert_eq!(token.refresh.as_deref(), Some("1//ref"));

        let address = answers.recv().unwrap();
        assert!(address.starts_with(&endpoints.auth_url));
        assert_eq!(param(&address, "state").unwrap(), base64url(&RANDOM[32..]));
        assert_eq!(param(&address, "client_id").unwrap(), CLIENT.id);
        let silent = answers.recv().unwrap();
        assert_eq!(
            silent, "silent:",
            "a connection that sends nothing gets nothing"
        );
        for _ in 0..3 {
            let answer = answers.recv().unwrap();
            assert!(answer.starts_with("HTTP/1.1 404 Not Found\r\n"), "{answer}");
            assert!(answer.ends_with("\r\n\r\n"), "no body: {answer}");
        }
        let done = answers.recv().unwrap();
        assert!(done.starts_with("HTTP/1.1 200 OK\r\n"), "{done}");
        assert!(done.contains("<p>Connected &lt;now&gt;</p>"), "{done}");

        let seen = seen.lock().unwrap();
        assert_eq!(seen.len(), 1, "one token request");
        let exchange = &seen[0];
        assert_eq!(
            (exchange.method.as_str(), exchange.target.as_str()),
            ("POST", "/token")
        );
        assert_eq!(
            exchange.header("content-type"),
            Some("application/x-www-form-urlencoded")
        );
        let verifier = param(&exchange.body, "code_verifier").unwrap();
        assert_eq!(verifier, base64url(&RANDOM[..32]));
        assert_eq!(
            challenge(&verifier),
            param(&address, "code_challenge").unwrap()
        );
        assert_eq!(
            param(&exchange.body, "redirect_uri"),
            param(&address, "redirect_uri"),
            "the exchange names the address the browser was sent back to"
        );
        assert_eq!(param(&exchange.body, "code").as_deref(), Some("4/0c1"));
        assert_eq!(
            param(&exchange.body, "client_secret").as_deref(),
            Some(CLIENT.secret)
        );
        assert_eq!(
            param(&exchange.body, "grant_type").as_deref(),
            Some("authorization_code")
        );

        // The loopback address is closed once the answer came.
        let redirect = param(&address, "redirect_uri").unwrap();
        assert!(TcpStream::connect(redirect.trim_start_matches("http://")).is_err());
    }

    // spec: calendar R7
    #[test]
    fn a_refusal_ends_the_sign_in_with_its_page_and_no_exchange() {
        let (endpoints, seen) = fake_google(|_| reply("200 OK", SIGNED_IN));
        let http = Http::loopback();
        let limits = limits(Duration::from_secs(10));
        let google = Google {
            http: &http,
            endpoints: &endpoints,
            client: CLIENT,
            limits: &limits,
        };
        let (open, answers) = browser(vec![Visit::Get(
            "/?error=access_denied&state={state}".into(),
        )]);
        let result = sign_in(&google, &RANDOM, &AtomicBool::new(false), &PAGES, open);
        assert_eq!(result.unwrap_err(), FlowError::Denied);
        answers.recv().unwrap();
        assert!(answers.recv().unwrap().contains("<p>Not connected</p>"));
        assert!(seen.lock().unwrap().is_empty());
    }

    // spec: calendar R7
    #[test]
    fn a_sign_in_ends_at_its_wait_or_a_cancel_and_when_the_browser_cannot_open() {
        let (endpoints, seen) = fake_google(|_| reply("200 OK", SIGNED_IN));
        let http = Http::loopback();
        let short = limits(Duration::from_millis(200));
        let google = Google {
            http: &http,
            endpoints: &endpoints,
            client: CLIENT,
            limits: &short,
        };
        let nothing = |_: &str| Ok(());
        let result = sign_in(&google, &RANDOM, &AtomicBool::new(false), &PAGES, nothing);
        assert_eq!(result.unwrap_err(), FlowError::TimedOut);

        let long = limits(Duration::from_secs(60));
        let google = Google {
            limits: &long,
            ..google
        };
        let cancel = Arc::new(AtomicBool::new(false));
        let setter = cancel.clone();
        std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(100));
            setter.store(true, Ordering::SeqCst);
        });
        let began = Instant::now();
        let result = sign_in(&google, &RANDOM, &cancel, &PAGES, nothing);
        assert_eq!(result.unwrap_err(), FlowError::Cancelled);
        assert!(began.elapsed() < Duration::from_secs(5));

        let broken = |_: &str| Err(io::Error::other("no browser"));
        let result = sign_in(&google, &RANDOM, &AtomicBool::new(false), &PAGES, broken);
        assert_eq!(result.unwrap_err(), FlowError::Browser);
        assert!(seen.lock().unwrap().is_empty());
    }

    // spec: calendar R7
    #[test]
    fn a_sign_in_whose_answer_has_no_refresh_token_fails() {
        let (endpoints, seen) = fake_google(|path| match path {
            "/token" => reply("200 OK", r#"{"access_token":"ya29.tok","expires_in":3599}"#),
            _ => reply("200 OK", ""),
        });
        let http = Http::loopback();
        let limits = limits(Duration::from_secs(10));
        let google = Google {
            http: &http,
            endpoints: &endpoints,
            client: CLIENT,
            limits: &limits,
        };
        let (open, _answers) = browser(vec![Visit::Get("/?code=c1&state={state}".into())]);
        let result = sign_in(&google, &RANDOM, &AtomicBool::new(false), &PAGES, open);
        assert_eq!(result.unwrap_err(), FlowError::Token(TokenError::Invalid));
        // The grant it cannot keep is ended at Google with the access token it got.
        let seen = seen.lock().unwrap();
        assert_eq!(seen.len(), 2);
        assert_eq!(seen[1].target, "/revoke");
        assert_eq!(seen[1].body, revoke_form("ya29.tok"));

        // A revoke that fails says so.
        let (endpoints, _) = fake_google(|path| match path {
            "/token" => reply("200 OK", r#"{"access_token":"ya29.tok","expires_in":3599}"#),
            _ => reply("503 Service Unavailable", ""),
        });
        let google = Google {
            endpoints: &endpoints,
            ..google
        };
        let (open, _answers) = browser(vec![Visit::Get("/?code=c1&state={state}".into())]);
        let result = sign_in(&google, &RANDOM, &AtomicBool::new(false), &PAGES, open);
        assert_eq!(result.unwrap_err(), FlowError::Unrevoked);
    }

    // spec: calendar R7
    #[test]
    fn a_head_past_its_cap_gets_nothing_and_the_wait_goes_on() {
        let (endpoints, _) = fake_google(|_| reply("200 OK", SIGNED_IN));
        let http = Http::loopback();
        let limits = limits(Duration::from_secs(10));
        let google = Google {
            http: &http,
            endpoints: &endpoints,
            client: CLIENT,
            limits: &limits,
        };
        let long = format!("/?code=c0&state={{state}}&pad={}", "x".repeat(9000));
        let (open, answers) = browser(vec![
            Visit::Get(long),
            Visit::Get("/?code=c1&state={state}".into()),
        ]);
        let token = sign_in(&google, &RANDOM, &AtomicBool::new(false), &PAGES, open).unwrap();
        assert_eq!(token.access, "ya29.tok");
        answers.recv().unwrap();
        assert!(!answers.recv().unwrap().starts_with("HTTP/1.1"));
        assert!(answers.recv().unwrap().starts_with("HTTP/1.1 200 OK"));
    }

    // spec: calendar R8
    #[test]
    fn a_refresh_and_a_revoke_send_their_forms_in_the_body() {
        let (endpoints, seen) = fake_google(|path| match path {
            "/token" => reply("200 OK", r#"{"access_token":"ya29.new","expires_in":3599}"#),
            _ => reply("200 OK", ""),
        });
        let http = Http::loopback();
        let limits = limits(Duration::from_secs(10));
        let google = Google {
            http: &http,
            endpoints: &endpoints,
            client: CLIENT,
            limits: &limits,
        };
        let token = refresh(&google, "1//ref").unwrap();
        assert_eq!((token.access.as_str(), token.refresh), ("ya29.new", None));
        revoke(&google, "1//ref").unwrap();
        let seen = seen.lock().unwrap();
        assert_eq!(seen[0].target, "/token");
        assert_eq!(seen[0].body, refresh_form(&CLIENT, "1//ref"));
        assert_eq!(
            (seen[1].method.as_str(), seen[1].target.as_str()),
            ("POST", "/revoke")
        );
        assert_eq!(seen[1].body, revoke_form("1//ref"));
        assert_eq!(
            seen[1].header("content-type"),
            Some("application/x-www-form-urlencoded")
        );
    }

    // spec: calendar R8
    #[test]
    fn a_revoked_refresh_token_and_a_refused_revoke_come_back_as_such() {
        let (endpoints, _) = fake_google(|path| match path {
            "/token" => reply("400 Bad Request", r#"{"error":"invalid_grant"}"#),
            _ => reply("400 Bad Request", r#"{"error":"invalid_token"}"#),
        });
        let http = Http::loopback();
        let limits = limits(Duration::from_secs(10));
        let google = Google {
            http: &http,
            endpoints: &endpoints,
            client: CLIENT,
            limits: &limits,
        };
        assert_eq!(
            refresh(&google, "1//ref").unwrap_err(),
            FlowError::Token(TokenError::Revoked)
        );
        assert_eq!(
            revoke(&google, "1//ref").unwrap_err(),
            FlowError::Status(400)
        );
    }

    const ANSWER: &str = r#"{"items":[{"id":"e1","summary":"Sync","status":"confirmed",
        "start":{"dateTime":"2026-11-18T10:00:00Z"},"end":{"dateTime":"2026-11-18T10:30:00Z"},
        "hangoutLink":"https://meet.google.com/x"}]}"#;

    // spec: calendar R8
    #[test]
    fn a_read_sends_the_access_token_only_in_its_header_and_gives_the_events() {
        let (endpoints, seen) = fake_google(|_| reply("200 OK", ANSWER));
        let http = Http::loopback();
        let limits = limits(Duration::from_secs(10));
        let google = Google {
            http: &http,
            endpoints: &endpoints,
            client: CLIENT,
            limits: &limits,
        };
        let window = Window {
            from_ms: 1_794_992_400_000,
            to_ms: 1_795_078_800_000,
            max: 50,
            max_pages: 1,
        };
        let hosts = ["meet.google.com".to_string()];
        let event_limits = EventLimits {
            conference_hosts: &hosts,
            max_attendees: 30,
            max_agenda_chars: 2000,
        };
        let events = upcoming(&google, "ya29.tok", &window, &event_limits).unwrap();
        assert_eq!(events.len(), 1);
        assert_eq!((events[0].id.as_str(), events[0].conference), ("e1", true));
        let seen = seen.lock().unwrap();
        let read = &seen[0];
        assert_eq!(read.method, "GET");
        let url = events_url(&endpoints.events_url, &window, None);
        assert_eq!(read.target, url[url.find("/events").unwrap()..]);
        assert_eq!(read.header("authorization"), Some("Bearer ya29.tok"));
        assert!(!read.target.contains("ya29"));
    }

    // spec: calendar R8
    #[test]
    fn a_read_asks_for_a_new_access_token_only_when_it_has_none_or_google_refuses_it() {
        // The events answer takes only the token the refresh gives.
        let (endpoints, seen) = fake_google(|path| match path {
            "/token" => reply("200 OK", r#"{"access_token":"ya29.new","expires_in":3599}"#),
            _ => reply("401 Unauthorized", ""),
        });
        let http = Http::loopback();
        let limits = limits(Duration::from_secs(10));
        let google = Google {
            http: &http,
            endpoints: &endpoints,
            client: CLIENT,
            limits: &limits,
        };
        let window = Window {
            from_ms: 0,
            to_ms: 1,
            max: 1,
            max_pages: 1,
        };
        let event_limits = EventLimits {
            conference_hosts: &[],
            max_attendees: 30,
            max_agenda_chars: 2000,
        };
        let paths = |seen: &Arc<Mutex<Vec<Seen>>>| -> Vec<String> {
            let seen = std::mem::take(&mut *seen.lock().unwrap());
            seen.into_iter()
                .map(|s| s.target.split('?').next().unwrap().to_string())
                .collect()
        };
        // Refused, refreshed, read again; the second read is refused too, so it fails without a third.
        let got = read(&google, "1//ref", Some("ya29.old"), &window, &event_limits);
        assert_eq!(got.err(), Some(FlowError::Unauthorized));
        assert_eq!(paths(&seen), ["/events", "/token", "/events"]);
        // With no access token it refreshes first.
        let _ = read(&google, "1//ref", None, &window, &event_limits);
        assert_eq!(paths(&seen), ["/token", "/events"]);

        let (endpoints, seen) = fake_google(|path| match path {
            "/token" => reply("200 OK", r#"{"access_token":"ya29.new","expires_in":3599}"#),
            _ => reply("200 OK", ANSWER),
        });
        let google = Google {
            endpoints: &endpoints,
            ..google
        };
        let fresh = read(&google, "1//ref", None, &window, &event_limits).unwrap();
        assert_eq!(fresh.events.len(), 1);
        assert_eq!(fresh.token.unwrap().access, "ya29.new");
        let cached = read(&google, "1//ref", Some("ya29.new"), &window, &event_limits).unwrap();
        assert!(cached.token.is_none());
        assert_eq!(paths(&seen), ["/token", "/events", "/events"]);

        // A revoked refresh token stops it.
        let (endpoints, _) =
            fake_google(|_| reply("400 Bad Request", r#"{"error":"invalid_grant"}"#));
        let google = Google {
            endpoints: &endpoints,
            ..google
        };
        let got = read(&google, "1//ref", None, &window, &event_limits);
        assert_eq!(got.err(), Some(FlowError::Token(TokenError::Revoked)));
    }

    fn item(id: &str) -> String {
        format!(
            r#"{{"id":"{id}","summary":"Sync","start":{{"dateTime":"2026-11-18T10:00:00Z"}},"end":{{"dateTime":"2026-11-18T10:30:00Z"}}}}"#
        )
    }

    // spec: calendar R8
    #[test]
    fn a_read_follows_the_next_pages_until_it_has_its_events_or_its_pages() {
        // A first page with one event and a next page; the next with one more and none after it.
        let (endpoints, seen) = fake_google_targets(|target| {
            if target.contains("pageToken=p2") {
                reply("200 OK", &format!(r#"{{"items":[{}]}}"#, item("e2")))
            } else {
                reply(
                    "200 OK",
                    &format!(r#"{{"nextPageToken":"p2","items":[{}]}}"#, item("e1")),
                )
            }
        });
        let http = Http::loopback();
        let limits = limits(Duration::from_secs(10));
        let google = Google {
            http: &http,
            endpoints: &endpoints,
            client: CLIENT,
            limits: &limits,
        };
        let event_limits = EventLimits {
            conference_hosts: &[],
            max_attendees: 30,
            max_agenda_chars: 2000,
        };
        let window = |max, max_pages| Window {
            from_ms: 0,
            to_ms: 1,
            max,
            max_pages,
        };
        let ids = |events: Vec<Event>| events.into_iter().map(|e| e.id).collect::<Vec<_>>();
        let pages = |seen: &Arc<Mutex<Vec<Seen>>>| std::mem::take(&mut *seen.lock().unwrap()).len();

        let got = upcoming(&google, "ya29.tok", &window(50, 5), &event_limits).unwrap();
        assert_eq!(ids(got), ["e1", "e2"]);
        let read = std::mem::take(&mut *seen.lock().unwrap());
        assert_eq!(read.len(), 2);
        assert!(!read[0].target.contains("pageToken"));
        assert!(read[1].target.ends_with("&pageToken=p2"));
        // At most `max_pages` pages, and no further page once it has `max` events.
        let got = upcoming(&google, "ya29.tok", &window(50, 1), &event_limits).unwrap();
        assert_eq!((ids(got), pages(&seen)), (vec!["e1".to_string()], 1));
        let got = upcoming(&google, "ya29.tok", &window(1, 5), &event_limits).unwrap();
        assert_eq!((ids(got), pages(&seen)), (vec!["e1".to_string()], 1));
    }

    // spec: calendar R8
    #[test]
    fn a_read_that_fails_says_why() {
        let cases: [(&str, String, FlowError); 4] = [
            ("401 Unauthorized", String::new(), FlowError::Unauthorized),
            (
                "503 Service Unavailable",
                String::new(),
                FlowError::Status(503),
            ),
            ("200 OK", "not json".to_string(), FlowError::Invalid),
            (
                "200 OK",
                format!("{{\"items\":\"{}\"}}", "x".repeat(5000)),
                FlowError::TooLarge,
            ),
        ];
        for (status, body, expected) in cases {
            let (endpoints, _) = fake_google(move |_| reply(status, &body));
            let http = Http::loopback();
            let limits = limits(Duration::from_secs(10));
            let google = Google {
                http: &http,
                endpoints: &endpoints,
                client: CLIENT,
                limits: &limits,
            };
            let window = Window {
                from_ms: 0,
                to_ms: 1,
                max: 1,
                max_pages: 1,
            };
            let event_limits = EventLimits {
                conference_hosts: &[],
                max_attendees: 30,
                max_agenda_chars: 2000,
            };
            let got = upcoming(&google, "ya29.tok", &window, &event_limits);
            assert_eq!(got.unwrap_err(), expected, "{status}");
        }
    }
}
