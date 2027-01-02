# The delia.py tool

Pick the right repository check, generator, or measurement utility. Start in `tools/delia.py`.

Use the shared checker before opening a PR. Regenerate only the artifact you changed: the docs index, localized accessors, or notices. A green shared check verifies repository contracts; it does not launch a desktop app or prove recording behavior.

Run every command from the repository root. The tool uses only the Python standard library and needs Python 3.9 or later. It runs on Windows, Linux and the Mac. On Linux and the Mac the command is `python3`.

## Commands

| Command | What it does |
|---|---|
| `python tools/delia.py check` | Runs the seven shared repository checks, not app builds or test suites. Also run the tool tests before a commit. |
| `python tools/delia.py docs` | Runs the docs check alone. |
| `python tools/delia.py docs --write` | Regenerates `docs/README.md`, then runs the docs check. |
| `python tools/delia.py strings` | Writes the app accessors and Windows installer translations from `shared/strings/catalog.json`. If the catalog has errors, it prints them and writes nothing. See [Strings](strings.md). |
| `python tools/delia.py notice` | Writes `NOTICE.md` from the license header, `shared/config/ported.json`, `shared/config/libraries.json`, `shared/config/models.json` and, when present, `shared/config/models-mac.json`. If a manifest has errors, it prints them and writes nothing. |
| `python tools/delia.py models <set> [--dir DIR] [--manifest FILE]` | Fetches every file of one model set from `FILE`, defaulting to the manifest of the app the platform runs, `shared/config/models-mac.json` on macOS and `shared/config/models.json` on Windows/Linux, into `DIR`, else the folder `DELIA_MODELS_DIR` names, else `models/` in the data folder (on Linux, an absolute `$XDG_DATA_HOME/cloud.lazarev.delia/`, otherwise `~/.local/share/cloud.lazarev.delia/`): each file to a `.part` that is renamed into place only when its size and sha256 match the manifest, and skipped when it is already there with both. A failed file is reported and its `.part` is deleted; a cleanup failure is reported too. The remaining files are attempted and any failure makes the exit code 1. Invalid paths or colliding destination/staging names stop the command before any write. Used by the hardware tests and the bench; no app downloads through it ([Hardware tests](hardware-tests.md)). |
| `python tools/delia.py energy <run capture> <its baseline capture>...` | Joules per subsystem of `delia-speech-bench` runs from `powermetrics` captures, in pairs: each run's own quiet baseline, scaled to the run's length, is subtracted and named, and the median of the runs' net totals is printed last ([Hardware tests](hardware-tests.md)). |
| `python tools/delia.py evidence <index>` | Checks the schema 3 Mac transcription evidence index, `_prive/transcription/evidence.json`, with `tools/delialib/transcription_evidence.py`, against the limits in `shared/config/transcription-mac.json`, `transcription-bench-mac.json`, `sherpa-diarizer-mac.json`, `mac-capture-checks.json` and `speech.json`. The [per-speaker results](hardware-tests.md#mac-diarizer-gate-recordings) must agree with the overall score on the 10 ms grid. Every artifact must be a regular file inside the index's folder, not a symlink, with its listed SHA-256; every workload's metrics must meet its gate, the diarizer's being `diarizerGates` of `transcription-mac.json`, which its gate tests read too; the decision must use Parakeet Ultra as the primary engine for all recordings with the accepted sherpa-onnx diarizer of the configured version and print fingerprint; each release must be stable and at least 14 days old, FluidAudio 0.18.2 excepted. A row measured at an older SHA needs a written reason in `equivalentSHAs`; the model fingerprint must match on every row. The only measured miss the index may list as a limitation is the real boundary meeting's speaker count. It prints `accepted` when every workload passed, or `provisional` with the owner-pending workloads (live latency on both real sources, Stop through the controller, the app's own check, energy, 8 GB and macOS 26), and fails on provisional too. A workload an agent can run may never be pending. A repeated key, NaN, a home path or URL in the index, or any failed check is `invalid` with a fixed code ([Mac](../platforms/mac.md#system-stage-decision)). |
| `python tools/delia.py outline <doc>` | Prints the `#`, `##` and `###` headings of one doc, in order, so a reader can pick a section without opening the file. |
| `python tools/delia.py note-handoff <note.json> <new-local.json> --line ID` | Development-only selected structured export; exact terminal preview and digest confirmation. See Local note handoff below. |
| `python tools/delia.py note-handoff <note.json> <new-local.json> --pick-lines` | Development-only private terminal picker for transcript lines, then the same exact export review. No other fields selected. |

For on-demand comparisons of local models using pinned weights and synthetic calls, see
[Local model comparison](hardware-tests.md#local-model-comparison).

## Local note handoff (development tool)

`tools/delialib/note_handoff.py` creates a reviewed JSON-only projection from one
explicit ready saved `note.json` (Windows/Linux schema 4 or Mac envelope schemas
2–4). It is not part of a native desktop app or import/backup functionality, and
does not replace Markdown export.

- Select each transcript line explicitly by its saved ID using repeatable
  `--line ID`. Without a line selection no transcript is exported. Unfiltered
  text, IDs and exact relative milliseconds of selected lines are retained.
- Alternatively, `--pick-lines` displays paged, escaped local snippets (saved line
  IDs and relative millisecond ranges). Add or remove explicit row numbers,
  navigate with `next` and `back`, then enter `review` or `cancel`. Shortened
  snippets are labelled; the final JSON review contains exact selected text, not
  snippets. The observed source SHA-256 is kept private and must still match when
  final review begins; the source is checked again before saving. The picker
  cannot be combined with other selection flags. It does not send anything to
  a recipient or model, or establish authorization for a downstream import.
- `--notes` selects the entire saved My notes; `--title` selects the title;
  `--speaker-names` selects names only for selected speakers. Each is independently
  opt-in and must be checked for repeated withheld content. No summary, follow-up,
  highlight, calendar or voice data embedded in the parsed source is exported.
  No audio or sidecar files are opened.
  The helper does not automatically redact words within a selected field.
- `--origin-identity` explicitly includes the native note ID and SHA-256 of the
  exact source JSON bytes; otherwise both remain withheld. Platform/schema
  metadata and a separate new artifact ID are retained. No global namespace
  or externally trusted signature is claimed.
- Review the exact escaped JSON in a private interactive terminal and confirm its
  displayed SHA-256. Unicode roundtrips as text; the source native bytes are not
  copied. Use a new local destination that is not shared or synced. Both parent directories
  must be trusted and stable during the operation; this is not a defense against
  concurrent adversarial filesystem changes. If cancelled,
  source changed, output exists or a local no-clobber publication is unsupported,
  the original and any existing file remain untouched. No remote access, app
  startup, provider call or unattended mode. Partial staging is removed where
  possible; cleanup failure is reported.
- Use only a note whose contents you are authorized to review locally. The
  development helper does not establish recipient consent, legal authority or
  downstream validity, nor verify the full native codec schema. A future native
  picker/preview and consumer require their own acceptance tests. See
  [portable note handoff plan](../../plans/2026-12-24-portable-note-handoff.md).

## Exit codes

| Code | Meaning |
|---|---|
| 0 | The requested checks, generation, fetch, energy report or outline succeeded, or the transcription evidence is accepted. |
| 1 | A check, generation, model fetch or energy report failed, the transcription evidence is invalid or only provisional, or `outline` could not read the doc (missing, not UTF-8, or with a BOM). Reported errors go to stderr. |
| 2 | Wrong usage: an unknown command or a missing argument. The usage text is on stderr. |

A file that a command cannot read or write, for example one that is locked or that it has no permission for, is one error line that names the file, and the exit code is 1. `check` prints an error line once, even when several checks report it, as they do for a file that more than one of them reads.

The `models` command reports the OS error's standard description, an HTTP status, or the exception type when there is no safe code. It never prints raw download exception text, which can contain a URL query or credentials. A cleanup failure is appended to the same file's error line.

## The docs check

It reads every `.md` file under `docs/` except `docs/README.md`. The extension is compared exactly, so `NOTES.MD` is not a doc. Each error names the file and, where it has one, the line.

- Every doc sits directly inside one of the six folders listed under The index, because the index lists no other doc. Files outside `docs/`, including `AGENTS.md`, the root `README.md` and `NOTICE.md`, are not checked here.
- Every doc is UTF-8 without a BOM. A doc that is not is reported on its own line and skipped by the other rules.
- Line 1 is `# <Title>`.
- The first non-empty line after the title is the scope line: a plain paragraph line. A heading, a list item, a table row (a line that starts with `|`, or a line with a `|` whose next line is a `--- | ---` row), a quote (`>`), HTML or an HTML comment (`<`), a code fence or a horizontal rule (`---`, `***`, `___`) is not one.
- Every relative Markdown link and image resolves, from the folder of the doc that holds it. This covers inline links, `[text](target)`, and the target of each reference definition, `[ref]: target`; a footnote, `[^1]: …`, is not a link. A target may hold balanced parentheses, as in `a_(b).md`. Letter case must match the file name exactly, because Linux is case-sensitive. A `#fragment` or `?query` is ignored. Links with a scheme (`https:`, `mailto:`) and links to a heading in the same doc are not checked.
- Every backticked path with one of the root prefixes accepted by `PATH` in `tools/delialib/docs.py` (in any letter case) exists with exactly that case. Only text with no space in it counts as a path; a command such as `python tools/delia.py check` is not read as one. A path is literal: wildcards and placeholders are reported as missing. A path inside a folder that the root `.gitignore` names by its path from the root, with a slash inside and at the end and no wildcard (such as `apps/mac/Packages/DeliaKit/Frameworks/`), need not exist, unless it has a `..` part: the folder is built, and a fresh checkout lacks it.
- Fenced code blocks are skipped, and the text inside inline code is not read as a link. As in CommonMark, a fence closes only with a line of the same character, backtick or tilde, at least as many of them as opened it, and nothing else. A fence that is never closed is an error on the line that opens it, and the rest of the doc is not checked.
- `docs/README.md` equals what `docs --write` generates, byte for byte: LF line endings and a trailing newline.
- Every module is named in at least one doc in the `specs` or `architecture` folder of `docs/`. The modules are each folder in apps/windows/crates, apps/windows/shell, each folder in apps/mac/Packages, each target folder in the Sources folder of a Mac package, and apps/mac/App. A doc names a module with a backticked path to the module or to a file inside it, or with the module's folder name alone in backticks.

## The strings check

It reads `shared/strings/catalog.json` and the generated files named in [Strings](strings.md). Each error is one line that names the key or the file. It reports:

- A catalog that cannot be read, is not valid JSON, repeats a key, or does not declare `"languages": ["en", "ru", "es"]` and a `"strings"` object.
- A key that is not lowercase dotted words, or whose accessor name is reserved or is also another key's.
- A key with a missing or empty English, Russian or Spanish text, or an unknown language field other than the optional `platforms` and `linux` metadata.
- A `linux` value, the texts Linux shows in place of the key's own, that is not an object with a nonempty English, Russian and Spanish text, or whose placeholders differ from the key's.
- A `platforms` value that is not a nonempty list of unique strings drawn from `windows` and `mac`. An omitted value defaults to all platforms; generation filters accessors accordingly.
- A text with a lone surrogate, half of a UTF-16 pair that a JSON escape can write and UTF-8 cannot hold, a control character, a brace that is not a placeholder, or placeholders that skip a number.
- A key whose Russian or Spanish placeholders differ from its English ones.
- A generated file that is missing, or that differs from what the generator writes. The comparison is by bytes, so a file with CRLF line endings is stale.
- An unknown or missing installer message, incorrect NSIS arguments, or NSIS syntax inside a translation.
- An app key with no literal accessor match in a source file under apps/: `S.<name>` in a `.ts`, `.svelte` or `.swift` file, or `s::<name>(` in a `.rs` file. The generated files and the build folders `node_modules`, `target`, `dist`, `.build`, `.svelte-kit`, `DerivedData` and `__pycache__` do not count.
- A generated file when `shared/strings/catalog.json` is missing. With neither the catalog nor a generated file, the check passes.

After catalog errors, the other strings rules do not run; fix the catalog first. Accessor matching scans raw source across apps, including comments and tests, without platform-specific use scanning. It does not detect hardcoded UI text or prove that a call is reachable. Generation validates before writing, but an I/O failure can leave only some output files updated.

## The rules check

It checks links between rule labels and test tags. It does not run tests or prove that an assertion covers a rule. A matching tag on either platform is enough. The specs are the `.md` files directly inside the `specs` folder of `docs/`; the file name without `.md` is the spec's stem.

A rule is an unindented list item in the spec's `## Rules` section that starts `- **R<n>**`, for example `- **R3** A call ends the recording.` It is live unless a marker stands right after its label: `- **R3** (manual) …` or, inside the bold, `- **R3 (retired)** …`. The word `(manual)` or `(retired)` anywhere else in the text marks nothing. Indented sub-bullets, prose, and everything under other headings or inside fenced code blocks are not read as rules.

A test names rules with a tag, `spec: <stem> R<n>`, optionally followed by more rule numbers separated by spaces: `spec: detection R3 R4`. One tag can name rules of several specs, each spec's stem followed by its numbers: `spec: setup R22 recording R30`; every one is checked. A tag is read in these files under `apps/` and `tools/`:

- any file inside a folder named `tests`, `Tests` or `AppTests`, at any depth: the Cargo integration tests in `crates/<crate>/tests/`, the front-end tests in `ui/tests/`, the Swift package tests in `Tests/`, the Mac app's tests in `apps/mac/AppTests/` and the tool tests in `tools/tests/`. A word such as `latest` in a path does not make a test file;
- any `.rs` file that holds `#[cfg(test)]`.

In a Python test a tag counts only on a comment line, `# spec: …`: the tool tests also write tags into strings as test data.

The build folders `node_modules`, `target`, `dist`, `.build`, `.svelte-kit`, `DerivedData` and `__pycache__` are skipped. A file that cannot be read is an error line. Bytes that are not UTF-8 are ignored, because tags are ASCII.

It reports:

- A live rule that no tag names. A `(manual)` rule needs none, and neither does any rule of a spec whose fixture area is pending on every platform: the folder in `shared/fixtures` named like the spec's stem is listed for `windows`, `mac` and `linux` in `shared/fixtures/pending.json`.
- A tag that names a spec that does not exist, a rule the spec does not have, or a retired rule.
- A rule number that a spec uses twice.
- An unindented list item in `## Rules` that is not in the rule form, such as `- R1 …`, `1. **R1** …`, `-  **R1** …` or `- **R1a** …`: "not a rule; write '- **R<n>** …'".
- An indented list item in `## Rules` that starts like a rule, such as a `- **R5** …` indented under R4: "an indented rule is not read".
- A heading at any level, indented or not, whose text starts with `rules` in any letter case but that is not exactly `## Rules`, such as `## Rules and limits`, `## rules`, `### Rules` or `## Rules` indented by a space. It does not start the rules section, so the items under it are not read. The title on line 1 and a heading inside `## Rules` are not reported.
- A spec that cannot be read, on its own line. The tags that name it are then not checked.

A spec with no `## Rules` section has no rules to check.

## The fixtures check

Linux is a separate fixture consumer in `pending.json`, sharing Rust/Svelte tests with Windows. Windows-only test crates and native modules replaced by Linux siblings do not count as Linux reads. The scan checks references; the full Linux test run establishes that the selected tests execute. Linux packaging tests for file modes and atomic publication require POSIX; portable ELF, font and configuration checks still run on Windows.

Each folder directly inside `shared/fixtures` is a fixture area. For each area not marked pending, at least one Rust test file or front-end test file (in `apps/windows/ui/tests`, the path in double quotes) under `apps/windows` and at least one Swift test file under `apps/mac` must hold `fixtures/<area>` inside a string literal, such as `"../../../../shared/fixtures/note"` or a Rust raw string `r#"…"#`. A mention in a comment does not count. A matching literal does not prove that every fixture is executed. A test file is one the rules check reads, with the suffix `.rs` or `.ts` under `apps/windows` and `.swift` under `apps/mac`. The area name must end there: `fixtures/note-v2` does not read `note`.

`shared/fixtures/pending.json` lists, per area, the platforms whose suite does not read it yet: `{"mac-note": ["windows"]}`. The platforms are `windows`, `mac` and `linux`. The file may be missing; that means nothing is pending. It reports:

- An area that a suite does not read, when its platform is not pending for that area.
- A pending entry whose platform already reads the area: "remove from pending.json".
- A pending entry for an area that has no folder.
- A file in `shared/fixtures/note/valid/` with the suffix `.json` (compared exactly) that is not UTF-8 JSON, or whose bytes differ from its canonical form `json.dumps(value, indent=2, ensure_ascii=False) + "\n"` ([note spec](../specs/note.md) R1).
- A `pending.json` that cannot be read or is not an object that maps each area to a list of the strings `windows`, `mac` and `linux`. The other rules do not run then.

## The notice check

`NOTICE.md` is generated by `python tools/delia.py notice` and compared byte for byte, so CRLF line endings or a hand edit make it stale. It holds a fixed header that names the MIT license of Delia's code (see `LICENSE`) and `LICENSE-ASSETS.md`, the terms of her name and artwork, a Ported code section, a Libraries section and a Models section. When `shared/config/models-mac.json` exists, its rows are validated the same way and listed under a `## Models (Mac)` section. A section with no entries says so: "Nothing is ported yet.", "No library is listed yet." and "No model is listed yet."

The three required manifests and the optional Mac model manifest are JSON lists in `shared/config/`:

- `ported.json`: `[{"path", "from", "license"}]`. `path` is the file in Delia and `from` is its source in Coucou, the project Delia ported code from.
- `libraries.json`: `[{"name", "version", "license", "url", "shipped"}]`. The libraries in Delia's binaries, statically or as the archive brings them, and those the Windows installer and the Mac app ship as files of their own; `shipped` is the notice's line on how.
- `models.json` and, when present, `models-mac.json`: `[{"name", "url", "sha256", "size", "license", "origin", "allowedRedirectHosts"}]`. `size` is an integer in bytes and `allowedRedirectHosts` is a list of host names.

An entry must have exactly these fields, each of its type; anything else is an error line, and `notice` writes nothing. A missing required manifest is an error, except in a tree that has no manifest and no `NOTICE.md`. `models-mac.json` is validated when it exists.

A model row's `name` in either manifest is a canonical relative path `<set>/<path>`: no empty, `.` or `..` part, no part ending in a dot or space, no leading `/` or `\`, no drive letter, no backslash, and no name twice. Names are compared with Unicode NFC normalization and `casefold()` on every host; a destination must not equal another row's staging name (`<name>.part`) under that comparison. The check and the `models` command refuse invalid names and these collisions before any write.

## The config check

The app identity lives in `shared/config/app.json`: `identifier`, `displayName` and `repo`, each a non-empty string. The check compares it with the files of the two apps:

- The `tauri.conf.json` of the Windows shell: `identifier` equals `identifier` and `productName` equals `displayName`.
- The `project.yml` of the Mac app: every `PRODUCT_BUNDLE_IDENTIFIER:` line equals `identifier`, with or without quotes around the value, and there is at least one. The value stands on the same line as the key.

A missing app config is skipped; `app.json` is not read while both app configs are absent. JSON must parse, but `project.yml` is scanned for identifier lines, not parsed as YAML. This check does not compare the Mac display name, repository coordinates, other settings or dependency pins, with two exceptions: the sherpa-onnx archive that Windows CI downloads, `SHERPA_ONNX_VERSION` in `.github/workflows/windows.yml`, must be the version that `apps/windows/crates/delia-speech/Cargo.toml` pins for the `sherpa-onnx` crate, as the crate links that archive. Either file missing skips it; a file with no such line, or more than one, is an error. It also checks that the `csp` of `apps/windows/shell/tauri.conf.json` has a `media-src` that names `http://<scheme>.localhost`, with `scheme` of `shared/config/playback.json`, the origin the window asks a note's audio from ([Playback](../specs/playback.md) R1). Either file missing skips it; a `scheme` that is not a non-empty string is an error.

## The version check

- `package.json` and `package-lock.json` of `apps/windows` have the version of its `Cargo.toml`.
- An app whose version has a tag, `v<version>` for Windows and Linux or `mac-v<version>` for the Mac, is the tagged one: a tracked file it is built from that differs from the tag is an error, and the version must be raised ([Versions](../operations/build.md#versions)). `tools/delialib/version.py` lists what each app is built from.

A missing app is skipped, and so is a tag the checkout does not have, as in CI.

## The index

`docs/README.md` is generated; never edit it by hand. It holds one section per folder of `docs/`, in this order: `specs`, `architecture`, `platforms`, `operations`, `development`, `brand`. A folder with no docs has no section. Each doc is one line, `- [Title](folder/file.md) — scope line`, in file-name order. Only the `.md` files directly inside those folders are listed.

## The Windows speech bench runner

`tools/speech-bench.py` runs the [Windows speech bench](hardware-tests.md#windows-speech-bench) on a Windows PC, from the repository root, with the Python standard library:

| Command | What it does |
|---|---|
| `python tools/speech-bench.py run --mode load\|transcribe --output <json> [--wav <wav> [--reference <txt>] \| --manifest <manifest.json>] [--set-dir <folder>] [--max-chunk-seconds <s>]` | Refuses an existing output, builds the `speech_bench` test of `delia-speech` in release, then runs it once in its own process with `DELIA_HW_TESTS=1` and the request in `DELIA_BENCH`: absolute paths, and a `context` with the tested commit, whether the tree is clean, the date and each input's SHA-256. It prints the result's path. With `--max-chunk-seconds`, the request's `maxChunkSeconds` plans chunks of at most that length instead of `shared/config/speech.json`'s, for measurement only. |
| `python tools/speech-bench.py report <json>...` | Prints Markdown tables of results: one row per run with its chunk length, then each meeting run's languages, with their insertions, deletions and substitutions, and its items. |

It exits 0 on success, 1 when the build or the run fails or the output exists, and 2 on wrong usage. The request rules, the scoring and the result are the test's; the runner's own tests are in `tools/tests/test_speech_bench.py`.

## The Windows energy tool

`tools/windows-energy.py` measures a running `delia.exe` on a Windows PC in a normal user session, from the repository root, with the Python standard library; what it measures and the baselines are in [Windows](../platforms/windows.md#energy-and-idle):

| Command | What it does |
|---|---|
| `python tools/windows-energy.py measure --pid <pid> --label <name> --output <json> [--seconds <s>]` | Refuses an existing output, then reads the system's process snapshot (`NtQuerySystemInformation`, `SystemProcessInformation`) every `energy.sampleIntervalSeconds` for `--seconds`, else `energy.quietSeconds` from `shared/config/speech.json`, and writes the result: the process and every process it started, transitively, as WebView2's are, with each thread's context switches, CPU time and processor cycles over the interval, and the machine's package energy from the Energy Meter Interface. It prints each thread that woke. |
| `python tools/windows-energy.py measure --pid <pid> --label <name> --output <json> --until-ready <note.json> [--seconds <s>]` | The same from the process's launch until `note.json` says `ready`, with the wall time from the launch to that save and the peak commit; a `failed` note, `--seconds` passed first, or a note saved ready at or before the launch, another run's, writes no result. |
| `python tools/windows-energy.py compare --baseline <json>... --runs <json>...` | The 20 % rule: each metric's median over the runs against its median over the baseline's results, with `energy.worseLimit` as the limit. Results of different labels are refused. |

A result holds `label`, `mode` (`interval` or `untilReady`), `seconds`, `samples`, the measured `exe` with its SHA-256, and:

- `metrics`, every one worse when higher, which `compare` holds to the rule: over an interval `cpuMsPerMinute`, `cyclesPerMinute`, `contextSwitchesPerMinute` and `maxPrivateBytes`, the largest commit of the tree at one sample; from the launch `cpuMs`, `cycles`, `contextSwitches`, `maxPrivateBytes`, `wallSeconds` and `peakPrivateBytes`, the process's peak commit (`PeakPagefileUsage`).
- `processes`: each one's CPU time, cycles, private bytes, peak commit and peak working set, and whether it started or exited during the measurement. A process that exited is read once more through the handle the tool kept (`GetProcessTimes`, `QueryProcessCycleTime`), so the work it did after its last sample counts.
- `threads`: each one's id, name (`GetThreadDescription`), `start`, the module of its start address and the offset in it, `contextSwitches`, `wokeInSamples` (the sample intervals in which it switched at least once), `cpuMs`, `cycles` (`QueryThreadCycleTime`), its state and wait reason at its last sample, and whether it started or exited during the measurement. A thread that exited is read once more through the handle the tool kept (`ThreadSystemThreadInformation`), so the switches it made to exit count.
- `otherWork`: the five processes outside the tree that used the most CPU time meanwhile.
- `machine`: logical processors, AC power, and `energy`, the joules of each Energy Meter Interface channel over the sampled seconds, or the reason there is none.
- `context`: the date and the tool's commit and whether its tree was clean.

It exits 0 on success, 1 when a measurement or a comparison fails, a metric is more than the limit worse, or the output exists, and 2 on wrong usage. Its tests, `tools/tests/test_windows_energy.py`, cover the snapshot's layout, the tree, the deltas, the energy meter's records and the comparison, without Windows.

## Adding a check

A check is a module in `tools/delialib/` with `check(root: Path) -> list[str]`, which returns one error line per problem and an empty list when it passes. Add it to `CHECKS` in `tools/delia.py` and `check` runs it. `tools/delia.py` only parses arguments and dispatches; the rules live in the modules.

Each module has its tests in `tools/tests/`, which build a temporary repository tree. Run them with `python -m unittest discover -s tools/tests -v`.

## Source reference

The commands of `tools/delia.py`, their exit codes, the docs, strings, rules, fixtures, notice, config and version checks, model fetching, energy parsing and the Mac transcription evidence check in `tools/delialib/`, the Mac capture inputs from `apps/mac/scripts/speech-energy.sh`, the Windows speech bench's runner `tools/speech-bench.py`, and the Windows energy tool `tools/windows-energy.py`.
