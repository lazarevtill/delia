<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="shared/brand/wordmarks/delia-horizontal-dark.png">
    <img src="shared/brand/wordmarks/delia-horizontal-light.png" alt="Delia" width="260">
  </picture>
</p>

<h1 align="center">Be present in the conversation.</h1>

<p align="center">
  Delia is a quiet meeting notetaker for Windows, Mac and Linux.<br>
  Record your conversations, get a transcript and turn them into notes you can come back to.
</p>

<p align="center">
  <strong>On-device transcription · No meeting bot · Open source</strong>
</p>

<p align="center">
  <a href="https://delia.lazarev.cloud">Website</a> ·
  <a href="#get-delia">Get Delia</a> ·
  <a href="#what-you-can-do">Features</a> ·
  <a href="#your-conversations-your-choice">Privacy</a> ·
  <a href="#getting-help">Help</a>
</p>

Most of us have been there: a useful conversation ends, and the next morning
you can't remember exactly what was agreed. Delia helps keep the important parts,
so you can focus on the people in front of you instead of writing everything down.

It works on your own computer, without inviting a recording bot into the meeting.

## Get Delia

**[Download Delia for Windows](https://delia.lazarev.cloud/download)**, or have a look at
[her website](https://delia.lazarev.cloud) first. On a Mac or on Linux, build her from the source for now. Delia is open source and in active
development.

| Your computer | What it needs | How to get Delia |
| --- | --- | --- |
| **Windows** | Windows 11, build 22000 or later, on a 64-bit Intel or AMD PC | [Download the installer](https://delia.lazarev.cloud/download), or [build it](docs/development/getting-started.md) |
| **Mac** | macOS 26 or later, with an Apple Silicon chip | [Build it](docs/platforms/mac.md) |
| **Linux** | x86_64 or ARM64, with glibc 2.39 or newer, or the GNOME 51 Flatpak | [Build it](docs/platforms/linux.md); [package formats and tested configurations](docs/platforms/linux.md#packages-and-compatibility) |

The Windows installer is unsigned, so Windows may warn you or block it. If it is
blocked, leave your security protections on and contact support or your IT team,
or wait for a signed installer. If Windows allows installation, no administrator
rights are needed. Once installed, Delia looks for a newer version once a day and
installs it the next time she starts; you can turn that off in Settings. Installing a
newer version over an old one keeps your recordings, notes and settings.

## What you can do

<p align="center">
  <img src="shared/brand/mascot/delia-ready.png" alt="Delia's quiet rounded triangle character" width="112">
</p>

**Stay focused.** Record microphone and computer audio without a meeting bot.
Delia can also notice supported meeting apps and offer to record. Manual recording
is available when automatic detection is not supported.

**Find the important parts later.** Local speech recognition turns conversations
into searchable notes. Search by words, people or dates; highlight passages,
write your own notes alongside the transcript, and revisit audio you chose to retain.
The speech model supports 25 European languages, including English, Russian and
Croatian. Mandarin and Cantonese use a separate local model once downloaded.
See [supported languages and limits](docs/specs/speech.md#what-the-user-sees).

On Apple Silicon, **Settings → Speaker labels → Download and use Nemotron**
adds a separate 102 MB download for faster [local speaker labeling](docs/platforms/mac.md#speaker-labels-with-nemotron).
The first use can take longer while the model loads. You can switch back or
remove the download at any time between runs. Always check who said what
before relying on automatic labels.

**Turn a conversation into something useful.** Generate a summary and action
items, draft a follow-up email, or ask a question about saved meetings.
Check the result and edit it before sharing. Local summary engines are the
default. To use your own Claude or OpenAI key, open **Settings → Summaries**.
Choosing a hosted engine can turn on automatic summaries for new calls.
Check the destination and automatic summaries switch before recording.
The switch uses the saved engine. For a new server, you can turn it off
before the first save. Checking a connection saves the address, model
and any new key, then sends a fixed message without call content.
At the provider's own address you can pick a model from the list and save
it. Open the address settings to type a different name. Provider API usage
is billed separately from a chat subscription.

**Bring earlier conversations along.** Import an existing audio or video file
to transcribe its audio. Export a note as Markdown, a simple text format you
can keep with your other notes.

**Use your notes with another AI assistant.** Choose Connect AI assistants in
the sidebar to find Claude Code, Codex, GitHub Copilot, Google Antigravity,
Claude, Grok Build (Cursor) and VS Code. With Copilot CLI installed, choose **GitHub Copilot →
Connect** to set up Copilot for VS Code and the terminal. Otherwise, use
**VS Code → Copy JSON** and merge the entry into your personal Copilot
configuration. For [Google Antigravity](https://antigravity.google/docs/mcp/),
choose **Copy JSON** and add `delia` under `mcpServers` in
`~/.gemini/config/mcp_config.json`. If you use the CLI, check
`agy mcp list` before running the command from **Google Antigravity → Copy command**.
Running it replaces any entry named `delia`.

Windows and Linux also offer this page under Settings › Sharing. On the
Mac the sidebar or Home opens Settings › AI apps. The local helper can read all ready saved calls,
but cannot edit notes or read audio. First-run setup offers this optional step;
opening or skipping it does not enable access. New installs start with access
off. Connected apps may send the text to their own AI provider; turn off saved
call access to prevent future helper reads.

On Mac and Windows, **ChatGPT Desktop → Copy request** enables access and
copies a request for [Plugin Creator](https://help.openai.com/en/articles/20001256-plugins-in-chatgpt).
In ChatGPT Desktop, open **Plugins → +** and install Plugin Creator if prompted.
Review the request before sending it. It includes Delia’s local path and no
call content. Your account or workspace may limit plugin creation.

**Record while speech models download.** Capture needs usable local storage and
at least one authorized audio source, not a downloaded speech model. Automatic
recording waits for the capture checks and your opt-in, and starts only for a
current detected call. Audio before a successful start is not recoverable by
Delia; saved recordings can wait for transcription locally.

**Know what is coming.** Connect a supported calendar to see meeting details
and prepare a brief from relevant earlier conversations. Calendar setup and
meeting detection depend on your platform.

### What a meeting note could look like

*Illustrative example, not an actual recording or screenshot.*

> **Project check-in**
>
> **Summary:** We agreed to simplify the onboarding flow and test it with a
> small group before expanding the rollout.
>
> **Next steps**
> - Maya: prepare the revised onboarding outline.
> - Alex: gather feedback from test participants.
>
> **Open question:** Which part should be ready for the next review?

Delia keeps the source conversation and the note together. You can check what
was actually said rather than trusting a generated summary on its own.

## Your first meeting

Once Delia is installed, or built from source:

1. Open Delia. Follow the first-run guidance and allow the microphone and
   computer-audio permissions you need. Speech models download during setup;
   you can still use the rest of the app while they prepare.
2. Let participants know you plan to record, obtain any required consent, and
   follow your organization’s recording rules. Start recording from Delia.
3. Stop when you're done. Delia transcribes the audio on your computer.
4. Open the ready note. Read the transcript, add your own thoughts, review the
   summary and action items if available, and export or copy what you need.

If a meeting was missed, try manual recording first. Delia records audio, not
the call's video. Setup, recording and playback behavior can vary by OS and device.

## Your conversations, your choice

Delia is designed to keep your conversations close to home.

- **Audio and transcription:** recording and speech recognition take place on your
  own computer. Retained audio and notes are stored locally.
- **Summaries:** the local summary engine is the default (On this PC on Windows
  and Linux; On this Mac on a Mac with 16 GB of memory or more, else Apple's
  on-device model). Availability depends on your device
  and model readiness. You can turn off automatic summaries.
- **Other AI services:** if you choose an external AI engine, it receives relevant
  transcript and note text when you request an answer or summary, and can receive
  it automatically when a note is ready while automatic summaries are enabled.
  Check the chosen destination in Settings before using it.
- **Optional connections:** model downloads, the update check and calendar
  connections require a network; a configured webhook sends note content on your action. An AI app
  you connect to Delia can independently send data to its provider.
- **No telemetry or analytics** in the app's documented network behavior.

Recording is local, but "local" is not the same as "every feature is offline."
Read the [Privacy and network guide](docs/architecture/privacy.md) for the exact
data, destinations and triggers.

## Getting help

- [Troubleshooting](docs/operations/troubleshooting.md) — setup, audio, transcription
  and integration problems.
- [Windows](docs/platforms/windows.md) · [Mac](docs/platforms/mac.md) ·
  [Linux](docs/platforms/linux.md) — platform-specific limitations and controls.
- [Report a problem](https://github.com/lazarevtill/delia/issues) — include the
  app version, operating system and observable error. Please do not share
  private audio, transcripts, credentials or note files.

## For developers

Delia is built as native macOS and shared Windows/Linux desktop applications.
The [project tour](docs/development/project-tour.md), [build guide](docs/operations/build.md),
[documentation index](docs/README.md) and [repository rules](AGENTS.md) cover
implementation, contribution and verification. Future work and open checks are in
[Plans](plans/README.md), not presented as shipped behavior.

Delia's code is licensed under the [MIT License](LICENSE). Her name, character, icons,
wordmarks and pictures are © Anatoly Lazarev, all rights reserved: see
[LICENSE-ASSETS.md](LICENSE-ASSETS.md). If you ship your own app from this code, give it its
own name and look.
