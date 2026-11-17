// Spec: docs/specs/webhook.md
//! A webhook the user sets (R1, R2): its address as it is used, and what a call becomes on the wire, as JSON or as a
//! Slack message.

use crate::summary::{UrlError, local};
use serde_json::{Value, json};
use ureq::http::Uri;

/// R1: the address as it is used, trimmed and its scheme in lower case, its path and query as typed; or why it is
/// refused: not a URL with a host, another scheme than `https` (or `http` to this computer or the user's own network),
/// a user name or password in it, or a fragment.
pub fn webhook_url(text: &str) -> Result<String, UrlError> {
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
    let path_and_query = uri.path_and_query().map_or("", |p| p.as_str());
    Ok(format!("{scheme}://{}{path_and_query}", authority.as_str()))
}

/// R1: the host of an address `webhook_url` takes, in lower case: what the page names, and what the address is saved
/// for.
pub fn webhook_host(url: &str) -> Option<String> {
    let uri: Uri = webhook_url(url).ok()?.parse().ok()?;
    uri.host().map(|h| h.to_ascii_lowercase())
}

/// R2: what a webhook gets in the body of its POST.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Format {
    Json,
    Slack,
}

impl Format {
    pub fn parse(text: &str) -> Option<Format> {
        match text {
            "json" => Some(Format::Json),
            "slack" => Some(Format::Slack),
            _ => None,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Format::Json => "json",
            Format::Slack => "slack",
        }
    }
}

/// R2: one transcript line as it goes: the speaker's name, the start as `m:ss` and in ms, and its words.
pub struct CallLine<'a> {
    pub speaker: &'a str,
    pub start: String,
    pub start_ms: u64,
    pub text: &'a str,
}

/// R2: a call as it goes.
pub struct Call<'a> {
    pub title: &'a str,
    pub start: &'a str,
    pub start_ms: i64,
    pub minutes: u64,
    pub people: &'a [String],
    pub agenda: Option<&'a str>,
    pub my_notes: &'a str,
    pub summary: Option<&'a str>,
    pub lines: Vec<CallLine<'a>>,
}

/// R2: the body for `format`: the call's fields as JSON, or as a Slack message, `*<title>*`, `<start> · <minutes>
/// <minutes label>`, a blank line and the summary, else My notes, cut to `slack_chars` characters with `…`.
pub fn payload(call: &Call, format: Format, minutes_label: &str, slack_chars: usize) -> Value {
    match format {
        Format::Json => json!({
            "title": call.title,
            "start": call.start,
            "startMs": call.start_ms,
            "minutes": call.minutes,
            "people": call.people,
            "agenda": call.agenda,
            "myNotes": call.my_notes,
            "summary": call.summary,
            "transcript": call.lines.iter().map(|l| json!({
                "speaker": l.speaker,
                "start": l.start,
                "startMs": l.start_ms,
                "text": l.text,
            })).collect::<Vec<_>>(),
        }),
        Format::Slack => {
            let body = call.summary.map_or("", str::trim);
            let mut text = format!(
                "*{}*\n{} · {} {minutes_label}",
                slack_escaped(call.title),
                slack_escaped(call.start),
                call.minutes
            );
            if !body.is_empty() {
                text.push_str("\n\n");
                text.push_str(&slack_escaped(body));
            }
            if text.chars().count() > slack_chars {
                text = text.chars().take(slack_chars.saturating_sub(1)).collect();
                text.push('…');
            }
            json!({ "text": text })
        }
    }
}

/// R2: `&`, `<` and `>` as Slack's text takes them, so a call's words never become a mention or a link.
fn slack_escaped(text: &str) -> String {
    text.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}
