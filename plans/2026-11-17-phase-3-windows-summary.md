# Phase 3 on Windows: summary and follow-ups

**Goal:** a ready note gets a summary and one-click follow-ups from the engine the user chose (design §7.4), on a click only, with the user's notes as the backbone, and the local MCP server for saved calls.

**Spec:** `docs/specs/summary.md`, which grows a rule set per task below; the design is `plans/delia-design.md` §7.4 and §6.3.

## Global constraints

- **Only on a click:** a summary, a follow-up and the engine check. Nothing is sent by itself (AGENTS.md anti-goals).
- **What leaves the computer:** the title, My notes, the transcript and, for a follow-up, the summary, to the base URL the user set, and nothing else; attendees and the agenda join with the calendar (phase 4).
- **Keys:** only in Credential Manager, target `summary-<preset>.cloud.lazarev.delia`; never in `settings.json`, the log, an error, a fixture or the page, which learns only whether a key is saved.
- **The log:** the event, the failure code, the status and the duration; never a URL, a model name, a key, an engine's message or any note text.
- **Network:** no redirect is followed; `https`, or `http` only inside the user's network (R7); proxies and TLS as the model client has them.
- **Strings** through the catalog; prompt text is config (`shared/config/summary.json`), sent in English with the instruction to answer in the transcript's language.
- **Storage:** a note's summary lives in `notes/<id>/summary.json`, beside `note.json`, so the note schema and its fixtures, which the Mac reads, stay as they are.
- **The Mac:** `summary` is pending for the Mac in `shared/fixtures/pending.json` until its session builds it (with Apple Intelligence, `plans/delia-mac-design.md` §12, the first run's defaults).

## Tasks

1. **Rules and contract (done in this task's PR):** R1 to R7, the request builder in `delia-core`, the wire rules in `delia-net`, the fixtures `request.json`, `protocol.json`, `url.json`, the config.
2. **The client and the key:**
   - `delia-net`: a POST of a `WireRequest`, with no redirect and with connect and whole-request timeouts from `summary.json`. It returns the status and body for R6.
   - An agent that allows `http` only after R7 took the URL.
   - Tests against a fake server on `127.0.0.1`, including a redirect, a timeout and a body larger than the configured cap.
   - The shell's `credentials.rs`, through `CredWriteW`, `CredReadW` and `CredDeleteW`: a generic credential, local-machine persistence. Tested against a throwaway target.
   - New rules for the transport and the key.
3. **The summary file:** `delia-store` reads and writes `notes/<id>/summary.json`.
   - **Content:** `version` 1; `summary` as `{text, template, preset, model, createdMs}` or null; the latest answer of each follow-up.
   - **Writing:** atomic, as the note file is.
   - **Edge cases:** a file of a newer version is left alone and read as none; a broken one is set aside.
   - New rules and a `file/` fixture area.
4. **The runner and the commands:**
   - **Commands:**
     - the engine settings, saved in `settings.json` under `summary`: the preset, and each preset's base URL and model;
     - set and clear the key;
     - the engine check, a one-line request;
     - Write summary with a template;
     - a follow-up;
     - read a note's summary file.
   - **Runner:** one request at a time per note, with R3's parts in sequence. The page hears `summary-changed`.
   - **Docs in the same commit, since this is the first send:**
     - `docs/architecture/privacy.md` (the AI endpoint);
     - the AGENTS.md intro, which says no app generates summaries;
     - `storage.md` and the command table in `windows.md`.
5. **The pages:**
   - **Settings, Summaries section:**
     - the engine, from the seven presets, with the base URL and the model;
     - the key, a password field that never shows a saved key back;
     - Check.
   - **The note page:**
     - My notes and Enhanced;
     - Write summary with the template picker, and "Sends the transcript and your notes to <host>" under it;
     - progress, and the failure in plain words with the engine's message;
     - the summary rendered from a safe Markdown subset (headings, lists, task lists, emphasis; no HTML, no links that open by themselves);
     - the follow-ups with Copy.
   - **Checks:** screenshots on a hidden desktop against a fake engine on `127.0.0.1`.
6. **Export:** the Markdown export adds the summary after My notes. This changes note R4 and the export fixtures; the new case stays pending for the Mac.
7. **To-dos:** the summary's task list can be ticked on the note page, and the ticks are saved in `summary.json`.
8. **The local MCP server for saved calls:** its own spec first.
   - **Transport:** stdio.
   - **Access:** reads the notes folder read-only.
   - **Tools:** list, read and search calls.
   - **Setup:** each client's own install flow, with a command to copy; Delia never edits another program's files.
9. **Owner checks:** a live summary with the owner's own key for Claude, and one with a local Ollama. Until then, summaries are verified against the fake engine only.

## Review focus

- **A transcript far over the local limit:** a 3-hour call on a 24,000-character engine reads in parts and still gives one summary, or says it is too long, never a cut transcript.
- **An engine that never answers:** the runner ends at the timeout, the note stays as it was and Write summary works again.
- **A key typed with spaces or a line break:** the key is trimmed before it is stored, never shown back, and a failed save says so.
- **A base URL pasted with a trailing slash, `/v1` or `/chat/completions`:** taken as written when valid. The page says which endpoint a request goes to, so a doubled path is visible before the first send.
- **A note recorded while a summary of another note runs:** Record never waits for a summary, and a summary never takes a recording's decoder or slot.
