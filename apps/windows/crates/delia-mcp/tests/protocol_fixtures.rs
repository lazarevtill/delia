// Spec: docs/specs/mcp.md
// Replays shared/fixtures/mcp/protocol.json and mcp-cache/protocol.json: each case's lines through a new server over
// a data folder made from the fixture's notes and summaries.

use delia_mcp::{Labels, Library, Server};
use delia_store::notes::NoteStore;
use delia_store::summary_file::{Summary, SummaryFile};
use serde_json::Value;
use std::fs;
use std::path::{Path, PathBuf};

fn shared() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../shared/fixtures")
}

/// R2: a disabled server returns only the configured refusal, never a call or a successful empty list.
fn assert_access_off(reply: &str) {
    let config: Value =
        serde_json::from_str(include_str!("../../../../../shared/config/mcp.json")).unwrap();
    let response: Value = serde_json::from_str(reply).unwrap();
    let result = &response["result"];
    assert_eq!(result["isError"], true);
    assert_eq!(
        result["content"],
        serde_json::json!([{ "type": "text", "text": config["messages"]["off"] }])
    );
}

/// A data folder holding the fixture's notes, summaries and broken summary files, removed on drop.
struct Data(PathBuf);

impl Drop for Data {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn data(fixture: &Value) -> Data {
    let root = std::env::temp_dir().join(format!("delia-mcp-{}", std::process::id()));
    let _ = fs::remove_dir_all(&root);
    for note in fixture["notes"].as_array().unwrap() {
        let bytes = fs::read(shared().join(note.as_str().unwrap())).unwrap();
        let id = serde_json::from_slice::<Value>(&bytes).unwrap()["id"]
            .as_str()
            .unwrap()
            .to_string();
        let folder = root.join("notes").join(&id);
        fs::create_dir_all(&folder).unwrap();
        fs::write(folder.join("note.json"), bytes).unwrap();
    }
    let store = NoteStore::at(root.join("notes")).unwrap();
    for (id, text) in fixture["summaries"].as_object().unwrap() {
        let file = SummaryFile {
            summary: Some(Summary {
                text: text.as_str().unwrap().to_string(),
                template: "general".into(),
                preset: "custom".into(),
                model: "local".into(),
                created_ms: 1,
            }),
            ..SummaryFile::default()
        };
        store.save_summary(id, &file).unwrap();
    }
    for id in fixture["broken"].as_array().unwrap() {
        fs::write(
            root.join("notes")
                .join(id.as_str().unwrap())
                .join("summary.json"),
            "not json",
        )
        .unwrap();
    }
    Data(root)
}

/// A reply as the fixture writes it: a `result` with `structuredContent` and no `content` expects one text item
/// holding that value as JSON.
fn matches(reply: &Value, expected: &Value) -> bool {
    let result = &expected["result"];
    if result.get("structuredContent").is_none() || result.get("content").is_some() {
        return reply == expected;
    }
    let mut reply = reply.clone();
    let Some(content) = reply["result"]
        .as_object_mut()
        .and_then(|r| r.remove("content"))
    else {
        return false;
    };
    let [item] = content.as_array().map(Vec::as_slice).unwrap_or_default() else {
        return false;
    };
    let text: Option<Value> = item["text"]
        .as_str()
        .and_then(|t| serde_json::from_str(t).ok());
    item["type"] == "text"
        && text.as_ref() == Some(&result["structuredContent"])
        && &reply == expected
}

// spec: mcp R1
// spec: mcp R4 R5 R6 R8 R9
#[test]
fn output_schemas_follow_the_negotiated_version_and_describe_short_calls() {
    let data: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/mcp/versions.json"
    ))
    .unwrap();
    let mut server = Server::new(
        Library::none(),
        "1",
        Labels {
            transcript: String::new(),
            minutes: String::new(),
            my_notes: String::new(),
            summary: String::new(),
        },
    );
    let mut request = |method: &str, params: Value| {
        let line =
            serde_json::json!({"jsonrpc": "2.0", "id": 1, "method": method, "params": params});
        let reply = server.handle(&line.to_string()).unwrap();
        serde_json::from_str::<Value>(&reply).unwrap()["result"].take()
    };
    for row in data["handshakes"].as_array().unwrap() {
        let reply = request(
            "initialize",
            serde_json::json!({"protocolVersion": row["request"]}),
        );
        assert_eq!(reply["protocolVersion"], row["reply"]);
        for modern in [false, true, false] {
            let params = if modern {
                serde_json::json!({"_meta": {"io.modelcontextprotocol/protocolVersion": "2026-07-28",
                                               "io.modelcontextprotocol/clientCapabilities": {}}})
            } else {
                serde_json::json!({})
            };
            let result = request("tools/list", params);
            let tools = result["tools"].as_array().unwrap();
            assert_eq!(tools.len(), 3);
            let names: Vec<_> = tools
                .iter()
                .filter(|t| t.get("outputSchema").is_some())
                .map(|t| &t["name"])
                .collect();
            if modern || row["schemas"] == true {
                assert_eq!(serde_json::json!(names), data["schemaTools"]);
            } else {
                assert!(names.is_empty());
            }
        }
    }
    for row in data["minutes"].as_array().unwrap() {
        let minutes =
            delia_core::markdown::minutes(row["start"].as_i64().unwrap(), row["end"].as_i64());
        assert_eq!(minutes, row["expected"].as_i64().unwrap() as i128);
    }
}

