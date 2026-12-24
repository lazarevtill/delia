# On this Mac: Windows' built-in summary engine on the Mac

The Mac's design to port On this PC to the Mac: `apps/mac/App`, `shared/config/llama-server-mac.json`; open.

Design, 2026-12-03, for `main` at 2e779a61.

**Status:** all four pull requests are done, the last as the owner's ruling at the end has it (On this Mac is the default, and its file downloads by itself once setup's speech downloads have ended). One change to ruling 1: a settings file with no engine but an entry of Apple's model, which an earlier choice of Apple Intelligence, a Remove or Apple's switch wrote, keeps Apple's model, so no update undoes such a choice. The owner's checks are open.

## Why

The owner: "summary should be written the same way as on Windows — automatically too", and later, binding: "make same way as on win - all should be autoinstalled and configured best possible way for each hw and without anything while call running to avoid troubles and noises".

On the owner's Mac (a 16 GB Mac, macOS 26) Apple's model writes no Russian and is `modelNotReady`, so Russian calls never get a summary by themselves. Windows writes them with On this PC: llama.cpp's `llama-server` on loopback with Gemma 4 E4B, a file it downloads by itself (summary R28 to R30). This design ports that to the Mac as **On this Mac**.

## What was checked

- `llama-b12359-bin-macos-arm64.tar.gz`, downloaded into a scratch folder only: 16,907,811 bytes, sha256 `82b00abc740160e1b9980e6cc79c117345fa34af058c80e6c0a69aa8ddccde75`, both as given. Nothing in it was run.
- `llama-server` is a 49,984-byte arm64 Mach-O, `minos 13.3`, SDK 26.5, ad-hoc linker-signed, rpath `@loader_path` only. It loads `@rpath/libllama-server-impl.dylib` and the `.1.dylib` names of nine versioned libraries. Each of those libraries also has rpath `@loader_path` and links only within the set, apart from `/usr/lib` and `/System`. `/usr/lib/librdma.dylib` is linked weak. No libomp. The ggml backends are linked, not loaded with dlopen. The Metal shader source is embedded in `libggml-metal` (1,591 `kernel_` strings), so no `.metallib` resource is needed.
- These 11 files are all it needs, 31,556,856 bytes in total. The published name is the library's install name (the third column is sha256):

| Published name | From the tarball | Bytes | sha256 |
|---|---|---|---|
| `llama-server` | same | 49,984 | `685941b8df982e4e205fd20492f9aaa9418f2d1224ba3d311a686abd0edb0439` |
| `libllama-server-impl.dylib` | same | 10,016,120 | `1f027d62af4fb070413fe20b6e07e7c95520196592e58fceb2a2d84c6a992449` |
| `libllama-common.1.dylib` | `libllama-common.1.0.0.dylib` | 8,175,368 | `2a944a59202b6577e694b8d0feb7ecb00d0e48d66ebeb38d6df5d793b0e18aa0` |
| `libmtmd.1.dylib` | `libmtmd.1.0.0.dylib` | 1,728,064 | `6707bc4f3e7c403b9416a1a1f18a694de4bfab0fbdd81156c91e776aac883c29` |
| `libllama.1.dylib` | `libllama.1.0.0.dylib` | 3,806,816 | `dfc60f3c5001e4cd75fd09dca393c4f825dcce3856709ff0faed57344aab6215` |
| `libggml.1.dylib` | `libggml.1.0.0.dylib` | 60,016 | `7d3702e5e30ba6a7b342bee26496a018bc289d44c90c6c5627b75dd9862b2cde` |
| `libggml-cpu.1.dylib` | `libggml-cpu.1.0.0.dylib` | 959,168 | `d33d9aba808ea37e279cfc696fcaf4ba63a4133f6e7559748148c5b961d2a319` |
| `libggml-blas.1.dylib` | `libggml-blas.1.0.0.dylib` | 58,776 | `8bfc2b86400db027c4d85571e838c149bd09e66093d707405f9be37fd51bdccc` |
| `libggml-metal.1.dylib` | `libggml-metal.1.0.0.dylib` | 5,688,296 | `e6cca52435be9682e2473ffa43123549590710c0e8d586e3e12360de80097e7f` |
| `libggml-rpc.1.dylib` | `libggml-rpc.1.0.0.dylib` | 243,488 | `565efd05cd9960542218c74b6249db43d18d30c81331ee6ce151e692f0096146` |
| `libggml-base.1.dylib` | `libggml-base.1.0.0.dylib` | 770,760 | `27921afe159a36c5fdfd293da51beee0ae83587db99a8434241cd92fd4478e6a` |

- The tarball's `LICENSE` is MIT, "Copyright (c) 2023-2026 The ggml authors".
- The Mac app today:
  - The app is signed ad-hoc, or with the team in `Signing.xcconfig`, with no Hardened Runtime. Developer ID signing and notarization are not set up (mac.md, Signing).
  - The DMG is made by the owner's local DMG script. That script is untracked: it builds Release and checks the app with `codesign --verify --deep --strict`.
  - `delia-mcp` is already a nested executable, in `Contents/MacOS`.
  - Nothing on the Mac uses `NWPathMonitor` today.
  - A call reaches the automatic summaries through `auto?.callStarts()` and `auto?.callEnded()` in two places: `connectCall` (MeetingDetection.swift:371) and `recording.willStart` / `didBecomeIdle` (NotesLibrary.swift:419–420). The final transcription queue's own pause from #224 is `coordinator.callDetected`.

## Rulings

Each ruling gives the cost if it is wrong. The standing rule throughout: as automatic as possible, no decision asked of the user, and an explicit choice always wins.

### 1. Which engine writes (decided by the owner: mirror Windows)

**Ruling:**
- On a Mac with at least `download.minMemoryBytes` (16,000,000,000 bytes, as on Windows), nothing chosen means On this Mac.
  - Its file downloads by itself, and until the file is in place its runs wait, as Apple's model's do while it gets ready.
  - The engine never falls back to Apple's model meanwhile.
