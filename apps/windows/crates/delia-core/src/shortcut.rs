// Spec: docs/specs/shortcuts.md
//! A global combination as `settings.json` and `shared/config/shortcuts.json` write it (shortcuts R1): two or more
//! of Ctrl, Alt and Shift, in that order, joined by `+` to one key, A to Z, 0 to 9 or F1 to F11: `Ctrl+Alt+Shift+R`.

/// A global combination; only `parse` makes one, so every one is valid.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Shortcut {
    pub ctrl: bool,
    pub alt: bool,
    pub shift: bool,
    key: String,
}

impl Shortcut {
    /// The combination `text` writes, or `None` when it is not one (R1): only the exact form `text()` gives parses.
    pub fn parse(text: &str) -> Option<Shortcut> {
        let mut parts: Vec<&str> = text.split('+').collect();
        let key = parts.pop()?;
        let shortcut = Shortcut {
            ctrl: parts.contains(&"Ctrl"),
            alt: parts.contains(&"Alt"),
            shift: parts.contains(&"Shift"),
            key: key.to_string(),
        };
        // Comparing with the written form refuses another order, a repeated or unknown modifier, and spaces.
        let modifiers = [shortcut.ctrl, shortcut.alt, shortcut.shift];
        (modifiers.iter().filter(|&&held| held).count() >= 2
            && virtual_key(key).is_some()
            && shortcut.text() == text)
            .then_some(shortcut)
    }

    /// The combination as it is written and shown: `Ctrl+Alt+Shift+R`.
    pub fn text(&self) -> String {
        let modifiers = [
            (self.ctrl, "Ctrl+"),
            (self.alt, "Alt+"),
            (self.shift, "Shift+"),
        ];
        let mut text: String = modifiers
            .iter()
            .filter(|(held, _)| *held)
            .map(|(_, name)| *name)
            .collect();
        text.push_str(&self.key);
        text
    }

    /// The key's Windows virtual-key code, as `RegisterHotKey` takes it: a letter or digit is its ASCII code, F1 is
    /// 0x70.
    pub fn virtual_key(&self) -> u32 {
        virtual_key(&self.key).expect("parse admits only keys with a code")
    }
}

/// The virtual-key code of a key name: `A` to `Z` and `0` to `9` are their ASCII codes, `F1` to `F11` 0x70 to 0x7A.
/// F12 has none: Windows keeps it for debuggers.
fn virtual_key(key: &str) -> Option<u32> {
    match key.as_bytes() {
        [c @ (b'A'..=b'Z' | b'0'..=b'9')] => Some(u32::from(*c)),
        _ => (1..=11).find(|n| format!("F{n}") == key).map(|n| 0x6F + n),
    }
}

#[cfg(test)]
mod tests {
    use super::Shortcut;

    fn fixture() -> serde_json::Value {
        serde_json::from_str(include_str!(
            "../../../../../shared/fixtures/shortcuts/combinations.json"
        ))
        .unwrap()
    }

    // spec: shortcuts R1
    #[test]
    fn only_two_or_more_modifiers_and_one_key_in_their_order_are_a_combination() {
        let fixture = fixture();
        let cases = fixture["texts"].as_array().unwrap();
        assert!(!cases.is_empty());
        for case in cases {
            let text = case["text"].as_str().unwrap();
            let parsed = Shortcut::parse(text);
            assert_eq!(
                parsed.is_some(),
                case["valid"].as_bool().unwrap(),
                "{text:?}"
            );
            if let Some(shortcut) = parsed {
                assert_eq!(
                    shortcut.text(),
                    text,
                    "a combination is written as it was read"
                );
            }
        }
    }

    // spec: shortcuts R1 R5. What the Settings recorder makes of a key press is a combination here too.
    #[test]
    fn every_combination_the_recorder_makes_parses() {
        let fixture = fixture();
        let made: Vec<&str> = fixture["presses"]
            .as_array()
            .unwrap()
            .iter()
            .map(|case| case["recorded"].as_str().unwrap())
            .filter(|recorded| !matches!(*recorded, "wait" | "invalid" | "cancel" | "pass"))
            .collect();
        assert!(!made.is_empty());
        for text in made {
            assert!(Shortcut::parse(text).is_some(), "{text}");
        }
    }

    // spec: shortcuts R1
    #[test]
    fn keys_are_windows_virtual_keys() {
        let key = |text: &str| Shortcut::parse(text).unwrap().virtual_key();
        assert_eq!(key("Ctrl+Alt+Shift+R"), 0x52);
        assert_eq!(key("Ctrl+Alt+A"), 0x41);
        assert_eq!(key("Ctrl+Alt+Z"), 0x5A);
        assert_eq!(key("Ctrl+Alt+0"), 0x30);
        assert_eq!(key("Ctrl+Alt+9"), 0x39);
        assert_eq!(key("Ctrl+Alt+F1"), 0x70);
        assert_eq!(key("Ctrl+Alt+F11"), 0x7A);
        let shortcut = Shortcut::parse("Alt+Shift+F11").unwrap();
        assert!(!shortcut.ctrl && shortcut.alt && shortcut.shift);
    }
}
