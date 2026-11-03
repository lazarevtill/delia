# Delia Phase 0 (bootstrap) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** an empty-but-real Delia on both platforms. It has:
- the repo, its rules and its doc tree, with one check command
- the shared strings and data
- CI
- a Windows app and a Mac app that each launch under `cloud.lazarev.delia` with a tray or menu-bar icon and a main window (Home, Notes, Settings)
- a guided setup that runs its first steps automatically, without waiting for the user

**Architecture:**
- **Shared data:** `shared/` holds the strings, config and test fixtures.
- **Pure rules:** they live in `core`, written in Rust (`delia-core`) and in Swift (`DeliaCore`). Both run the same fixtures: the setup step runner and the version comparison.
- **Store:** `delia-store` and `DeliaKit/Store` own the data folder, atomic writes, the clock and the saved setup state.
- **Apps:** thin shells (Tauri 2 + Svelte 5 on Windows, SwiftUI + AppKit on the Mac) run the setup effects and draw the pages.
- **Tool:** `tools/delia.py` (Python standard library) checks docs, rules, strings, fixtures, NOTICE and config consistency.

**Tech Stack:** Rust (stable, pinned), Tauri 2, Svelte 5, Vite, TypeScript, Node LTS (`node --test`); Swift 6, SwiftUI, AppKit, XcodeGen; Python 3.9+ standard library; GitHub Actions.

**Spec:** `plans/delia-design.md`, the approved design. It covers phase 0 in §9 and §7.11, rules in §5, §6 and §10, and the owner decisions in §3. Executors read both files.

**Hosts:**
- **[Windows]** tasks run on the owner's Windows PC.
- **[Mac]** tasks run in a Claude Code session on the owner's Mac. It clones `lazarevtill/delia`, checks out branch `phase-0` and reads this file.
- **[Owner]** is a person's action.
- The Mac tasks start after task 9 is pushed. They may trail Windows (design §9).

**Status:** the Windows Tasks 1–9 and Task 14 are done. The Mac Tasks 10–12 and the owner's Task 13 are open.

## Global Constraints

- **Identity:** `cloud.lazarev.delia`, display name `Delia`. These are the only lazarev.cloud strings allowed in the repo; nothing else about the owner's infrastructure goes in.
- **Platforms:** Windows 11 (build ≥ 22000); macOS 15.0 or later (deployment target 15.0).
- **Data folder:**
  - Windows: `%LOCALAPPDATA%\cloud.lazarev.delia\`, never `%APPDATA%`.
  - Mac: `~/Library/Application Support/cloud.lazarev.delia/`.
- **Versions:** every dependency, toolchain and GitHub Action is the latest stable release at task time, checked against upstream (`npm view <pkg> version`, the crates.io API, GitHub releases). Pin them exactly:
  - Cargo uses `=x.y.z`.
  - npm uses no `^` or `~`.
  - GitHub Actions are pinned by full commit SHA with the version in a comment.
  - Toolchains go in `rust-toolchain.toml` and `.nvmrc`.
  - Each one is recorded in `docs/architecture/dependencies.md` with why it is needed and the date it was checked.
- **Nothing hardcoded:** identity, repo coordinates, limits and timings live in `shared/config/*.json`. Code reads them at build time (`include_str!` or resources), never from a path on the user's machine.
- **Strings:** only through `shared/strings/catalog.json`, English and Russian.
  - Keys are literal; code uses only the generated typed accessors.
  - The language is the system UI language: Russian when it starts with `ru`, else English.
- **Secrets:** none in phase 0. Never in code, commands, logs or fixtures.
- **Docs:** current state only.
  - Each doc is `# Title` followed by one scope line naming its code paths.
  - A behaviour change and its docs land in the same commit.
  - `docs/README.md` is generated.
- **Tests:**
  - Pure rules run the shared fixtures.
  - Tests carry `spec: <spec-stem> R<n> …` tags.
  - Bug fixes start with a failing test.
- **Network:** phase 0 makes no network calls at run time.
- **Commits:**
  - small, with a plain imperative subject, no trailers, never `--no-verify`
  - pushed to branch `phase-0`, with the remote SHA checked after each push
  - never force-pushed
- **Line endings:** `.gitattributes` forces LF on text files, and generators write LF.
- **Desktop input:** none on any host.
- **Brand:** art, icons and colours come only from the committed kit in `shared/brand/` (described in `docs/brand/`); no placeholder art.
- **Deferred to phase 1:** the `tools/delia.py` check of the Mac folder-import rules (design §6.2). It waits until `DeliaKit` has more than one folder.

## Review Focus

1. **Quitting mid-step:**
   - **Case:** Delia quits while a setup step is running (in later phases, a half-done download).
   - **Expected:** on the next launch, the step runs again; it is never shown as done.
   - **Pinned by:** fixture `restart-mid-step.json`, Tasks 5, 6 and 10.
2. **Stray events:**
   - **Case:** a late, duplicate or stray event, such as `finished` for a skipped step or `retry` for a step that is done.
   - **Expected:** nothing changes and nothing starts.
   - **Pinned by:** fixture `ignores-stray-events.json`.
3. **Odd version strings:**
   - **Case:** `10.0.22631` against `10.0.9999`, `15` against `15.0.1`, or a garbage string.
   - **Expected:** numeric comparison. An unparseable string fails the step with a reason; it never crashes or passes.
   - **Pinned by:** `versions.json`, Tasks 5, 6 and 10.
4. **Bad data folder or state file:**
   - **Case:** the data folder can't be created, or `setup-state.json` is corrupt.
   - **Expected:**
     - Startup shows the folder path and the OS error, then exits.
     - A corrupt state file is moved aside to `setup-state.json.bad`, and setup starts fresh.
   - **Pinned by:** store tests in Tasks 7 and 11.
5. **Stale generated files:**
   - **Case:** someone edits the catalog without regenerating, or checks out with CRLF line endings.
   - **Expected:** `python tools/delia.py check` fails, and names the stale generated file.
   - **Pinned by:** tool tests in Task 3.

---

### Task 1 [Windows]: Repository foundation

**Files:**
- Create:
  - `LICENSE`: MIT. First the notice `Copyright (c) 2026 Louis Raillé` for code ported from Coucou, then the owner's notice.
  - `README.md`: what Delia is (2 lines), "private until the first release", a link to `AGENTS.md` and `docs/README.md`.
  - `AGENTS.md`: see Step 1.
  - `CLAUDE.md`: exactly `@AGENTS.md`.
  - `.gitignore`: `_prive/`, `target/`, `node_modules/`, `dist/`, `*.xcodeproj/`, `.build/`, `DerivedData/`, `apps/mac/Signing.xcconfig`, `.DS_Store`.
  - `.gitattributes`: `* text=auto eol=lf`, plus `binary` for png, ico, icns and wav.
  - `plans/README.md`: what is in `plans/`. The design is `delia-design.md`, and there is one plan per phase. These are not current-state docs; a phase's plan is deleted once its phase lands, and git keeps it.
- Already present: `plans/delia-design.md`, this plan, `docs/operations/google-calendar-access.md`, and the owner's brand kit in `shared/brand/` with its docs in `docs/brand/`.

- [ ] **Step 1: Write `AGENTS.md`.**
  - **What it holds:**
    - what Delia is, in 3 lines
    - "Start at `docs/README.md`"
    - the hosts (Windows PC, the owner's Mac)
    - the check command, `python tools/delia.py check`
    - the per-app test commands, filled in as Tasks 6–12 land
    - the rules list
  - **The rules:** the Global Constraints above, as bullets, plus the design's §2 anti-goals and §10 rules:
    - no telemetry
    - zero idle CPU beyond the listed background tasks
    - no action without a click except opt-in automatic recording
    - never edit another program's files
    - the privacy list
    - no skills: repo knowledge lives in `docs/` and `tools/`
  - **Length:** at most 60 lines.
- [ ] **Step 2: Verify the foundation.** Run `git status`: only the files above are new. Run `git check-ignore -v _prive/x`: it is ignored.
- [ ] **Step 3: Commit on `main`, one commit per part, and push.** The foundation goes first, so `.gitattributes` applies to every later commit: `Start the Delia repository with its license, rules and line endings`. Then the design with `plans/README.md`, the Google Calendar access doc, the brand kit, and this plan.
  - Run `git push -u origin main`.
  - Then create branch `phase-0` and push it.
  - Check the remote SHAs with `git ls-remote origin`.

### Task 2 [Windows]: `tools/delia.py` with `docs` and `outline`

**Files:**
- Create:
  - `tools/delia.py` (entry point and argument parsing)
  - `tools/delialib/__init__.py`, `tools/delialib/docs.py`
  - `tools/tests/test_docs.py`
  - `docs/development/tools.md`, `docs/development/writing-docs.md`
  - `docs/README.md`, generated

**Interfaces:**
- **Produces:**
  - `python tools/delia.py docs [--write]`
  - `python tools/delia.py outline <doc>`
  - `python tools/delia.py check`, which for now runs `docs` and later tasks add their checks
  - `delialib.docs.check(root: Path) -> list[str]`, which returns error lines; empty means it passed
  - `delialib.docs.index(root: Path) -> str`, the text of `docs/README.md`
- **Exit codes:** 0 when the check passes, 1 when it fails, with one error per line on stderr.

**What `docs` checks**, for `docs/**/*.md` except the generated `docs/README.md`:
- Line 1 is `# <Title>`.
- The first non-empty line after it is a plain sentence: not a heading and not a list. This is the scope line.
- Every relative Markdown link resolves.
- Every backticked path that starts with `apps/`, `shared/`, `tools/`, `docs/`, `plans/` or `.github/` exists.
- `docs/README.md` equals `index(root)`.
- Every module is named, as a backticked path or its name, in at least one doc under `docs/specs/` or `docs/architecture/`. The modules are each directory in `apps/windows/crates/*`, `apps/windows/shell`, each `apps/mac/Packages/*`, and `apps/mac/App`.