- On a Mac below that, On this Mac is not listed and nothing chosen stays Apple's model.
- Choosing Apple Intelligence from now on saves `apple` in `summaryEngine`, so it stays chosen. Today `choose` writes nil for Apple.
- An explicit choice of any engine wins.
- **A switch turned off stays off across the change.** A settings file with nothing chosen and Apple's automatic summaries turned off (`summaryAuto.apple.on` false) gets On this Mac's entry turned off too, `summaryAuto.delia` `{"on": false}`, in the first save after the update, before anything can run by itself; an upgrade test pins it (AGENTS.md: a switch turned off stays off).

This is simpler than Windows' `summaryDefaultPending` and `summaryUsePending`. Nothing switches the engine when the file lands: the default *is* On this Mac, and only its state changes.

**Why, by criterion:**
- **Quality:** Gemma writes Russian. It takes about an hour of call (60,000 characters) in one request, against Apple's 5,000.
- **Speed:** a summary in about a minute is likely. The owner measures it.
- **Energy and heat:** the graphics chip runs hard for that minute, more than Apple's model would. This never happens during a call (ruling 3).
- **Memory:** about 6 to 7 GB while the program runs, and none otherwise.
- **The owner's Russian calls:** fixed.
- **A Mac below the floor:** keeps today's behaviour.

**Cost if wrong:**
- English-only users on 16 GB trade Apple's lighter run for a heavier one. One choice of Apple Intelligence undoes that, and it sticks.
- A choice of Apple Intelligence saved before this version reads as nothing chosen, so it becomes On this Mac. Only the owner's builds exist, so this hits nobody else.
- On a first install, no summary is written until the 5.15 GB file lands.

### 2. Where the program lives, how it is built in and signed

**Ruling:**
- **Location:** the 11 files go in `Delia.app/Contents/Helpers/llama/` under their published names. There are no symlinks, so `@loader_path` resolves without touching the binaries.
- **Pin:** a new `shared/config/llama-server-mac.json` holds the release (`version` `b12359`, `published` 2026-11-13, `eligible` 2026-11-27), the tarball (name, URL, size, sha256), its folder `llama-b12359`, the `files` map above (`from`, `size`, `sha256`) and the run values (ruling 3).
- **Fetch:** `apps/mac/scripts/fetch-llama-server.py <checkout> <cache>`, shaped like `build-sherpa-diarizer.py`:
  - It downloads into a git-ignored local folder and checks the tarball's size and sha256.
  - It extracts with `filter='data'` and checks each listed file's size and sha256.
  - It stages exactly those 11 files in `apps/mac/Vendor/llama/`, which git ignores. A receipt `apps/mac/Vendor/llama-server-build.json` sits beside the folder, never inside it.
  - A later run never re-stages. It passes on a matching receipt and fails otherwise, until the folder is removed.
  - `check-all.sh` runs it right after `build-sherpa-diarizer.py`.
- **Build:** `project.yml` adds `Vendor/llama` as a source of the `Delia` target with build phase `copyFiles` (`destination: wrapper`, `subpath: Contents/Helpers/llama`) and `attributes: [CodeSignOnCopy]`.
  - Xcode signs each file with the app's identity before it seals the app: ad-hoc today, the team with `Signing.xcconfig`.
  - If XcodeGen does not pass `attributes` down to a folder's files, list the 11 files one by one.
- **Bundle check:** a new `apps/mac/scripts/check-llama-server.py <Debug|Release>` runs after each app build, beside `check-mcp-helper.py`. It checks five things:
  - exactly the 11 files are there;
  - each is arm64;
  - `codesign --verify --strict` passes on each;
  - every `@rpath/` that `otool -L` names is a file in that folder;
  - `llama-server --version` exits 0. That needs no file to write with and no network, and it proves dyld and the signature together.
- **Hardened Runtime:** not turned on by this work. When a notarized release turns it on, the program and its libraries are signed by the same team, so library validation passes with no entitlement. Metal and a loopback socket need none either.
- **DMG:** the owner's local `package-dmg.sh` must run `fetch-llama-server.py` before XcodeGen, and the same bundle check on the DMG's app. It is untracked, so the session updates it, not a pull request.
- **License:**
  - `shared/config/libraries.json`: the llama.cpp entry's `shipped` also names the Mac app's `Contents/Helpers/llama`.
  - Regenerate `NOTICE.md`.
  - `docs/architecture/dependencies.md`: the llama.cpp row names the Mac tarball and its sha256.
  - Gemma 4 E4B is already in `models.json` and in NOTICE. The Mac reads that same row (ruling 4), so there is no second pin.

**Cost if wrong:**
- Dylibs in `Contents/Helpers` may upset a future notarization; codesign `--strict` accepts them today, and the PR 1 check proves it. The fallback is `Contents/Frameworks/llama/`, with one `install_name_tool -add_rpath` on a copy of `llama-server`.
- The app grows by 31.6 MB, about 13 MB in the DMG.

### 3. The process, the hardware rule, and calls

**Process ruling:** `LocalProgram`, an actor in `DeliaNet`, owns one child.
- **Start:** on the first request.
  - Arguments: the closed list `run.arguments` of `llama-server-mac.json`, the same as Windows: `--host 127.0.0.1 --port {port} --offline --no-slots --no-ui --cache-ram 0 -m {model} -c 32768 -np 1 -n 4096 --reasoning off -ngl {gpuLayers} -t {threads}`.
  - Port: macOS gives it to a socket bound to port 0 of 127.0.0.1, which is closed again.
  - Environment: `TMPDIR` and `LLAMA_API_KEY` only. The key is 32 random bytes for this start, and each request sends it as R5's bearer key.
  - Output goes to `/dev/null`, and the child runs at `qualityOfService = .utility`.
