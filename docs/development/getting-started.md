# Getting started

Where a new maintainer or agent starts: what to read first, what a fresh checkout needs before its first build, how a change reaches a pull request, how the two apps stay in step and the words the docs use, with `apps/windows/scripts/check-all.mjs`, `apps/mac/scripts/check-all.sh`, `shared/fixtures/pending.json` and `plans/README.md`.

## What to read first

1. [AGENTS.md](../../AGENTS.md): the rules and the commands.
2. [The documentation index](../README.md): every doc, one line each.
3. [Architecture overview](../architecture/overview.md) for the modules, and [Repository areas](../architecture/repository.md) for the folders and scripts.
4. The host's doc: [Windows](../platforms/windows.md) or [Mac](../platforms/mac.md).
5. The spec of the feature being changed, in `docs/specs/`.

## A fresh checkout

- **Windows** ([Build](../operations/build.md#windows)): Visual Studio Build Tools with the C++ workload, rustup and the Node of `apps/windows/.nvmrc`; a folder with the checked sherpa-onnx static archive, named by `SHERPA_ONNX_ARCHIVE_DIR` ([The sherpa-onnx archive](../operations/build.md#the-sherpa-onnx-archive)); and `npm ci` in `apps/windows` before running `npm test` on its own (`check-all.mjs` runs `npm ci` itself).
- **Mac** ([Build](../operations/build.md#mac)): a full Xcode, a `python3` with tarfile extraction filters, and XcodeGen at the pinned version. The diarizer's framework and the Xcode project are generated and ignored by git; `apps/mac/scripts/check-all.sh` makes both.

On your host, run its every-check command ([AGENTS.md](../../AGENTS.md#commands)) once on the fresh checkout. It must pass before you change anything.

## From change to pull request

1. Follow the rules in [AGENTS.md](../../AGENTS.md#rules): commits are small, a bug fix starts with a failing test, and a behaviour change and its docs land in the same commit.
2. Run the every-check command of the host whose app you changed, as [AGENTS.md](../../AGENTS.md#commands) says, before you open the pull request.
3. On the pull request, CI runs only the shared checks; the Windows checks run on GitHub only by hand, and the Mac has no CI ([CI](../operations/ci.md)).
4. No workflow builds a release. The Windows installer comes from `npm run tauri build`, unsigned ([Build › The installer](../operations/build.md#the-installer)); the Mac app is signed only to run on the Mac that built it ([Mac › Signing](../platforms/mac.md#signing)).

## Two apps in step

A feature has one spec for both apps, and its Code section says which app has no implementation yet ([Writing docs](writing-docs.md#the-shape-of-a-spec)). Both apps' tests replay the same fixture folder under `shared/fixtures`. An app that has not caught up stays listed for that area in `shared/fixtures/pending.json` until its tests read it ([The delia.py tool](tools.md#the-fixtures-check)).

## Terms

- **island:** the Mac's panel at the notch, in `apps/mac/App/Island` ([Mac](../platforms/mac.md#the-notch-island)).
- **pill:** the Windows panel at the right edge of the screen ([Windows](../platforms/windows.md#the-pill)). Its code is `apps/windows/shell/src/island.rs`, and some of its strings use the `island.*` keys it shares with the Mac.
- **spec, rule, tag:** a spec is one doc per feature in `docs/specs/`; a rule is one of its numbered rules, `R<n>`; a test names each rule it pins with the tag `spec: <spec> R<n>` ([Writing docs](writing-docs.md)).
- **diarizer, sherpa-onnx, Parakeet:** the diarizer tells speakers apart, and Parakeet turns speech into text. Both apps run the diarizer through the sherpa-onnx library; Windows runs Parakeet through it too, and the Mac through Core ML ([Speech to text](../specs/speech.md), [Model downloads](../specs/models.md)).
- **hardware test:** an opt-in, marked test that plays audio or loads models ([Hardware tests](hardware-tests.md)).
- **owner check:** a check a person does by hand at the device, which no agent runs: on the Mac, [Owner checks](../platforms/mac.md#owner-checks); on Windows, the Owner checks bullets in [Windows](../platforms/windows.md#the-ready-notification) and the owner's open tasks in [Plans](../../plans/README.md).
- **run check:** a launch of a built app that reports on itself or is driven through its own page, with isolated data under `_prive/` and no desktop input. On the Mac: the run check (`-DeliaRunCheck`) and the capture check ([The run check](../platforms/mac.md#the-run-check)), and the UI check, `apps/mac/scripts/ui-check.sh` ([The UI check](../platforms/mac.md#the-ui-check)). On Windows: the UI run check, `apps/windows/scripts/ui-check.mjs` ([The UI run check](../platforms/windows.md#the-ui-run-check)).
- **plan, design:** [Repository areas](../architecture/repository.md#tools-and-automation) says what `plans/` holds and how code and docs cite a design's sections.
- **`_prive/`:** the git-ignored local folder the docs' commands write to; see [Repository areas](../architecture/repository.md#tools-and-automation).
- **Coucou:** the MIT project Delia ported code from. Each ported file is listed in `shared/config/ported.json`, and `NOTICE.md` names them.
