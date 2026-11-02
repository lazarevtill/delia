//! The saved setup state, `setup-state.json` in the data folder (docs/specs/setup.md, R7).
//! `{"version": 1, "steps": {"<id>": "done" | "skipped"}}`: only done and skipped steps are saved.

use crate::{DataDir, write_atomic};
use delia_core::setup::StepState;
use serde_json::{Map, Value, json};
use std::collections::BTreeMap;
use std::io;
use std::path::Path;

const FILE: &str = "setup-state.json";
const VERSION: i32 = 1;

/// A missing file is an empty map. A file that cannot be read or is not valid is moved to `setup-state.json.bad`
/// (replacing an earlier one), and setup starts fresh.
pub fn load_setup_state(dir: &DataDir) -> BTreeMap<String, StepState> {
    let path = dir.root().join(FILE);
    match std::fs::read_to_string(&path) {
        Ok(text) => parse(&text).unwrap_or_else(|| set_aside(&path)),
        Err(e) if e.kind() == io::ErrorKind::NotFound => BTreeMap::new(),
        Err(_) => set_aside(&path),
    }
}

/// Saves the done and skipped steps; every other state is left out.
pub fn save_setup_state(dir: &DataDir, states: &[(String, StepState)]) -> io::Result<()> {
    let steps: Map<String, Value> = states
        .iter()
        .filter_map(|(id, state)| match state {
            StepState::Done => Some((id.clone(), json!("done"))),
            StepState::Skipped => Some((id.clone(), json!("skipped"))),
            _ => None,
        })
        .collect();
    let mut text = serde_json::to_string_pretty(&json!({ "version": VERSION, "steps": steps }))?;
    text.push('\n');
    write_atomic(&dir.root().join(FILE), text.as_bytes())
}

fn parse(text: &str) -> Option<BTreeMap<String, StepState>> {
    let file: Value = serde_json::from_str(text).ok()?;
    if file["version"] != VERSION {
        return None;
    }
    file["steps"]
        .as_object()?
        .iter()
        .map(|(id, state)| match state.as_str()? {
            "done" => Some((id.clone(), StepState::Done)),
            "skipped" => Some((id.clone(), StepState::Skipped)),
            _ => None,
        })
        .collect()
}

/// Renames the state file to `<name>.bad`. If even that fails, the next save overwrites the file anyway.
fn set_aside(path: &Path) -> BTreeMap<String, StepState> {
    let mut bad = path.as_os_str().to_os_string();
    bad.push(".bad");
    let _ = std::fs::rename(path, bad);
    BTreeMap::new()
}

#[cfg(test)]
mod tests {
    use super::{load_setup_state, save_setup_state};
    use crate::{DataDir, tests::TempDir};
    use delia_core::setup::StepState;

    fn data_dir(tmp: &TempDir) -> DataDir {
        DataDir::at(tmp.path().join("data")).unwrap()
    }

    #[test]
    fn saves_only_done_and_skipped_and_reloads_them() {
        let tmp = TempDir::new("state-roundtrip");
        let dir = data_dir(&tmp);
        let states = vec![
            ("a".to_string(), StepState::Done),
            ("b".to_string(), StepState::Skipped),
            ("c".to_string(), StepState::Pending),
            ("d".to_string(), StepState::Running),
            ("e".to_string(), StepState::WaitingForUser),
            ("f".to_string(), StepState::Failed("boom".to_string())),
        ];
        save_setup_state(&dir, &states).unwrap();
        let loaded = load_setup_state(&dir);
        assert_eq!(loaded.len(), 2);
        assert_eq!(loaded["a"], StepState::Done);
        assert_eq!(loaded["b"], StepState::Skipped);
        let text = std::fs::read_to_string(dir.root().join("setup-state.json")).unwrap();
        assert!(!text.contains('\r'), "LF only");
        assert!(text.ends_with("}\n"));
        assert!(!dir.root().join("setup-state.json.bad").exists());
    }

    #[test]
    fn missing_file_is_an_empty_map() {
        let tmp = TempDir::new("state-missing");
        let dir = data_dir(&tmp);
        assert!(load_setup_state(&dir).is_empty());
        assert!(!dir.root().join("setup-state.json.bad").exists());
    }

    // spec: setup R7
    #[test]
    fn corrupt_state_is_moved_aside_and_setup_starts_fresh() {
        let tmp = TempDir::new("state-corrupt");
        let dir = data_dir(&tmp);
        let file = dir.root().join("setup-state.json");
        let bad = dir.root().join("setup-state.json.bad");
        std::fs::write(&bad, "an earlier bad file").unwrap();
        std::fs::write(&file, "{").unwrap();
        assert!(load_setup_state(&dir).is_empty());
        assert!(!file.exists());
        assert_eq!(
            std::fs::read_to_string(&bad).unwrap(),
            "{",
            "replaces the earlier .bad"
        );
    }

    #[test]
    fn valid_json_of_the_wrong_shape_is_moved_aside() {
        for (i, text) in [
            r#"{"version": 2, "steps": {"a": "done"}}"#,
            r#"{"steps": {"a": "done"}}"#,
            r#"{"version": 1}"#,
            r#"{"version": 1, "steps": {"a": "pending"}}"#,
            r#"{"version": 1, "steps": {"a": 1}}"#,
            r#"[]"#,
        ]
        .iter()
        .enumerate()
        {
            let tmp = TempDir::new(&format!("state-shape-{i}"));
            let dir = data_dir(&tmp);
            std::fs::write(dir.root().join("setup-state.json"), text).unwrap();
            assert!(load_setup_state(&dir).is_empty(), "{text}");
            assert!(dir.root().join("setup-state.json.bad").exists(), "{text}");
        }
    }

    // spec: setup R7
    #[test]
    fn unreadable_state_is_moved_aside() {
        let tmp = TempDir::new("state-binary");
        let dir = data_dir(&tmp);
        std::fs::write(dir.root().join("setup-state.json"), [0xff, 0xfe, 0x00]).unwrap();
        assert!(load_setup_state(&dir).is_empty());
        assert!(dir.root().join("setup-state.json.bad").exists());
    }
}