**What `index` writes:**
- `# Delia docs`, a fixed scope line, then the folders `specs`, `architecture`, `platforms`, `operations`, `development` and `brand`, in that order.
- For each folder: `## <folder>` followed by one line per doc in name order, `- [<Title>](<folder>/<file>) — <scope line>`.
- LF line endings and a trailing newline.

- [ ] **Step 1: Write the failing tests** in `tools/tests/test_docs.py`, each building a temporary repo tree:
  - `test_missing_scope_line_is_reported`: a doc whose second non-empty line is `## X` → one error naming the file.
  - `test_broken_link_and_missing_path_are_reported`: `[a](nope.md)` and `` `apps/none/x` `` → two errors.
  - `test_index_is_generated_and_checked`: `index()` text equals the expected fixed string for two docs. A stale `docs/README.md` → error `docs/README.md is stale; run: python tools/delia.py docs --write`.
  - `test_module_without_doc_is_reported`: `apps/windows/crates/delia-x/` exists and no doc names it → error naming `delia-x`.
  - `test_outline_prints_headings`: `outline` prints the `#`/`##`/`###` lines in order.
- [ ] **Step 2: Run them; they fail.** Run `python -m unittest discover -s tools/tests -v`. Expected: the tests fail with an import error.
- [ ] **Step 3: Implement `delialib/docs.py` and `tools/delia.py`.** Use only the standard library, and keep Python 3.9 syntax (no `match`, `from __future__ import annotations`).
- [ ] **Step 4: Write `docs/development/tools.md` and `docs/development/writing-docs.md`,** then generate the index. `docs/operations/google-calendar-access.md` and the four docs in `docs/brand/` already exist; they get indexed and must pass the check as written.
  - `tools.md` covers the commands and the exit codes.
  - `writing-docs.md` covers the doc shape from the design's §5, the rule-ID rules (never renumber, retire as `R<n> (retired)`), the "same commit" rule, and "no skills".
  - Generate with `python tools/delia.py docs --write`.
- [ ] **Step 5: Run the checks.** `python -m unittest discover -s tools/tests -v` passes, and `python tools/delia.py check` exits 0.
- [ ] **Step 6: Commit.** Message: `Add the docs check, the generated doc index and the doc-writing guide`. Push to `phase-0`.

### Task 3 [Windows]: Strings catalog and typed accessors

**Files:**
- Create:
  - `shared/strings/catalog.json`
  - `tools/delialib/strings.py`, `tools/tests/test_strings.py`
  - `docs/development/strings.md`
  - the generated files:
    - `apps/windows/ui/src/lib/strings.ts`
    - `apps/windows/shell/src/strings.rs`
    - `apps/mac/App/Generated/Strings.swift`

**Interfaces:**
- **The catalog format:** `{ "languages": ["en", "ru"], "strings": { "<key>": { "en": "…", "ru": "…" } } }`.
  - Keys are lowercase dotted words.
  - Placeholders are `{0}`, `{1}`, ….
- **Accessor names:** the key `tray.open` becomes `trayOpen` in TypeScript and Swift and `tray_open` in Rust. A string with N placeholders becomes a function of N string arguments.
- **Each generated file:**
  - starts with `// Generated by tools/delia.py strings. Do not edit.`
  - holds the table for both languages and one accessor per key
  - has a `lang()` that picks `ru` when the system UI language starts with `ru`:
    - TypeScript: `navigator.language`
    - Swift: `Locale.preferredLanguages.first`
    - Rust: `GetUserDefaultUILanguage`, mapped to a tag
  - TypeScript exports the accessors as `export const S`; Swift as `enum S` with static members; Rust as `pub mod s` functions.
