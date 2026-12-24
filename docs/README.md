# Delia docs

Every doc in this repository, one line each: its title and what it covers.

## specs

- [Ask anything](specs/ask.md) — Ask about one call or the saved calls, or prepare a brief before a meeting. Start in `apps/windows/crates/delia-core/src/ask.rs`.
- [Calendar](specs/calendar.md) — Follow calendar connection, event selection, reminders, and the event attached to a note. Start in `shared/config/calendar.json` and `shared/config/calendar-mac.json`.
- [Collections](specs/collections.md) — Organize notes automatically, move them manually, and assign summary templates. Start in `apps/windows/crates/delia-core/src/collections.rs`.
- [Meeting detection](specs/detection.md) — Understand when Delia notices a meeting, offers to record, or stops recording. Start in `apps/windows/crates/delia-core/src/detection.rs`.
- [Filler words](specs/fillers.md) — Hide filler words in the displayed transcript and export without losing the saved transcript. Start in `apps/windows/crates/delia-core/src/fillers.rs`.
- [Import audio or video](specs/import.md) — Turn an existing audio or video file into a transcribed note. Start in `apps/windows/crates/delia-core/src/import.rs`.
- [Speaker insights](specs/insights.md) — Read per-speaker talk time, pace, and other estimates from a ready transcript. Start in `apps/windows/crates/delia-core/src/insights.rs`.
- [Highlights](specs/marks.md) — Highlight a transcript line, add a comment, and include it in an export. Start in `apps/windows/crates/delia-store/src/marks_file.rs`.
- [Local MCP server](specs/mcp.md) — Connect an AI app to Delia's saved calls through a local read-only interface. Start in `apps/windows/crates/delia-mcp/`.
- [Model downloads](specs/models.md) — Download, verify, and retry each platform's speech models during setup, and the file the engine On this PC, or On this Mac, writes with after it. Start in `shared/config/models.json`.
- [Note file](specs/note.md) — Understand note states, saved fields, editing, and Markdown export. Start in `apps/windows/crates/delia-store`.
- [People and the meeting](specs/people.md) — Track attendees, agenda, and calendar details without confusing them with speaker labels. Start in `apps/windows/crates/delia-store/src/meeting_file.rs`.
- [Playback](specs/playback.md) — Play retained audio, seek from transcript lines, and save a clip. Start in `apps/windows/crates/delia-core/src/playback.rs`.
- [Recording and transcription](specs/recording.md) — Follow captured audio through the recorder, transcription queue, and ready note. Start in `apps/windows/crates/delia-audio/` and `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/`.
- [Search](specs/search.md) — Find notes by words, people, dates, or collections and clear the filters. Start in `apps/windows/crates/delia-core/src/search.rs` and `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Search.swift`.
- [Guided setup](specs/setup.md) — Complete the first-run checks without losing access to the rest of the app. Start in `apps/windows/crates/delia-core/src/setup.rs`.
- [Shortcuts](specs/shortcuts.md) — Use and change recording shortcuts, and troubleshoot key conflicts. Start in `apps/windows/crates/delia-core/src/shortcut.rs`.
- [Speech to text](specs/speech.md) — Find the local speech engine, its inputs, timestamps, and known limits. Start in `shared/config/speech.json`.
- [Summary and follow-ups](specs/summary.md) — Generate summaries and follow-ups with the selected engine and template, on a click or by themselves for a ready note with its title, and run the engine On this PC, or On this Mac, on the computer itself. Start in `apps/windows/crates/delia-core/src/summary.rs`.
- [Updates](specs/updates.md) — Bring a newer Delia to a Windows PC or a Mac by itself, checked and without interrupting a call. Start in `apps/windows/shell/src/update.rs` or `apps/mac/App/Updates.swift`.
- [Vocabulary](specs/vocabulary.md) — Teach Delia how to write names and terms in new transcriptions. Start in `apps/windows/crates/delia-core/src/vocabulary.rs`.
- [Voice prints](specs/voice-prints.md) — Understand speaker grouping, saved voice prints, and unverified identity suggestions. Start in `apps/windows/crates/delia-core/src/voice.rs`.
- [Webhook](specs/webhook.md) — Send a ready note to a chosen destination and understand exactly what is shared. Start in `apps/windows/crates/delia-net/src/webhook.rs`.