- **Ready:** `GET /health` answers 200 within `run.startSeconds` (180), looked at every `run.pollMs` (250), and the child's own open sockets hold a listener on 127.0.0.1 at that port (`proc_pidfdinfo`). Readiness polls only during a start.
- **One at a time:** one slot (`-np 1`). Each request waits in Delia, and its 1,800-second limit (`onThisPc.requestSeconds`) starts once it holds the slot.
- **End:**
  - `run.idleSeconds` (30) after its last request ended. That is one one-shot wait, armed only after a request, so parts, the title and the next queued note reuse the same start. Windows' leases are not ported.
  - At once when a call starts.
  - At Remove and at Quit (`QuitFlow`, after `SummaryAuto.close`).
  - Each end is SIGTERM, then SIGKILL after `run.stopSeconds` (5).
- **Never two:** one actor in a single-instance app. At launch, a `llama-server` running from this app's own `Contents/Helpers/llama` whose parent is gone (`proc_listallpids`, `proc_pidpath`, the parent pid) is ended. That is the crash case.
- **Graphics chip or processor:** Metal with every layer (`run.gpuLayers` 99). A start that ends, does not answer in time or has no listener of its own on its port is made once more on the processor alone (`run.processorArguments` `--device none`, no layers on the chip). Every later start of that launch stays there, as on Windows.
- **Failures:**
  - A request that fails ends the start it went to. The next request starts it again, on a new port with a new key.
  - A missing or damaged program, or a start that fails on the processor too, pauses automatic summaries (R26).
- **Anti-goal on idle CPU:** no process, timer or poll while idle. The child lives only while requests run, plus 30 seconds asleep in `accept`.

**Cost if wrong:**
- The idle end keeps about 6 GB for 30 seconds after a run. Leases would free it at once, but they need hooks in three runners.
- After a Delia crash, the orphan holds memory, with no CPU, until Delia's next launch.
- The listener check proves the child listens on that port, not that nobody shares it. Sharing needs `SO_REUSEPORT` from another local process. Same-user processes can read the data folder anyway (Risks).