- **Commands:**
  - `python tools/delia.py strings` writes the three files.
  - `check` runs `delialib.strings.check(root) -> list[str]`, which reports:
    - a generated file that differs from what would be generated (byte-for-byte, LF)
    - a key whose accessor appears in no source file outside the generated files (`S.<name>` in `.ts`/`.svelte`/`.swift`, `s::<name>(` in `.rs`)
    - a key missing a language
    - a placeholder count that differs between languages

**Phase 0 keys** (exact copy):

| key | en | ru |
|---|---|---|
| app.name | Delia | Delia |
| page.home | Home | Главная |
| page.notes | Notes | Заметки |
| page.settings | Settings | Настройки |
| page.setup | Setup | Настройка |
| setup.title | Setting up Delia | Настройка Delia |
| setup.progress | {0} of {1} done | Готово {0} из {1} |
| setup.step.os-version | Checking the system version | Проверка версии системы |
| setup.step.disk-space | Checking free disk space | Проверка свободного места |
| setup.state.pending | Waiting | Ожидает |
| setup.state.running | Running | Выполняется |
| setup.state.waiting-for-user | Needs you | Нужны вы |
| setup.state.done | Done | Готово |
| setup.state.failed | Failed | Ошибка |
| setup.state.skipped | Skipped | Пропущено |
| setup.action.retry | Retry | Повторить |
| setup.action.skip | Skip | Пропустить |
| setup.action.run-again | Run again | Запустить снова |
| setup.fail.os | Needs {0} {1} or later; this computer has {2}. | Нужна {0} {1} или новее; на этом компьютере {2}. |
| setup.fail.os-unknown | Could not read the system version: {0} | Не удалось прочитать версию системы: {0} |
| setup.fail.disk | Needs {0} free on the data folder's disk; {1} is free. | Нужно {0} свободного места на диске с папкой данных; свободно {1}. |
| notes.empty | No notes yet | Заметок пока нет |
| tray.open | Open Delia | Открыть Delia |
| tray.quit | Quit Delia | Выйти из Delia |
| error.data-folder | Delia can't create its data folder {0}: {1} | Delia не может создать папку данных {0}: {1} |

Key names use hyphens inside a segment: `setup.step.os-version` → `setupStepOsVersion` / `setup_step_os_version`.

- [ ] **Step 1: Write the failing tests** in `tools/tests/test_strings.py`:
  - `test_accessor_names`: `tray.open` → `trayOpen` / `tray_open`; `setup.step.os-version` → `setupStepOsVersion`.
  - `test_placeholders_become_arguments`: `setup.progress` → TS `setupProgress(a0: string, a1: string)`; Swift `static func setupProgress(_ a0: String, _ a1: String) -> String`; Rust `pub fn setup_progress(a0: &str, a1: &str) -> String`.
  - `test_stale_generated_file_is_reported`: edit one generated byte → an error naming the file.
  - `test_crlf_generated_file_is_reported`: the same file with CRLF endings → reported as stale.
  - `test_unused_key_is_reported`: a key whose accessor appears in no source file → reported.
  - `test_placeholder_mismatch_is_reported`: `{0}` in `en` but none in `ru` → reported.
- [ ] **Step 2: Run them; they fail.** Run `python -m unittest discover -s tools/tests -v`.
- [ ] **Step 3: Implement `delialib/strings.py`** and wire it into `strings` and `check`.
- [ ] **Step 4: Write the catalog and generate.** Write `shared/strings/catalog.json` from the table, then run `python tools/delia.py strings`.
  - `check` reports a key that no source file under `apps/` uses. There is no marker that defers this: `shared/strings/pending-usage.json` does not exist.
- [ ] **Step 5: Write `docs/development/strings.md`:** the format, the naming, the language choice, the generated paths, and "never build keys at run time".
- [ ] **Step 6: Run the checks.** The unit tests and `python tools/delia.py check` pass.
- [ ] **Step 7: Commit.** Message: `Add the shared string catalog with typed accessors for both apps`. Push.

### Task 4 [Windows]: The `rules`, `fixtures`, `notice` and `config` checks

**Files:**
- Create:
  - `tools/delialib/{rules,fixtures,notice,config}.py`
  - `tools/tests/test_{rules,fixtures,notice,config}.py`
  - `shared/config/app.json`: `{"identifier": "cloud.lazarev.delia", "displayName": "Delia", "repo": "lazarevtill/delia"}`
  - `shared/config/models.json`: `[]`
  - `shared/config/ported.json`: `[]`
  - `shared/fixtures/pending.json`: `{}`
  - `NOTICE.md`, generated
- Modify: `docs/development/tools.md`, to add the new checks.

**Interfaces:**
- **`rules`:**
  - Spec rules are list items in a spec's `## Rules` section of the form `- **R<n>** …`. They are marked `(retired)` or `(manual)` when that applies.
  - Test tags match `spec: <stem> R<n>[ R<m>…]` in any file under `apps/**` inside a folder named `tests` or `Tests`, or in any Rust file holding `#[cfg(test)]` ([The delia.py tool](../docs/development/tools.md)).
  - Errors:
    - a live, non-manual rule with no tag
    - a tag naming a missing or retired rule
    - a duplicate rule number in one spec
- **`fixtures`:**
  - Each folder `shared/fixtures/<area>/` must be referenced by the string `fixtures/<area>` in at least one Rust test file (under `apps/windows`) and at least one Swift test file (under `apps/mac`).
  - The exception is a platform listed for that area in `shared/fixtures/pending.json` (`{"<area>": ["mac"]}`).
  - A pending entry whose platform already references the area is an error ("remove from pending.json").
- **`notice`:** `NOTICE.md` is generated from a fixed header (the Delia license line), `ported.json` (`[{path, from, license}]`) and `models.json` (`[{name, url, sha256, size, license, allowedRedirectHosts}]`). The check compares it byte-for-byte.
- **`config`:** these must equal `app.json`:
  - `apps/windows/shell/tauri.conf.json` `identifier` and `productName`
  - the line `PRODUCT_BUNDLE_IDENTIFIER: <identifier>` in `apps/mac/project.yml`

  A file that doesn't exist yet is skipped; the check applies once it exists.

- [ ] **Step 1: Write the failing tests:**
  - `test_untagged_rule_and_dangling_tag` (two errors)
  - `test_retired_and_manual_rules_need_no_tag`
  - `test_fixture_area_needs_both_suites_unless_pending`
  - `test_stale_pending_entry_is_reported`
  - `test_notice_is_generated_and_checked`
  - `test_identifier_mismatch_is_reported` (a `tauri.conf.json` with `cloud.example` → error)
