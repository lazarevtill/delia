// Spec: docs/specs/summary.md
//! What a summary request looks like on the wire (R4, R5), what its answer means (R6), which base URLs an engine may
//! have (R7), and its sending through the client of `download.rs` (R8).

use crate::download::Http;
use serde_json::{Value, json};
use std::net::IpAddr;
use ureq::http::Uri;

/// Why a base URL is refused (R7).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UrlError {
    /// Not a URL, or one with no host.
    Invalid,
    /// Neither `https` nor `http`.
    Scheme,
    /// A user name or password in the URL.
    Userinfo,
    /// A query or a fragment.
    Query,
    /// `http` to a host that is not this computer or a private address.
    Insecure,
}

impl UrlError {
    /// The code the window words the refusal by.
    pub fn code(self) -> &'static str {
        match self {
            UrlError::Invalid => "invalid",
            UrlError::Scheme => "scheme",
            UrlError::Userinfo => "userinfo",
            UrlError::Query => "query",
            UrlError::Insecure => "insecure",
        }
    }
}

/// R7: the base URL as it is used, the scheme in lower case and no slash at the end, or why it is refused.
pub fn base_url(text: &str) -> Result<String, UrlError> {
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
    if uri.query().is_some() || text.ends_with('?') {
        return Err(UrlError::Query);
    }
    let host = authority.host();
    if host.is_empty() {
        return Err(UrlError::Invalid);
    }
    match scheme.as_str() {
        "https" => {}
        "http" if local(host) => {}
        "http" => return Err(UrlError::Insecure),
        _ => return Err(UrlError::Scheme),
    }
    Ok(format!(
        "{scheme}://{}{}",
        authority.as_str(),
        uri.path().trim_end_matches('/')
    ))
}

/// R12: the host of a base URL that R7 takes, in lower case; the key of an engine belongs to it.
pub fn host(base: &str) -> Option<String> {
    let uri: Uri = base_url(base).ok()?.parse().ok()?;
    uri.host().map(|h| h.to_ascii_lowercase())
}

/// R12: an engine's base URL as the user typed it over `before`: the base as kept, empty when the text is, and
/// whether the engine's key must go first, because the host is another one; or why R7 refuses it.
pub fn edited_base(before: &str, text: &str) -> Result<(String, bool), UrlError> {
    let base = match text.trim() {
        "" => String::new(),
        text => base_url(text)?,
    };
    let drop_key = host(before) != host(&base);
    Ok((base, drop_key))
}

/// R25: whether an engine whose base URL is `base` writes a ready note's summary by itself, as the user chose,
/// `(host, on)`: turned off, never; turned on, while it was for its host now; else only on this computer, `localhost`
/// or a loopback address. A base URL R7 refuses writes nothing.
pub fn auto_on(base: &str, chosen: Option<(&str, bool)>) -> bool {
    let Some(host) = host(base) else {
        return false;
    };
    match chosen {
        Some((_, false)) => false,
        Some((for_host, true)) if for_host == host => true,
        _ => loopback(&host),
    }
}

/// R25: this computer: `localhost` or a loopback address. `localhost.` is not, as the proxy rule (`local`) sends it on.
fn loopback(host: &str) -> bool {
    host.eq_ignore_ascii_case("localhost")
        || host
            .trim_start_matches('[')
            .trim_end_matches(']')
            .parse::<IpAddr>()
            .is_ok_and(|ip| ip.is_loopback())
}

/// This computer or a private network: `localhost`, a loopback, private or link-local address.
pub(crate) fn local(host: &str) -> bool {
    if host.eq_ignore_ascii_case("localhost") {
        return true;
    }
    match host
        .trim_start_matches('[')
        .trim_end_matches(']')
        .parse::<IpAddr>()
    {
        Ok(IpAddr::V4(ip)) => ip.is_loopback() || ip.is_private() || ip.is_link_local(),
        Ok(IpAddr::V6(ip)) => {
            let first = ip.segments()[0];
            ip.is_loopback() || first & 0xfe00 == 0xfc00 || first & 0xffc0 == 0xfe80
        }
        Err(_) => false,
    }
}

