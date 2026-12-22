// Spec: docs/specs/setup.md
//! The OS language while Settings follows the system (docs/specs/setup.md R24).

#[cfg(windows)]
pub(crate) fn language() -> &'static str {
    use windows_sys::Win32::Globalization::GetUserDefaultUILanguage;
    // SAFETY: the call takes no arguments and cannot fail. The low 10 bits are the primary language.
    match unsafe { GetUserDefaultUILanguage() } & 0x3ff {
        0x19 => "ru",
        0x0a => "es",
        _ => "en",
    }
}

#[cfg(target_os = "linux")]
pub(crate) fn language() -> &'static str {
    // Read once; no background task and no process-wide setlocale or environment mutation.
    static SYSTEM: std::sync::LazyLock<&'static str> =
        std::sync::LazyLock::new(|| from_environment(|key| std::env::var(key).ok()));
    *SYSTEM
}

#[cfg(target_os = "linux")]
fn from_environment(mut read: impl FnMut(&str) -> Option<String>) -> &'static str {
    let locale = ["LC_ALL", "LC_MESSAGES", "LANG"]
        .into_iter()
        .find_map(|key| read(key).filter(|value| !value.is_empty()))
        .unwrap_or_default();
    match locale
        .split(['_', '-', '.', '@'])
        .next()
        .unwrap_or("")
        .to_ascii_lowercase()
        .as_str()
    {
        "ru" => "ru",
        "es" => "es",
        _ => "en",
    }
}

#[cfg(all(test, target_os = "linux"))]
mod tests {
    use super::from_environment;

    // spec: setup R24
    #[test]
    fn linux_language_obeys_locale_precedence_and_keeps_c_as_english() {
        let pick = |all: Option<&str>, messages: Option<&str>, lang: Option<&str>| {
            from_environment(|key| {
                match key {
                    "LC_ALL" => all,
                    "LC_MESSAGES" => messages,
                    "LANG" => lang,
                    _ => None,
                }
                .map(str::to_owned)
            })
        };
        assert_eq!(
            pick(Some("es_ES.UTF-8"), Some("ru_RU"), Some("en_US")),
            "es"
        );
        assert_eq!(pick(Some(""), Some("ru_RU.UTF-8"), Some("es_ES")), "ru");
        assert_eq!(pick(None, None, Some("ES-mx")), "es");
        assert_eq!(pick(None, Some("ru_RU@variant"), None), "ru");
        for locale in ["C", "C.UTF-8", "POSIX", "fr_FR", "rubbish", "esperanto"] {
            assert_eq!(pick(Some(locale), Some("ru_RU"), Some("es_ES")), "en");
        }
        assert_eq!(pick(None, None, None), "en");
    }
}