- [ ] **Step 2: Run them; they fail.**
- [ ] **Step 3: Implement the four modules and wire them into `check`.**
- [ ] **Step 4: Generate and check.** Run `python tools/delia.py notice` (it writes `NOTICE.md`), then run the unit tests and `python tools/delia.py check`. Both pass.
- [ ] **Step 5: Commit.** Message: `Check spec rules, shared fixtures, NOTICE and the app identity`. Push.

### Task 5 [Windows]: The guided-setup spec, config and fixtures

**Files:**
- Create:
  - `docs/specs/setup.md`
  - `shared/config/setup.json`: `{"maxParallel": 3, "minFreeDiskBytes": 5000000000, "minVersions": {"windows": "10.0.22000", "macos": "15.0"}}`
  - `shared/fixtures/setup/*.json`, as listed below
- Modify:
  - `shared/fixtures/pending.json`: `{"setup": ["windows", "mac"]}`
  - `docs/README.md` (regenerated)

**`docs/specs/setup.md` content:**
- **What the user sees:** the first launch opens the main window on the Setup page. Every page stays usable; setup is never a modal. Home shows "{done} of {total} done" until setup is complete. Settings has a Setup section.
- **Steps defined in phase 0:** `os-version` and `disk-space`, both automatic, with no dependencies.
- **Settings:** `shared/config/setup.json`.
- **Failure and privacy:** no network; a failed step shows its reason.
- **Code:** `apps/windows/crates/delia-core`, `apps/windows/shell`, `apps/mac/Packages/DeliaCore`, `apps/mac/App`.
- **Rules,** exact copy:
  - **R1** On `start`, every automatic step whose dependencies are all done starts, up to `maxParallel` running at once, in definition order.
  - **R2** When a step becomes done, any step whose dependencies are now all done becomes eligible. Every free slot starts the next eligible automatic step in definition order.
  - **R3** A step that needs the user moves to `waitingForUser` (its card shows) once its dependencies are done. It uses no slot and never delays an automatic step. `userCompleted` makes it done.
  - **R4** `failed` keeps the step's reason and leaves its dependents pending. `retry` on a failed step makes it pending, and it starts when a slot is free.
  - **R5** `userSkipped` is accepted for a failed step or a waiting card. The step and all its transitive dependents become skipped.
  - **R6** `rerun` on a done or skipped step makes it and all its transitive dependents pending, then R1 and R2 apply.
  - **R7** On launch, done and skipped steps keep their saved state. Every other saved state, and every step with no saved state, becomes pending. Saved steps that are no longer defined are dropped.
  - **R8** Setup is complete when every step is done or skipped.
  - **R9** An event that names an unknown step, or is not valid in the step's current state, changes nothing and produces no effect.
  - **R10** Step definitions with an unknown dependency, a duplicate id or a cycle are rejected when the runner is created.
  - **R11** Versions compare as dotted numbers, with missing parts read as 0 (`15` = `15.0.0`). A version with a non-numeric part cannot be compared, and the check fails with `setup.fail.os-unknown`.
  - **R12** `disk-space` passes when the free bytes on the data folder's volume are at least `minFreeDiskBytes`. An error reading them fails the step with the OS error.
  - **R13 (manual)** The app is usable during setup. Setup is a page, never a modal, and the first launch opens on it.
  - **R14 (manual)** Settings → Setup lists every step with its state, Retry or Skip on a failed step, and Run again on a done or skipped step.

**Fixture format,** `shared/fixtures/setup/<name>.json`:

```json
{
  "rules": ["R1", "R2"],
  "maxParallel": 2,
  "steps": [{"id": "a", "needsUser": false, "dependsOn": []}],
  "saved": {"a": "done"},
  "expectError": false,
  "trace": [
    {"event": {"type": "start"},
     "effects": [{"type": "startStep", "id": "b"}],
     "states": {"a": "done", "b": "running"}}
  ]
}
```

- **Event types:** `start`; `finished` (`id`); `failed` (`id`, `reason`); `userCompleted` (`id`); `userSkipped` (`id`); `retry` (`id`); `rerun` (`id`).
- **State names:** `pending`, `running`, `waitingForUser`, `done`, `failed`, `skipped`.
- **Details:**
  - `saved` may be `null`.
  - Effects are compared in order.
  - `states` lists every step after the event.
  - A trace may end with `"complete": true` or `false`.
  - When `expectError` is true, `trace` is empty and creating the runner must fail.

**Fixture files:**

| File | Rules | What it pins |
|---|---|---|
| `parallel-start.json` | R1, R8 | 4 automatic steps with `maxParallel` 2: 2 start, then each `finished` starts the next; complete at the end |
| `dependencies.json` | R2 | a depends on b and c; it starts only after both finish |
| `user-card.json` | R3 | an automatic step and a card start together; finishing the automatic step doesn't touch the card; `userCompleted` completes it |
| `failure-retry.json` | R4 | a failed step keeps its reason and its dependent stays pending; `retry` restarts it |
| `skip-cascade.json` | R5, R8 | skipping a failed step skips its transitive dependents; setup is complete |
| `rerun.json` | R6 | `rerun` of a done step resets its dependents and starts it |
| `restart-mid-step.json` | R7 | saved `{a: done, b: running, c: failed, z: done}`, with z no longer defined: a stays done, b and c become pending and start, z is dropped |
| `ignores-stray-events.json` | R9 | `finished` for a skipped step, `retry` for a done step, `userCompleted` for an automatic step, an unknown id: each produces no effect and no change |
| `invalid-definitions.json` | R10 | three cases: unknown dependency, duplicate id, cycle. Each `expectError: true`, split into three files `invalid-*.json` if one file can't hold three definitions |
| `versions.json` | R11 | the `cases` listed below |

The `versions.json` cases, each `{"actual", "min", "result"}`:
- `10.0.22631` ≥ `10.0.22000` → true
- `10.0.9999` ≥ `10.0.22000` → false
- `15` ≥ `15.0` → true
- `15.0.1` ≥ `15.1` → false
- `26.0` ≥ `15.0` → true
- `abc` ≥ `15.0` → null
- `15.x` ≥ `15.0` → null
- `""` ≥ `15.0` → null

- [ ] **Step 1: Write the spec, config and fixtures** exactly as above. Set `pending.json` to `{"setup": ["windows", "mac"]}`.
- [ ] **Step 2: Run the check.** `python tools/delia.py docs --write`, then `python tools/delia.py check`. Expected: it passes.
  - The setup rules are untagged until Task 6, so the `rules` step skips any spec whose fixture area is pending on every platform. A spec's fixture area is the folder in `shared/fixtures/` with the same name as the spec's file stem.
  - Implement that one exception in `rules.py`, with the test `test_rules_of_fully_pending_area_are_not_required`.
- [ ] **Step 3: Commit.** Message: `Specify the guided setup and add its shared fixtures`. Push.