/// R8: how long a request may take, and how large its answer may be.
pub struct SendLimits {
    pub request_seconds: u64,
    pub max_answer_bytes: u64,
}

/// Why a request got no answer (R8).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SendError {
    /// `http` to a host R7 does not let through: nothing was sent.
    Insecure,
    /// The answer did not come within `requestSeconds`.
    Timeout,
    /// The answer was longer than `maxAnswerBytes`.
    TooLarge,
    /// No connection, or it broke.
    Network,
}

impl SendError {
    /// The code the window words the failure by.
    pub fn code(self) -> &'static str {
        match self {
            SendError::Insecure => "insecure",
            SendError::Timeout => "timeout",
            SendError::TooLarge => "tooLarge",
            SendError::Network => "network",
        }
    }
}

/// R8: `request` sent as a POST: the answer's status and body for `answer`, or why there is none. No redirect is
/// followed: a 3xx comes back as it is. A host on this computer or the user's own network is reached directly; any
/// other only over `https`, through the proxy the model downloads use.
pub fn send(request: &WireRequest, limits: &SendLimits) -> Result<(u16, Vec<u8>), SendError> {
    RequestStop::default().send(request, limits)
}

/// Summary R8, R14 and ask R3: one run, with at most one engine request in flight. A stop
/// permanently closes the run, whether before a request, during the POST or between parts.
#[derive(Default)]
pub struct RequestStop {
    state: std::sync::Mutex<RequestState>,
}

#[derive(Default)]
enum RequestState {
    #[default]
    Idle,
    Sending(ureq::Agent),
    Stopped,
}

/// The registration belongs to just this POST, even if the worker unwinds.
struct Sending<'a>(&'a RequestStop);

impl Drop for Sending<'_> {
    fn drop(&mut self) {
        let mut state = self.0.state.lock().unwrap();
        if matches!(*state, RequestState::Sending(_)) {
            *state = RequestState::Idle;
        }
    }
}

impl RequestStop {
    pub fn stop(&self) {
        let previous = std::mem::replace(&mut *self.state.lock().unwrap(), RequestState::Stopped);
        if let RequestState::Sending(agent) = previous {
            // This client belongs to one POST. Nothing else shares it.
            agent.shutdown();
        }
    }

    pub fn stopped(&self) -> bool {
        matches!(*self.state.lock().unwrap(), RequestState::Stopped)
    }

    /// Only register the agent under the lock. A Cancel can close a blocked read without waiting for it.
    pub fn send(
        &self,
        request: &WireRequest,
        limits: &SendLimits,
    ) -> Result<(u16, Vec<u8>), SendError> {
        let uri: Uri = request.url.parse().map_err(|_| SendError::Network)?;
        let local = uri.host().is_some_and(local);
        if !local && uri.scheme_str() != Some("https") {
            return Err(SendError::Insecure);
        }
        let body = serde_json::to_vec(&request.body).map_err(|_| SendError::Network)?;
        let http = Http::engine(local, limits.request_seconds);
        {
            let mut state = self.state.lock().unwrap();
            if !matches!(*state, RequestState::Idle) {
                return Err(SendError::Network);
            }
            *state = RequestState::Sending(http.agent.clone());
        }
        let sending = Sending(self);
        let answer = http
            .post(
                &request.url,
                &request.headers,
                &body,
                limits.max_answer_bytes,
            )
            .map_err(|e| match e {
                ureq::Error::Timeout(_) => SendError::Timeout,
                ureq::Error::BodyExceedsLimit(_) => SendError::TooLarge,
                _ => SendError::Network,
            });
        drop(sending);
        if self.stopped() {
            return Err(SendError::Network);
        }
        answer
    }
}

/// The wire formats an engine speaks.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Protocol {
    Anthropic,
    OpenAi,
    Responses,
}

