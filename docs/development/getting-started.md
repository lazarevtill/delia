# Getting started

Build the correct app, make a first change, and collect evidence for a pull request. Start in `apps/windows/scripts/check-all.mjs`.

Use the short sequence below on the OS you are changing. Read the relevant feature spec before modifying behavior; it tells you what tests need to prove. Start with shared checks, then the native checks for the app you touched.

## Your first build

Use the host that matches the app. Building from another OS is not a substitute for the native result.

| Host | Prepare | Run |
| --- | --- | --- |
| Windows 11 | Install the C++ build tools and the pinned Node and Rust versions. Set `SHERPA_ONNX_ARCHIVE_DIR` to the folder containing the verified static archive, `LLAMA_SERVER_ARCHIVE_DIR` to the folder containing the llama.cpp zip, and `VC_REDIST_DIR` to the one containing Microsoft's VC++ redistributable. See [Windows build prerequisites](../operations/build.md#windows). | From the Windows app folder: `node scripts/check-all.mjs`. |
| Apple Silicon Mac | Use the supported macOS, Xcode, Python and XcodeGen. The aggregate script prepares the generated diarizer framework, llama.cpp's server staged from its pinned release, and the project. See [Mac build prerequisites](../operations/build.md#mac). | From the repository root: `apps/mac/scripts/check-all.sh`. |
| Linux desktop | Install the pinned Rust/Node toolchains, Python 3 and the GTK/WebKitGTK/audio development libraries listed in [Linux](../platforms/linux.md). | From the root: `apps/linux/scripts/check-all.sh`; `build.sh` builds the release app. The backend-only script remains available without GUI libraries. |
| Other hosts | Use a supported Python version for the repository tooling. | From the root: `python -m unittest discover -s tools/tests`, then `python tools/delia.py check`. These do not build either desktop app. |

Run the baseline before making changes. If it fails, record the exact step and resolve it before attributing failures to your patch.

## Make your first change

1. Pick the behavior in the [feature specs](../README.md#specs). Follow [Architecture overview](../architecture/overview.md) to find the app entry point and the rule or service behind it.
2. For a bug, reproduce the wrong behavior with a failing test. For a shared rule, check the fixture on both platforms and whether either platform still marks it pending.
3. Update the code and current-state docs together. For copy, follow [Strings](strings.md); for a numbered behavior, keep its rule ID and update the test named by that ID.
4. Run the relevant native preflight and the shared checks. If the behavior needs a real microphone, OS permission prompt, or installed build, use the separate [hardware and run checks](hardware-tests.md) and say which steps actually ran.
5. In the PR, list the changed behavior, test commands, and what is still unverified. A Shared CI pass is not a Windows or Mac app run. See [CI](../operations/ci.md).

## Two apps in step

A feature has one spec for both apps, and its Code section says which app has no implementation yet ([Writing docs](writing-docs.md#the-shape-of-a-spec)). Both apps' tests replay the same fixture folder under `shared/fixtures`. An app that has not caught up stays listed for that area in `shared/fixtures/pending.json` until its tests read it ([The delia.py tool](tools.md#the-fixtures-check)).

## Terms

- **island:** the Mac's panel at the notch, in `apps/mac/App/Island` ([Mac](../platforms/mac.md#the-notch-island)).
- **pill:** the Windows panel at the right edge of the screen ([Windows](../platforms/windows.md#the-pill)). Its code is `apps/windows/shell/src/island.rs`, and some of its strings use the `island.*` keys it shares with the Mac.
- **spec, rule, tag:** a spec is one doc per feature in `docs/specs/`; a rule is one of its numbered rules, `R<n>`; a test names each rule it pins with the tag `spec: <spec> R<n>` ([Writing docs](writing-docs.md)).
- **diarizer, sherpa-onnx, Parakeet:** the diarizer tells speakers apart, and Parakeet turns speech into text. Both apps run the diarizer through the sherpa-onnx library; Windows runs Parakeet through it too, and the Mac through Core ML ([Speech to text](../specs/speech.md), [Model downloads](../specs/models.md)).
- **engine On this PC, llama.cpp:** the Windows summary engine that writes on the PC itself: llama.cpp's server, `llama-server.exe` from the installer's `llama` folder, which `apps/windows/shell/src/local_engine.rs` starts with the Gemma 4 E4B file Delia downloads after setup ([Summary and follow-ups](../specs/summary.md) R28 to R30, [Build](../operations/build.md#the-llamacpp-archive)).
- **hardware test:** an opt-in, marked test that plays audio or loads models ([Hardware tests](hardware-tests.md)).
- **owner check:** a check a person does by hand at the device, which no agent runs: on the Mac, [Owner checks](../platforms/mac.md#owner-checks); on Windows, the Owner checks bullets of [The pill](../platforms/windows.md#the-pill) and [The ready notification](../platforms/windows.md#the-ready-notification), [Windows sleep and wake](hardware-tests.md#windows-sleep-and-wake), [Windows microphone permission](hardware-tests.md#windows-microphone-permission), and the owner's open tasks in [Plans](../../plans/README.md).
- **run check:** a launch of a built app that reports on itself or is driven through its own page, with isolated data (under `_prive/` on the Mac, a temporary `LOCALAPPDATA` on Windows) and no desktop input. On the Mac: the run check (`-DeliaRunCheck`) and the capture check ([The run check](../platforms/mac.md#the-run-check)), and the UI check, `apps/mac/scripts/ui-check.sh` ([The UI check](../platforms/mac.md#the-ui-check)). On Windows: the UI run check, `apps/windows/scripts/ui-check.mjs` ([The UI run check](../platforms/windows.md#the-ui-run-check)).
- **plan, design:** [Repository areas](../architecture/repository.md#tools-and-automation) says what `plans/` holds and how code and docs cite a design's sections.
- **`_prive/`:** the git-ignored local folder the docs' commands write to; see [Repository areas](../architecture/repository.md#tools-and-automation).
- **Coucou:** the MIT project Delia ported code from. Each ported file is listed in `shared/config/ported.json`, and `NOTICE.md` names them.

## Source reference

Where a new maintainer or agent starts: what to read first, what a fresh checkout needs before its first build, how a change reaches a pull request, how the two apps stay in step and the words the docs use, with `apps/windows/scripts/check-all.mjs`, `apps/mac/scripts/check-all.sh`, `shared/fixtures/pending.json` and `plans/README.md`.