### Task 6 [Windows]: `delia-core`, the setup runner and the version check in Rust

**Files:**
- Create:
  - `apps/windows/Cargo.toml` (a workspace with members `crates/delia-core`, `crates/delia-store`, `shell`)
  - `apps/windows/rust-toolchain.toml`
  - `apps/windows/crates/delia-core/{Cargo.toml, src/lib.rs, src/setup.rs, src/version.rs, tests/fixtures.rs}`
  - `docs/architecture/overview.md`, `docs/architecture/dependencies.md`
- Modify: `shared/fixtures/pending.json` (remove `windows` from `setup`).

**Interfaces (Produces):**

```rust
// delia_core::setup
pub struct StepDef { pub id: String, pub needs_user: bool, pub depends_on: Vec<String> }
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum StepState { Pending, Running, WaitingForUser, Done, Failed(String), Skipped }
pub enum SetupEvent { Start, Finished(String), Failed(String, String), UserCompleted(String), UserSkipped(String), Retry(String), Rerun(String) }
#[derive(Debug, PartialEq, Eq)]
pub enum SetupEffect { StartStep(String) }
pub struct SetupRunner { /* private */ }
impl SetupRunner {
    pub fn new(steps: Vec<StepDef>, max_parallel: usize, saved: &std::collections::BTreeMap<String, StepState>) -> Result<SetupRunner, String>;
    pub fn handle(&mut self, event: SetupEvent) -> Vec<SetupEffect>;
    pub fn states(&self) -> Vec<(String, StepState)>; // definition order
    pub fn is_complete(&self) -> bool;
}
// delia_core::version
pub fn version_at_least(actual: &str, min: &str) -> Option<bool>;
```

`delia-core` has no dependencies outside dev-dependencies: `serde_json` and `serde` are used only by the fixture test.

- [ ] **Step 1: Write the failing test** `apps/windows/crates/delia-core/tests/fixtures.rs`:
  - It reads every file in `../../../../shared/fixtures/setup/` (from `env!("CARGO_MANIFEST_DIR")`).
  - For each file it builds the runner and replays the trace, asserting effects, states and `complete` per event. On `expectError` it asserts that `new` returns `Err`.
  - It runs `versions.json` through `version_at_least`.
  - Tag line: `// spec: setup R1 R2 R3 R4 R5 R6 R7 R8 R9 R10 R11`.
- [ ] **Step 2: Run it; it fails.** Run `cargo test -p delia-core --locked` from `apps/windows/`. Expected: a compile error, because the types don't exist yet.
- [ ] **Step 3: Implement `setup.rs` and `version.rs`.** Keep the states in definition order (a `Vec`), with the dependency graph checked in `new` (R10: unknown dependency, duplicate id, cycle via depth-first search).
- [ ] **Step 4: Run it; it passes.** Then remove `windows` from `pending.json`.
- [ ] **Step 5: Write the architecture docs and run the checks.**
  - `docs/architecture/overview.md` covers what exists after phase 0: the layout, the modules present (core, store, shell or app), and the dependency rules from the design's §6.2. The roadmap lives in `plans/`.
  - `docs/architecture/dependencies.md` gets its first rows.
  - Then run `python tools/delia.py docs --write && python tools/delia.py check`; it passes.
- [ ] **Step 6: Commit.** Message: `Add the setup step runner and version check in Rust, run on the shared fixtures`. Push.

### Task 7 [Windows]: `delia-store`: the data folder, atomic writes, the clock and the setup state

**Files:**
- Create: `apps/windows/crates/delia-store/{Cargo.toml, src/lib.rs, src/data_dir.rs, src/atomic.rs, src/setup_state.rs, src/disk.rs}`.
- Modify: `docs/architecture/overview.md`.

**Interfaces (Produces):**

```rust
pub struct DataDir { /* root */ }
impl DataDir {
    pub fn system() -> std::io::Result<DataDir>;           // <env LOCALAPPDATA>\<identifier from shared/config/app.json>, created; missing env var -> Err
    pub fn at(root: std::path::PathBuf) -> std::io::Result<DataDir>; // created; for tests
    pub fn root(&self) -> &std::path::Path;
}
pub fn write_atomic(path: &std::path::Path, bytes: &[u8]) -> std::io::Result<()>; // temp file in same dir, fsync, rename
pub fn now_ms() -> i64;
pub fn load_setup_state(dir: &DataDir) -> std::collections::BTreeMap<String, delia_core::setup::StepState>;
pub fn save_setup_state(dir: &DataDir, states: &[(String, delia_core::setup::StepState)]) -> std::io::Result<()>;
pub fn free_bytes(path: &std::path::Path) -> std::io::Result<u64>;
```

- **The file:** `setup-state.json` holds `{"version": 1, "steps": {"<id>": "done" | "skipped"}}`. Only done and skipped steps are saved.
- **Loading:**
  - A missing file gives an empty map.
  - An unreadable or invalid file is renamed to `setup-state.json.bad` (replacing any earlier `.bad`) and gives an empty map.
- **Free space** is read with `GetDiskFreeSpaceExW` on Windows.

- [ ] **Step 1: Write the failing tests,** inline as `#[cfg(test)]`, using a temporary folder:
  - `saves_only_done_and_skipped_and_reloads_them`
  - `corrupt_state_is_moved_aside_and_setup_starts_fresh`: `{` in the file → empty map and `setup-state.json.bad` exists (tag `// spec: setup R7`)
  - `atomic_write_replaces_whole_file`
  - `free_bytes_of_data_folder_is_positive`
  - `data_dir_under_unwritable_parent_is_an_error`: a root path under a file, not a folder → `Err`
- [ ] **Step 2: Run them; they fail.** Run `cargo test -p delia-store --locked`.
- [ ] **Step 3: Implement.** The identifier comes from `include_str!` of `shared/config/app.json`, parsed with `serde_json`.
- [ ] **Step 4: Run them; they pass,** then run `python tools/delia.py check`.
- [ ] **Step 5: Commit.** Message: `Add the Windows data folder, atomic writes and saved setup state`. Push.

### Task 8 [Windows]: The Windows app: tray, main window, pages and the guided setup

**Files:**
- Create:
  - `apps/windows/package.json` (scripts: `dev`, `build`, `test`, `check`, `tauri`)
  - `apps/windows/.nvmrc`, `apps/windows/vite.config.ts`, `apps/windows/tsconfig.json`
  - `apps/windows/ui/index.html`
  - `apps/windows/ui/src/{main.ts, App.svelte}`
  - `apps/windows/ui/src/pages/{Home,Notes,Settings,Setup}.svelte`
  - `apps/windows/ui/src/lib/setup.ts`
  - `apps/windows/ui/tests/setup.test.ts`
  - `apps/windows/shell/{Cargo.toml, build.rs, tauri.conf.json, capabilities/default.json, src/main.rs, src/lib.rs, src/setup.rs, src/tray.rs}`
  - `docs/platforms/windows.md`
