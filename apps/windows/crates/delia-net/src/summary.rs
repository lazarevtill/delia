// Spec: docs/specs/summary.md
//! What a summary request looks like on the wire (R4, R5), what its answer means (R6), and which base URLs an engine
//! may have (R7). Pure: the request is sent by the client of `download.rs`.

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

/// This computer or a private network: `localhost`, a loopback, private or link-local address.
fn local(host: &str) -> bool {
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

/// The two protocols an engine speaks.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Protocol {
    Anthropic,
    OpenAi,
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

/// One request on the wire: where it goes, its headers and its JSON body.
#[derive(Debug, PartialEq)]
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
    let mut headers = vec![("content-type", "application/json".to_string())];
    if let Some(key) = key {
        headers.push(("authorization", format!("Bearer {key}")));
    }
    WireRequest {
        url: format!("{base}{path}"),
        headers,
        body: json!({
            "model": model,
            "messages": [
                {"role": "system", "content": system},
                {"role": "user", "content": user},
            ],
        }),
    }
}

/// Why an answer is not a summary (R6), with what the engine said about it, if anything.
#[derive(Debug, PartialEq, Eq)]
pub struct Failure {
    pub code: &'static str,
    pub detail: Option<String>,
}

/// R6: the text of an answer, or why there is none. The engine's own error message has the request's `key` masked,
/// wherever it is echoed, and is cut to `detail_chars` characters after that.
pub fn answer(
    protocol: Protocol,
    status: u16,
    body: &[u8],
    key: Option<&str>,
    detail_chars: usize,
) -> Result<String, Failure> {
    let json: Option<Value> = serde_json::from_slice(body).ok();
    let detail: Option<String> = json
        .as_ref()
        .and_then(|j| j["error"]["message"].as_str())
        .map(str::trim)
        .filter(|m| !m.is_empty())
        .map(|m| match key.filter(|k| !k.is_empty()) {
            Some(key) => m.replace(key, "***"),
            None => m.to_string(),
        })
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
    let (text, stop) = match protocol {
        Protocol::Anthropic => {
            let Some(blocks) = json["content"].as_array() else {
                return Err(fail("invalid"));
            };
            let text: String = blocks
                .iter()
                .filter(|b| b["type"] == "text")
                .filter_map(|b| b["text"].as_str())
                .collect();
            let stop = match json["stop_reason"].as_str() {
                Some("refusal") => Some("refused"),
                Some("max_tokens") => Some("cut"),
                _ => None,
            };
            (text, stop)
        }
        Protocol::OpenAi => {
            let choice = &json["choices"][0];
            if choice["message"]["refusal"]
                .as_str()
                .is_some_and(|r| !r.trim().is_empty())
            {
                return Err(fail("refused"));
            }
            let Some(text) = choice["message"]["content"].as_str() else {
                return match choice["finish_reason"].as_str() {
                    Some("content_filter") => Err(fail("refused")),
                    Some("length") => Err(fail("cut")),
                    _ => Err(fail("invalid")),
                };
            };
            let stop = match choice["finish_reason"].as_str() {
                Some("content_filter") => Some("refused"),
                Some("length") => Some("cut"),
                _ => None,
            };
            (text.to_string(), stop)
        }
    };
    if let Some(code) = stop {
        return Err(fail(code));
    }
    if text.trim().is_empty() {
        return Err(fail("empty"));
    }
    Ok(text.trim().to_string())
}