/// `anthropic` of `shared/config/summary.json`.
pub struct AnthropicConfig<'a> {
    pub path: &'a str,
    pub version: &'a str,
    pub max_tokens: u32,
    pub effort: &'a str,
    pub fallback_beta: &'a str,
    pub fallback_value: &'a str,
    pub fallback_models: &'a [String],
}

/// One request on the wire: where it goes, its headers and its JSON body. It carries the engine's key, so it is never
/// formatted for a log or a panic: it has no `Debug`.
pub struct WireRequest {
    pub url: String,
    pub headers: Vec<(&'static str, String)>,
    pub body: Value,
}

/// R4: the Messages API request: the key as `x-api-key` when there is one, the configured version, and the model's
/// server-side fallback when the model is one the config lists.
pub fn anthropic_request(
    base: &str,
    model: &str,
    key: Option<&str>,
    system: &str,
    user: &str,
    config: &AnthropicConfig,
) -> WireRequest {
    let mut headers = vec![
        ("content-type", "application/json".to_string()),
        ("anthropic-version", config.version.to_string()),
    ];
    if let Some(key) = key {
        headers.push(("x-api-key", key.to_string()));
    }
    let mut body = json!({
        "model": model,
        "max_tokens": config.max_tokens,
        "system": system,
        "messages": [{"role": "user", "content": user}],
    });
    if !config.effort.is_empty() {
        body["output_config"] = json!({"effort": config.effort});
    }
    if config.fallback_models.iter().any(|m| m == model) {
        headers.push(("anthropic-beta", config.fallback_beta.to_string()));
        body["fallbacks"] = json!(config.fallback_value);
    }
    WireRequest {
        url: format!("{base}{}", config.path),
        headers,
        body,
    }
}

/// R5: the chat completions request: the key as a bearer token when there is one, the system text and the user's
/// text as two messages.
pub fn openai_request(
    base: &str,
    path: &str,
    model: &str,
    key: Option<&str>,
    system: &str,
    user: &str,
) -> WireRequest {
    let body = json!({
        "model": model,
        "messages": [
            {"role": "system", "content": system},
            {"role": "user", "content": user},
        ],
    });
    bearer_request(base, path, key, body)
}

/// R5: one stateless text request to the provider, without tools, a conversation or stored state.
pub fn responses_request(
    base: &str,
    path: &str,
    model: &str,
    key: Option<&str>,
    system: &str,
    user: &str,
) -> WireRequest {
    let body = json!({"model": model, "instructions": system, "input": user, "store": false});
    bearer_request(base, path, key, body)
}

fn bearer_request(base: &str, path: &str, key: Option<&str>, body: Value) -> WireRequest {
    let mut headers = vec![("content-type", "application/json".to_string())];
    if let Some(key) = key {
        headers.push(("authorization", format!("Bearer {key}")));
    }
    WireRequest {
        url: format!("{base}{path}"),
        headers,
        body,
    }
}

/// R6: use only completed, final assistant messages. A response may also contain reasoning and
/// progress messages before its answer. Never save a partial, filtered or refused answer.
fn response_text(response: &Value) -> Result<String, &'static str> {
    match response["status"].as_str() {
        Some("incomplete") if response["incomplete_details"]["reason"] == "content_filter" => {
            return Err("refused");
        }
        Some("incomplete") => return Err("cut"),
        Some("failed") => return Err("server"),
        Some("completed") => {}
        _ => return Err("invalid"),
    }
    let mut messages = Vec::new();
    for item in response["output"].as_array().ok_or("invalid")? {
        match item["type"].as_str() {
            Some("reasoning") => continue,
            Some("message") if item["role"] == "assistant" => {}
            _ => return Err("invalid"),
        }
        match item["status"].as_str() {
            Some("incomplete") => return Err("cut"),
            Some("completed") => {}
            _ => return Err("invalid"),
        }
        let blocks = item["content"].as_array().ok_or("invalid")?;
        let commentary = item["phase"] == "commentary";
        if !commentary && !item["phase"].is_null() && item["phase"] != "final_answer" {
            return Err("invalid");
        }
        let mut text = String::new();
        for block in blocks {
            match block["type"].as_str() {
                Some("refusal") => return Err("refused"),
                Some("output_text") => {
                    let value = block["text"].as_str().ok_or("invalid")?;
                    if !commentary {
                        text.push_str(value);
                    }
                }
                _ => return Err("invalid"),
            }
        }
        if !commentary {
            messages.push(text);
        }
    }
    Ok(messages.join("\n"))
}

