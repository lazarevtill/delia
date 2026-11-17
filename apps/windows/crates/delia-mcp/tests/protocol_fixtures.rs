// Spec: docs/specs/mcp.md
// Replays shared/fixtures/mcp/protocol.json: each case's lines through a new server over a data folder made from the
// fixture's notes and summaries.

use delia_mcp::{Labels, Library, Server};
use delia_store::notes::NoteStore;
use delia_store::summary_file::{Summary, SummaryFile};
use serde_json::Value;
use std::fs;
use std::path::{Path, PathBuf};

fn shared() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../../shared/fixtures")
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
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../../shared/fixtures/mcp/protocol.json"
    ))
    .unwrap();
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
    let before: Vec<u8> = fs::read(&broken[0]).unwrap();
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
            let reply: Value = reply.map_or(Value::Null, |r| serde_json::from_str(&r).unwrap());
            assert!(
                matches(&reply, expected),
                "{name} #{i}:\n got {reply}\nwant {expected}"
            );
        }
    }
    for path in &broken {
        assert_eq!(
            fs::read(path).unwrap(),
            before,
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
    assert!(
        reply.contains("turned off"),
        "no settings file reads as off: {reply}"
    );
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
    assert!(reply.contains("turned off"), "{reply}");
}