## architecture

- [Shared configuration](architecture/configuration.md) — Find where a setting is defined, validated, and loaded on each platform. Start in `shared/config/`.
- [Dependencies](architecture/dependencies.md) — Find the pinned dependencies, toolchains, and system libraries behind each app. Start in `apps/windows/Cargo.toml`.
- [Architecture overview](architecture/overview.md) — Understand how each app turns captured audio into a note, and where to make a change. Start in `apps/windows/`, `apps/mac/` and `apps/linux/`.
- [Privacy and network](architecture/privacy.md) — Understand what stays local, what leaves the computer, and what triggers a request. Start in `apps/windows/crates/delia-net/` and `apps/mac/Packages/DeliaKit/Sources/DeliaNet/`.
- [Repository areas](architecture/repository.md) — Find the owner of a behavior, a shared contract, or a build and test tool. Start in `apps/windows`.
- [Storage](architecture/storage.md) — Find where notes, media, and settings live, and how each app writes them. Start in `apps/windows/crates/delia-store`.

## platforms

- [Linux](platforms/linux.md) — Build, package and validate the Linux Rust/Svelte app in `apps/windows/` with the native adapters and scripts in `apps/linux/`.
- [Mac](platforms/mac.md) — Run, troubleshoot, and verify Delia on Apple Silicon, including native capture and local speech. Start in `apps/mac/`.
- [Windows](platforms/windows.md) — Run, troubleshoot, and verify the Windows shell, Notes UI, tray, and capture. Start in `apps/windows/`.

## operations

- [Build](operations/build.md) — Build and package the Windows, Mac or Linux app. Start in `apps/windows/`, `apps/mac/` or `apps/linux/`.
- [CI](operations/ci.md) — Understand which checks GitHub runs, which are local, and how to read a result. Start in `.github/workflows/shared.yml`.
- [Calendar access](operations/google-calendar-access.md) — Connect a calendar on Windows, by Google sign-in or by private link, and identify access that needs an administrator. Start in `apps/windows/shell/src/calendar.rs`.
- [Host the server](operations/hosting.md) — Put Delia's website and update server on a Cloudflare account, under one address, by hand or as infrastructure code. Start in `site/wrangler.jsonc`.
- [The website](operations/site.md) — Change, check and publish Delia's one-page website. Start in `site/public/index.html`.
- [Troubleshooting](operations/troubleshooting.md) — Find the first failing stage in setup, recording, transcription, note storage, or integrations in `apps/windows/` and `apps/mac/`.
- [Give a version out](operations/updates.md) — Set up the update server once, then give each Windows or Mac version out with two commands. Start in `tools/release.py`.

## development

- [Getting started](development/getting-started.md) — Build the correct app, make a first change, and collect evidence for a pull request. Start in `apps/windows/scripts/check-all.mjs`.
- [Hardware tests](development/hardware-tests.md) — Choose a native capture, speech, energy, or device test and record what actually ran. Start in `apps/windows/crates`.
- [A tour of Delia](development/project-tour.md) — Follow a meeting from capture to a saved note and find the layer to change in `apps/windows/`, `apps/mac/`, and `shared/`.
- [Strings](development/strings.md) — Add or change a translated string without changing the wrong screen or platform. Start in `shared/strings/catalog.json`.
- [The delia.py tool](development/tools.md) — Pick the right repository check, generator, or measurement utility. Start in `tools/delia.py`.
- [Writing docs](development/writing-docs.md) — Write a current-state page and preserve stable, testable spec rules. Start in `tools/delialib/docs.py` and `tools/delialib/rules.py`.

## brand

- [Brand colours](brand/colours.md) — Use the shared light and dark palette and check text contrast. Start in `shared/brand/tokens/delia-colours.json`.
- [Brand identity](brand/identity.md) — Choose the mascot, icon, or wordmark asset for the surface you are designing. Start in `shared/brand/mascot/`.
- [Motion](brand/motion.md) — Use the mascot's motion references and the Windows window's motion tokens without losing reduced-motion behavior. Start in `shared/brand/mascot/` and `apps/windows/ui/src/app.css`.
- [Sounds](brand/sounds.md) — Read the sound recipes and distinguish the design from shipped audio. Start in `shared/brand/tokens/delia-sounds.json`.