/// Why an answer is not a summary (R6), with what the engine said about it, if anything.
#[derive(Debug, PartialEq, Eq)]
pub struct Failure {
    pub code: &'static str,
    pub detail: Option<String>,
}

/// R6: the text of an answer, or why there is none. The engine's own error message has the request's `key` masked,
/// wherever it is echoed, and is cut to `detail_chars` characters after that; one that, masked, still holds the whole
/// key is dropped.
pub fn answer(
    protocol: Protocol,
    status: u16,
    body: &[u8],
    key: Option<&str>,
    detail_chars: usize,
) -> Result<String, Failure> {
    let json: Option<Value> = serde_json::from_slice(body).ok();
    let key = key.filter(|k| !k.is_empty());
    let detail: Option<String> = json
        .as_ref()
        .and_then(|j| j["error"]["message"].as_str())
        .map(str::trim)
        .filter(|m| !m.is_empty())
        .map(|m| match key {
            Some(key) => m.replace(key, "***"),
            None => m.to_string(),
        })
        // as `sk-sk-***` masked for the key `sk-***`
        .filter(|m| key.is_none_or(|key| !m.contains(key)))
        .map(|m| m.chars().take(detail_chars).collect());
    let fail = |code| Failure {
        code,
        detail: detail.clone(),
    };
    match status {
        200..=299 => {}
        300..=399 => return Err(fail("redirect")),
        401 | 403 => return Err(fail("unauthorized")),
        404 => return Err(fail("notFound")),
        429 => return Err(fail("rateLimited")),
        500.. => return Err(fail("server")),
        _ => return Err(fail("rejected")),
    }
    let Some(json) = json else {
        return Err(fail("invalid"));
    };
    let text = match protocol {
        Protocol::Anthropic => {
            match json["stop_reason"].as_str() {
                Some("refusal") => return Err(fail("refused")),
                Some(
                    "max_tokens"
                    | "model_context_window_exceeded"
                    | "server_timeout"
                    | "pause_turn",
                ) => {
                    return Err(fail("cut"));
                }
                Some("end_turn" | "stop_sequence") => {}
                _ => return Err(fail("invalid")),
            }
            if json.get("role").is_some_and(|role| role != "assistant") {
                return Err(fail("invalid"));
            }
            let mut text = String::new();
            for block in json["content"].as_array().ok_or_else(|| fail("invalid"))? {
                match block["type"].as_str() {
                    Some("thinking" | "redacted_thinking") => continue,
                    Some("text") => {
                        text.push_str(block["text"].as_str().ok_or_else(|| fail("invalid"))?)
                    }
                    _ => return Err(fail("invalid")),
                }
            }
            text
        }
        Protocol::Responses => response_text(&json).map_err(fail)?,
        Protocol::OpenAi => {
            let choice = &json["choices"][0];
            let message = &choice["message"];
            if message["refusal"]
                .as_str()
                .is_some_and(|r| !r.trim().is_empty())
            {
                return Err(fail("refused"));
            }
            if let Some(reason) = choice.get("finish_reason") {
                match reason.as_str() {
                    Some("stop" | "eos_token" | "stop_sequence") => {}
                    Some("content_filter") => return Err(fail("refused")),
                    Some("length") => return Err(fail("cut")),
                    _ => return Err(fail("invalid")),
                }
            }
            if message.get("role").is_some_and(|role| role != "assistant") {
                return Err(fail("invalid"));
            }
            message["content"]
                .as_str()
                .ok_or_else(|| fail("invalid"))?
                .to_owned()
        }
    };
    if text.trim().is_empty() {
        return Err(fail("empty"));
    }
    Ok(text.trim().to_string())
}

