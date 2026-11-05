# Strings

The English and Russian UI catalog `shared/strings/catalog.json` and the typed accessors that `python tools/delia.py strings` generates from it (generator: `tools/delialib/strings.py`).

## The catalog

```json
{
  "languages": ["en", "ru"],
  "strings": {
    "setup.progress": { "en": "{0} of {1} done", "ru": "Готово {0} из {1}" }
  }
}
```

- `languages` is `["en", "ru"]`. Every key has a non-empty text in both.
- An entry may include `platforms`, a nonempty unique list drawn from `windows` and `mac`. Omitting it means both platforms. Both English and Russian texts are required even for an entry scoped to one platform.
- The file is UTF-8 with LF line endings. Cyrillic is written as it is, not as `\u` escapes.
- A key is lowercase words joined by dots, with hyphens inside a word: `setup.step.os-version`. Each dotted segment starts with a letter; a hyphen may also be followed by a digit.
- A placeholder is `{0}`, `{1}` and so on. They are numbered from 0 with none skipped, both languages use the same ones, and the order may differ between languages. A placeholder used twice is one argument. Any other brace is an error, and so is a control character such as a newline.

## The accessors

A key becomes one function. Dots and hyphens are word breaks: `tray.open` is `trayOpen` in TypeScript and Swift and `tray_open` in Rust. The function takes one string for each placeholder, in order, and returns the text in the current language. A key with no placeholder is a function with no arguments.

| App | Generated file | Call |
|---|---|---|
| Windows front end | `apps/windows/ui/src/lib/strings.ts` | `S.setupProgress(done, total)` |
| Windows shell | `apps/windows/shell/src/strings.rs` | `s::setup_progress(done, total)` |
| Mac | `apps/mac/App/Generated/Strings.swift` | `S.setupProgress(done, total)` |

- TypeScript exports `S` as a `const` object, Swift declares `enum S` with static functions, and Rust declares `pub mod s`.
- Generation filters entries by platform: TypeScript and Rust include `windows`, and Swift includes `mac`. Unscoped entries keep their previous output byte for byte; adding a Mac-only entry leaves both Windows generated files byte-identical.
- When filtering leaves a platform with no entries, its generated file still contains the full helper prelude and an empty accessor container. On Mac, the Python regressions parse the Swift output from both Mac-only and Windows-only catalogs with `swiftc -parse`.
- Each accessor holds both texts. A placeholder is replaced in one pass, so an argument that contains `{1}` is shown as it is.
- `lang`, `pick` and `fill` are the helpers inside the generated code; no key may produce one of those names.
- The Rust file calls the `windows-sys` crate and needs its `Win32_Globalization` feature. It carries `#[rustfmt::skip]`, because the generator owns its layout.

## The language

Accessors choose a language at each call: Russian when it starts with `ru`, otherwise English.

- TypeScript takes the shell's language, which the shell sets as `globalThis.deliaLanguage` when it creates the window. That value stays fixed for the window; without it, as in the tests, it uses `navigator.language`.
- Swift reads `Locale.preferredLanguages.first`.
- Rust calls `GetUserDefaultUILanguage` and takes Russian when the primary language id is `0x19`.

## Adding or changing a string

1. Edit `shared/strings/catalog.json`.
2. Run `python tools/delia.py strings`. It writes the three generated files, or prints the catalog errors and writes nothing. Never edit a generated file by hand.
3. Use the accessor in the source.
4. Run `python tools/delia.py check`. [The delia.py tool](tools.md) lists what the strings check reports.

## Never build keys at run time

Keys are literal. Write the accessor out where the text is shown, as in `S.trayOpen()`. Never look a text up by a computed name such as `S[name]` or `"setup.state." + state`. To choose a text by state, `switch` over the states and call a different accessor in each branch.

The check scans literal accessor names across apps, including comments and tests; it does not scope use scanning by platform, prove runtime use or reject hardcoded text. A key that is only built at run time looks unused, and the check reports it.

User text, model output, device names and OS errors do not come from the catalog. The export filename fallback `Delia notes` is also hardcoded in `apps/windows/shell/src/notes.rs`; the catalog-only rule is not fully enforced.