- Modify: `docs/architecture/overview.md`, `docs/architecture/dependencies.md`, `AGENTS.md` (the Windows commands).

**Interfaces:**
- **Consumes:** Task 6 (`SetupRunner`, `version_at_least`), Task 7 (`DataDir`, state, `free_bytes`), Task 3 (`strings.ts`, `strings.rs`).
- **Produces, Tauri commands** (thin; each returns the new `Vec<StepView>`):
  - `setup_view()`
  - `setup_retry(id: String)`
  - `setup_skip(id: String)`
  - `setup_rerun(id: String)`
  - `setup_card_done(id: String)`

  Every change also emits the event `setup-changed`.
- **`StepView`:** `#[derive(Serialize)] #[serde(rename_all = "camelCase")] struct StepView { id: String, state: String /* fixture state names */, reason: Option<String>, needs_user: bool }`.
- **`ui/src/lib/setup.ts`:**
  - `export function progress(steps: StepView[]): { done: number; total: number; complete: boolean }`. Done counts done and skipped steps (R8).
  - `export function actions(step: StepView): ("retry" | "skip" | "runAgain")[]`:
    - failed → `["retry", "skip"]`
    - `waitingForUser` → `["skip"]`
    - done or skipped → `["runAgain"]`
    - otherwise `[]`

**Behaviour:**
- **Window and tray:**
  - Single instance (`tauri-plugin-single-instance`). A second launch focuses the window.
  - The main window opens hidden. Closing it hides it.
  - The tray icon is the brand's solid tray art (see Brand below). Its menu has `tray.open` and `tray.quit`, and a left click opens the window.
- **Startup:** `DataDir::system()`. If it fails, show a native error dialog with `error.data-folder` (the path and the OS error), then exit with code 1.
- **Setup steps:** the shell runs the effects:
  - `os-version` compares the version from `RtlGetVersion` (`10.0.<build>`) with `minVersions.windows`, and reports `setup.fail.os` or `setup.fail.os-unknown`.
  - `disk-space` calls `free_bytes(data_dir)` and reports `setup.fail.disk`, with sizes formatted in GB to one decimal.
  - Each step runs on a background thread. Setup state is saved after every event.
- **Launch:** if setup is not complete, the window is shown on the Setup page. Otherwise it stays hidden in the tray.
- **Pages:** a sidebar with Home, Notes, Settings and Setup, all usable at any time.
  - Home: `setup.progress` until complete.
  - Notes: `notes.empty`.
  - Settings: a Setup section listing each step with its state, reason and the `actions()` buttons (R13, R14).
- **Brand,** from the committed kit (`docs/brand/identity.md`, `docs/brand/colours.md`):
  - **App icon:** `bundle.icon` in `tauri.conf.json` lists `shared/brand/icons/windows/Delia.ico` by its path relative to `apps/windows/shell/`. Nothing is generated or copied.
  - **Tray icon:** `src/tray.rs` embeds `delia-tray-solid-<size>.png` from `shared/brand/tray/` for 16, 20, 24, 32, 40, 48 and 64 px with `include_bytes!`.
    - `fn tray_icon_px(scale: f64) -> u32` picks the size for the primary monitor's scale: 1.0 → 16, 1.25 → 20, 1.5 → 24, 2.0 → 32, 2.5 → 40, 3.0 → 48, 4.0 → 64. Between two steps it takes the larger; below 1.0 it is 16 and above 4.0 it is 64.
    - The art is black. When `SystemUsesLightTheme` under `HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize` is 0 or missing, `fn invert_rgb(rgba: &mut [u8])` inverts the colour channels and keeps alpha, so the icon is white on a dark taskbar.
    - Scale and theme are read at startup, marked `shortcut: a DPI or theme change shows after a restart; phase 5 owns the tray states`.
  - **Colours:** the UI imports `shared/brand/tokens/delia-colours.css` at build time and sets `data-theme` on `<html>` from `prefers-color-scheme`, following changes.

- [ ] **Step 1: Write the failing test** `ui/tests/setup.test.ts` (`node --test`):
  - `progress` counts done + skipped and sets `complete` only when every step is done or skipped (`spec: setup R8`).
  - `actions` returns exactly the arrays above for each state. Tag the file `// spec: setup R8`.
  - In `src/tray.rs`, the Rust tests `tray_icon_px_follows_the_dpi_table` (1.0 → 16, 1.25 → 20, 1.75 → 32, 2.0 → 32, 0.5 → 16, 5.0 → 64) and `invert_rgb_keeps_alpha` (`[0, 0, 0, 255, 0, 0, 0, 0]` → `[255, 255, 255, 255, 255, 255, 255, 0]`).
- [ ] **Step 2: Run it; it fails.** Run `npm test` from `apps/windows/`. Expected: the module is not found.
- [ ] **Step 3: Implement the shell, `setup.ts` and the pages,** as described above. Pin every new dependency per the Global Constraints, and add a row for each to `dependencies.md`.
- [ ] **Step 4: Run the checks:**
  - `npm test` passes.
  - `npx svelte-check` reports 0 errors.
  - `npm run build` exits 0.
  - `cargo test --workspace --locked` passes.
  - `npm run tauri build -- --debug --no-bundle` exits 0.
  - `python tools/delia.py check` passes.
- [ ] **Step 5: Run check (no desktop input):**
  1. Start `apps/windows/shell/target/debug/delia.exe` with `LOCALAPPDATA` pointed at an empty temporary folder.
  2. Within 10 s, a window titled `Delia` exists (UI Automation lookup by process id).
  3. `<tmp>/cloud.lazarev.delia/setup-state.json` contains `os-version` and `disk-space` as `done`.
  4. Take a screenshot of that window only, save it to `_prive/`, and look at it.
  5. Stop the process by its pid.
  6. Run it again with the same folder: no window appears within 10 s, because setup is complete.
  7. Stop it.
- [ ] **Step 6: Write `docs/platforms/windows.md`** (identity, data folder, tray and window behaviour, single instance, build commands) and update `AGENTS.md` with the Windows commands. Run `python tools/delia.py docs --write && python tools/delia.py check`.
- [ ] **Step 7: Commit.** Message: `Add the Windows app with tray, pages and the automatic guided setup`. Push.

### Task 9 [Windows]: CI

**Files:**
- Create:
  - `.github/workflows/shared.yml`, `.github/workflows/windows.yml`, `.github/workflows/mac.yml`
  - `docs/operations/ci.md`, `docs/operations/build.md`

**What each workflow does:**
- **`shared.yml`:**
  - Runs on every push and pull request, on `ubuntu-latest`.
  - Steps: `actions/checkout`, `actions/setup-python` (3.12), `python -m unittest discover -s tools/tests`, `python tools/delia.py check`.