#[cfg(test)]
mod tests {
    use super::{SendError, SendLimits, WireRequest, auto_on, send};

    // spec: summary R25
    #[test]
    fn summaries_are_written_by_themselves_on_this_computer_and_elsewhere_once_turned_on_for_its_host()
     {
        // On by default only on this computer: localhost or a loopback address.
        for base in [
            "http://localhost:11434/v1",
            "http://LOCALHOST:11434/v1",
            "http://127.0.0.1:8080",
            "http://127.5.6.7:8080",
            "http://[::1]:1234/v1",
        ] {
            assert!(auto_on(base, None), "{base}");
        }
        // Off for any other host until turned on for it: the user's own network, Claude and ChatGPT among them.
        for base in [
            "https://localhost./v1",
            "https://192.168.1.20/v1",
            "http://10.0.0.5:11434/v1",
            "http://[fe80::1]/v1",
            "http://[fd00::1]/v1",
            "https://api.anthropic.com",
            "https://llm.example.org/v1",
        ] {
            assert!(!auto_on(base, None), "{base}");
        }
        assert!(auto_on(
            "http://192.168.1.20/v1",
            Some(("192.168.1.20", true))
        ));
        assert!(auto_on(
            "https://api.anthropic.com",
            Some(("api.anthropic.com", true))
        ));
        // Turned on for another host is no choice for this one: the default holds.
        assert!(!auto_on(
            "https://llm.example.org/v1",
            Some(("api.anthropic.com", true))
        ));
        assert!(auto_on(
            "http://localhost:11434/v1",
            Some(("api.anthropic.com", true))
        ));
        // Turned off, it stays off at any address.
        assert!(!auto_on(
            "http://localhost:11434/v1",
            Some(("localhost", false))
        ));
        assert!(!auto_on(
            "http://127.0.0.1:11434/v1",
            Some(("localhost", false))
        ));
        // A host compared as R12 keeps a key's: in lower case.
        assert!(auto_on(
            "https://API.anthropic.com/",
            Some(("api.anthropic.com", true))
        ));
        // An address R7 refuses, or none, sends nothing.
        assert!(!auto_on(
            "http://api.anthropic.com",
            Some(("api.anthropic.com", true))
        ));
        assert!(!auto_on("", None));
    }
    use serde_json::json;
    use std::io::{BufRead, BufReader, Read, Write};
    use std::net::TcpListener;
    use std::sync::mpsc;
    use std::time::Duration;

    /// One request a fake engine on 127.0.0.1 took: its request line, its headers in lower case and its body.
    struct Seen {
        line: String,
        headers: Vec<(String, String)>,
        body: Vec<u8>,
    }

    fn read_post(mut reader: impl BufRead) -> Seen {
        let mut line = String::new();
        let _ = reader.read_line(&mut line);
        let mut headers = Vec::new();
        loop {
            let mut header = String::new();
            if reader.read_line(&mut header).unwrap_or(0) == 0 || header == "\r\n" {
                break;
            }
            if let Some((name, value)) = header.split_once(':') {
                headers.push((name.trim().to_ascii_lowercase(), value.trim().to_string()));
            }
        }
        let length = headers
            .iter()
            .find(|(n, _)| n == "content-length")
            .and_then(|(_, v)| v.parse().ok())
            .unwrap_or(0);
        let mut body = vec![0; length];
        let _ = reader.read_exact(&mut body);
        Seen {
            line: line.trim().to_string(),
            headers,
            body,
        }
    }