// spec: mcp R2
// spec: mcp R3
// spec: mcp R4
// spec: mcp R5
// spec: mcp R6
// spec: mcp R7
// spec: mcp R8
// spec: mcp R9
// spec: mcp R10
#[test]
fn protocol_fixtures_match() {
    // One after the other, as both make the same data folder. `mcp/protocol.json` is the shared rule both apps serve;
    // the caching hints of R4's modern server/discover and tools/list are pinned by `mcp-cache/protocol.json`.
    replay(
        include_str!("../../../../../shared/fixtures/mcp/protocol.json"),
        false,
    );
    replay(
        include_str!("../../../../../shared/fixtures/mcp-cache/protocol.json"),
        true,
    );
}

/// Each case of `fixture`; without `hints`, the `ttlMs` and `cacheScope` of a modern server/discover or tools/list
/// result are left out of the comparison, and every other reply is compared whole.
fn replay(fixture: &str, hints: bool) {
    let fixture: Value = serde_json::from_str(fixture).unwrap();
    let data = data(&fixture);
    let broken: Vec<PathBuf> = fixture["broken"]
        .as_array()
        .unwrap()
        .iter()
        .map(|id| {
            data.0
                .join("notes")
                .join(id.as_str().unwrap())
                .join("summary.json")
        })
        .collect();
    let labels = |key: &str| fixture["labels"][key].as_str().unwrap().to_string();
    for case in fixture["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let switch = case["switch"].as_bool().unwrap();
        fs::write(
            data.0.join("settings.json"),
            format!("{{\"version\": 1, \"mcpServer\": {switch}}}"),
        )
        .unwrap();
        let mut server = Server::new(
            Library::new(data.0.clone()),
            fixture["serverVersion"].as_str().unwrap(),
            Labels {
                transcript: labels("transcript"),
                minutes: labels("minutes"),
                my_notes: labels("myNotes"),
                summary: labels("summary"),
            },
        );
        let messages = case["messages"].as_array().unwrap();
        let replies = case["replies"].as_array().unwrap();
        assert_eq!(messages.len(), replies.len(), "{name}");
        for (i, (message, expected)) in messages.iter().zip(replies).enumerate() {
            let line = match message {
                Value::String(line) => line.clone(),
                other => other.to_string(),
            };
            let reply = server.handle(&line);
            assert!(
                !reply.as_deref().unwrap_or_default().contains('\n'),
                "{name} #{i}: a reply is one line"
            );
            let mut reply: Value = reply.map_or(Value::Null, |r| serde_json::from_str(&r).unwrap());
            let cacheable = matches!(
                message["method"].as_str(),
                Some("server/discover" | "tools/list")
            ) && message["params"]["_meta"]
                .get("io.modelcontextprotocol/protocolVersion")
                .is_some();
            if !hints
                && cacheable
                && let Some(result) = reply.get_mut("result").and_then(Value::as_object_mut)
            {
                result.remove("ttlMs");
                result.remove("cacheScope");
            }
            assert!(
                matches(&reply, expected),
                "{name} #{i}:\n got {reply}\nwant {expected}"
            );
        }
    }
    for path in &broken {
        assert_eq!(
            fs::read(path).unwrap(),
            b"not json",
            "a broken summary file is left as it is"
        );
        assert!(!path.with_extension("json.bad").exists());
    }
}

// spec: mcp R2
#[test]
fn a_data_folder_that_is_not_there_holds_no_calls_and_is_not_made() {
    let root = std::env::temp_dir().join(format!("delia-mcp-none-{}", std::process::id()));
    let _ = fs::remove_dir_all(&root);
    let words = || "x".to_string();
    let mut server = Server::new(
        Library::new(root.clone()),
        "1",
        Labels {
            transcript: words(),
            minutes: words(),
            my_notes: words(),
            summary: words(),
        },
    );
    let meta = r#""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#;
    let reply = server
        .handle(&format!(
            r#"{{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{{"name":"list_calls",{meta}}}}}"#
        ))
        .unwrap();
    assert_access_off(&reply);
    assert!(!root.exists(), "nothing is created");
}