- **`windows.yml`:**
  - Runs on push and pull request for the paths `apps/windows/**`, `shared/**` and `.github/workflows/windows.yml`, on `windows-latest`.
  - Steps:
    1. checkout
    2. `actions/setup-node` (with `node-version-file: apps/windows/.nvmrc`)
    3. the Rust toolchain from `rust-toolchain.toml`
    4. `npm ci`
    5. `npm test`
    6. `npx svelte-check`
    7. `cargo test --workspace --locked`
    8. `npm run tauri build -- --debug --no-bundle`

    Steps 4 to 8 run in `apps/windows`.
- **`mac.yml`:**
  - Runs on push to `main` for the paths `apps/mac/**`, `shared/**` and `.github/workflows/mac.yml`, and on `workflow_dispatch`. The runner is `macos-15`.
  - Steps:
    1. checkout
    2. `swift test` for `apps/mac/Packages/DeliaCore` and `apps/mac/Packages/DeliaKit`
    3. install XcodeGen from its pinned release zip, with the sha256 checked
    4. `xcodegen --spec apps/mac/project.yml`
    5. `xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug build CODE_SIGNING_ALLOWED=NO`
  - Until Task 12 lands, the job's first step exits 0 when `apps/mac/project.yml` doesn't exist, with a log line saying so. Task 12 removes that step.
- **All workflows:** actions are pinned by SHA, and `permissions: contents: read`.

- [ ] **Step 1: Write the workflows and docs.**
  - `ci.md` covers what runs where and why the Mac CI runs only on `main` (private repo, macOS minutes cost 10×).
  - `build.md` covers how to build each app locally.
- [ ] **Step 2: Push, and check that `shared.yml` and `windows.yml` pass on `phase-0`.** Run `gh run list --branch phase-0 --limit 5`, then `gh run view <id>`. Both must show `completed success`.
- [ ] **Step 3: Commit (with the docs) and push.** Message: `Add CI for the shared checks and both apps`.

### Before Tasks 10–12: what changed while the Windows side was built

