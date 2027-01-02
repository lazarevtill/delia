// Spec: docs/specs/mcp.md
//! The local MCP server (R2 to R11): one JSON-RPC message in, at most one reply out, over Delia's ready calls, which it
//! reads without changing anything. Modern requests (per-request `_meta`) are served on their own; `initialize` starts
//! the legacy revision for the rest of the process.

use delia_core::markdown::{MarkdownLabels, markdown, minutes};
use delia_core::note::{Note, NoteHeader, NoteStatus};
use delia_core::search;
use delia_store::notes::NoteStore;
use delia_store::settings::mcp_server_on;
use serde::Deserialize;
use serde_json::{Map, Value, json};
use std::io;
use std::path::PathBuf;
use std::sync::LazyLock;
use std::sync::atomic::{AtomicBool, Ordering};

mod stdio;

#[derive(Deserialize)]
struct Config {
    server: ServerName,
    versions: Versions,
    cache: Cache,
    instructions: String,
    limits: Limits,
    tools: Vec<Tool>,
    messages: Messages,
    errors: Errors,
}

#[derive(Deserialize)]
struct ServerName {
    name: String,
    title: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Versions {
    modern: Vec<String>,
    legacy: Vec<String>,
    output_schema_since: String,
}

/// R4: the caching hints of the modern revision's server/discover and tools/list results.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Cache {
    ttl_ms: u64,
    scope: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Limits {
    pending_requests: usize,
    list_default: u64,
    list_max: u64,
    search_default: u64,
    search_max: u64,
    query_max_chars: usize,
    snippets_per_call: usize,
    snippet_chars: usize,
    read_chars: usize,
}

#[derive(Deserialize)]
struct Tool {
    name: String,
    title: String,
    description: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Messages {
    off: String,
    not_found: String,
    bad_arguments: String,
    unreadable: String,
    part: String,
    last_part: String,
    no_part: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Errors {
    parse: String,
    invalid_request: String,
    method_not_found: String,
    invalid_params: String,
    missing_meta: String,
    unsupported_version: String,
    unknown_tool: String,
}

static CONFIG: LazyLock<Config> = LazyLock::new(|| {
    serde_json::from_str(include_str!("../../../../../shared/config/mcp.json"))
        .expect("shared/config/mcp.json is valid; the fixture test reads it")
});

const VERSION_KEY: &str = "io.modelcontextprotocol/protocolVersion";
const CAPABILITIES_KEY: &str = "io.modelcontextprotocol/clientCapabilities";
const SERVER_INFO_KEY: &str = "io.modelcontextprotocol/serverInfo";

/// The export's words for `read_call` (R10), in the language Delia shows (setup R24).
pub struct Labels {
    pub transcript: String,
    pub minutes: String,
    pub my_notes: String,
    pub summary: String,
}

/// Delia's data folder, read only (R2, R7): its switch, its ready calls and their summaries.
pub struct Library {
    /// None: no data folder to read, so the switch reads as off.
    data_root: Option<PathBuf>,
    store: NoteStore,
}

impl Library {
    pub fn new(data_root: PathBuf) -> Library {
        let store = NoteStore::existing(&data_root);
        Library {
            data_root: Some(data_root),
            store,
        }
    }

    /// R2: no data folder, as without an absolute `LOCALAPPDATA`; never a folder found another way.
    pub fn none() -> Library {
        Library {
            data_root: None,
            store: NoteStore::existing(std::path::Path::new("")),
        }
    }

    fn switch_on(&self) -> bool {
        self.data_root.as_deref().is_some_and(mcp_server_on)
    }

    /// R7: the ready calls, newest first; a notes folder that is not there holds none.
    fn calls(&self, stop: &AtomicBool) -> io::Result<Vec<NoteHeader>> {
        let Some(listing) = self.store.list_until(|| stop.load(Ordering::Relaxed)) else {
            return Ok(Vec::new());
        };
        match listing.folder_error {
            Some(e) if e.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
            Some(e) => return Err(e),
            None => {}
        }
        Ok(listing
            .notes
            .into_iter()
            .filter(|n| n.status == NoteStatus::Ready)
            .collect())
    }

    /// A ready call whole, or none when there is no such call.
    fn call(&self, id: &str) -> io::Result<Option<Note>> {
        match self.store.load(id) {
            Ok(note) => Ok((note.status == NoteStatus::Ready).then_some(note)),
            Err(e)
                if matches!(
                    e.kind(),
                    io::ErrorKind::NotFound | io::ErrorKind::InvalidInput
                ) =>
            {
                Ok(None)
            }
            Err(e) => Err(e),
        }
    }

    /// R7: the call's summary text; a summary file that is missing, broken or newer has none.
    fn summary(&self, id: &str) -> Option<String> {
        self.store
            .read_summary(id)
            .ok()
            .flatten()
            .and_then(|file| file.summary)
            .map(|summary| summary.text)
    }
}

/// One server process: its data, how it names itself and the legacy revision `initialize` chose, if any (R5).
pub struct Server {
    library: Library,
    version: String,
    labels: Labels,
    legacy: Option<String>,
}

impl Server {
    pub fn new(library: Library, version: &str, labels: Labels) -> Server {
        Server {
            library,
            version: version.to_string(),
            labels,
            legacy: None,
        }
    }

    /// R3: the reply to one line of input, as one line, or none for a blank line or a notification.
    pub fn handle(&mut self, line: &str) -> Option<String> {
        if line.trim().is_empty() {
            return None;
        }
        let reply = match serde_json::from_str::<Value>(line) {
            Ok(message) => self.reply(&message, &AtomicBool::new(false))?,
            Err(_) => return Some(parse_error()),
        };
        Some(reply.to_string())
    }

    fn reply(&mut self, message: &Value, stop: &AtomicBool) -> Option<Value> {
        let invalid = |id: Value| Some(error(id, -32600, &CONFIG.errors.invalid_request, None));
        let Some(object) = message.as_object() else {
            return invalid(Value::Null);
        };
        let id = object.get("id");
        let usable_id = id
            .filter(|id| id.is_string() || id.is_i64() || id.is_u64())
            .cloned();
        let method = object.get("method").and_then(Value::as_str);
        if object.get("jsonrpc").and_then(Value::as_str) != Some("2.0") || method.is_none() {
            return invalid(usable_id.unwrap_or(Value::Null));
        }
        id?; // a notification: no reply
        let Some(id) = usable_id else {
            return invalid(Value::Null);
        };
        let method = method.unwrap_or_default();
        let params = object.get("params");
        let meta = params.and_then(|p| p.get("_meta"));
        if let Some(asked) = meta.and_then(|m| m.get(VERSION_KEY)) {
            return Some(self.modern(id, method, params, meta, asked, stop));
        }
        if method == "initialize" {
            return Some(self.initialize(id, params));
        }
        let Some(version) = &self.legacy else {
            return Some(error(id, -32602, &CONFIG.errors.missing_meta, None));
        };
        let result = match method {
            "ping" => Ok(json!({})),
            "tools/list" => Ok(tools_list(version >= &CONFIG.versions.output_schema_since)),
            "tools/call" => self.tools_call(params, stop),
            _ => Err((-32601, CONFIG.errors.method_not_found.clone())),
        };
        Some(match result {
            Ok(result) => json!({"jsonrpc": "2.0", "id": id, "result": result}),
            Err((code, words)) => error(id, code, &words, None),
        })
    }

    /// R4: a request of a per-request revision.
    fn modern(
        &mut self,
        id: Value,
        method: &str,
        params: Option<&Value>,
        meta: Option<&Value>,
        asked: &Value,
        stop: &AtomicBool,
    ) -> Value {
        let Some(version) = asked.as_str() else {
            return error(id, -32602, &CONFIG.errors.invalid_params, None);
        };
        if !CONFIG.versions.modern.iter().any(|v| v == version) {
            let data = json!({"supported": CONFIG.versions.modern, "requested": asked});
            return error(id, -32022, &CONFIG.errors.unsupported_version, Some(data));
        }
        if !meta
            .and_then(|m| m.get(CAPABILITIES_KEY))
            .is_some_and(Value::is_object)
        {
            return error(id, -32602, &CONFIG.errors.missing_meta, None);
        }
        let result = match method {
            "server/discover" => Ok(json!({
                "supportedVersions": CONFIG.versions.modern,
                "capabilities": {"tools": {}},
                "instructions": CONFIG.instructions,
            })),
            "tools/list" => Ok(tools_list(true)),
            "tools/call" => self.tools_call(params, stop),
            _ => Err((-32601, CONFIG.errors.method_not_found.clone())),
        };
        match result {
            Ok(mut result) => {
                if matches!(method, "server/discover" | "tools/list") {
                    result["ttlMs"] = json!(CONFIG.cache.ttl_ms);
                    result["cacheScope"] = json!(CONFIG.cache.scope);
                }
                result["resultType"] = json!("complete");
                result["_meta"] = json!({SERVER_INFO_KEY: self.server_info()});
                json!({"jsonrpc": "2.0", "id": id, "result": result})
            }
            Err((code, words)) => error(id, code, &words, None),
        }
    }

    /// R5: the legacy handshake, which serves this process's later legacy requests.
    fn initialize(&mut self, id: Value, params: Option<&Value>) -> Value {
        let legacy = &CONFIG.versions.legacy;
        let asked = params
            .and_then(|p| p.get("protocolVersion"))
            .and_then(Value::as_str);
        let chosen = asked
            .filter(|v| legacy.iter().any(|l| l == v))
            .unwrap_or(&legacy[0])
            .to_string();
        self.legacy = Some(chosen.clone());
        json!({"jsonrpc": "2.0", "id": id, "result": {
            "protocolVersion": chosen,
            "capabilities": {"tools": {}},
            "serverInfo": self.server_info(),
            "instructions": CONFIG.instructions,
        }})
    }

    fn server_info(&self) -> Value {
        json!({"name": CONFIG.server.name, "title": CONFIG.server.title, "version": self.version})
    }

    /// R6: a tool call; a protocol error as `Err((code, message))`, every other outcome as a result.
    fn tools_call(
        &self,
        params: Option<&Value>,
        stop: &AtomicBool,
    ) -> Result<Value, (i64, String)> {
        let invalid = || (-32602, CONFIG.errors.invalid_params.clone());
        let params = params.and_then(Value::as_object).ok_or_else(invalid)?;
        let name = params
            .get("name")
            .and_then(Value::as_str)
            .ok_or_else(invalid)?;
        let empty = Map::new();
        let arguments = match params.get("arguments") {
            None => &empty,
            Some(Value::Object(arguments)) => arguments,
            Some(_) => return Err(invalid()),
        };
        if !CONFIG.tools.iter().any(|t| t.name == name) {
            return Err((-32602, CONFIG.errors.unknown_tool.replace("{0}", name)));
        }
        if !self.library.switch_on() {
            return Ok(refused(&CONFIG.messages.off));
        }
        let limits = &CONFIG.limits;
        let outcome = match name {
            "list_calls" => limit(arguments, &["limit"], limits.list_default, limits.list_max)
                .map(|limit| self.list_calls(limit, stop)),
            "search_calls" => query(arguments).and_then(|query| {
                limit(
                    arguments,
                    &["query", "limit"],
                    limits.search_default,
                    limits.search_max,
                )
                .map(|limit| self.search_calls(&query, limit, stop))
            }),
            _ => read_arguments(arguments).map(|(id, part)| self.read_call(&id, part, stop)),
        };
        // R2: access can change while a long scan is reading the library.
        if stop.load(Ordering::Relaxed) || !self.library.switch_on() {
            return Ok(refused(&CONFIG.messages.off));
        }
        Ok(outcome.unwrap_or_else(|| refused(&CONFIG.messages.bad_arguments)))
    }

    /// R8.
    fn list_calls(&self, limit: u64, stop: &AtomicBool) -> Value {
        let calls = match self.library.calls(stop) {
            Ok(calls) => calls,
            Err(e) => return refused(&CONFIG.messages.unreadable.replace("{0}", &e.to_string())),
        };
        let calls: Vec<Value> = calls
            .iter()
            .take(limit as usize)
            .take_while(|_| !stop.load(Ordering::Relaxed))
            .map(|call| {
                json!({
                    "id": call.id,
                    "title": call.title,
                    "start": call.start_local,
                    "minutes": minutes(call.start_ms, call.end_ms),
                    "summary": self.library.summary(&call.id).is_some(),
                })
            })
            .collect();
        structured(json!({ "calls": calls }))
    }

    /// R9.
    fn search_calls(&self, query: &str, limit: u64, stop: &AtomicBool) -> Value {
        let calls = match self.library.calls(stop) {
            Ok(calls) => calls,
            Err(e) => return refused(&CONFIG.messages.unreadable.replace("{0}", &e.to_string())),
        };
        let words = search::words(query);
        let mut found = Vec::new();
        for header in &calls {
            if found.len() as u64 == limit || stop.load(Ordering::Relaxed) {
                break;
            }
            // A call whose file cannot be read now is left out, as the notes list leaves it (note R6).
            let Ok(Some(note)) = self.library.call(&header.id) else {
                continue;
            };
            let fields = search::fields(&note, self.library.summary(&note.id).as_deref());
            let Some(snippets) = search::found(
                &fields,
                &words,
                CONFIG.limits.snippet_chars,
                CONFIG.limits.snippets_per_call,
            ) else {
                continue;
            };
            let snippets: Vec<Value> = snippets
                .into_iter()
                .map(|(field, text)| json!({"in": field, "text": text}))
                .collect();
            found.push(json!({
                "id": note.id,
                "title": note.title,
                "start": note.start_local,
                "snippets": snippets,
            }));
        }
        structured(json!({ "calls": found }))
    }

    /// R10: the call's export, or the `part` of it that was asked for.
    fn read_call(&self, id: &str, part: usize, stop: &AtomicBool) -> Value {
        match self.library.call(id) {
            Ok(Some(note)) => {
                if stop.load(Ordering::Relaxed) {
                    return Value::Null; // The transport discards the whole reply.
                }
                let labels = MarkdownLabels {
                    transcript: &self.labels.transcript,
                    minutes: &self.labels.minutes,
                    my_notes: &self.labels.my_notes,
                    summary: &self.labels.summary,
                };
                let summary = self.library.summary(id);
                let export = markdown(&note, summary.as_deref(), &labels);
                let all = parts(&export, CONFIG.limits.read_chars);
                let count = all.len().to_string();
                let messages = &CONFIG.messages;
                match all.get(part - 1) {
                    None => refused(
                        &messages
                            .no_part
                            .replace("{0}", &part.to_string())
                            .replace("{1}", &count),
                    ),
                    Some(text) if all.len() == 1 => done(text),
                    Some(text) => {
                        let marker = if part == all.len() {
                            messages.last_part.replace("{1}", &count)
                        } else {
                            messages
                                .part
                                .replace("{1}", &count)
                                .replace("{2}", &(part + 1).to_string())
                        };
                        done(&format!(
                            "{}\n\n{}",
                            text.trim_end_matches('\n'),
                            marker.replace("{0}", &part.to_string())
                        ))
                    }
                }
            }
            Ok(None) => refused(&CONFIG.messages.not_found.replace("{0}", id)),
            Err(e) => refused(&CONFIG.messages.unreadable.replace("{0}", &e.to_string())),
        }
    }
}

/// R6: the tools in the config's order, with their schemas and limits.
fn tools_list(output_schemas: bool) -> Value {
    let limits = &CONFIG.limits;
    let tools: Vec<Value> = CONFIG
        .tools
        .iter()
        .map(|tool| {
            let schema = match tool.name.as_str() {
                "list_calls" => json!({
                    "type": "object",
                    "properties": {"limit": {"type": "integer", "minimum": 1, "maximum": limits.list_max}},
                    "additionalProperties": false,
                }),
                "search_calls" => json!({
                    "type": "object",
                    "properties": {
                        "query": {"type": "string", "minLength": 1, "maxLength": limits.query_max_chars},
                        "limit": {"type": "integer", "minimum": 1, "maximum": limits.search_max},
                    },
                    "required": ["query"],
                    "additionalProperties": false,
                }),
                _ => json!({
                    "type": "object",
                    "properties": {"id": {"type": "string"}, "part": {"type": "integer", "minimum": 1}},
                    "required": ["id"],
                    "additionalProperties": false,
                }),
            };
            let mut entry = json!({
                "name": tool.name,
                "title": tool.title,
                "description": tool.description,
                "inputSchema": schema,
                "annotations": {"readOnlyHint": true, "openWorldHint": false},
            });
            if output_schemas && let Some(schema) = output_schema(&tool.name) {
                entry["outputSchema"] = schema;
            }
            entry
        })
        .collect();
    json!({ "tools": tools })
}

/// R6, R8, R9: list and search describe their structured results. read_call returns Markdown only.
fn output_schema(name: &str) -> Option<Value> {
    let limits = &CONFIG.limits;
    let mut fields =
        json!({"id": {"type":"string"}, "title": {"type":"string"}, "start": {"type":"string"}});
    let mut required = vec!["id", "title", "start"];
    let maximum = match name {
        "list_calls" => {
            fields["minutes"] = json!({"type":"integer", "minimum": 1});
            fields["summary"] = json!({"type":"boolean"});
            required.extend(["minutes", "summary"]);
            limits.list_max
        }
        "search_calls" => {
            fields["snippets"] = json!({
                "type": "array", "maxItems": limits.snippets_per_call,
                "items": {
                    "type": "object", "additionalProperties": false,
                    "properties": {
                        "in": {"type": "string", "enum": ["title", "myNotes", "summary", "transcript"]},
                        "text": {"type": "string"}
                    },
                    "required": ["in", "text"]
                }
            });
            required.push("snippets");
            limits.search_max
        }
        _ => return None,
    };
    Some(json!({
        "type": "object", "required": ["calls"], "additionalProperties": false,
        "properties": {"calls": {
            "type": "array", "maxItems": maximum,
            "items": {
                "type": "object", "properties": fields, "required": required,
                "additionalProperties": false
            }
        }}
    }))
}

/// `limit` from 1 to `max`, `default` when absent; none when it is not, or when a key outside `keys` is there.
fn limit(arguments: &Map<String, Value>, keys: &[&str], default: u64, max: u64) -> Option<u64> {
    if arguments.keys().any(|k| !keys.contains(&k.as_str())) {
        return None;
    }
    match arguments.get("limit") {
        None => Some(default),
        Some(value) => value.as_u64().filter(|n| (1..=max).contains(n)),
    }
}

/// R9: the query, when it is text that is not blank and not longer than `limits.queryMaxChars` characters.
fn query(arguments: &Map<String, Value>) -> Option<String> {
    let query = arguments.get("query")?.as_str()?;
    (!query.trim().is_empty() && query.chars().count() <= CONFIG.limits.query_max_chars)
        .then(|| query.to_string())
}

/// R10: the call's id, and the part asked for, 1 when not given; none when they do not match the schema.
fn read_arguments(arguments: &Map<String, Value>) -> Option<(String, usize)> {
    if arguments.keys().any(|k| k != "id" && k != "part") {
        return None;
    }
    let id = arguments.get("id")?.as_str()?.to_string();
    let part = match arguments.get("part") {
        None => 1,
        Some(value) => usize::try_from(value.as_u64().filter(|&n| n >= 1)?).ok()?,
    };
    Some((id, part))
}

/// R10: `text` in parts of at most `max` characters: as many whole lines as fit, with the line breaks between them, a
/// line longer than `max` cut into pieces of `max` characters, each packed as a line. An empty text is one empty part.
/// Return slices so a request for one part never copies all of them. Include the LF
/// at the limit in the search. Without one, the first line itself needs splitting.
pub fn parts(mut text: &str, max: usize) -> Vec<&str> {
    let mut parts = Vec::new();
    while text.len() > max {
        let size = if max == 0 && !text.starts_with('\n') {
            1
        } else {
            max
        };
        let mut chars = text.chars();
        let Some(last) = chars.nth(size) else { break };
        let end = text.len() - chars.as_str().len();
        if let Some(newline) = text[..end].rfind('\n') {
            parts.push(&text[..newline]);
            text = &text[newline + 1..];
        } else {
            let edge = end - last.len_utf8();
            parts.push(&text[..edge]);
            text = &text[edge..];
        }
    }
    parts.push(text);
    parts
}

/// R3: the reply to a line that is not JSON, as one line; also to one that is not UTF-8, which the program reads.
pub fn parse_error() -> String {
    error(Value::Null, -32700, &CONFIG.errors.parse, None).to_string()
}

fn error(id: Value, code: i64, message: &str, data: Option<Value>) -> Value {
    let mut error = json!({"code": code, "message": message});
    if let Some(data) = data {
        error["data"] = data;
    }
    // MCP permits an absent request ID on malformed input, never a null one.
    let mut reply = json!({"jsonrpc": "2.0", "error": error});
    if !id.is_null() {
        reply["id"] = id;
    }
    reply
}

fn done(text: &str) -> Value {
    json!({"content": [{"type": "text", "text": text}], "isError": false})
}

fn refused(text: &str) -> Value {
    json!({"content": [{"type": "text", "text": text}], "isError": true})
}

fn structured(value: Value) -> Value {
    json!({"content": [{"type": "text", "text": value.to_string()}], "structuredContent": value, "isError": false})
}
