// Spec: docs/specs/calendar.md
//! The Google sign-in's pure rules (R5, R6): the PKCE challenge, the sign-in address, the one redirect it takes, and
//! what a token answer means.

use serde_json::Value;
use sha2::{Digest, Sha256};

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
    let params = [
        ("client_id", client_id),
        ("redirect_uri", redirect),
        ("response_type", "code"),
        ("scope", scope),
        ("code_challenge", challenge),
        ("code_challenge_method", "S256"),
        ("access_type", "offline"),
        ("prompt", "consent"),
        ("state", state),
    ];
    let query: Vec<String> = params
        .iter()
        .map(|(k, v)| format!("{k}={}", encode(v)))
        .collect();
    format!("{auth}?{}", query.join("&"))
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
#[derive(Debug, PartialEq, Eq)]
pub struct Token {
    pub access: String,
    pub expires_in: u64,
    pub refresh: Option<String>,
}

/// R6: why a token request gave no token.
#[derive(Debug, PartialEq, Eq)]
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