`docs/specs/setup.md` and the fixtures are the authority; where this plan's Tasks 10–12 differ, they win. The changes the Mac side must mirror:
- **Rules:** R4 (a failed step's freed slot starts the next eligible step), R6 (a rerun also resets skipped prerequisites, re-skips steps that still depend on a skipped step, and is refused while any step it would reset is running), R7 (an unreadable saved state counts as none; dependents of a skipped step are skipped at load), R10 (`maxParallel` below 1 is rejected). R12 is pinned in Rust by a pure `enough_disk(free, min)` test; give `DeliaCore` the same function and test.
- **Fixtures:** 18 files now. A trace step may carry `"reasons": {"<id>": "<text>"}` for every failed step. The Rust replay is strict, and the Swift one must be too: unknown keys on events and effects are rejected, every `versions.json` case needs `result`, `versions.json` must be seen, and an empty trace fails.
- **Strings:** accessors are functions (`S.trayOpen()`). `python tools/delia.py strings` generates the Swift accessors of every key in `shared/strings/catalog.json`, the Phase 1 keys included. `shared/strings/pending-usage.json` does not exist, and `check` already requires every catalog key to be used. A key counts as used when any source file under `apps/` uses its accessor, so the Windows sources already cover every key.
- **CI:** `mac.yml`'s gate is a step that writes an output, and the five later steps check it with `if:`. Task 12 deletes the gate step and all five `if:` lines.
- **Saved state:** `docs/specs/setup.md` "Saved state" describes the file, including the `.bad` rule for any version other than 1.

### Task 10 [Mac]: `DeliaCore` in Swift, on the same fixtures

**Files:**
- Create:
  - `apps/mac/Packages/DeliaCore/Package.swift` (swift-tools-version 6.0, platform macOS 15)
  - `apps/mac/Packages/DeliaCore/Sources/DeliaCore/{SetupRunner.swift, Version.swift}`
  - `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/FixtureTests.swift`
- Modify:
  - `shared/fixtures/pending.json` (remove `mac`; delete the `setup` entry)
  - `docs/architecture/overview.md`

**Interfaces (Produces):** the same model as Task 6, in Swift:

```swift
public struct StepDef: Sendable { public let id: String; public let needsUser: Bool; public let dependsOn: [String] }
public enum StepState: Equatable, Sendable { case pending, running, waitingForUser, done, failed(String), skipped }
public enum SetupEvent: Sendable { case start, finished(String), failed(String, String), userCompleted(String), userSkipped(String), retry(String), rerun(String) }
public enum SetupEffect: Equatable, Sendable { case startStep(String) }
public struct SetupRunner: Sendable {
    public init(steps: [StepDef], maxParallel: Int, saved: [String: StepState]) throws
    public mutating func handle(_ event: SetupEvent) -> [SetupEffect]
    public var states: [(String, StepState)] { get }   // definition order
    public var isComplete: Bool { get }
}
public func versionAtLeast(_ actual: String, _ min: String) -> Bool?
```

- [ ] **Step 1: Write the failing test** `FixtureTests.swift`:
  - It finds the repo root from `#filePath` and reads `shared/fixtures/setup/*.json`, decoding them with `Codable` structs private to the test.
  - It replays every trace exactly as Task 6 does, and runs `versions.json`.
  - Tag: `// spec: setup R1 R2 R3 R4 R5 R6 R7 R8 R9 R10 R11`.
- [ ] **Step 2: Run it; it fails.** Run `swift test --package-path apps/mac/Packages/DeliaCore`. Expected: the build fails because the types are missing.
- [ ] **Step 3: Implement** `SetupRunner.swift` and `Version.swift`, mirroring Task 6's behaviour, with no Foundation-only shortcuts that change the semantics.
- [ ] **Step 4: Run it; it passes.** Remove the `setup` entry from `pending.json`, then run `python3 tools/delia.py check`; it passes.
- [ ] **Step 5: Commit.** Message: `Add the setup step runner and version check in Swift, run on the shared fixtures`. Push to `phase-0`.

### Task 11 [Mac]: `DeliaKit/Store`

**Files:**
- Create:
  - `apps/mac/Packages/DeliaKit/Package.swift` (it depends on `../DeliaCore`)
  - `apps/mac/Packages/DeliaKit/Sources/DeliaKit/Store/{DataDir.swift, AtomicWrite.swift, Clock.swift, SetupStateStore.swift, Disk.swift}`
  - `apps/mac/Packages/DeliaKit/Tests/DeliaKitTests/StoreTests.swift`
- Modify: `docs/architecture/overview.md`.

**Interfaces (Produces):** mirrors Task 7.
- `DataDir.system() throws -> DataDir`: the Application Support folder plus the identifier from a copy of `shared/config/app.json` that the package carries as a resource.
  - `python3 tools/delia.py config --write` makes the copy at `apps/mac/Packages/DeliaKit/Sources/DeliaKit/Resources/app.json`.
  - `check`'s `config` step verifies it is identical.
- `DataDir.at(_ root: URL) throws -> DataDir`.
- `writeAtomic(_ data: Data, to url: URL) throws`.
- `nowMs() -> Int64`.
- `loadSetupState(_ dir: DataDir) -> [String: StepState]` and `saveSetupState(_ dir: DataDir, _ states: [(String, StepState)]) throws`, with the same file format and the same `.bad` rule as Task 7.
- `freeBytes(_ url: URL) throws -> Int64`, from `volumeAvailableCapacityForImportantUsageKey`.

- [ ] **Step 1: Write the failing tests** with the same names and cases as Task 7, in camelCase:
  - `savesOnlyDoneAndSkippedAndReloadsThem`
  - `corruptStateIsMovedAsideAndSetupStartsFresh`, tagged `spec: setup R7`
  - `atomicWriteReplacesWholeFile`
  - `freeBytesOfDataFolderIsPositive`
  - `dataDirUnderAFileIsAnError`
- [ ] **Step 2: Run them; they fail.** Run `swift test --package-path apps/mac/Packages/DeliaKit`.
- [ ] **Step 3: Implement.** Add `config --write` and the copy check to `tools/delialib/config.py`, with the test `test_app_json_copy_is_checked` in `tools/tests/test_config.py`.
- [ ] **Step 4: Run them; they pass,** then run `python3 tools/delia.py check`.
- [ ] **Step 5: Commit.** Message: `Add the Mac data folder, atomic writes and saved setup state`. Push.

### Task 12 [Mac]: The Mac app: menu bar, main window, pages and the guided setup

**Files:**
- Create:
  - `apps/mac/project.yml` (XcodeGen; target `Delia`, macOS 15.0, `PRODUCT_BUNDLE_IDENTIFIER: cloud.lazarev.delia`, `LSUIElement: true`, local packages DeliaCore and DeliaKit, `configFiles` → `Base.xcconfig`)
  - `apps/mac/Base.xcconfig` (holds `#include? "Signing.xcconfig"`)
  - `apps/mac/Signing.example.xcconfig` (`DEVELOPMENT_TEAM = <your team id>`; `CODE_SIGN_STYLE = Automatic`)
  - `apps/mac/App/{DeliaApp.swift, AppState.swift}`
  - `apps/mac/App/Setup/{SetupController.swift, SetupPage.swift}`
  - `apps/mac/App/Pages/{HomePage.swift, NotesPage.swift, SettingsPage.swift}`
  - `docs/platforms/mac.md`
- Delete: the gate step "Check that the Mac project exists" (`id: project`) in `mac.yml`, and the `if:` line of each later step.
- Modify: `AGENTS.md` (the Mac commands), `docs/architecture/overview.md`.

**Behaviour:** mirrors Task 8.
- **Menu bar and window:**
  - `MenuBarExtra` whose label is the brand's solid tray art: `delia-tray-solid-18.png` and `delia-tray-solid-18@2x.png` from `shared/brand/tray/`, bundled as resources and loaded into one `NSImage` of 18 × 18 points with `isTemplate = true`. Its menu holds `S.trayOpen` and `S.trayQuit`.
  - A `Window` with id `main`. It has a sidebar with Home, Notes, Settings and Setup, and the same page content as Windows.
  - While the window is open, the activation policy is `.regular`. When it closes, it goes back to `.accessory`.
- **Startup:** if `DataDir.system()` fails, show an `NSAlert` with `S.errorDataFolder(path, error)` and terminate.
- **`SetupController`** (`@MainActor`, `ObservableObject`):
  - It owns the `SetupRunner`.
  - It runs the effects in `Task`s:
    - `os-version` uses `ProcessInfo.processInfo.operatingSystemVersion` formatted as `major.minor.patch`, compared with `minVersions.macos`.
    - `disk-space` uses `freeBytes(dataDir)`.
  - It saves the state after every event.
  - On launch, if setup is not complete, it opens the window on Setup.
- **Icon:** `shared/brand/icons/macos/Delia.icns`, bundled as a resource through `project.yml`, with `CFBundleIconFile: Delia`. Nothing is generated or copied.
- **Signing:** the owner copies `Signing.example.xcconfig` to `Signing.xcconfig` (git-ignored) with their personal team id. Without it, the build is unsigned and still runs locally.

- [ ] **Step 1: Generate and build.** `xcodegen --spec apps/mac/project.yml`, then `xcodebuild -project apps/mac/Delia.xcodeproj -scheme Delia -configuration Debug build` succeeds. Then `python3 tools/delia.py check` passes, with every string key used.
- [ ] **Step 2: Run check on the Mac (no desktop input):**
  1. Launch the built app with `HOME` unchanged.
  2. The window `Delia` appears on Setup, and both steps show Done within 10 s (screenshot the window with `screencapture -l <windowid>`, saved under `_prive/`).
  3. `~/Library/Application Support/cloud.lazarev.delia/setup-state.json` holds both steps as `done`.
  4. Quit from the menu-bar menu, by the owner or via AppleScript `quit app "Delia"`.
  5. Relaunch: no window appears.
- [ ] **Step 3: Write `docs/platforms/mac.md`** (identity, data folder, activation policy, signing setup, build commands) and the `AGENTS.md` Mac commands. Run `python3 tools/delia.py docs --write && python3 tools/delia.py check`.
- [ ] **Step 4: Commit.** Message: `Add the Mac app with menu bar, pages and the automatic guided setup`. Push. Then run `gh workflow run mac.yml --ref phase-0` and check that the run succeeds.

### Task 13 [Owner]: Ask IT about Google Calendar access

This is not code. It has to happen now, because phase 3 depends on the answer.

- [ ] Send IT the request in `docs/operations/google-calendar-access.md` ("Request to send to IT").
- [ ] Record the answer in `plans/delia-design.md` §7.2, in one line.

### Task 14 [Windows]: Finish phase 0

- [ ] **Step 1: Run the checks on both hosts.**
  - Windows: `python tools/delia.py check`, `npm test`, `cargo test --workspace --locked`, and a debug build. CI is green on `phase-0` for `shared` and `windows`, and the `mac` dispatch run succeeded.
- [ ] **Step 2: Whole-branch review** by a fresh reviewer against `plans/delia-design.md` and this plan.
- [ ] **Step 3: Open the pull request** `phase-0` → `main` with a summary and the check results. Merging needs the owner's go-ahead.
- [ ] **Step 4: Trim the plans.** After the merge, delete this plan from `plans/`; git keeps it. Update `plans/README.md`.