// spec: mcp R2
#[test]
fn without_a_data_folder_the_switch_is_off_whatever_the_working_folder_holds() {
    let words = || "x".to_string();
    let mut server = Server::new(
        Library::none(),
        "1",
        Labels {
            transcript: words(),
            minutes: words(),
            my_notes: words(),
            summary: words(),
        },
    );
    let meta = r#""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#;
    let reply = server
        .handle(&format!(
            r#"{{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{{"name":"read_call","arguments":{{"id":"1"}},{meta}}}}}"#
        ))
        .unwrap();
    assert_access_off(&reply);
}

// spec: mcp R10
#[test]
fn parts_fixtures_match() {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/mcp/parts.json"
    ))
    .unwrap();
    for case in fixture["cases"].as_array().unwrap() {
        let name = case["name"].as_str().unwrap();
        let parts = delia_mcp::parts(
            case["text"].as_str().unwrap(),
            case["maxChars"].as_u64().unwrap() as usize,
        );
        let expected: Vec<&str> = case["parts"]
            .as_array()
            .unwrap()
            .iter()
            .map(|p| p.as_str().unwrap())
            .collect();
        assert_eq!(parts, expected, "{name}");
    }
}

// spec: mcp R10
#[test]
fn a_long_call_is_read_in_parts_that_say_which_to_read_next() {
    let root = std::env::temp_dir().join(format!("delia-mcp-long-{}", std::process::id()));
    let _ = fs::remove_dir_all(&root);
    let mut note: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/note/valid/ready-call.json"
    ))
    .unwrap();
    let line = |i: u64| {
        serde_json::json!({"id": format!("l{i}"), "speaker": "me", "startMs": i * 10_000, "endMs": i * 10_000 + 9_000,
            "text": "we agreed to ship the beta on friday and send the build to qa before the review"})
    };
    note["lines"] = Value::Array((0..1500).map(line).collect());
    note["endMs"] = Value::from(note["startMs"].as_i64().unwrap() + 15_000_000);
    let folder = root.join("notes").join("1762070400000");
    fs::create_dir_all(&folder).unwrap();
    fs::write(folder.join("note.json"), note.to_string()).unwrap();
    fs::write(
        root.join("settings.json"),
        r#"{"version": 1, "mcpServer": true}"#,
    )
    .unwrap();
    let words = |w: &str| w.to_string();
    let mut server = Server::new(
        Library::new(root.clone()),
        "1",
        Labels {
            transcript: words("Transcript"),
            minutes: words("min"),
            my_notes: words("My notes"),
            summary: words("Summary"),
        },
    );
    let meta = r#""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#;
    let mut read = |arguments: &str| -> (String, bool) {
        let reply = server
            .handle(&format!(
                r#"{{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{{"name":"read_call","arguments":{arguments},{meta}}}}}"#
            ))
            .unwrap();
        let reply: Value = serde_json::from_str(&reply).unwrap();
        let result = &reply["result"];
        (
            result["content"][0]["text"].as_str().unwrap().to_string(),
            result["isError"].as_bool().unwrap(),
        )
    };
    let (first, refused) = read(r#"{"id":"1762070400000"}"#);
    assert!(!refused);
    let marker = first.rsplit("\n\n").next().unwrap().to_string();
    let count: usize = marker
        .split(' ')
        .nth(3)
        .unwrap()
        .trim_end_matches('.')
        .parse()
        .unwrap();
    assert!(count > 1, "{marker}");
    assert_eq!(
        marker,
        format!("Part 1 of {count}. Read part 2 for the rest of this call.")
    );
    let mut body = vec![
        first
            .trim_end_matches(&marker)
            .trim_end_matches("\n\n")
            .to_string(),
    ];
    for part in 2..=count {
        let (text, refused) = read(&format!(r#"{{"id":"1762070400000","part":{part}}}"#));
        assert!(!refused);
        let marker = text.rsplit("\n\n").next().unwrap().to_string();
        let want = if part == count {
            format!("Part {part} of {count}, the last.")
        } else {
            format!(
                "Part {part} of {count}. Read part {} for the rest of this call.",
                part + 1
            )
        };
        assert_eq!(marker, want);
        let kept = text
            .strip_suffix(&marker)
            .unwrap()
            .strip_suffix("\n\n")
            .unwrap();
        assert!(
            kept.chars().count() <= 40_000,
            "part {part}: {} characters",
            kept.chars().count()
        );
        body.push(kept.to_string());
    }
    assert!(
        body.join("\n").trim_end().ends_with("before the review"),
        "the parts hold the whole call, in order"
    );
    let (past, refused) = read(&format!(r#"{{"id":"1762070400000","part":{}}}"#, count + 1));
    assert!(refused);
    assert_eq!(
        past,
        format!("This call has no part {}; it has {count}.", count + 1)
    );
    let _ = fs::remove_dir_all(&root);
}
