//! The saved setup state, `setup-state.json` in the data folder (docs/specs/setup.md, R7).
//! `{"version": 1, "steps": {"<id>": "done" | "skipped"}}`: only done and skipped steps are saved.

use crate::DataDir;
use crate::json_file::{read_or_set_aside, write_json};
use delia_core::setup::StepState;
use serde_json::{Map, Value, json};
use std::collections::BTreeMap;
use std::io;

const FILE: &str = "setup-state.json";
const VERSION: i32 = 1;

/// A missing file is an empty map. A file that is not valid is moved to `setup-state.json.bad` (replacing an earlier
/// one), and setup starts fresh. A file another program still holds after the wait is an error: it may hold done and
/// skipped steps, so it is left as it is (R7).
pub fn load_setup_state(dir: &DataDir) -> io::Result<BTreeMap<String, StepState>> {
    read_or_set_aside(&dir.root().join(FILE), parse).map(Option::unwrap_or_default)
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
    write_json(
        &dir.root().join(FILE),
        &json!({ "version": VERSION, "steps": steps }),
    )
}

fn parse(bytes: &[u8]) -> Option<BTreeMap<String, StepState>> {
    let file: Value = serde_json::from_slice(bytes).ok()?;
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
        let loaded = load_setup_state(&dir).unwrap();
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
        assert!(load_setup_state(&dir).unwrap().is_empty());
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
        assert!(load_setup_state(&dir).unwrap().is_empty());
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
            assert!(load_setup_state(&dir).unwrap().is_empty(), "{text}");
            assert!(dir.root().join("setup-state.json.bad").exists(), "{text}");
        }
    }

    // spec: setup R7
    #[test]
    #[cfg(windows)]
    fn a_state_another_program_holds_for_a_moment_is_still_read() {
        use std::os::windows::fs::OpenOptionsExt;
        let tmp = TempDir::new("state-held");
        let dir = data_dir(&tmp);
        save_setup_state(&dir, &[("a".to_string(), StepState::Skipped)]).unwrap();
        // A backup tool opens the file without sharing it, and lets go a moment later.
        let held = std::fs::OpenOptions::new()
            .read(true)
            .share_mode(0)
            .open(dir.root().join("setup-state.json"))
            .unwrap();
        let release = std::thread::spawn(move || {
            std::thread::sleep(std::time::Duration::from_millis(120));
            drop(held);
        });
        let loaded = load_setup_state(&dir).unwrap();
        release.join().unwrap();
        assert_eq!(
            loaded.get("a"),
            Some(&StepState::Skipped),
            "the skipped step survives"
        );
    }

    // spec: setup R7
    #[test]
    #[cfg(windows)]
    fn a_state_held_past_the_wait_is_an_error_and_left_as_it_is() {
        use std::os::windows::fs::OpenOptionsExt;
        let tmp = TempDir::new("state-held-long");
        let dir = data_dir(&tmp);
        save_setup_state(&dir, &[("a".to_string(), StepState::Skipped)]).unwrap();
        let file = dir.root().join("setup-state.json");
        let before = std::fs::read(&file).unwrap();
        let held = std::fs::OpenOptions::new()
            .read(true)
            .share_mode(0)
            .open(&file)
            .unwrap();
        assert!(
            load_setup_state(&dir).is_err(),
            "unreadable is not the same as no state"
        );
        drop(held);
        assert_eq!(std::fs::read(&file).unwrap(), before);
        assert!(!dir.root().join("setup-state.json.bad").exists());
    }

    // spec: setup R7
    #[test]
    fn unreadable_state_is_moved_aside() {
        let tmp = TempDir::new("state-binary");
        let dir = data_dir(&tmp);
        std::fs::write(dir.root().join("setup-state.json"), [0xff, 0xfe, 0x00]).unwrap();
        assert!(load_setup_state(&dir).unwrap().is_empty());
        assert!(dir.root().join("setup-state.json.bad").exists());
    }
}
