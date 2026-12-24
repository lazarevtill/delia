# A tour of Delia

Follow a meeting from capture to a saved note and find the layer to change in `apps/windows/`, `apps/mac/`, and `shared/`.

Linux reuses the complete Rust/Svelte app in `apps/windows/`, with native adapters for capture, desktop services and local AI. [Linux](../platforms/linux.md) describes packaging, checks and desktop limitations. The call-to-note flow below applies to all three platforms; the Rust recording and consent rules are shared by Windows and Linux.

## Follow one call

1. **Start.** The user presses Record, accepts a detection prompt, or has opted into supported automatic recording. The app opens or creates the note and starts the requested audio capture. The microphone and computer sound are distinct sources. [Meeting detection](../specs/detection.md) explains what can trigger a recording.
2. **Capture.** The native audio layer owns device and permission handling. Recording status and the app's live view present progress; neither a detected meeting nor a UI indicator proves that the wanted source produced usable audio. [Recording and transcription](../specs/recording.md) defines the source and queue behavior.
3. **Process.** Stop queues local speech recognition. On Windows, a recording a detection prompt or automatic recording started, or one started by hand that a call corroborated, also stops by itself once its meeting app's episode ends and no other meeting app holds the microphone, cut back to just after the app let go, and its note says so; the Mac does the same without the cut, once the computer's sound has gone quiet ([Meeting detection](../specs/detection.md) R5, [Note file](../specs/note.md) R25). Model readiness can leave a note waiting instead of failed; while a note is transcribed, its header and the sidebar show how far it is ([Note file](../specs/note.md) R24). Speech recognition creates words and their times; diarization groups voices. Automatic speaker labels are not verified identities. [Speech to text](../specs/speech.md) and [Voice prints](../specs/voice-prints.md) explain the distinction.
4. **Save and review.** The note store persists the transcript and user edits. A calendar invite can supply context, but invitees are not the same as people who actually spoke. You can search, annotate and export a note; replay requires retained audio. See [Note file](../specs/note.md) and [Storage](../architecture/storage.md).
5. **Act on the note.** Summaries, Ask and webhooks are separate actions with different inputs and destinations. The chosen engine also writes each ready note's summary, then its title, by itself until its switch in Settings › Summaries is turned off ([Summary and follow-ups](../specs/summary.md) R24 to R27), and the engine On this PC writes them on the PC itself, with llama.cpp's server and a model Delia downloads after setup; on the Mac, On this Mac, llama.cpp's server too, is the default with the memory for it, and Apple's on-device model on any other Mac (R28 to R30). A local MCP connection also lets an authorized client read the library and manage its own downstream use. See [Privacy](../architecture/privacy.md) before enabling anything that shares content.

If the input is a file rather than a live call, [Import](../specs/import.md) handles decoding before the same local speech stage. Importing video is not video call recording.

## Find the layer to change

| If the change is about… | Start here | Verify |
| --- | --- | --- |
| A rule shared by both apps | The feature spec and its shared fixtures, then the Rust and Swift rule implementations | Both apps agree on the same inputs, or document the pending platform |
| A button, display, or keyboard action | Windows Svelte UI or Mac Swift app; look at the relevant platform guide | The label, action, focus, and behavior when no data is available |
| Microphone, system sound, or OS permissions | The platform's native capture layer | Local device evidence separately from automated unit or mock tests |
| Lost edits or audio | The note/store boundary before changing a view | The right note ID, operation, saved bytes and retention behavior |
| A provider or calendar failure | The appropriate network or settings layer | What was sent, to whom, and what existing state was preserved |
| A model, language, or default | Shared config, each reader, or the localized string catalog | Saved overrides, both app paths, and regeneration if applicable |

[Architecture overview](../architecture/overview.md) explains which modules call which. [Repository areas](../architecture/repository.md) maps directories to responsibilities. [Getting started](getting-started.md) shows the first successful change and checks.

## Read status correctly

- **Implemented:** there is current source and a documented contract. The strongest verified behavior still depends on the checks actually run.
- **Tested locally or in CI:** record the exact command, commit and result. Shared CI runs the Python repository checks and the optimized GLib iterator regression on Linux. The Linux workflow builds and tests the desktop on x86_64 and ARM64; private audio, model, package and display checks are separately named. Backend-only checks do not open the app.
- **Needs device validation:** label it explicitly when a finding depends on a real permission prompt, a device, an installed build, or OS window behavior.
- **Planned:** use [Plans](../../plans/README.md). A future phase, prototype, or benchmark fixture is not a feature announcement.