**Hardware rule (owner's point 2):** no setting is shown to the user. Only memory picks the file; nothing else does.
- **Below 16,000,000,000 bytes installed (8 GB Macs):** On this Mac is not listed, nothing downloads, and Apple's model stays. A hand-written `delia` reads as Apple's model.
  - Cost: an 8 GB Mac's Russian calls still get no automatic summary.
  - The way out is a smaller pinned set later, Gemma 4 E2B from Google's own repository. It would be one `models.json` row plus a `tiers` table in `llama-server-mac.json` keyed by `minMemoryBytes`, with no code beyond reading that table. It is not done now: it is unpinned, unmeasured and not asked for.
- **16 GB (all of 16, 18 and 24 GB and up):** Gemma 4 E4B q4_0 with every layer on Metal and context 32,768, so `maxRequestChars` is 60,000 (an hour in one request). `-n` stays 4,096. `-t` is the chip's performance cores (`hw.perflevel0.physicalcpu`): they only matter on the processor fallback. Batch sizes stay llama.cpp's defaults.
- **24 GB and more:** the same values. The request's bound is the model's context, not memory, and a larger context or file is a new pin plus a measurement nobody can make on the owner's 16 GB Mac. More memory buys nothing measured today.
  - Cost: a two-hour call on a big Mac takes R3's parts, three requests instead of one.
  - All values live in `llama-server-mac.json`. If the owner's measurement shows 16 GB is tight, the fix is config only: `-c 16384` there and a Mac `maxRequestChars` 30,000 key beside it.

**Calls (owner's point 3):** nothing of On this Mac runs while a call is on (recording R45's Mac line).

Wiring:
- `OnThisMac.callStarts()` and `callEnded()` go beside `auto?.callStarts()` and `auto?.callEnded()` in `connectCall` (MeetingDetection.swift) and in `recording.willStart` / `didBecomeIdle` (NotesLibrary.swift).
- `callStarts` acts at once. `callEnded` reads `transcription.callOn` again first, because the recording can end while detection still holds the call.
- The #224 final-queue pause is untouched.

| What | During a call | Wired through |
|---|---|---|
| Automatic run start | none starts | existing: `SummaryAuto`'s `call()` and `onThisMac`, which is true for On this Mac |
| Automatic run going on | stops as Cancel does; the note waits again, first | existing `SummaryAuto.callStarts()` |
| The program | ended at once, whoever's request it serves; no start until the call ends | `OnThisMac.callStarts()` → `LocalProgram.callStarts()` |
| A click's summary or follow-up | waits on its page ("Delia writes this on this Mac once the call ends."), with Cancel, then runs | the model's state `.call` (new), read by the runner's existing wait (`ready()`); an interrupted request fails `.call` and waits again |
| Ask and Brief | ask nothing; they say it answers once the call ends | the same state |
| The file's download | stops, keeping its bytes (models R5); starts again once the call ends | `OnThisMac.callStarts()` → `ModelCatalog.cancel(set:)` |

This departs from R45's "a click during a call still runs" and from Windows. There, a call only detection sees spares a clicked run's program. The owner's binding wins.

- Cost: no On this Mac summary during a call. A user who needs one then chooses another engine.

### 4. The download

**Ruling:**
- **What:** the set `gemma-4-e4b-it` of `shared/config/models.json`, the one pin both apps use. It goes into the data folder's `models` (`~/Library/Application Support/cloud.lazarev.delia/models/gemma-4-e4b-it/gemma-4-E4B_q4_0-it.gguf`). It uses a second `ModelCatalog` over just that set's rows, with its own `ModelDownloader` on the same root and the same `net.json` config. That gives resume from `.part` with Range, the redirect allowlist, the size and sha256 check and an atomic rename. One change to the downloader: its sha256 check of a finished file is made cancellable, hashing in chunks off the downloader's actor and checking for cancellation between them, so a call that starts while the 5.15 GB file is being checked stops the hashing at once, as it stops the transfer; the check runs again from the start after the call.
- **When:**
  - It downloads by itself, with no click, only while On this Mac is the engine, chosen or by default (ruling 1).
  - Triggers: once setup is complete (`SetupController.isComplete`, followed as `LaunchAtLogin.followSetup` does), at each launch once the notes are open, and on a choice of On this Mac.
  - It does not run while the file is in place, judged by its size alone (models R6), so a launch hashes nothing.
  - Unlike Windows, it does not download while another engine is chosen. An explicit choice wins and saves 5 GB, and Use On this Mac and Download and use become the picker itself.
  - Cost: switching to On this Mac later waits for the download.
- **Connection:** `NWPathMonitor` runs only while the download wants to run. It runs on a path that is `satisfied` and neither `isExpensive` nor `isConstrained`. A change stops the download, keeping the bytes, or starts it again. There is no `costCheckSeconds` poll.
  - Download anyway (its size rounded up to a tenth of a GB) ignores cost until the download ends or Delia quits, as on Windows.
- **Memory:** `ProcessInfo.physicalMemory >= download.minMemoryBytes`.
- **Space:** `Disk.swift`'s `volumeAvailableCapacityForImportantUsage` must be at least the bytes still missing plus `download.reserveBytes` (2 GB). Otherwise the space sentence shows, with Download.
- **Failure:** logged by code. Try again at the next launch or on Download.
- **Remove:**
  1. Stop the download.
  2. Stop every run on it as Cancel does.
  3. End the program.
  4. Delete the set's folder and its `.part`.
  5. Choose Apple Intelligence in the same save as any choice (R12, R25).

  There is no `.removed` mark: with Apple chosen, nothing downloads again until On this Mac is chosen. Cost: a removal also changes the engine; that is wanted, since summaries go on with Apple's model.
- **What Settings and the note say:**
  - In Settings, under On this Mac while it is shown: its sentence; then one line on the file, with a progress bar while it downloads; and Remove, Download or Download anyway, whichever applies (Strings).
  - A note whose run waits shows how far the download is, or Settings' sentence with its button when no download runs.
  - Ask and Brief show Settings' sentence in place of the field and Send.

### 5. R24, R25, Ask, Brief

On this Mac is an engine on this Mac that sends nothing, like Apple's model. It joins Apple's model wherever the Mac lines say "Apple's model" for waiting, persistence, the call and consent.

- **R25:** it writes by itself with no choice made (`autoOn(onThisMac: true)`), until its switch, `summaryAuto.delia`, is turned off.
- **R24:**
  - Notes saved ready while its file is not in place wait in the queue. That is the existing wait on the model's state, `.downloading`.
  - They are kept across a quit in `summaryAutoWaiting`. At launch they wait again while an engine that sends nothing is still the engine and its switch is on.
- **R26:** the file not in place, its download waiting and a call are no pause. A missing or damaged program, or a start that fails on the processor too, pauses.
- **Ask and Brief:**
  - They name it as answering or writing "on this Mac", and nothing is sent.
  - The size is the share of its 60,000 characters.
  - No question waits.

**Code shape:**
- **The engine is a `TextModel`:** `LlamaTextModel` in `apps/mac/App/LlamaTextModel.swift`.
  - Its `state` is `.ready`, `.downloading` or `.call`, from `OnThisMac` and the call.
  - Its `answer` is one R5 request (`wireRequest`, then `engineAnswer`) through `LocalProgram`.
  - `languages` is nil, and `maxRequestChars` is 60,000.
- **`EngineSnapshot`:** the case `.apple(any TextModel)` is renamed `.onDevice(any TextModel)`, and `TextModel` gains `engine` (`apple` or `delia`). Everything Apple's model already gets carries over: the queue's waiting, `summaryAutoWaiting`, the call stop, the pause on a Mac that can't run it, and a click waiting with Cancel.
- **Apple's guided notes:** split out into `GuidedNotes`, which only `AppleTextModel` adopts. The runner takes Apple's parts path only for it. On this Mac's long calls take R3's plain `partSystem`.
- **States:** `TextModelState` and `TextModelFailure` each gain `call`.

### 6. Strings

Windows' `summary.local.*`, `summary.engine.delia`, `summary.on-this-pc`, `summary.error.local-*`, `ask.on-this-pc-chosen`, `ask.call-on-this-pc` and `brief.on-this-pc` say "this PC". Russian calls a summary «резюме» there, and some of them are two sentences. All of that fails the Mac's rules: "this Mac", «итоги», one sentence, no "model", "disk" or "device", and no hyphenated word.

The Mac gets its own keys, platforms `["mac"]`, in English, Russian and Spanish. Russian says «итоги».

| Key | English |
|---|---|
| `summary.engine.delia-mac` | On this Mac (ru «На этом Mac», es «En este Mac») |
| `summary.on-this-mac-mac` | Delia writes summaries on this Mac itself, and nothing is sent. |
| `summary.local.ready-mac` | Delia can write summaries on this Mac, and what it needs takes {0}. |
| `summary.local.downloading-mac` | Delia is downloading what it needs to write summaries on this Mac: {0} of {1}. |
| `summary.local.waiting-mac` | Once setup is done, Delia downloads what it needs to write summaries on this Mac, {0}. |
| `summary.local.idle-mac` | Delia can download what it needs to write summaries on this Mac, {0}. |
| `summary.local.metered-mac` | Delia waits for a connection without data limits to download what it needs to write summaries on this Mac, {0}. |
| `summary.local.call-mac` | Delia downloads what it needs to write summaries on this Mac, {0}, once the call ends. |
| `summary.local.space-mac` | Delia needs {0} of free space on this Mac to download what it needs, and {1} is free. |
| `summary.local.preparing-mac` | Delia is getting ready to write summaries on this Mac: {0} %. |
| `summary.local.call-wait-mac` | Delia writes this on this Mac once the call ends. |
| `summary.error.local-program-mac` | Part of Delia is missing on this Mac, so install Delia again. |
| `summary.error.local-start-mac` | Delia couldn't start writing on this Mac, so close some apps and try again. |
| `ask.on-this-mac-mac` | Delia answers on this Mac from these calls ({0}): |
| `ask.call-on-this-mac-mac` | Delia answers on this Mac from this call. |
| `ask.call-on-this-mac-no-transcript-mac` | Delia answers on this Mac from this call, without its transcript. |
| `brief.on-this-mac-mac` | Delia writes this on this Mac from this meeting and your earlier calls with its people: {0}. |
| `ask.local.call-mac` | Delia answers on this Mac once the call ends, so ask again then. |
| `brief.local.call-mac` | Delia writes this on this Mac once the call ends, so click Send then. |

- **Shared with Windows** (add `mac` to their platforms): `summary.local.remove`, `summary.local.download` and `summary.local.anyway`. Their words already pass in all three languages.
- **Kept as they are:** `summary.waiting.call`, `summary.waiting.queue`, `summary.auto-mac` and `summary.auto.choice-mac`. Test's answer stays “<name> is working.”
- **Not needed:** a memory sentence, since the engine is unlisted below the floor; a "removed" sentence, since Remove chooses Apple; `summary.local.use` and `download-and-use`, since the picker does that.

`tools/tests/test_mac_plain_language.py` checks every one of these as it is called from the Mac's sources.

## Spec lines

### For `docs/specs/summary.md`

Drop these in as `Mac:` lines. R24, R25 and R26 already have Mac lines, so the text below is what to append and what to replace in them. Code names are the ones proposed above.

**R12, append to the Mac line:**
> Mac, On this Mac: nothing chosen is On this Mac on a Mac that lists it (R29), else Apple's model. Choosing Apple Intelligence saves `apple`, so it stays chosen; a `settings.json` from before this version that holds no engine reads as nothing chosen. `delia` on a Mac that does not list it reads as Apple's model.

**R13, append to the Mac line:**
> Mac: with On this Mac, Test shows only while it can write. It starts the program (R28), and nothing leaves the Mac.

**R24, replacements in the Mac line:**
- "except one Apple's model still owed its automatic summary" → "except one an engine on this Mac that sends nothing, Apple's model or On this Mac, still owed its automatic summary".
- "no run with an engine on this Mac starts, Apple's model included" → "…, Apple's model and On this Mac included".
- "none says either while Apple's model, when it writes, cannot write yet" → "none says either while Apple's model or On this Mac, when it writes, cannot write yet; On this Mac's note then says how far its file's download is, or Settings' sentence (R30)".
- "the notes Apple's model, which sends nothing, still owes" → "the notes an engine that sends nothing, Apple's model or On this Mac, still owes".
- "but only while Apple's model is the engine and its switch is on" → "but only while that engine is still the engine and its switch is on".

**R25, replacement in the Mac line:**
- "an engine on this Mac is Apple's model, and a server reached directly at…" → "an engine on this Mac is Apple's model, On this Mac (R29), and a server reached directly at…".

**R25, append:**
> On this Mac writes by itself with no choice made, as Apple's model does, until its switch is turned off. With nothing chosen, a note's ticket names the engine nothing chosen reads as then (R12).

**R26, append to the Mac line:**
> On this Mac's file not in place, its download waiting or running, and a call are no pause: its notes wait (R30, [Recording and transcription](../docs/specs/recording.md) R45). Its program missing or damaged, or a start that fails on the processor too, pauses (R28).

**R28, new Mac line:**
> Mac: the program is `llama-server` of llama.cpp's macOS arm64 release, with its ten libraries, in `Contents/Helpers/llama` of Delia.app (`shared/config/llama-server-mac.json`, [Build](../docs/operations/build.md#mac)). Its file is R30's.
>
> `LocalProgram` starts it for a request when it is not running:
> - with the closed argument list `run.arguments` of `llama-server-mac.json`, its port, its file, `run.gpuLayers` and the chip's performance cores (`hw.perflevel0.physicalcpu`) filled in;
> - from its own folder, with an environment of `TMPDIR` and `LLAMA_API_KEY` only, a key of 32 random bytes for this start, which each request sends as R5's bearer key;
> - with its output going nowhere, at utility priority.
>
> Its port is one macOS gives a socket bound to port 0 of 127.0.0.1, closed again. It is ready once `GET /health` answers 200 within `run.startSeconds`, looked at every `run.pollMs`, and its own sockets hold a listener on 127.0.0.1 at that port. A request is sent only while it runs.
>
> Requests go one at a time (`-np 1`), each waiting in Delia, its `onThisPc.requestSeconds` starting once it holds the slot.
>
> It ends:
> - `run.idleSeconds` after its last request ended;
> - at once when a call starts ([Recording and transcription](../docs/specs/recording.md) R45), whoever's request it serves, after which it starts no more until the call ends;
> - at Remove (R30) and at Quit.
>
> Each end is SIGTERM, then SIGKILL after `run.stopSeconds`.
>
> Never two run. At launch, a `llama-server` of this app's own folder whose parent is gone is ended.
>
> A start that ends, does not answer in time, or has no listener of its own on its port has its exit status logged, never its output. It is made once more on the processor alone (`run.processorArguments`, no layers on the chip), as every later start of the launch is.
>
> A request that fails ends the start it was sent to, and the next starts it again on a new port with a new key. A program missing or damaged (`summary.error.local-program-mac`), and a start that fails on the processor too (`summary.error.local-start-mac`), pause automatic summaries (R26).
>
> A click's summary or follow-up on it during a call waits for the call's end on its page (`summary.local.call-wait-mac`), with Cancel, and a request a call ended is asked again then; a question or a brief says it answers once the call ends ([Ask anything](../docs/specs/ask.md) R3, R5, R6). The helper for AI apps never starts it. A check launch holds a stand-in.

**R29, new Mac line:**
> Mac: the engine On this Mac (`summary.engine.delia-mac`) is `onThisPc` (`delia`). It is listed first, before Apple Intelligence, only on a Mac with at least `download.minMemoryBytes` of `llama-server-mac.json` installed. It writes on this Mac as Apple's model does, behind `TextModel` (`LlamaTextModel`), with no address, AI or key:
> - `maxRequestChars` and `requestSeconds` of `onThisPc`, and at most 4,096 tokens of an answer (`-n`);
> - any language, so the summary row offers every language and nothing is refused for its language;
> - a long call's parts take R3's `partSystem`, never Apple's guided points.
>
> Settings says “Delia writes summaries on this Mac itself, and nothing is sent.” (`summary.on-this-mac-mac`), with Test while it can write, and the switch. Ask and Brief name it as on this Mac ([Ask anything](../docs/specs/ask.md) R3, R5, R6), never by its loopback address. R25 treats it as this Mac.

**R30, new Mac line:**
> Mac: the file is the same set, `gemma-4-e4b-it` of `shared/config/models.json`, in the data folder's `models`. It comes through the Mac's verified download (`ModelCatalog`, [Model downloads](../docs/specs/models.md) R1 to R6).
>
> It downloads by itself, with no click and no decision asked, while On this Mac is the engine, chosen or with nothing chosen (R12):
> - once setup is complete, when it completes and at each launch once the notes are open;
> - when On this Mac is chosen.
>
> It does not download:
> - while the file is in place, judged by its size (models R6), or on a Mac that does not list On this Mac (R29);
> - with less free space on the data folder's volume than the bytes still missing and `download.reserveBytes`, or space macOS does not tell (`summary.local.space-mac`, with Download);
> - while a call is on (`summary.local.call-mac`). A call that starts stops it at once, keeping its bytes (models R5), and the call's end starts it again;
> - while macOS says the connection is expensive or constrained, or there is none (`NWPathMonitor`), read as it starts and as macOS reports a change. That stops it, keeping its bytes, and starts it again once the connection allows (`summary.local.metered-mac`). Meanwhile Settings offers Download anyway with its size rounded up to a tenth of a gigabyte (`summary.local.anyway`); no connection's cost stops that download until it ends or Delia quits.
>
> The monitor runs only while the download waits for a connection or runs. Nothing polls.
>
> Settings shows, under On this Mac while it is shown:
> - before setup completes, `summary.local.waiting-mac`;
> - while it downloads, `summary.local.downloading-mac` with a progress bar;
> - once the file is in place, `summary.local.ready-mac` with Remove;
> - after a failure, `summary.local.idle-mac` with Download. The next launch tries again too.
>
> Remove, in this order: stops the download; stops every run on it as Cancel does; ends the program (R28); deletes the set's folder with its `.part`; and chooses Apple Intelligence in the same save as a choice (R12, R25). Nothing downloads again until On this Mac is chosen.
>
> Until the file is in place:
> - a request to it waits, as for Apple's model getting ready;
> - a click's run shows how far the download is (`summary.local.preparing-mac`), or Settings' sentence with its Download or Download anyway when no download runs, and Cancel;
> - notes saved ready wait in the queue (R24);
> - Ask and Brief show Settings' sentence in place of their field and Send, and ask nothing.
>
> The words never name a model, a disk or a device.

**Other changes in `summary.md`:**
- The summary paragraph, "What the user sees on the Mac" and the table for `llama-server-mac.json`: list its keys `archive`, `files`, `run.*` and `download.minMemoryBytes` / `reserveBytes`.
- Code: `LocalProgram`, `LlamaTextModel`, `OnThisMac` and their tests.

### Other specs and the rules file

**`docs/specs/recording.md` R45, Mac line:**
- Replace "Once setup is complete the Mac downloads nothing without a click (speech R12 is Windows only…), so no download waits for a call." with:
  > Once setup is complete the Mac downloads nothing without a click but On this Mac's file (summary R30), which a call stops, keeping its bytes, and the call's end starts again; speech R12 is Windows only. On this Mac's program runs during no call: a call that starts ends it whoever's request it serves (summary R28).
- And: "A summary, a follow-up, a question or a brief the user clicks during a call still runs" → "…still runs, but with On this Mac, which waits for the call's end, or says so for a question or a brief".

**`docs/specs/ask.md`, R3, R5 and R6 Mac lines:**
> With On this Mac: “Delia answers on this Mac from these calls ({0}):” (`ask.on-this-mac-mac`), “Delia answers on this Mac from this call.” (`ask.call-on-this-mac-mac`, and its no-transcript key), and the brief “Delia writes this on this Mac from this meeting and your earlier calls with its people: {0}.” (`brief.on-this-mac-mac`). Nothing leaves the Mac.
>
> While its file is not in place, Settings' sentence with its Download or Download anyway shows in place of the field and Send. During a call it shows `ask.local.call-mac` or `brief.local.call-mac`. No question waits.

**`docs/specs/setup.md`, one sentence where setup completes:**
> Once setup is complete, the Mac downloads On this Mac's file by itself while it is the engine (summary R30).

**`AGENTS.md` (PR 4):**
- In the intro, the Mac writes "with On this Mac, llama.cpp's server and a file it downloads by itself once setup is done, on a Mac with 16 GB of memory or more, else with Apple's model".
- In the anti-goals:
  - the summary request's "(on the Mac, Apple's model sends nothing)" → "(on the Mac, Apple's model and On this Mac send nothing)";
  - "Acting without a click" also names, on the Mac, downloading On this Mac's file while it is the engine, chosen or by default, once setup is complete and while the connection is neither expensive nor constrained, or at once after Download anyway.
- The fresh-checkout line names `fetch-llama-server.py` (PR 1).

**`plans/2026-11-26-mac-handoff.md`:** the #174, #208 and #241 rows ruled R28 to R30 Windows-only. Each PR adds a row saying what it ports.

## Pull requests, in order

Each PR runs `apps/mac/scripts/check-all.sh` and the UI check (`apps/mac/scripts/ui-check.sh`) before merge. That includes PR 1, which changes no view, per the memory note on config changes.

### PR 1: Ship llama.cpp's server inside Delia.app

**Behaviour:** none.

**Files:**
- New: `shared/config/llama-server-mac.json`, `apps/mac/scripts/fetch-llama-server.py`, `apps/mac/scripts/check-llama-server.py`.
- Changed: `apps/mac/scripts/check-all.sh`, which fetches before XcodeGen and checks after each app build, and `apps/mac/project.yml`.
- `.gitignore`: add `apps/mac/Vendor/`.

**Shared:** `libraries.json` (`shipped`) and `NOTICE.md` (`python3 tools/delia.py notice`). No catalog, fixtures or `pending.json` change.

**Docs:**
- `docs/operations/build.md` (Mac: the llama.cpp tarball).
- `docs/architecture/dependencies.md` (llama.cpp row).
- `docs/architecture/configuration.md` (new row for `llama-server-mac.json`).
- `docs/platforms/mac.md` (Build and run).
- `AGENTS.md` (the fresh-checkout command).

**Tests:**
- The bundle check runs in `check-all.sh` for Debug and Release: 11 files, arm64, signatures, rpaths and `--version`.
- `tools/tests/test_notice.py` passes after regeneration.
- No spec test, since no rule changes.

**UI check:** passes unchanged.

### PR 2: The program, measured

**Files:**
- `apps/mac/Packages/DeliaKit/Sources/DeliaNet/LocalProgram.swift`, holding the start, readiness, the slot, the idle end, the call stop, the processor fallback, the orphan sweep and the end.
- `apps/mac/Packages/DeliaKit/Tests/DeliaNetTests/LocalProgramTests.swift`.
- An opt-in hardware test, `LocalProgramHardwareTests`.

Nothing in the app uses it yet.

**Tests (`spec: summary R28`), with `/bin/sleep` as the stand-in child and an injected health probe and clock:**
- `aRequestStartsTheProgramWithTheClosedArgumentsAndOnlyItsKey`
- `requestsTakeTheOneSlotInTurnAndTheLimitStartsAtTheSlot`
- `theProgramEndsIdleSecondsAfterTheLastRequest`
- `aCallEndsItAtOnceAndNoStartUntilTheCallEnds`
- `aFailedStartIsMadeOnceMoreOnTheProcessorAndStaysThere`
- `aFailedRequestEndsOnlyItsOwnStart`
- `neverTwoAndQuitEndsIt`
- `anOrphanOfThisFolderIsEndedAtLaunch`, over a fake process list.

**Hardware test (`DELIA_HW_TESTS=1`, documented in `docs/development/hardware-tests.md`, "Mac On this Mac"):**
- It installs the Gemma set through `ModelCatalog` into a folder the owner names.
- It starts the staged `apps/mac/Vendor/llama/llama-server` and summarizes the hour-long English call `AppleModelLongCallTests` builds, and a Russian one of the same length.
- It logs:
  - start seconds, cold and warm;
  - prompt and answer tokens per second, from the answer's `timings`;
  - the child's peak footprint (`proc_pid_rusage` `ri_lifetime_max_phys_footprint`);
  - whether the processor fallback was taken.
- Evidence stays in local evidence.

**Shared:** none. **Docs:** `summary.md` (R28's Mac line, marked as not used by the app yet, and Code) and `hardware-tests.md`.

**UI check:** passes unchanged.

The owner's numbers from this PR settle the 16 GB values before any UI is built.

### PR 3: On this Mac as an engine the user chooses

**Files:**
- **New, app:** `apps/mac/App/LlamaTextModel.swift` and `apps/mac/App/OnThisMac.swift` (the file's state, the catalog, `NWPathMonitor`, space, floor, the call, Remove, Download and Download anyway).
- **Changed, engine and runs:**
  - `TextModel.swift`: `.call`, the `GuidedNotes` split, and `engine`.
  - `AppleTextModel.swift`.
  - `SummaryEngines.swift`: `delia` listed above the floor, `.onDevice`, and `delia` below the floor read as `apple`.
  - `SummaryRunner.swift`: the rename, guided notes only for Apple, a click waiting through `.call`.
  - `SummaryAuto.swift`: the rename, and `summaryAutoWaiting` for any engine that sends nothing.
  - `Ask.swift`.
- **Changed, pages:** `Pages/SummarySettings.swift`, `Pages/SummaryView.swift`.
- **Changed, wiring:**
  - `QuitFlow.swift`.
  - `DeliaApp.swift`: composition, the launch's orphan sweep, check-launch stand-ins.
  - `MeetingDetection.swift` and `NotesLibrary.swift`: the two call hooks.
- **Changed, checks:** `UIRunCheck.swift`, and `apps/mac/scripts/check-capture-controller.py`'s file list for the new App and AppTests files.

**Shared:**
- `shared/strings/catalog.json`: the 19 keys above, and `mac` added to three. Then `python3 tools/delia.py strings` and `privacy-strings.py`.
- No config beyond PR 1. No fixtures: the new rules are Mac app rules tested in AppTests, so `pending.json` is untouched.

**Tests:**
- `SummaryEnginesTests` (`spec: summary R12 R29`): On this Mac listed first only at or above the floor; `delia` below it reads as Apple's model; no address, AI or key; Test only while it can write.
- `LlamaTextModelTests` (`spec: summary R29 R5`): the request is R5's wire with the start's bearer key; 60,000 characters; any language; a call turns a request into `.call`.
- `SummaryRunnerTests`:
  - `spec: summary R3`: On this Mac's parts take `partSystem`.
  - `spec: summary R28`: a click's run waits through a call and through the download, Cancel ends the wait, and an interrupted request is asked again after the call.
- `OnThisMacTests` (`spec: summary R30`):
  - The download runs only while On this Mac is chosen.
  - A call that starts while the finished file's sha256 is being checked stops the hashing at once (`ModelDownloaderTests`, `spec: models R5`), and the check runs again after the call.
  - An expensive, constrained or missing connection waits, and a path change starts it again.
  - Download anyway ignores cost.
  - A call stops it, keeping its bytes, and its end starts it again.
  - Space is refused.
  - Nothing happens when the file is in place.
  - Remove follows its order and chooses Apple in one save.
- `SummaryAutoTests` (`spec: summary R24 R25 R26`):
  - A chosen On this Mac's notes wait while its file downloads and run once it lands, kept across a quit.
  - A call stops its run.
  - Program failures pause; download states do not.
- `AskTests` (`spec: ask R3 R5 R6`): the lines and the states.
- `tools/tests/test_mac_plain_language.py` and `test_mac_strings.py` pass.

**Docs:**
- `summary.md`: R12, R13, R24 to R26, R29 and R30's Mac lines (the choice parts), "What the user sees on the Mac", and Code.
- `ask.md`, `recording.md` R45.
- `docs/platforms/mac.md`: a section "On this Mac" beside "Apple's on-device model", the UI check step, and owner checks.
- `docs/architecture/configuration.md`: `summaryAuto.delia` and `summaryEngine` `apple`.
- The hand-off row.

**UI check (new step `on-this-mac`):** the check launch's On this Mac stand-in reports a Mac below the floor by default, so every existing step still sees Apple Intelligence as the default. The step:
1. Turns the stand-in capable.
2. Shows Settings › Summaries with On this Mac first, choosing it showing `summary.on-this-mac-mac`, and the download line at a fixed share with its progress bar.
3. Shows a note whose Write summary waits with `summary.local.preparing-mac` and Cancel.
4. Shows Ask's line naming this Mac.
5. Calls the call stand-in, showing `summary.local.call-mac` and a clicked run's `summary.local.call-wait-mac`.
6. Lands the file and shows `summary.local.ready-mac` with Remove.
7. Clicks Remove, after which Apple Intelligence is chosen.

### PR 4: On this Mac by itself

**Files:**
- `SummaryEngines.swift`: nothing chosen reads as On this Mac on a capable Mac, and choosing Apple saves `apple`.
- `OnThisMac.swift`: downloads after setup completes and at launch, while it is the engine.
- `DeliaApp.swift`: follows setup.
- `UIRunCheck.swift`.

**Shared:** none.

**Docs:**
- `summary.md`: R12's and R30's default parts, and the summary paragraph.
- `setup.md`, `mac.md`, `configuration.md`.
- `AGENTS.md`: the intro and the anti-goals.
- The hand-off row.

**Tests:**
- `SummaryEnginesTests` (`spec: summary R12`): nothing chosen reads by memory; `apple` is saved and stays.
- `SummaryEnginesTests` (`spec: summary R25`): a settings file from before, with nothing chosen and Apple's switch off, reads On this Mac's switch off after the update, and nothing runs by itself.
- `OnThisMacTests` (`spec: summary R30`): it starts when setup completes and at launch once the notes are open; not before setup; not while another engine or Apple is chosen.
- `SummaryAutoTests` (`spec: summary R24`): on a fresh install, a note saved ready waits for the file and is written and named once it lands. Notes Apple's model owed at the last quit run on On this Mac when it is now the engine.

**UI check:**
- In step `on-this-mac`, a fresh settings file with a capable stand-in shows On this Mac selected with no click, `summary.local.waiting-mac` before setup completes, then the downloading line.
- The `auto` step runs once more with On this Mac as the default.

## Risks

- **Port sharing:** the listener check shows the child listens, not that it is alone. Another local process binding 127.0.0.1 on the same port with `SO_REUSEPORT` could take some connections. The window to guess the port is short. A same-user process can read the data folder anyway, and another user's process would need to guess the port first.
  - If this matters, the stronger check is counting listeners through `sysctl net.inet.tcp.pcblist_n`, which any user can read.
- **The program's environment:** it may need `HOME` despite `--offline -m`. PR 2's hardware test proves the start; if it fails, add `HOME` set to a folder in Delia's caches.
- **The firewall:** with the macOS firewall on, an ad-hoc signed `llama-server` listening on loopback may prompt. Loopback-only is expected not to.
- **XcodeGen:** `attributes` on a folder source may not reach its files. The fallback is 11 listed entries; the PR 1 bundle check catches it.
- **Memory on 16 GB:** context 32,768 plus 5.15 GB of weights is about 6 to 7 GB, unmeasured on Metal. The fix is config only (ruling 3).
- **First start:** Metal compiles its embedded shaders at the first start. That adds seconds once; macOS caches it.
- **Unchanged without a 16 GB Mac:** the downloader's 5 GB path has never run on a 5 GB file on the Mac. The speech sets are smaller.

## What only the owner can check on the Mac

1. **A real run (PR 2 hardware test):**
   - start seconds, cold and warm;
   - an hour-long English call and an hour-long Russian call: total seconds, prompt and answer tokens per second;
   - the child's peak footprint and swap growth;
   - heat and fan, and battery drop per summary on battery, with `powermetrics` as `speech-energy.sh` does;
   - whether the processor fallback was ever taken.
2. **Quality:** the Russian summaries and titles read well.
3. **A call:**
   - A call that starts during a run: the program is gone from Activity Monitor within 5 seconds, with no graphics or fan load after.
   - A download in flight pauses (network graph) and resumes after the call.
   - A clicked Write summary waits and then writes.
4. **From the DMG:** Delia opened from the DMG, quarantined and ad-hoc signed, starts the program. With the macOS firewall on, no dialog shows.
5. **Connection:** on an iPhone hotspot or in Low Data Mode the download waits, Download anyway goes, and a dropped Wi-Fi resumes from the `.part`.
6. **Quit and crash:** Quit during a run leaves no `llama-server`. `kill -9` of Delia during a run leaves an orphan that the next launch ends.
7. **The default:** the owner's own `settings.json`, with no engine saved and no entry of Apple's model, shows On this Mac as the engine after PR 4, and its download starts with no click; with such an entry it keeps Apple Intelligence until On this Mac is chosen.

## Owner ruling, 2026-12-03 (binding, overrides ruling 4's "When" and PR 4's trigger)

The owner: "on setup make that download automatically without request". The Gemma file's download is part of setup:
it starts by itself during setup, with no click and no question, right after setup's own speech downloads end (so
recording is ready first and the two downloads never share the connection), on a capable Mac (memory floor) with On
this Mac the engine (chosen or by default). It never holds setup's completion: setup completes as today, and the
download goes on after it, shown in Settings › Summaries and as one quiet line where Home says Delia is getting ready.
It also starts at each launch while the file is missing. The connection's cost, the free space and calls still pause
it as ruling 4 and 3 say.
