# Strings

Add or change a translated string without changing the wrong screen or platform. Start in `shared/strings/catalog.json`.

Search the catalog before adding a key. A shared key can change both apps; use the generated accessors rather than runtime-built keys. Update English, Russian, and Spanish, regenerate the accessors, then check the actual UI context and permission descriptions if affected.

## The catalog

```json
{
  "languages": ["en", "ru", "es"],
  "strings": {
    "notes.stage.microphone": { "en": "Transcribing your microphone: {0} of {1}", "ru": "Расшифровка микрофона: {0} из {1}", "es": "Transcribiendo tu micrófono: {0} de {1}" }
  }
}
```

- `languages` is `["en", "ru", "es"]`. Every key has a non-empty text in each.
- An entry may include `platforms`, a nonempty unique list drawn from `windows` and `mac`. Omitting it means both platforms. All three texts are required even for an entry scoped to one platform.
- The file is UTF-8 with LF line endings. Cyrillic and accented letters are written as they are, not as `\u` escapes.
- A key is lowercase words joined by dots, with hyphens inside a word: `setup.step.os-version`. Each dotted segment starts with a letter; a hyphen may also be followed by a digit.
- A placeholder is `{0}`, `{1}` and so on. They are numbered from 0 with none skipped, every language uses the same ones, and the order may differ between languages. A placeholder used twice is one argument. Any other brace is an error, and so is a control character such as a newline.

## The accessors

An app key becomes one function. Dots and hyphens are word breaks: `tray.open` is `trayOpen` in TypeScript and Swift and `tray_open` in Rust. The function takes one string for each placeholder, in order, and returns the text in the current language. A key with no placeholder is a function with no arguments.

| App | Generated file | Call |
|---|---|---|
| Windows and Linux front end | `apps/windows/ui/src/lib/catalog.ts` | `S.notesStageMicrophone(done, total)` |
| Windows shell and `delia-mcp.exe` | `apps/windows/crates/delia-strings/src/lib.rs`, the shell's `strings` | `s::notes_stage_microphone(done, total)` |
| Mac | `apps/mac/App/Generated/Strings.swift` | `S.notesStageMicrophone(done, total)` |

- In the desktop interface import `S` and `each` from `lib/strings.ts`. It re-exports the generated TypeScript module as `S`. Each accessor has a named export so Vite can omit translations unused by the interface. Swift declares `enum S` with static functions and Rust declares `pub mod s`.
- Generation filters entries by platform: TypeScript and Rust include `windows`, and Swift includes `mac`. Unscoped entries keep their previous output byte for byte; adding a Mac-only entry leaves both Windows generated files byte-identical.
- When filtering leaves a platform with no entries, its generated file still contains the full helper prelude. On Mac, the Python regressions parse the Swift output from both Mac-only and Windows-only catalogs with `swiftc -parse`.
- Each accessor holds the three texts. A placeholder is replaced in one pass, so an argument that contains `{1}` is shown as it is.
- `lang`, `pick`, `fill` and `each` are the helpers inside the generated code, and the Rust file adds `choose`; no key may produce one of those names.
- The Rust file calls the hand-written `apps/windows/crates/delia-strings/src/locale.rs` adapter. That adapter uses `windows-sys` with `Win32_Globalization` only on Windows, and locale environment variables on Linux. The generated accessor module carries `#[rustfmt::skip]`, because the generator owns its layout.

`apps/mac/scripts/privacy-strings.py` maps `capture.mic-usage`, `capture.system-usage` and `calendar.usage-mac` to NSMicrophoneUsageDescription, NSAudioCaptureUsageDescription and NSCalendarsFullAccessUsageDescription. It writes `InfoPlist.strings` in `apps/mac/App/Generated/en.lproj`, `ru.lproj` and `es.lproj`, one for each language of the catalog, and writes the English values into project.yml as the fallback. These descriptions are catalog data, not duplicated handwritten English.

The Windows installer uses the `installer.*` keys. These have `platforms` set to `["windows"]` and generate only `LangString` symbols in the English, Russian and Spanish files under `apps/windows/shell/installer-text/`. The `NSIS_ARGS` table in `tools/delialib/strings.py` maps the numbered arguments to Tauri’s product, version and error values. Keep dollar signs, backslashes and straight double quotes out of these translations. Regenerate all three files together. Tauri 2.13 also reads the old spelling `choowHowToInstall` during reinstall. The generator supplies the same text for that alias to prevent NSIS warning 6040.

## The language

Accessors choose a language at each call: Russian when it starts with `ru`, Spanish when it starts with `es`, otherwise English.