    /// A fake engine that answers each request with `answer`, after `delay`, and reports what it took.
    fn engine(answer: Vec<u8>, delay: Duration) -> (String, mpsc::Receiver<Seen>) {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let (tx, rx) = mpsc::channel();
        std::thread::spawn(move || {
            for stream in listener.incoming() {
                let Ok(mut stream) = stream else { continue };
                let _ = tx.send(read_post(BufReader::new(&stream)));
                std::thread::sleep(delay);
                let _ = stream.write_all(&answer);
            }
        });
        (url, rx)
    }

    fn reply(status: &str, extra: &str, body: &[u8]) -> Vec<u8> {
        let head = format!(
            "HTTP/1.1 {status}\r\n{extra}Content-Length: {}\r\nConnection: close\r\n\r\n",
            body.len()
        );
        [head.as_bytes(), body].concat()
    }

    fn request(url: String) -> WireRequest {
        WireRequest {
            url,
            headers: vec![
                ("content-type", "application/json".to_string()),
                ("x-api-key", "test-key".to_string()),
            ],
            body: json!({"model": "m", "messages": [{"role": "user", "content": "Звонок"}]}),
        }
    }

    const LIMITS: SendLimits = SendLimits {
        request_seconds: 10,
        max_answer_bytes: 1000,
    };

    // spec: summary R8 R14, ask R3. Partial text is no answer, even without a Content-Length.
    // The provider sees the client close while it is still waiting to send the rest.
    #[test]
    fn cancel_disconnects_during_a_reply_and_never_returns_the_fragment() {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let (finished, result) = mpsc::channel();
        let stop = std::sync::Arc::new(super::RequestStop::default());
        let worker = std::thread::spawn({
            let stop = stop.clone();
            move || finished.send(stop.send(&request(url), &LIMITS))
        });
        let (sent, accepted) = mpsc::channel();
        std::thread::spawn(move || sent.send(listener.accept()).unwrap());
        let (mut stream, _) = accepted
            .recv_timeout(Duration::from_secs(5))
            .unwrap()
            .unwrap();
        stream
            .set_read_timeout(Some(Duration::from_secs(3)))
            .unwrap();
        assert_eq!(read_post(BufReader::new(&stream)).line, "POST / HTTP/1.1");
        stream
            .write_all(b"HTTP/1.1 200 OK\r\nConnection: close\r\n\r\npartial")
            .unwrap();
        stop.stop();
        assert_eq!(
            result.recv_timeout(Duration::from_secs(3)).unwrap(),
            Err(SendError::Network)
        );
        worker.join().unwrap().unwrap();
        match stream.read(&mut [0]) {
            Ok(0) => (),
            Err(e) if e.kind() == std::io::ErrorKind::ConnectionReset => (),
            other => panic!("the provider still has a client: {other:?}"),
        }
    }

    // spec: summary R8 R14, ask R3: a stop wakes even a request for which no reply bytes have arrived.
    #[test]
    fn cancel_closes_the_current_request_and_no_other_one() {
        let (url, seen) = engine(reply("200 OK", "", b"later"), Duration::from_secs(15));
        let (finished, result) = mpsc::channel();
        let stop = std::sync::Arc::new(super::RequestStop::default());
        let worker = std::thread::spawn({
            let stop = stop.clone();
            move || finished.send(stop.send(&request(url), &LIMITS))
        });
        seen.recv_timeout(Duration::from_secs(5))
            .expect("the question went");
        stop.stop();
        stop.stop();
        assert_eq!(
            result.recv_timeout(Duration::from_secs(3)).unwrap(),
            Err(SendError::Network)
        );
        worker.join().unwrap().unwrap();
        // A stop before another part, or before a worker got to send, lets nothing out.
        let (url, seen) = engine(reply("200 OK", "", b"new"), Duration::ZERO);
        assert_eq!(
            stop.send(&request(format!("{url}/late")), &LIMITS),
            Err(SendError::Network)
        );
        assert_eq!(
            send(&request(format!("{url}/other")), &LIMITS),
            Ok((200, b"new".to_vec()))
        );
        assert_eq!(
            seen.recv_timeout(Duration::from_secs(5)).unwrap().line,
            "POST /other HTTP/1.1"
        );
        assert!(seen.try_recv().is_err());
    }