- TypeScript takes the shell's language, which the shell sets as `globalThis.deliaLanguage` when it creates the window, and the page sets again when Settings' Language changes ([Guided setup](../specs/setup.md) R24); without it, as in the tests, it uses `navigator.language`. `each(() => …)` calls its accessors once in each language of the catalog and gives the three results, as Rust's does, for the names Delia gives speakers ([Summary and follow-ups](../specs/summary.md) R23).
- Swift reads `Locale.preferredLanguages.first`.
- Rust takes the language `s::choose` set, the one chosen in Windows' Settings (R24), on any thread; with none, or one not in `s::LANGUAGES`, it calls `GetUserDefaultUILanguage` and takes Russian when the primary language id is `0x19` and Spanish when it is `0x0a`. `s::each(|| …)` calls its accessors once in each language of the catalog, English, Russian and Spanish, and gives the three results, for a rule that must know a text in every language, such as Delia's own note titles.
- On Linux, the same Rust crate follows the first nonempty LC_ALL, LC_MESSAGES or LANG when no language is chosen. It reads the system value once, recognizes Russian and Spanish locale prefixes as whole language codes, and falls back to English for C, POSIX or an unsupported locale. The Linux desktop uses the Rust/Svelte accessor set. Entries may include a `linux` object with all three translations and exactly the base placeholders; the generator selects it with Rust target configuration or the shell-provided `globalThis.deliaPlatform`. This keeps Windows and Mac wording unchanged while naming Linux settings, Trash, Secret Service and portal limits accurately.

## Adding or changing a string

1. Edit `shared/strings/catalog.json`.
2. Run `python tools/delia.py strings`. It writes the app accessors and Windows installer translations, or prints the catalog errors and writes nothing. Never edit a generated file by hand.
3. On Mac, run `python3 apps/mac/scripts/privacy-strings.py`, then `xcodegen --spec apps/mac/project.yml`; the privacy generator also updates project.yml.
4. For app keys, use the accessor in the source.
5. Run `python tools/delia.py check`. [The delia.py tool](tools.md) lists what the strings check reports.

## Plain words on the Mac

Every string the Mac shows, in each language, is at most one plain sentence with at most one action, with no technical word and no code, so a user who is not technical reads what happened and what to do. `tools/tests/test_mac_plain_language.py` checks each catalog entry the Mac shows, one scoped to the Mac and called as `S.<name>` from `apps/mac/App`, against `shared/config/plain-language.json`: `words` are whole words in any case (model, device, input, WAV, diarizer, ASR, chunk, codec, disk, Markdown and their plurals), `stems` are Russian word starts (модел, устройств, диариз, чанк, кодек, диск), and `code` is the pattern of a fixed code such as `model-unavailable`; a second sentence fails too. The same test fails when a Mac source reads `localizedDescription`, so no system error text reaches the screen; the log keeps only codes. Where a shared text does not pass, the Mac has its own Mac-only key and the Windows text stays as it is: `setup.step.free-space`, `setup.step.download-speech`, `setup.step.download-voices`, `setup.fail.space`, `setup.fail.space-unknown`, `note.unreadable`, `note.save-failed`, `note.changed`, `note.export`, `settings.shortcut.in-use`, `settings.shortcut.not-saved` and `error.start-failed`. The UI check ([Mac](../platforms/mac.md#the-ui-check)) reads every text on screen by the same rule and skips what is not Delia's own: a node whose accessibility identifier starts with `external.`, as a summary's or a follow-up's text and tasks, a service's own message, an address and an AI's name; `UIRunCheckTests` pins both ways.

## Never build keys at run time

Keys are literal. Write the accessor out where the text is shown, as in `S.trayOpen()`. Never look a text up by a computed name such as `S[name]` or `"setup.state." + state`. To choose a text by state, `switch` over the states and call a different accessor in each branch.

The check scans literal accessor names across apps, including comments and tests; it does not scope use scanning by platform, prove runtime use or reject hardcoded text. A key that is only built at run time looks unused, and the check reports it.

User text, model output and device names do not come from the catalog, nor do the OS errors Windows shows; the Mac shows none. The export filename fallback `Delia notes` is also hardcoded in `apps/windows/shell/src/notes.rs`; the catalog-only rule is not fully enforced.

## Source reference

The English, Russian and Spanish UI catalog `shared/strings/catalog.json` and the typed accessors that `python tools/delia.py strings` generates from it (generator: `tools/delialib/strings.py`), plus localized permission descriptions generated by `apps/mac/scripts/privacy-strings.py` into `apps/mac/project.yml` and `apps/mac/App/Generated`.