    // spec: summary R8
    #[test]
    fn a_request_goes_as_a_post_with_its_headers_and_body_and_the_answer_comes_back() {
        let (url, seen) = engine(reply("200 OK", "", br#"{"ok": true}"#), Duration::ZERO);
        let answer = send(&request(format!("{url}/v1/messages")), &LIMITS);
        assert_eq!(answer, Ok((200, br#"{"ok": true}"#.to_vec())));
        let seen = seen.recv_timeout(Duration::from_secs(5)).unwrap();
        assert_eq!(seen.line, "POST /v1/messages HTTP/1.1");
        let header = |name: &str| {
            seen.headers
                .iter()
                .find(|(n, _)| n == name)
                .map(|(_, v)| v.as_str())
        };
        assert_eq!(header("content-type"), Some("application/json"));
        assert_eq!(header("x-api-key"), Some("test-key"));
        assert!(header("user-agent").is_some_and(|ua| ua.starts_with("Delia/")));
        let body: serde_json::Value = serde_json::from_slice(&seen.body).unwrap();
        assert_eq!(body["messages"][0]["content"], "Звонок");
    }

    // spec: summary R8
    #[test]
    fn a_redirect_comes_back_as_it_is_and_is_never_followed() {
        let (other, followed) = engine(reply("200 OK", "", b"{}"), Duration::ZERO);
        let (url, _) = engine(
            reply(
                "302 Found",
                &format!("Location: {other}/v1/messages\r\n"),
                b"",
            ),
            Duration::ZERO,
        );
        let answer = send(&request(format!("{url}/v1/messages")), &LIMITS);
        assert_eq!(answer.map(|(status, _)| status), Ok(302));
        assert!(
            followed.recv_timeout(Duration::from_millis(300)).is_err(),
            "the redirect's target got no request"
        );
    }

    // spec: summary R8
    #[test]
    fn an_engine_that_answers_too_late_times_out() {
        let (url, _) = engine(reply("200 OK", "", b"{}"), Duration::from_secs(4));
        let limits = SendLimits {
            request_seconds: 1,
            max_answer_bytes: 1000,
        };
        assert_eq!(
            send(&request(format!("{url}/v1/messages")), &limits),
            Err(SendError::Timeout)
        );
    }

    // spec: summary R8
    #[test]
    fn an_answer_over_the_cap_is_refused() {
        let (url, _) = engine(reply("200 OK", "", &[b'x'; 2000]), Duration::ZERO);
        assert_eq!(
            send(&request(format!("{url}/v1/messages")), &LIMITS),
            Err(SendError::TooLarge)
        );
    }

    // spec: summary R8
    #[test]
    fn an_answer_at_the_cap_or_below_is_taken() {
        for length in [999, 1000] {
            let (url, _) = engine(reply("200 OK", "", &vec![b'x'; length]), Duration::ZERO);
            let answer = send(&request(format!("{url}/v1/messages")), &LIMITS);
            assert_eq!(
                answer.map(|(_, body)| body.len()),
                Ok(length),
                "{length} bytes"
            );
        }
    }

    // spec: summary R8
    #[test]
    fn plain_http_to_a_host_outside_the_users_network_is_never_sent() {
        assert_eq!(
            send(
                &request("http://example.com/v1/messages".to_string()),
                &LIMITS
            ),
            Err(SendError::Insecure)
        );
    }

    // spec: summary R8
    #[test]
    fn a_closed_port_is_a_network_failure() {
        let port = TcpListener::bind("127.0.0.1:0")
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        assert_eq!(
            send(
                &request(format!("http://127.0.0.1:{port}/v1/messages")),
                &LIMITS
            ),
            Err(SendError::Network)
        );
    }
}
