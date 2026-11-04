# Delia Mac Phase 1, plan 1: the speech gate's engine stage Implementation Plan

> Executed task by task; each task is reviewed before the next. Steps use checkboxes (`- [ ]`). A task restates every rule it depends on, because the agent that runs it sees only that task.

**Goal:** the engine stage of the Mac's speech gate (Mac design §4, as Task 1 amends it): Parakeet on Core ML through FluidAudio, in two variants (v3 and Ultra), measured on file input for every language, with product GigaAM and the sherpa-onnx XCFramework built only if the selected variant's Russian needs them, and nothing of plans 2 and 3 built on an engine before the stage passes. It has:
- the owner's decision of 2026-11-04 in the design: the Mac and Windows apps need not be compatible, so no Windows code changes here and the Mac has its own model manifest
- the pure speech rules in `DeliaCore`, ported from Rust on the same cases, with a word clamped to the chunk's real audio and the last-word timing read from `shared/config/speech.json` (`lastWordSeconds`); the Rust twins of both become Windows follow-ups
- the Mac engine keys in `shared/config/speech.json`, with the Parakeet variant selected by `engines.mac.parakeet.version`, and the two Core ML Parakeet sets in the new `shared/config/models-mac.json`, nested paths validated by the shared check
- `python3 tools/delia.py models <set> [--manifest FILE]`, which fetches a set of the Mac manifest by default, or the named model manifest, with every size and sha256 checked
- the `DeliaSpeech` target: `SpeechEngine`, the presence check of a set by the manifest's sizes (R6), a transcription through a reader that never holds a recording whole, a warm-up, and Parakeet through FluidAudio with FluidAudio's logger silenced
- the `DeliaAudio` target's WAV reader
- the accuracy tests as opt-in hardware tests for both variants: English, Spanish and Russian word error rates and word times, with a Spanish reference and a word-time fixture added
- `delia-speech-bench`, a Release executable that measures cold, cached and same-process load, first-decode readiness, speed, CPU time, peak memory, swap and Core ML placement, each run written to `_prive/gate/`
- the real multilingual meetings in `_prive/meetings/`, the variant chosen by their English, Spanish and Russian WER with energy as the tie-break, and GigaAM references measured in an isolated venv
- the Russian rule, applied to that selected variant: Parakeet for every language, or GigaAM through sherpa-onnx for Russian; only in the second case the XCFramework, GigaAM, the link smoke test and the sherpa Parakeet benchmark adapter are built (Task 9)
- `python3 tools/delia.py energy`, which turns `powermetrics` captures into joules with a quiet baseline subtracted, and `apps/mac/scripts/speech-energy.sh`, which runs three bench runs per engine under `powermetrics` after the owner's `sudo -v`
- the baseline in `docs/platforms/mac.md` and the decisions in the last task: the variant, and the sherpa 10 % rule where sherpa stays

**Architecture:**
- **Pure rules:** `apps/mac/Packages/DeliaCore` gains `Rate.swift` (the one sample rate), `Cut.swift`, `Chunks.swift`, `Words.swift` and `Text.swift`, Swift twins of the Rust files, with no I/O. The chunk plan reads the audio through a closure, as `plan_chunks_from` does.
- **Modules with I/O:** `apps/mac/Packages/DeliaKit` gains `DeliaAudio` (the reader only; the writer and capture come in plan 2), `DeliaSpeech` (the config, the manifest rows, the engine interface, the transcription, Parakeet, and GigaAM only in Task 9) and the executable `DeliaSpeechBench`, product `delia-speech-bench`, which the app never links and where the sherpa Parakeet benchmark adapter would live. `DeliaSpeech` uses `DeliaCore` and the libraries, never `DeliaAudio` or `DeliaStore`; its tests and the bench use `DeliaAudio` and `DeliaStore`.
- **Libraries:** FluidAudio, a SwiftPM package pinned exactly with no trait, so only its ASR code is built. The product links sherpa-onnx only on the Russian rule's second branch (Task 9): a binary target whose XCFramework `apps/mac/scripts/sherpa-xcframework.sh` builds into the git-ignored `apps/mac/Vendor/` from the pinned archive and header of `shared/config/sherpa-onnx-mac.json`, with `check-all.sh` building or checking it before the package tests.
- **Models:** the Mac reads `shared/config/models-mac.json`, its own manifest with the same row shape as Windows' `models.json` and nested paths. A set is fetched with `python3 tools/delia.py models <set>` into `~/Library/Application Support/cloud.lazarev.delia/models/`, or the folder `DELIA_MODELS_DIR` names. Delia's own downloads come in plan 3.
- **The engine stage:** accuracy in Swift Testing hardware tests enabled only by `DELIA_HW_TESTS=1`, run for each Parakeet variant; every timing, memory, placement and energy number from `delia-speech-bench` built in Release, one run per process, written as JSON under `_prive/gate/`; energy from `powermetrics` around three bench runs, parsed by `tools/delialib/energy.py`. First measure both variants on the real meetings and measure Core ML energy. Select the variant, then apply the Russian rule to it. The GigaAM comparison uses a PyPI wheel in `_prive/`, before any product sherpa work.

**Tech Stack:** the reference-only PyPI wheel `sherpa-onnx==2.0.1` in an isolated venv; Swift 6.4.2 (Xcode 27.2) in the Swift 6 language mode, Swift Testing, Foundation, Core ML (`MLComputePlan`), `os`, FluidAudio 0.18.2; on the Russian rule's second branch only, sherpa-onnx 2.0.1 (its C API) with onnxruntime 1.28.2 inside; Bash, `libtool`, `xcodebuild -create-xcframework`, `afconvert`, `powermetrics`; Python 3.9+ standard library (`tools/delia.py`).

**Spec:** `plans/delia-mac-design.md` §1, §2, §4, §7, §8, §9, §10, §11 and §12, which wins over `plans/delia-design.md` for the Mac, with the owner's decision of 2026-11-04, the two-stage gate and the Russian rule that Task 1 writes into it; `docs/specs/speech.md`, the authority on the speech rules and references; `docs/specs/models.md` for the manifests; `docs/specs/recording.md` R14 for the WAV reader. Executors read all of them.

**Coverage and deferrals:**
- Plan 1 of four for Mac Phase 1. Plans 2 to 4 are written later, so this plan names them only where it defers something to them.
- **The owner's decision of 2026-11-04 (Task 1 writes it into design §1):** the Windows and Mac apps need not be compatible. A user stays on one platform; notes, voice prints, settings, model files and their formats never move between the apps. Specs describe each platform's behaviour, with a per-platform line where they differ; shared fixtures are used where a Mac rule is the same rule. Parity is no reason for any Mac choice, so this plan changes no Windows code: the Rust clamp bug and the Rust `lastWordSeconds` move are Windows follow-ups in design §11, for the Windows host.
- **The engine stage** (this plan): WER for English, Russian and Spanish through Delia's chunks, for both Parakeet variants; word times; cold, cached-new-process and same-process load and first-decode readiness; speed; peak memory and swap; Core ML compute-unit placement; energy per hour of audio. It decides the Parakeet variant, the Russian rule, and, where sherpa stays, FluidAudio against sherpa Parakeet.
- **The Parakeet variants (design §4):** `v3` (`parakeet-tdt-0.6b-v3-coreml`, FluidInference's conversion of NVIDIA's model, 6-bit palettized encoder) and `ultra` (`parakeet-ultra-coreml`, FluidInference's conversion of moondream's Parakeet Ultra, a full-precision post-training of v3 with an int8-linear encoder of 594 MB: the same tokenizer, 15 s window and decoder and joint contract, so only `AsrModels.loadLocal(…, version:)` differs). FluidAudio 0.18.2 has `AsrModelVersion.ultra`. Both are CC-BY-4.0. The decision rule is in Task 8 Step 8 and is confirmed in Task 11.
- **The Russian rule (design §4, ruling 18):** first select the Core ML variant by the lower mean meeting-set WER over English, Spanish and Russian; within 0.5 percentage points, the lower median net energy wins. R7, R10 and R11 must pass for that variant. Then compare that selected variant's Russian meeting WER with GigaAM v3 e2e_rnnt on exactly the same Russian meeting items. Parakeet keeps Russian only when its meeting WER is at most the GigaAM reference plus 2 percentage points and its FLEURS Russian WER is at most 12 %. Otherwise Task 9 runs and GigaAM handles Russian. R9 applies to whichever engine handles Russian. The reference uses the Windows model pin and the PyPI wheel `sherpa-onnx==2.0.1` in a venv under `_prive/`, without building the XCFramework into the product. GigaAM v3 rnnt without punctuation is also measured, for information only. No earlier FLEURS result decides this branch.
- **Diarization in plan 3** may use FluidAudio's `OfflineDiarizerManager` (Core ML) instead of sherpa's pyannote and CAM++, since prints need not match Windows; plan 3 decides by measurement. Task 1 writes that into the design; nothing of it is built here.
- **The system stage** (with plans 2 and 3, before plan 4 starts): R27's loopback within 3 points, the live latency with both sources, Stop-to-ready, and the energy of Auto restarts and diarization. Those need capture and the pipeline, and Auto and diarization run identically under both Parakeet engines, so they cannot change the engine choice; a failure there can still send Parakeet to the sherpa fallback. Task 1 writes this into the design.
- **To plan 2:** the WAV writer. **To plan 3:** diarization and voice prints, `DeliaNet` and the app's own downloads (`shared/fixtures/models/` stays pending), shared-decoder residency beyond what this plan needs, and, on the Russian rule's first branch, the removal of `engines.mac.gigaam` from the shared config together with Auto's engine switch (recording R29), which plan 3 owns.
- **`speech` stays in `shared/fixtures/pending.json`:** its two diarization fixtures are read by plan 3, which removes the entry once every file of the family is strictly replayed on the Mac. The Mac tests of this plan reach the speech fixtures through a joined path, not the whole name, so the fixtures check keeps the entry honest until then. `recording`, `note`, `models` and `voice-prints` stay pending too.
- **No shared fixture family covers the four ported rules:** the Rust pins them with inline unit tests, so the Swift ports replay those cases verbatim and add the Mac's.
- **Versions:** FluidAudio's latest release is 0.18.2 (2026-11-01), the design's pin. sherpa-onnx's latest release is 2.0.1 (2026-10-26), the Windows pin, used on the second branch because it is the latest, not for parity.
- **Windows:** nothing. `shared/config/models.json` and every Windows test stay untouched; the Mac manifest is `shared/config/models-mac.json`.
- **Encoder precision:** both variants load with FluidAudio's default `encoderPrecision: .int8`, which names `Encoder.mlmodelc` of each set: the 6-bit palettized encoder for v3 and the int8-linear one for Ultra. If both variants fail an accuracy limit, the first remedy is v3's `.int8V2` (`Encoder_v2.mlmodelc`, FluidAudio's re-quantized rebuild for issue 760) with its rows in the Mac manifest, before anything else changes.
- **FluidAudio's token text** drops the `▁`: `TokenTiming.token` carries a space in its place (`normalizedTimingToken` in `AsrManager.swift`). R5 reads both.
- **Windows tests for R10 and R11** are a Windows follow-up, said in the spec and listed in design §11.

**Hosts:**
- **[Mac]** tasks run in a Claude Code session on the owner's Mac (Apple M3, 16 GB, macOS 27.0.1, Xcode 27.2, Swift 6.4.2, XcodeGen 2.46.0). It works on branch `mac/phase-1-speech-gate`, made from an up-to-date `main`.
- **[Owner]** is a person's action: `sudo -v` before the energy runs, and the Instruments step if `MLComputePlan` cannot read a model.

**Status:** open; Tasks 1–11 are to do. Task 9 runs only on the Russian rule's second branch. Ruling 18 supersedes the earlier short-reference variant choice and Russian comparator.

**Order:** Tasks 1–7, then Task 8 through Step 7, including the meeting runs. Task 8 Step 8 first calls Task 10 through its Core ML energy runs and result commit. It then selects the variant and applies the Russian rule. Only then may Task 9 run. Task 10 resumes for the sherpa energy runs, if needed, and the complete baseline. Task 11 confirms the decisions and removes the losing variant. Task numbers stay as written.

**Evidence:** before any measured run in Tasks 7–10, commit its implementation, tests and command docs, then require `git status --porcelain` to be empty. Build from that clean commit and check the tree again. Use the full `git rev-parse HEAD`, never the preceding commit or a short SHA. Write results only into ignored artifacts during the run. Measured numbers go into a later documentation commit. A changed measurement implementation starts a new clean tested SHA.

Task 7 creates `_prive/gate/evidence.json`. It has `schema: 1`, a `measurements` list and a `decision` object. Each measurement names `kind`, `engine`, `variant` where used, `testedSHA`, `artifact`, `artifactSha256`, the input and model manifest hashes, and `russianDecision` (`pending`, `parakeet` or `gigaam` at capture time). Artifacts live under `_prive/gate/<full tested SHA>/`; paths are relative to the checkout. The decision names the selected variant, the Russian engine, the three language WERs, both means, the energy medians, the selected variant's FLEURS WER, the GigaAM e2e_rnnt meeting WER, the rule and the measurement entries it uses. Its Russian value stays `pending` until selection and comparison finish. The rnnt result is marked `informational`. Each later task reads and validates this file first, follows its paths across SHAs, and adds entries without relabelling older evidence. A rerun gets a new artifact name. A missing artifact or a hash mismatch stops the decision. Documentation records the tested SHAs separately from its own commit; it copies the evidence map so the ignored index is not the only record.

**Earlier draft checks** (2026-11-04, on the owner's Mac, outside the repository, in two copies of `apps/mac`, `shared/` and `tools/` with the plan's changes applied: one without sherpa for Tasks 1 to 8, one with it for Task 9):
- The Swift of Task 1, exactly as written, passed `swift test` in `DeliaCore`: `✔ Test run with 15 tests in 0 suites passed`. The clamp test failed on the unclamped words (`Expectation failed: close(words[0].start, 15.06) && close(words[0].end, 15.06)`) and passed after the fix.
- The Core ML sets: the Hugging Face trees of `FluidInference/parakeet-tdt-0.6b-v3-coreml` at `7dd20fe6…` and `FluidInference/parakeet-ultra-coreml` at `95eaa59a…` were listed through the API; the 21 and 18 files FluidAudio loads were downloaded (483,105,645 and 632,162,964 bytes) and hashed; every LFS file's sha256 equals its LFS oid. `parakeet-ultra-coreml`'s card says CC-BY-4.0 with base model `moondream/parakeet-ultra`.
- FluidAudio 0.18.2 (tag commit `e396cf780c4abf8e395087467c0585d3b0d17f68`), read in the checkout SwiftPM made: `AsrModelVersion.ultra` exists and maps to `FluidInference/parakeet-ultra-coreml`, loading the same five files as v3; `AsrModels.loadLocal(from:version:configuration:encoderPrecision:encoderComputeUnits:)`, `AsrManager(config:models:)` (there is no `initialize(models:)`), `AsrManager.transcribe(_:decoderState:language:)` on `[Float]`, `ASRResult.tokenTimings` with `token`, `startTime`, `endTime`, `TdtDecoderState.make(decoderLayers:)`, `ModelHub.offlineMode`, and `AppLogger.minimumLevel` (`Level` has `.fault`) and `AppLogger.mirrorsToConsole`, both `public static var`. `loadLocal` and `parseVocabulary` log the model paths at info and warning level through `AppLogger`.
- The earlier Swift of Tasks 4 to 8 compiled with FluidAudio resolved (`traits: []`; SwiftPM still downloads FluidAudio's 87 MB `NemoTextProcessing.xcframework.zip` at resolution and links nothing of it) and passed `swift test`: 14 store, 13 speech (4 hardware tests skipped), 2 bench and 3 audio tests. The decode-time length check and the presence check were each shown failing their test when removed.
- With `DELIA_HW_TESTS=1` and the sets in `DELIA_MODELS_DIR`, the accuracy tests of Task 7 passed for both variants: v3 English 0.79 % (1 error in 126), Spanish 1.92 % (1 in 52), Russian 3.33 % (2 in 60); Ultra English 0.00 %, Spanish 1.92 %, Russian 0.00 %; all 126 aligned words found with every start within 0.5 s (worst 0.29 s) for both.
- `delia-speech-bench` of Task 8, built in Release and run as the binary from a detached utility task: the JSON records `qos` and `task` as `utility`; a relative path and a short WAV for `--hour` are refused with exit 1 and no JSON. Cold load 17.10 s (v3) and 10.94 s (Ultra) with first-decode readiness 0.06 s later (Core ML compiling the model; its cache appeared at `~/Library/Caches/delia-speech-bench/com.apple.e5rt.e5bundlecache`), cached new process 0.12 s and 0.10 s, same process 0.11 s and 0.10 s; the references at 116 to 161 × real time; the hour of English in 25.9 s (139 ×, 31.9 s CPU, 222 MB peak, no swap delta) for v3 and 26.7 s (135 ×, 32.6 s CPU, 217 MB) for Ultra; placement with FluidAudio's compute units, both variants: the encoder's 1,385 assigned operations 99.5 % on the Neural Engine, 2,013 unassigned; the preprocessor, decoder and joint 100 % on the CPU.
- The sherpa copy (Task 9): the release archive (20,829,454 bytes, sha256 `d7a9b14f…`, 14 arm64 archives; `libsherpa-onnx-c-api.a` is not self-contained) and the header (sha256 `5698f38b…`) pinned in `shared/config/sherpa-onnx-mac.json`; the script's `--check` failed with `has no stamp`, `the module map … is not the expected one` and `has no Info.plist` on the respective damage, each rebuilt by the normal mode; the link smoke test passed; GigaAM through the C API gave Russian WER 3.33 % at 15.7 × real time with a 383 MB peak.
- `tools/delia.py` of Tasks 2, 3, 9 and 10 and its tests passed: `Ran 103 tests` and `OK`, three runs, with `-W error::ResourceWarning`. These were the earlier parser's tests. Task 10 replaces its CPU-column and completion handling. Its fixtures are synthetic powermetrics-format text, not a real capture (no `sudo` here); the first real capture of Task 10 confirms the format, failing-test-first if it differs.
- The Spanish reference and the word-time fixture of Task 7 and the hour of English of Task 8 were built as written; their hashes and counts are in those tasks.
- `xcodegen` and the `xcodebuild` Debug build of the app passed in the sherpa copy with the new package graph.
- Not run: `check-all.sh` end to end, the energy script past its argument and `sudo` guards, the hour of Russian, the sherpa Parakeet benchmark adapter (its set was not downloaded), and `MLComputePlan` on a model it cannot read.

## Global Constraints

- **Identity:** `cloud.lazarev.delia`, display name `Delia`. Swift code never spells the identifier: the tests and the bench read `shared/config/app.json` to find the data folder, as the app does.
- **Platforms:** macOS 26.0 or later, Apple Silicon only.
- **Data folder:** `~/Library/Application Support/cloud.lazarev.delia/`; the models are in its `models/` folder, one subfolder per set, with nested paths inside a set.
- **Versions:** every dependency is the latest stable release, checked against upstream on the day and pinned exactly, each with a row in `docs/architecture/dependencies.md`: Xcode 27.2 with Swift 6.4.2 (`swift-tools-version: 6.4`, `SWIFT_VERSION = 6.0`), XcodeGen 2.46.0, FluidAudio `exact: "0.18.2"` with no trait (its `Package.resolved` committed), the two Core ML sets each pinned to one Hugging Face commit with every file's size and sha256, and the reference-only PyPI wheel `sherpa-onnx==2.0.1` in Task 8; only in Task 9, the product sherpa-onnx 2.0.1 pinned by size and sha256 with its header in `shared/config/sherpa-onnx-mac.json`.
- **Nothing hardcoded:** the engine keys and timings live in `shared/config/speech.json`, the Mac's model files in `shared/config/models-mac.json`, the sherpa archive in `shared/config/sherpa-onnx-mac.json`. `DeliaSpeech` takes the config and the manifest as parameters; the tests read `shared/` from the checkout through `#filePath`; the bench takes the checkout as an argument. The one constant in code is the list of files FluidAudio loads, which is FluidAudio's contract, and the sherpa file names, which are the sets' contract, as on Windows.
- **Strings:** this plan adds no user-facing text.
- **Secrets:** none.
- **Network:** `DeliaSpeech` opens no connection: `ModelHub.offlineMode` is on before any FluidAudio call, and `loadWithAutoRecovery` is never called. Only the models command, the reference venv recipe, the meeting fetch script and the XCFramework script download, from pinned sources; none sends call content.
- **Docs:** current state only, one scope line each, a behaviour change and its docs in the same commit, `docs/README.md` generated. No doc points at this plan: every measuring command and recipe lives in `docs/development/hardware-tests.md`, `docs/platforms/mac.md`, the bench or the scripts, so the docs reproduce the gate without the plan. Every backticked path that starts with `apps/`, `shared/`, `tools/`, `docs/` or `plans/` must exist in the checkout: name the git-ignored `Vendor/SherpaOnnx.xcframework` and `_prive/` without a prefix.
- **Tests:** Swift Testing only; tags `// spec: <spec> R<n>` in files under `Tests`; a bug fix starts with a failing test; hardware tests are `.enabled(if:)` on `DELIA_HW_TESTS=1`, so `swift test` skips them and `check-all.sh` stays green without models, and each has a row in `docs/development/hardware-tests.md`. Timing, memory and energy come only from the bench, never from a test. Every measurement artifact lives under `_prive/gate/<full tested SHA>/`. `_prive/gate/evidence.json` records its actual implementation SHA and hash; every later task reads it, never memory or an assumed current `$gate` folder.
- **Concurrency:** each engine is an actor; `decode` runs on it, off the main actor. `chunkPlan` is `nonisolated let`.
- **Logging:** the unified log (`os.Logger`) only, error codes and counts marked `.public`; never paths, audio text or raw error descriptions. FluidAudio's own logger is raised to `.fault` with its console mirror off before any FluidAudio call.
- **Commits:** small, with a plain imperative subject and no trailers, never `--no-verify`, on branch `mac/phase-1-speech-gate`, pushed with `git push -u origin mac/phase-1-speech-gate` and the remote SHA checked with `git ls-remote origin mac/phase-1-speech-gate` after each push, never force-pushed.
- **Line endings:** LF on every text file.
- **Desktop input:** none on any host.
- **`sudo`:** an agent never runs `sudo` without `-n`, and never types a password. `powermetrics` runs after the owner's `sudo -v`, through `apps/mac/scripts/speech-energy.sh`.
- **No Windows code:** nothing under `apps/windows/` changes, and `shared/config/models.json` stays as it is (owner decision of 2026-11-04). Windows follow-ups are listed in design §11.
- **Downloads outside the repo:** the hour-long audio, the LibriSpeech and FLEURS archives and every measurement artifact go in the git-ignored `_prive/`, each in its own folder, with the exact source and command in `docs/development/hardware-tests.md`.
- **No macOS CI:** every Mac check runs on the owner's Mac through `apps/mac/scripts/check-all.sh`, and its output goes in the pull request.

## Review Focus

1. **A word inside the real audio, the chunk offset once:**
   - **Case:** a 0.1 s tail chunk at 14.96 s, padded to 0.3 s, whose token the model places at 0.24 s; a token before the chunk's start.
   - **Expected:** every token's time is clamped to the chunk's real bounds before the offset is added once, so no word starts or ends after the audio does (on the Mac; Windows has the same fix as a follow-up).
   - **Pinned by:** `aTokenInThePaddingIsClampedToTheRealAudio` and `tokensMakeWordsWithTheirTimes` (Task 1), `transcribeSkipsSilentChunksAndFailsOnAFailedChunk` (Task 5, the offsets through a fake engine) and `parakeetTimesTheWords` (Task 7, both variants against the aligned reference).
2. **One FluidAudio pass per chunk:**
   - **Case:** a chunk of 239,360 samples, and one of more.
   - **Expected:** 14.96 s is 187 frames of 1,280 samples, under FluidAudio's 240,000-sample pass, so its own chunker and seam repair never run. A longer chunk is refused with `nil` by a guard in `ParakeetEngine.decode`; that guard needs the model and is unpinned.
   - **Pinned by:** `theConfigReadsTheMacEngineKeys` (Task 5).
3. **A failed chunk never becomes a complete transcript, and a recording is never held whole:**
   - **Case:** an engine that gives no result for one chunk; a reader that comes back short while planning; one that is whole while planning and short when the chunk is read again for decoding; a first decode that gives nothing.
   - **Expected:** `transcribe` returns `nil`, not the words of the other chunks; a silent chunk is skipped; the reader-based entry reads one chunk's worth at a time, throws `ShortReadError` on a short planning read and returns `nil` on a short decode-time read; `warmUp` throws `loadFailed`, and the bench writes no artifact.
   - **Pinned by:** `transcribeSkipsSilentChunksAndFailsOnAFailedChunk` and `warmUpFailsWhenTheFirstDecodeGivesNoResult` (Task 5).
4. **A set is present only at its manifest sizes:**
   - **Case:** a missing nested file, a file of the wrong size, a folder where a file should be, a set with no rows.
   - **Expected:** `modelMissing` naming the set, before any model is opened.
   - **Pinned by:** `aSetIsPresentOnlyWithEveryFileAtItsManifestSize` and `missingModelIsModelMissing` (Tasks 5 and 6), `test_a_wrong_sha256_or_size_leaves_no_file` (Task 3).
5. **Nothing passes falsely on a bad model path, a bad sampler capture, a failed swap reading or a damaged XCFramework:**
   - **Case:** a manifest row `a-set/../x` or `C:/escape/x`; a `powermetrics` capture with no sample, a missing subsystem or no bench row; a `sysctl` that fails; and, where Task 9 ran, `check-all.sh` with the XCFramework's header or module map damaged.
   - **Expected:** the shared check and the models command refuse the row before touching a file; the energy command fails instead of printing 0 J; the bench fails instead of writing 0 bytes of swap; the script rebuilds the XCFramework from the pinned archive and header, `--check` names what is wrong, and the linked sherpa-onnx must report the pinned version.
   - **Pinned by:** `test_a_model_name_is_a_canonical_relative_path_and_names_one_file` and `test_a_row_that_escapes_the_models_folder_is_refused_before_anything_is_fetched` (Task 3), `test_a_capture_without_samples_or_without_a_subsystem_is_an_error` and `test_a_failed_run_with_a_bench_row_is_not_a_measurement` (Task 10), `aFailedSwapReadingFailsTheRun` (Task 8), and, in Task 9, `test_the_mac_pin_matches_the_library_version_and_has_its_shape` and `theLinkedSherpaOnnxIsThePinnedVersion`.

---

### Task 1 [Mac]: The design amendment, and the pure speech rules in `DeliaCore`

**Rules for this task:** `DeliaCore` imports nothing; the Swift mirrors the Rust line by line and its tests replay the Rust cases verbatim, with the Mac's cases next to them; Unicode scalars are trimmed and compared wherever the Rust trims chars or compares bytes; a bug fix starts with a failing test; tags `// spec: speech R<n>`; docs change in the same commit as the behaviour; the design amendment lands in this task's commit; no Windows code changes (owner decision of 2026-11-04): the Rust twins of the clamp and of `lastWordSeconds` become Windows follow-ups in design §11; commits are small with a plain imperative subject, on `mac/phase-1-speech-gate`.

**Files:**
- Create:
  - `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Rate.swift`, `Cut.swift`, `Chunks.swift`, `Words.swift`, `Text.swift`
  - `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/SpeechTests.swift`
- Modify: `plans/delia-mac-design.md` (§1, §2, §4, §10, §11), `plans/README.md`, `docs/architecture/overview.md`, `docs/specs/speech.md` (R5 and Code), `docs/README.md` (generated).

**Interfaces:**
- **Consumes:** the Rust in `apps/windows/crates/delia-core/src/cut.rs`, `apps/windows/crates/delia-speech/src/chunks.rs`, `apps/windows/crates/delia-speech/src/words.rs` and `apps/windows/crates/delia-core/src/text.rs`, and their unit tests.
- **Produces:**

```swift
public let sampleRate = 16_000
public func samples(_ seconds: Double) -> Int
public func seconds(_ samples: Int) -> Double
public func quietest(_ part: [Float], window: Int, search: Int) -> Int
public struct Chunk: Equatable, Sendable { public let offset: Int; public let count: Int; public let silent: Bool; public init(offset:count:silent:) }
public struct ChunkPlan: Sendable { public let maxSamples: Int; public let quietWindow: Int; public let search: Int; public init(maxSamples:quietWindow:search:) }
public struct ShortReadError: Error, Equatable { public let offset: Int; public let wanted: Int; public let got: Int }
public func planChunks(total: Int, plan: ChunkPlan, read: (_ offset: Int, _ count: Int) throws -> [Float]) throws -> [Chunk]
public func planChunks(_ samples: [Float], plan: ChunkPlan) -> [Chunk]
public func padded(_ chunk: [Float], to minSamples: Int) -> [Float]
public struct TimedWord: Equatable, Sendable { public var text: String; public var start: Double; public var end: Double; public init(text:start:end:) }
public func wordsFromTokens(_ tokens: [String], times: [Double], offset: Double, length: Double, lastWord: Double) -> [TimedWord]
public func normalizedWords(_ s: String) -> [String]
public func wordDistance(_ reference: [String], _ hypothesis: [String]) -> Int
```

**The clamp (R5):** the Rust adds the chunk's offset to a token's time and only bounds the last word's end, so a token the model places in the padding (a 0.1 s tail padded to 0.3 s, token at 0.24 s) gives a word after the real audio ends. The Swift port clamps every token's time to `0...length` of the real, unpadded chunk before the offset is added; the last word still ends at most `lastWordSeconds` after its last token and within the chunk. The Rust keeps the bug until the Windows host fixes it (design §11).

**The last-word timing (R5):** `LAST_WORD_SECONDS = 0.25` in `words.rs` is a timing in code, against AGENTS.md. The Mac reads it from `shared/config/speech.json` as `lastWordSeconds` beside `minDecodeSeconds` (Task 2 writes the file): the Swift port takes it as a parameter, which `SpeechConfig` supplies (Task 5). Windows keeps its constant until its follow-up; its serde `Config` has no `deny_unknown_fields`, so the new key never breaks it.

- [ ] **Step 1: Make the branch.** `git switch main && git pull --ff-only && git switch -c mac/phase-1-speech-gate`.
- [ ] **Step 2: Write the failing tests.** `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/SpeechTests.swift`:

```swift
// The cut, the chunks, the words and the word comparison (docs/specs/speech.md R2 to R5, R7), on the same cases
// as the Rust tests in apps/windows/crates/delia-core and delia-speech.

import DeliaCore
import Foundation
import Testing

private let rate = sampleRate

/// The chunk plan of `shared/config/speech.json`: a 0.1 s window searched over the last 8 s.
private func plan(maxSeconds: Double) -> ChunkPlan {
    ChunkPlan(maxSamples: Int(maxSeconds * Double(rate)), quietWindow: rate / 10, search: rate * 8)
}

private func tone(_ seconds: Double) -> [Float] {
    (0..<Int(Double(rate) * seconds)).map { i in
        Float(sin(2 * Double.pi * 300 * Double(i) / Double(rate))) * 0.5
    }
}

/// Speech-like noise whose loudness changes every 0.37 s, so every cut lands somewhere different.
private func noise(_ count: Int) -> [Float] {
    var seed: UInt32 = 20_261_102
    return (0..<count).map { i in
        seed = seed &* 1_664_525 &+ 1_013_904_223
        let level = 0.05 + Float((i / (rate * 37 / 100)) % 7) * 0.05
        return Float(seed >> 8) / Float(1 << 24) * 2 * level - level
    }
}

private func close(_ a: Double, _ b: Double) -> Bool {
    abs(a - b) < 1e-6
}

// spec: speech R2
@Test func theCutFallsInTheMiddleOfTheQuietestWindowOfTheSearch() {
    var part = [Float](repeating: 0.5, count: 100)
    part.replaceSubrange(70..<80, with: [Float](repeating: 0, count: 10))
    #expect(quietest(part, window: 10, search: 40) == 75)
    // A quiet window before the search span does not count.
    var early = [Float](repeating: 0.5, count: 100)
    early.replaceSubrange(10..<20, with: [Float](repeating: 0, count: 10))
    #expect(quietest(early, window: 10, search: 40) == 65, "the first of equally loud windows")
    #expect(quietest([0.5, 0.5, 0.5], window: 10, search: 40) == 3, "no window fits")
}

// spec: speech R2
@Test func longAudioIsCutInTheQuiet() {
    var samples = tone(25)
    samples += [Float](repeating: 0, count: rate)  // a pause from 25 s to 26 s
    samples += tone(20)
    let parts = planChunks(samples, plan: plan(maxSeconds: 28))
    #expect(parts.count == 2)
    let cut = Double(parts[1].offset) / Double(rate)
    #expect((25.0...26.0).contains(cut), "cut at \(cut)")
    #expect(parts.map(\.count).reduce(0, +) == samples.count)
    #expect(planChunks(Array(samples[..<1000]), plan: plan(maxSeconds: 28)) == [Chunk(offset: 0, count: 1000, silent: false)])
}

// spec: speech R2
@Test func chunksCoverTheAudioExactly() {
    let samples = noise(rate * 100)
    // The Rust cases, then the Mac's 14.96 s.
    for maxSeconds in [28.0, 20.0, 15.0, 14.96] {
        let parts = planChunks(samples, plan: plan(maxSeconds: maxSeconds))
        #expect(parts.count >= Int((100 / maxSeconds).rounded(.up)))
        var next = 0
        for part in parts {
            #expect(part.offset == next, "no gap and no overlap at \(maxSeconds) s")
            #expect(part.count > 0 && part.count <= Int(maxSeconds * Double(rate)), "\(part.count) samples at \(maxSeconds) s")
            next = part.offset + part.count
        }
        #expect(next == samples.count)
    }
    #expect(planChunks([], plan: plan(maxSeconds: 28)).isEmpty)
    #expect(planChunks(Array(samples[..<(rate * 28)]), plan: plan(maxSeconds: 28)) == [Chunk(offset: 0, count: rate * 28, silent: false)])
}

// spec: speech R2 R3
@Test func chunksPlannedThroughAReaderMatchAndReadOneChunkAtATime() throws {
    var samples = noise(rate * 100)
    samples.replaceSubrange(rate * 30..<rate * 90, with: [Float](repeating: 0, count: rate * 60))
    // The Rust cases are the Windows engines, 28 s and 20 s; the Mac's Parakeet is 14.96 s.
    for maxSeconds in [28.0, 20.0, 14.96] {
        let most = Int(maxSeconds * Double(rate))
        var reads: [Int] = []
        let planned = try planChunks(total: samples.count, plan: plan(maxSeconds: maxSeconds)) { offset, count in
            reads.append(count)
            return Array(samples[offset..<offset + count])
        }
        #expect(planned == planChunks(samples, plan: plan(maxSeconds: maxSeconds)))
        #expect(planned.contains { $0.silent })
        #expect(reads.allSatisfy { $0 <= most }, "\(reads)")
    }
    // A read that comes back short, as from a WAV that shrank, is an error and not a shorter plan: the Rust case
    // with Windows' Parakeet at 28 s, then the Mac's 14.96 s.
    let short = #expect(throws: ShortReadError.self) {
        try planChunks(total: samples.count, plan: plan(maxSeconds: 28)) { offset, count in
            Array(samples[offset..<offset + count / 2])
        }
    }
    #expect(short?.offset == 0 && short?.wanted == 448_000 && short?.got == 224_000, "\(String(describing: short))")
    let shortMac = #expect(throws: ShortReadError.self) {
        try planChunks(total: samples.count, plan: plan(maxSeconds: 14.96)) { offset, count in
            Array(samples[offset..<offset + count / 2])
        }
    }
    #expect(shortMac?.wanted == 239_360 && shortMac?.got == 119_680, "\(String(describing: shortMac))")
}

// spec: speech R3
@Test func onlyExactDigitalSilenceIsSilent() {
    var samples = [Float](repeating: 0, count: rate * 80)
    // Quiet audio at the very end must still reach the recognizer.
    let tail = samples.count - rate
    samples.replaceSubrange(tail..., with: [Float](repeating: 0.00001, count: rate))
    // The Rust case is Windows' Parakeet, 28 s; the Mac's is 14.96 s.
    for maxSeconds in [28.0, 14.96] {
        let chunks = planChunks(samples, plan: plan(maxSeconds: maxSeconds))
        #expect(chunks.count >= 3)
        let last = chunks[chunks.count - 1]
        #expect(chunks.dropLast().allSatisfy { $0.silent }, "\(chunks)")
        #expect(!last.silent)
        #expect(last.offset < tail && last.offset + last.count == samples.count)
    }
    #expect(planChunks([0, 0.00001, 0], plan: plan(maxSeconds: 28)) == [Chunk(offset: 0, count: 3, silent: false)])
    #expect(planChunks([0, -0.0, 0], plan: plan(maxSeconds: 28)) == [Chunk(offset: 0, count: 3, silent: true)])
}

// spec: speech R4
@Test func aShortFinalStretchIsPaddedNotDropped() {
    // The quietest window sits just before the end, so the cut leaves a 0.15 s tail.
    var samples = [Float](repeating: 0.1, count: rate * 28 + rate / 10)
    samples.replaceSubrange(rate * 28 - rate / 10..<rate * 28, with: [Float](repeating: 0, count: rate / 10))
    let chunks = planChunks(samples, plan: plan(maxSeconds: 28))
    #expect(chunks.count == 2)
    let tail = chunks[1]
    #expect(!tail.silent && tail.count < rate / 4, "\(tail)")
    let audio = Array(samples[tail.offset..<tail.offset + tail.count])
    let input = padded(audio, to: rate / 4)
    #expect(input.count == rate / 4)
    #expect(Array(input[..<audio.count]) == audio)
    #expect(input[audio.count...].allSatisfy { $0 == 0 })
    let long = [Float](repeating: 0.1, count: rate)
    #expect(padded(long, to: rate / 4) == long)
}

// spec: speech R5
@Test func tokensMakeWordsWithTheirTimes() {
    var words = wordsFromTokens(
        [" Ne", " vous", " dem", "ande", "z", " pas", "."], times: [0, 0.16, 0.32, 0.4, 0.56, 0.72, 0.8],
        offset: 10, length: 2, lastWord: 0.25)
    #expect(words.map(\.text) == ["Ne", "vous", "demandez", "pas."])
    let starts = [10.0, 10.16, 10.32, 10.72]
    let ends = [10.16, 10.32, 10.72, 11.05]  // each word ends where the next starts; the last 0.25 s after its token
    for (w, (start, end)) in zip(words, zip(starts, ends)) {
        #expect(close(w.start, start) && close(w.end, end), "\(w)")
    }

    // The last word ends within the chunk; `▁` starts a word like a space, also when it stands alone.
    words = wordsFromTokens(["▁It", "▁", "5", "▁wor", "ld"], times: [0, 0.32, 0.4, 0.56, 0.8], offset: 3, length: 0.9, lastWord: 0.25)
    #expect(words.map(\.text) == ["It", "5", "world"])
    #expect(close(words[0].end, 3.32) && close(words[1].start, 3.32) && close(words[1].end, 3.56))
    #expect(close(words[2].start, 3.56) && close(words[2].end, 3.9), "\(words[2])")

    // A bare space at the end starts no word: the word before it is the last word.
    words = wordsFromTokens([" a", " "], times: [0, 0.5], offset: 0, length: 2, lastWord: 0.25)
    #expect(words.count == 1)
    #expect(close(words[0].end, 0.25), "\(words)")

    #expect(wordsFromTokens([], times: [], offset: 0, length: 1, lastWord: 0.25).isEmpty)
}

// spec: speech R5
@Test func aTokenInThePaddingIsClampedToTheRealAudio() {
    // A 0.1 s tail chunk at 14.96 s, padded to 0.3 s for the model, whose one token the model places at 0.24 s:
    // the word lies inside the real audio, which ends at 15.06 s.
    let words = wordsFromTokens(["▁yes"], times: [0.24], offset: 14.96, length: 0.1, lastWord: 0.25)
    #expect(words.count == 1)
    #expect(close(words[0].start, 15.06) && close(words[0].end, 15.06), "\(words)")
    // A token before the chunk, a negative time, is clamped to its start.
    let early = wordsFromTokens(["▁a", "▁b"], times: [-0.5, 0.05], offset: 10, length: 0.1, lastWord: 0.25)
    #expect(close(early[0].start, 10) && close(early[0].end, 10.05) && close(early[1].end, 10.1), "\(early)")
}

// spec: speech R5
@Test func tokensAreTrimmedAndComparedByScalar() {
    // A combining mark right after the marker stays in the piece, as the Rust keeps it after trimming the char.
    let words = wordsFromTokens(["▁e", "\u{301}", "▁x"], times: [0, 0.1, 0.2], offset: 0, length: 1, lastWord: 0.25)
    #expect(words.map(\.text) == ["e\u{301}", "x"])
    // Canonically equal strings with different scalars are two different words, as bytes differ in Rust.
    #expect(wordDistance(["é"], ["e\u{301}"]) == 1)
    #expect(wordDistance(["é"], ["é"]) == 0)
}

// spec: speech R7
@Test func normalizedWordsFollowTheSpike() {
    #expect(normalizedWords("Ёлка, DON'T—stop!") == ["елка", "don", "t", "stop"])
    #expect(normalizedWords("  Twenty-1 \n") == ["twenty", "1"])
    #expect(normalizedWords(" .,— ").isEmpty)
}

// spec: speech R7
@Test func wordDistanceCountsEdits() {
    func words(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }
    #expect(wordDistance(words("a b c"), words("a b c")) == 0)
    #expect(wordDistance(words("a b c"), words("a x c")) == 1)
    #expect(wordDistance(words("a b c"), words("a c")) == 1)
    #expect(wordDistance(words("a b c"), words("a b b c d")) == 2)
    #expect(wordDistance(words("a b c"), []) == 3)
    #expect(wordDistance([], words("a b")) == 2)
    #expect(wordDistance(words("the cat sat"), words("cat sat the")) == 2)
}
```

- [ ] **Step 3: Run them; they fail.** `swift test --package-path apps/mac/Packages/DeliaCore`. Expected: the build fails with `error: cannot find 'sampleRate' in scope`, and the same for `quietest`, `ChunkPlan`, `planChunks`, `Chunk`, `ShortReadError`, `padded`, `wordsFromTokens`, `normalizedWords` and `wordDistance`.
- [ ] **Step 4: Implement,** mirroring the Rust. The clamp in `Words.swift` is the one line `let at = offset + min(max(…, 0), length)`; everything else is a port.

`apps/mac/Packages/DeliaCore/Sources/DeliaCore/Rate.swift`:

```swift
// The one sample rate of Delia's audio: every WAV holds, and every model takes, 16 kHz mono
// (docs/specs/recording.md R13, docs/specs/speech.md).

public let sampleRate = 16_000

/// Seconds as a whole number of samples, rounded down.
public func samples(_ seconds: Double) -> Int {
    Int(seconds * Double(sampleRate))
}

/// A sample count as seconds.
public func seconds(_ samples: Int) -> Double {
    Double(samples) / Double(sampleRate)
}
```

`apps/mac/Packages/DeliaCore/Sources/DeliaCore/Cut.swift`:

```swift
// Where a stretch of speech is cut so that both pieces decode: in the middle of its quietest window
// (docs/specs/speech.md R2, docs/specs/recording.md R34). A cut in the middle of a word can leave the recognizer
// with no words for a whole piece.

/// The middle of the quietest `window`-sample window in the last `search` samples of `part`, stepping half a window
/// at a time; the first of equally quiet windows wins. `part.count` when no window fits. `window` is at least 2, so
/// the cut always falls after the start of `part`.
public func quietest(_ part: [Float], window: Int, search: Int) -> Int {
    let window = max(window, 2)
    let limit = part.count
    var best = limit
    var bestEnergy = Double.greatestFiniteMagnitude
    var at = limit - min(search, limit)
    while at + window <= limit {
        var energy = 0.0
        for s in part[at..<at + window] {
            energy += Double(s) * Double(s)
        }
        if energy < bestEnergy {
            bestEnergy = energy
            best = at + window / 2
        }
        at += window / 2
    }
    return best
}
```

`apps/mac/Packages/DeliaCore/Sources/DeliaCore/Chunks.swift`:

```swift
// Long audio cut into the chunks a model takes at once (docs/specs/speech.md R2), the chunks of digital silence
// (R3), and a short chunk padded for the model (R4). The audio is read one chunk's worth at a time through a
// closure, so a long recording is never held whole.

/// A stretch of the recording, in samples. `silent` when every sample is exactly 0.0.
public struct Chunk: Equatable, Sendable {
    public let offset: Int
    public let count: Int
    public let silent: Bool

    public init(offset: Int, count: Int, silent: Bool) {
        self.offset = offset
        self.count = count
        self.silent = silent
    }
}

/// How chunks are cut: at most `maxSamples` each, at the middle of the quietest `quietWindow`-sample window in the
/// last `search` samples before the limit (R2).
public struct ChunkPlan: Sendable {
    public let maxSamples: Int
    public let quietWindow: Int
    public let search: Int

    public init(maxSamples: Int, quietWindow: Int, search: Int) {
        self.maxSamples = maxSamples
        self.quietWindow = quietWindow
        self.search = search
    }
}

/// A read that came back short, as from a WAV that shrank.
public struct ShortReadError: Error, Equatable {
    public let offset: Int
    public let wanted: Int
    public let got: Int
}

/// R2, R3: the chunks of `total` samples that `read(offset, count)` gives, each read once, with the silent ones
/// marked. A read that comes back short is an error, not a shorter plan.
public func planChunks(
    total: Int, plan: ChunkPlan, read: (_ offset: Int, _ count: Int) throws -> [Float]
) throws -> [Chunk] {
    let maxSamples = max(plan.maxSamples, 1)
    var out: [Chunk] = []
    var start = 0
    while start < total {
        let want = min(maxSamples, total - start)
        let part = try read(start, want)
        guard part.count == want else {
            throw ShortReadError(offset: start, wanted: want, got: part.count)
        }
        let count = total - start <= maxSamples
            ? want
            : quietest(part, window: plan.quietWindow, search: plan.search)
        // Only exact digital silence: a threshold would also drop quiet speech.
        out.append(Chunk(offset: start, count: count, silent: part[..<count].allSatisfy { $0 == 0 }))
        start += count
    }
    return out
}

/// R2, R3: the chunks of `samples`, held whole.
public func planChunks(_ samples: [Float], plan: ChunkPlan) -> [Chunk] {
    // A slice reads whole, so the read never throws.
    try! planChunks(total: samples.count, plan: plan) { offset, count in Array(samples[offset..<offset + count]) }
}

/// R4: a chunk shorter than `minSamples`, padded with digital silence to that length. A few samples would abort
/// the process inside the model, which needs at least one feature frame.
public func padded(_ chunk: [Float], to minSamples: Int) -> [Float] {
    chunk.count >= minSamples ? chunk : chunk + [Float](repeating: 0, count: minSamples - chunk.count)
}
```

`apps/mac/Packages/DeliaCore/Sources/DeliaCore/Words.swift`:

```swift
// A model's tokens as words with their times on the recording's timeline (docs/specs/speech.md R5).

/// A word with its start and end in seconds on the recording's timeline.
public struct TimedWord: Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

/// R5: tokens (" Ne", " vous", " dem", "ande", "z") and their times in the chunk as words placed at the chunk's
/// `offset`, in seconds. `length` is the chunk's real length in seconds, before any padding: every token's time is
/// clamped to it, so no word starts or ends after the audio does. A token that starts with a space or `▁` starts
/// a word; a missing time counts as 0. The last word ends at most `lastWord` seconds after its last token
/// (`lastWordSeconds` of `shared/config/speech.json`).
public func wordsFromTokens(_ tokens: [String], times: [Double], offset: Double, length: Double, lastWord: Double) -> [TimedWord] {
    var words: [TimedWord] = []
    var lastPiece = offset
    for (i, token) in tokens.enumerated() {
        // A token the model placed in the padding is clamped to the real audio's end.
        let at = offset + min(max(i < times.count ? times[i] : 0, 0), length)
        // Scalars, not characters, as the Rust trims chars: a combining mark after the marker stays in the piece.
        let piece = String(String.UnicodeScalarView(token.unicodeScalars.drop { $0 == " " || $0 == "▁" }))
        if !words.isEmpty, piece.unicodeScalars.count == token.unicodeScalars.count {
            words[words.count - 1].text += piece
        } else {
            // A bare space starts a word too: the pieces after it are that word, not the end of the one before.
            if !words.isEmpty {
                words[words.count - 1].end = max(at, words[words.count - 1].start)
            }
            words.append(TimedWord(text: piece, start: at, end: at))
        }
        if !piece.isEmpty {
            lastPiece = at
        }
    }
    words.removeAll { $0.text.isEmpty }
    if !words.isEmpty {
        let last = words.count - 1
        words[last].end = max(min(lastPiece + lastWord, offset + length), words[last].start)
    }
    return words
}
```

`apps/mac/Packages/DeliaCore/Sources/DeliaCore/Text.swift`:

```swift
// How a transcript is compared with its reference: normalized words and the word error count
// (docs/specs/speech.md R7).

/// Lowercase, `ё` as `е`, every character that is not a letter or a digit as a space, split on whitespace.
public func normalizedWords(_ s: String) -> [String] {
    var words: [String] = []
    var word = ""
    for scalar in s.lowercased().unicodeScalars {
        let p = scalar.properties
        if scalar == "ё" {
            word.unicodeScalars.append("е")
        } else if p.isAlphabetic || p.numericType != nil {
            word.unicodeScalars.append(scalar)
        } else if !word.isEmpty {
            words.append(word)
            word = ""
        }
    }
    if !word.isEmpty {
        words.append(word)
    }
    return words
}

/// The word-level Levenshtein distance: the fewest substitutions, deletions and insertions that turn `reference`
/// into `hypothesis`.
public func wordDistance(_ reference: [String], _ hypothesis: [String]) -> Int {
    // One row of the edit table: row[j] is the distance between the reference so far and hypothesis[..<j].
    var row = Array(0...hypothesis.count)
    for (i, r) in reference.enumerated() {
        var diagonal = row[0]
        row[0] = i + 1
        for (j, h) in hypothesis.enumerated() {
            // Scalar by scalar, as the Rust compares bytes: "é" and "e\u{301}" are two words.
            let substitution = diagonal + (r.unicodeScalars.elementsEqual(h.unicodeScalars) ? 0 : 1)
            diagonal = row[j + 1]
            row[j + 1] = min(substitution, row[j] + 1, diagonal + 1)
        }
    }
    return row[hypothesis.count]
}
```

- [ ] **Step 5: Run them; they pass.** `swift test --package-path apps/mac/Packages/DeliaCore`. Expected: `✔ Test run with 15 tests in 0 suites passed`, with no warning.
  - Prove the clamp test bites: in `Words.swift` change `let at = offset + min(max(i < times.count ? times[i] : 0, 0), length)` to `let at = offset + (i < times.count ? times[i] : 0)` and run `swift test --package-path apps/mac/Packages/DeliaCore --filter aTokenInThePaddingIsClampedToTheRealAudio`. Expected: `Expectation failed: close(words[0].start, 15.06) && close(words[0].end, 15.06)` and `Expectation failed: close(early[0].start, 10) && close(early[0].end, 10.05) && close(early[1].end, 10.1)`. Undo the change and run once more: it passes.
- [ ] **Step 6: Write the design amendment and the docs.**
  - `plans/delia-mac-design.md`:
    - §1, the sentence `It behaves as the Windows app does wherever macOS allows, held to the same specs (`docs/specs/`) and shared fixtures (`shared/fixtures/`).` becomes: `Owner decision of 2026-11-04: the Windows and Mac apps need not be compatible. A user on Windows stays on Windows and a user on a Mac stays on the Mac; notes, voice prints, settings, model files and their formats never move between the two apps. The specs (`docs/specs/`) describe each platform's behaviour, with a per-platform line where they differ, and the shared fixtures (`shared/fixtures/`) are used where a Mac rule is the same rule. Parity is no reason for any Mac choice.`
    - §1, the bullet `**Speech, the hybrid:** …` becomes: `- **Speech:** Parakeet through FluidAudio's Core ML models for every language if the gate's Russian rule allows it (§4), else GigaAM for Russian through sherpa-onnx; speaker separation and voice prints are plan 3's choice by measurement (§4).`
    - §2, the bullet `**Two third-party libraries, both in `DeliaSpeech`:**` and its three sub-bullets become:

```markdown
- **Third-party libraries, all in `DeliaSpeech`:**
  - FluidAudio, pinned exactly (0.18.2 when checked), for Parakeet on Core ML.
  - sherpa-onnx's Apple Silicon static archives, combined into one XCFramework for a SwiftPM binary target by a documented local command from the archive and header pinned by sha256 in `shared/config/sherpa-onnx-mac.json`, only if the gate's Russian rule keeps GigaAM (§4), or later if plan 3 chooses sherpa diarization.
  - Apple frameworks do everything else.
```

    - §4, the paragraph `**Engines.** One interface, …`, its two bullets, and the entire following paragraph beginning `Speaker separation (pyannote) and voice prints (CAM++) run through sherpa-onnx` become:

```markdown
**Engines.** One interface, `SpeechEngine.decode(samples, at:) -> [TimedWord]?`, with Parakeet TDT 0.6B v3 through FluidAudio's Core ML model, in one of two variants selected by `engines.mac.parakeet.version` in `shared/config/speech.json`: `v3`, FluidInference's conversion of NVIDIA's model with a 6-bit palettized encoder, and `ultra`, FluidInference's conversion of moondream's Parakeet Ultra, a full-precision post-training of v3 with an int8-linear encoder (the same tokenizer, 15 s window and decoder and joint contract, so only FluidAudio's `version` differs). Core ML places the model's work on the Neural Engine where it can; the placement is measured with `MLComputePlan`, never assumed. GigaAM v3 e2e_rnnt through sherpa-onnx on the CPU exists only if the Russian rule below keeps it. FluidAudio's own downloads (`AsrModels.download`, from Hugging Face `main` without a checksum) and its logger are never used: models come from Delia's pinned manifest, and FluidAudio's `AppLogger` is raised to `.fault` with its console mirror off.

Speaker separation and voice prints are plan 3's decision, by measurement: FluidAudio's `OfflineDiarizerManager` on Core ML, or sherpa-onnx's pyannote and CAM++. Prints need not match Windows.
```

    - §4, the paragraph `**Models.**` and its three bullets: the first bullet becomes `- Delia's own `DeliaNet` downloads the Core ML files from pinned Hugging Face commits, with each file's size and sha256 in `shared/config/models-mac.json`, the Mac's own manifest with the same row shape as Windows' `models.json`. A `.mlmodelc` is a folder, so the manifest allows nested relative paths (`<set>/Encoder.mlmodelc/weights/weight.bin`), one row per file plus the vocabulary; Windows never reads it, and `tools/delia.py` validates both manifests.`
    - §4, the paragraph `**The gate: the first speech task, on the owner's Mac.** Nothing is built on top until it passes.` and its four bullets become:

```markdown
**The gate, in two stages.** Nothing is built on top of an engine until its stage passes.
- **The engine stage** runs first on file input on the owner's Mac. Both Parakeet variants run through Delia's chunks on the committed references and on the real recorded meetings in `_prive/meetings/`: Russian, English and Spanish, about 3,000 or more reference words per language; German and French when available. The committed references keep the hard limits: R7 English at most 6 %, R10 Spanish at most 10 %, R11 word times, and R9 Russian at most 12 % for the engine that handles Russian. The bench reports each item's word distance and WER on `normalizedWords`, and each language's total errors divided by total reference words. It also measures cold, cached-new-process and same-process load, first-decode readiness, speed, peak memory, swap, Core ML placement and energy per hour, the median of three runs on battery with a quiet baseline subtracted.
- **The variant comes first:** among variants passing R7, R10 and R11, choose the lower mean of the meeting-set English, Spanish and Russian WERs. Within 0.5 percentage points, the lower median net energy wins. Optional German and French are reported separately. The loser's set and config entry leave the repository in the selection commit.
- **Then the Russian rule:** measure GigaAM v3 e2e_rnnt, the Windows model set, on the same Russian meeting items with the PyPI wheel `sherpa-onnx==2.0.1` in a venv under `_prive/`. This needs no product XCFramework. Record GigaAM v3 rnnt without punctuation too, for information only. The selected Parakeet variant keeps Russian when its meeting-set Russian WER is at most the e2e_rnnt reference plus 2 percentage points and its FLEURS Russian WER is at most 12 %. Otherwise build Task 9's GigaAM and sherpa support for Russian. R9 must pass for that resulting Russian engine before the stage passes. On the Parakeet branch, drop product GigaAM, sherpa-onnx, the XCFramework, the sherpa Parakeet benchmark adapter and Auto's engine switch. Plan 3 may still choose a sherpa diarizer by measurement.
- **Sherpa against FluidAudio,** only when the Russian rule kept sherpa: build the small sherpa Parakeet benchmark adapter. If plain sherpa comes within 10 % of the selected Core ML variant's energy, it wins on simplicity, and the whole engine stage runs again before merge. Every implementation is committed before a clean-tree measurement; results land in a later documentation commit. `_prive/gate/evidence.json` maps the tested SHAs, artifacts and Russian decision. Every later task reads it. All commands, including the reference venv and `_prive/meetings/fetch.sh`, live in `docs/development/hardware-tests.md`. Plans 2 and 3 build on no engine before the stage passes.
- **The system stage** runs with plans 2 and 3 and passes before Phase 1's plan 4 starts: the loopback proof within 3 points of the file (recording R27), the live latency with both sources, the Stop-to-ready time, and the energy of Auto restarts and diarization. These need capture and the pipeline, and Auto and diarization run identically under both Parakeet engines, so they cannot change the engine choice; a failure there can still send Parakeet to the sherpa fallback.
- An 8 GB Mac on macOS 26 is needed before release; the owner's M3 runs first.
```

    - §4, replace the complete residency bullet `Parakeet's Core ML encoder (about 445 MB), GigaAM (232 MB) and the diarizer (about 30 MB) fit an 8 GB Mac together; peak memory is measured.` with `Only the selected Parakeet variant is required for speech on the Parakeet Russian branch. On the GigaAM branch, GigaAM is resident only when the run needs Russian. Plan 3 chooses the diarizer and measures joint peak memory and swap on an 8 GB Mac; no unmeasured combined residency is assumed.`
    - §4, in the first-use bullet, replace `Auto's restart with GigaAM (R29)` with `Auto's restart with GigaAM on the GigaAM Russian branch (R29)`. Replace `GigaAM keeps 20 s (speech R8).` with `On the GigaAM Russian branch, its chunks stay at most 20 s (speech R8); on the Parakeet branch Russian uses the selected Parakeet's chunks.` Replace the Auto failure bullet with `On the GigaAM Russian branch, Auto's read or decode failure fails the check instead of choosing from partial words. On the Parakeet branch there is no engine switch. The Windows fix is a separate follow-up.` In Priorities, replace the unconditional GigaAM sentence with `On the GigaAM Russian branch, its thread count and the run's priority are set by measurement.`
    - §11, in `With Mac Phase 1`, replace `docs/specs/voice-prints.md (the Mac uses sherpa CAM++)` with `docs/specs/voice-prints.md (plan 3 chooses and measures the Mac diarizer and voice prints; CAM++ is required only if it chooses sherpa)`. Remove the mandate that prints match Windows.
    - §12 step 3, replace the full sentence about downloads of all three speech sets with `The downloads and first loads cover the selected Parakeet set and the diarizer set chosen by plan 3. GigaAM downloads only on the GigaAM Russian branch. The engine of the note being recorded downloads first.`
    - §12 step 7 becomes `Auto handles Russian without a question. On the GigaAM Russian branch, Auto's Russian check waits while GigaAM downloads; when the microphone has no speech in its first autoDetectSeconds, the check reads the computer's sound instead. On the Parakeet branch, the selected Parakeet transcribes Russian directly, with no wait for GigaAM and no Auto engine switch.`
    - §12's final specs paragraph replaces `R29: Auto waits for GigaAM and falls back to the computer's sound` with `R29: on the Mac's GigaAM Russian branch, Auto waits for GigaAM and falls back to the computer's sound; on its Parakeet branch there is no GigaAM wait or engine switch`. Read all of §1, §2, §4, §10, §11 and §12 again. No unconditional GigaAM download, residency, chunk rule or CAM++ mandate may remain; diarization and its dependencies follow plan 3's measured choice.

    In §10, Phase 1's Mac list, replace `the speech gate, Parakeet and GigaAM,` with `the speech gate's engine stage, then its system stage (§4), Parakeet and, if the Russian rule keeps it, GigaAM,`. In §11, Windows follow-ups, append ` the Windows tests for speech R10 and R11; the word clamp of R5 in `apps/windows/crates/delia-speech/src/words.rs` (a token the model places in the padding gives a word after the real audio ends; the Mac clamps every token's time to the chunk's real length); and `LAST_WORD_SECONDS` in the same file, a timing in code, which the Mac reads as `lastWordSeconds` from `shared/config/speech.json`.` to the end of that line.
  - `plans/README.md`, after the `2026-11-02-phase-0-bootstrap.md` line, add: `  - `2026-11-04-phase-1-mac-speech-gate.md`: plan 1 of four for Mac Phase 1, the speech gate's engine stage; plans 2 to 4 (capture and the note store, transcription, the app) are written when it lands.`
  - `docs/specs/speech.md`:
    - R5 becomes:

```markdown
- **R5** Words carry times on the recording's timeline: the chunk's offset plus the token's time. On the Mac the token's time is first clamped to the chunk's real audio, before any padding (R4), so a word never starts or ends outside it; on Windows that clamp is a follow-up (Mac design 11).
  - A token that starts with a space or `▁` starts a word.
  - A word ends where the next word starts. The last word ends at most 0.25 s after its last token (`lastWordSeconds` on the Mac; a constant in the Windows code until its follow-up), and within the chunk.
```

    - In Code, add as the first line: `- Mac: `apps/mac/Packages/DeliaCore`: the sample rate in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Rate.swift`, the cut (R2) in `Cut.swift`, the chunks (R2 to R4) in `Chunks.swift`, the timed word and the words (R5) in `Words.swift`, the normalized words and the word distance (R7) in `Text.swift`, their tests in `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/SpeechTests.swift`.`
  - `docs/architecture/overview.md`, the `apps/mac/Packages/DeliaCore` bullet becomes:

```markdown
- `apps/mac/Packages/DeliaCore`: the Mac `core` module, a Swift package whose one target, `DeliaCore`, holds pure rules with no I/O, no clock and no OS calls: the guided-setup step runner and the free-space comparison (`apps/mac/Packages/DeliaCore/Sources/DeliaCore/SetupRunner.swift`) and the version check (`Version.swift`) of [Guided setup](../specs/setup.md); and of [Speech to text](../specs/speech.md), the one sample rate (`Rate.swift`), where a stretch of speech is cut (`Cut.swift`), the chunks a model takes at once (`Chunks.swift`), the timed word and the words from a model's tokens (`Words.swift`) and the word comparison (`Text.swift`). Its tests replay `shared/fixtures/setup/`, read from the checkout through `#filePath`, and the Rust unit tests' cases for the speech rules.
```

  - `python3 tools/delia.py docs --write && python3 tools/delia.py check`. Expected: exit 0.
- [ ] **Step 7: Commit.** Message: `Port the speech rules to Swift, clamp words to the real audio and amend the Mac design`. Push.

### Task 2 [Mac]: The Mac engine keys, the Mac model manifest and the two Core ML Parakeet sets

**Rules for this task:** every model file is pinned to one Hugging Face commit with its size and lowercase hex sha256; a row's `name` is `<set>/<path>`, a canonical relative path; the Mac's manifest is `shared/config/models-mac.json` with the same row shape as `models.json`, which Windows reads and which stays untouched; the notice check validates both files and credits the Mac's rows apart; `NOTICE.md` is generated; `python3 tools/delia.py check` must exit 0 at the commit; no Windows code changes; tests failing-first.

**Files:**
- Modify: `docs/README.md` (generated).
- Create: `shared/config/models-mac.json`
- Modify:
  - `shared/config/speech.json`, `NOTICE.md` (generated)
  - `tools/delialib/notice.py`, `tools/tests/test_notice.py`
  - `docs/specs/speech.md`, `docs/specs/models.md`, `docs/architecture/storage.md`, `docs/development/tools.md`

**Interfaces:**
- **Consumes:** the Hugging Face trees of `FluidInference/parakeet-tdt-0.6b-v3-coreml` at commit `7dd20fe6b1797d35f5e3307e8b1732d9a178edfe` and of `FluidInference/parakeet-ultra-coreml` at commit `95eaa59a39d4394f047a4dc5cce480388a60d1b6`; the files FluidAudio 0.18.2 loads for `.v3` and `.ultra` with `encoderPrecision: .int8` (`ModelNames.ASR.requiredModelsV3(precision:)` and `vocabularyFile` in `Sources/FluidAudio/ModelNames.swift`): `Preprocessor.mlmodelc`, `Encoder.mlmodelc`, `Decoder.mlmodelc`, `JointDecisionv3.mlmodelc` and `parakeet_vocab.json`.
- **Produces:** `lastWordSeconds` and `engines.mac` in `speech.json`; `shared/config/models-mac.json` with the 21 rows of `parakeet-tdt-0.6b-v3-coreml` and the 18 rows of `parakeet-ultra-coreml`; `notice.MODELS_MAC`, read by the notice check and credited in `NOTICE.md` under `## Models (Mac)`.

**Behaviour:**
- Windows reads `engines.parakeet` and `engines.gigaam` as before; serde ignores the new keys, since its `Config` and `Engines` have no `deny_unknown_fields`. The Mac reads `lastWordSeconds`, `engines.mac.parakeet` (`version`, the chunk and the floor), `engines.mac.parakeetVariants` (the set of each variant) and `engines.mac.gigaam` (Task 5).
- `parakeet.minDecodeSeconds` 0.3 under `mac` is the Core ML engine's own floor; the top-level `minDecodeSeconds` 0.25 stays the sherpa engines' floor.
- A `.mlmodelc` is a folder of files (`analytics/coremldata.bin`, `coremldata.bin`, `model.mil`, `weights/weight.bin`, and `metadata.json` where the conversion wrote one), each its own row, so R3 to R6 of the models spec hold file by file: v3 has 21 rows and 483,105,645 bytes, Ultra 18 rows and 632,162,964 bytes. Each small non-LFS file has its sha256 computed from its bytes; each LFS file's sha256 is its LFS oid.

- [ ] **Step 1: The engine keys.** `shared/config/speech.json` becomes this one line, with its final newline:

```json
{"threads": 4, "minDecodeSeconds": 0.25, "lastWordSeconds": 0.25, "cut": {"quietWindowSeconds": 0.1, "searchSeconds": 8}, "engines": {"parakeet": {"set": "parakeet-tdt-0.6b-v3-int8", "maxChunkSeconds": 28}, "gigaam": {"set": "gigaam-v3-e2e-rnnt", "maxChunkSeconds": 20}, "mac": {"parakeet": {"version": "v3", "maxChunkSeconds": 14.96, "minDecodeSeconds": 0.3}, "parakeetVariants": {"v3": {"set": "parakeet-tdt-0.6b-v3-coreml"}, "ultra": {"set": "parakeet-ultra-coreml"}}, "gigaam": {"set": "gigaam-v3-e2e-rnnt", "maxChunkSeconds": 20}}}, "transcript": {"pauseSeconds": 1.4, "maxLineSeconds": 40, "assignWithinSeconds": 2.0, "echoMarginSeconds": 1.5, "echoMarginOneWordSeconds": 0.8, "echoShare": 0.6}, "auto": {"detectSeconds": 20, "cyrillicShare": 0.6}, "diarizer": {"set": "diarizer-pyannote3-campplus", "clusterDistance": 0.9, "minSeconds": 2, "minPrintSeconds": 1.5, "printMaxSeconds": 10, "callWords": 5, "roomWords": 20, "partSeconds": 1800, "fragmentLongestSeconds": 3, "fragmentTotalSeconds": 20, "fragmentShare": 0.1, "linkSimilarity": 0.5}}
```

- [ ] **Step 2: Write the failing notice test.** In `tools/tests/test_notice.py`, the `MODEL` constant's `"name": "Parakeet"` becomes `"name": "parakeet/encoder.onnx"`, and at the end of the file add:

```python


class MacManifest(NoticeTree):
    def test_the_mac_manifest_is_validated_and_credited_apart(self):
        self.manifests(models=[MODEL])
        self.write(notice.MODELS_MAC, json.dumps([dict(MODEL, name="a-set/Encoder.mlmodelc/weights/weight.bin"), dict(MODEL, name="C:/x.bin")], ensure_ascii=False) + "\n")
        _, errors = notice.render(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertTrue(errors[0].startswith(f"{notice.MODELS_MAC}[1]: name "), errors)
        self.write(notice.MODELS_MAC, json.dumps([dict(MODEL, name="a-set/Encoder.mlmodelc/weights/weight.bin")], ensure_ascii=False) + "\n")
        text, errors = notice.render(self.root)
        self.assertEqual(errors, [])
        self.assertIn("## Models (Mac)", text)
        self.assertLess(text.index("### parakeet/encoder.onnx"), text.index("## Models (Mac)"))
        self.assertIn("### a-set/Encoder.mlmodelc/weights/weight.bin", text)
```

  Run `python3 -m unittest discover -s tools/tests -p test_notice.py`. Expected: `AttributeError: module 'delialib.notice' has no attribute 'MODELS_MAC'`. (The name validation that makes `C:/x.bin` an error comes in Task 3; until then this test's first assertion fails on the count. Write Task 3's `path_error` into `notice.py` now, exactly as Task 3 shows it, so this test passes here; Task 3 then adds its own tests for it.)
- [ ] **Step 3: The notice check reads both manifests.** In `tools/delialib/notice.py`, after `MODELS = "shared/config/models.json"` add `MODELS_MAC = "shared/config/models-mac.json"`; in `render`, after the `models, rest = _load(root, MODELS, MODEL_FIELDS)` line:

```python
    # The Mac has its own manifest (docs/specs/models.md); it is validated the same way and credited apart.
    mac, mac_errors = _load(root, MODELS_MAC, MODEL_FIELDS) if (root / MODELS_MAC).exists() else ([], [])
    if errors or more or rest or mac_errors:
        return None, errors + more + rest + mac_errors
```

  (replacing the two lines `if errors or more or rest:` and `return None, errors + more + rest`), and before `return "\n\n".join(parts) + "\n", []`:

```python
    if (root / MODELS_MAC).exists():
        parts += ["## Models (Mac)"] + ([_model(m) for m in mac] or ["No model is listed yet."])
```

  In `check`, the tuple `(PORTED, LIBRARIES, MODELS)` becomes `(PORTED, LIBRARIES, MODELS, MODELS_MAC)`. Add `path_error` and the name validation in `_load` as Task 3, Step 3 writes them. Run the notice tests again: `OK`.
- [ ] **Step 4: Check both sets' files and hashes against Hugging Face before pinning them.** From the repository root:

```
mkdir -p _prive
curl -fsS "https://huggingface.co/api/models/FluidInference/parakeet-tdt-0.6b-v3-coreml/tree/7dd20fe6b1797d35f5e3307e8b1732d9a178edfe?recursive=true" -o _prive/coreml-v3-tree.json
curl -fsS "https://huggingface.co/api/models/FluidInference/parakeet-ultra-coreml/tree/95eaa59a39d4394f047a4dc5cce480388a60d1b6?recursive=true" -o _prive/coreml-ultra-tree.json
for tree in v3 ultra; do python3 -I -c '
import json, sys
want = {"Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc", "parakeet_vocab.json"}
for e in json.load(open(sys.argv[1])):
    if e["type"] == "file" and e["path"].split("/")[0] in want:
        print(e["path"], e["size"], (e.get("lfs") or {}).get("oid") or "-")
' "_prive/coreml-$tree-tree.json"; echo "-- $tree"; done
```

  Expected: 21 lines for v3 and 18 for Ultra; the sizes equal the `size` values of Step 5, and every line that ends in a 64-character oid equals the `sha256` of its row. The lines that end in `-` are the non-LFS files, whose sha256 values of Step 5 were computed from the downloaded bytes; `tools/delia.py models` checks them again in Task 3.
- [ ] **Step 5: The Mac manifest.** `shared/config/models-mac.json` is a JSON list in the style of `models.json` (two-space indent, one key per line) with 39 rows: the 21 of v3, then the 18 of Ultra. Every v3 row has `"license": "CC-BY-4.0"`, `"origin": "parakeet-tdt-0.6b-v3 by NVIDIA, https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3, converted to Core ML by FluidInference, https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml, the encoder palettized to 6 bits"` and `"allowedRedirectHosts": ["huggingface.co", "*.hf.co"]`, and its `url` is `https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml/resolve/7dd20fe6b1797d35f5e3307e8b1732d9a178edfe/<path>` for the `<path>` after `parakeet-tdt-0.6b-v3-coreml/` in its `name`:

| `name` | `size` | `sha256` |
|---|---|---|
| `parakeet-tdt-0.6b-v3-coreml/Decoder.mlmodelc/analytics/coremldata.bin` | 243 | `4238c4e81ecd0dc94bd7dfbb60f7e2cc824107c1ffe0387b8607b72833dba350` |
| `parakeet-tdt-0.6b-v3-coreml/Decoder.mlmodelc/coremldata.bin` | 554 | `18647af085d87bd8f3121c8a9b4d4564c1ede038dab63d295b4e745cf2d7fb99` |
| `parakeet-tdt-0.6b-v3-coreml/Decoder.mlmodelc/metadata.json` | 3427 | `a39e93cd8371b8ded92635c7804fcd0590f0d1dd9415c6d19a0484be073077d9` |
| `parakeet-tdt-0.6b-v3-coreml/Decoder.mlmodelc/model.mil` | 13110 | `ef2a0a281695398a62fde86ac269c68f73d5b578d7ed3b31f2ba91a2d1ea1f35` |
| `parakeet-tdt-0.6b-v3-coreml/Decoder.mlmodelc/weights/weight.bin` | 23604992 | `48adf0f0d47c406c8253d4f7fef967436a39da14f5a65e66d5a4b407be355d41` |
| `parakeet-tdt-0.6b-v3-coreml/Encoder.mlmodelc/analytics/coremldata.bin` | 243 | `42e638870d73f26b332918a3496ce36793fbb413a81cbd3d16ba01328637a105` |
| `parakeet-tdt-0.6b-v3-coreml/Encoder.mlmodelc/coremldata.bin` | 485 | `d48034a167a82e88fc3df64f60af963ab3983538271175b8319e7d5720a0fb86` |
| `parakeet-tdt-0.6b-v3-coreml/Encoder.mlmodelc/metadata.json` | 2921 | `da24da9cca943fb29d7fa8e376d57fca7cb3aa08ca51b956b0b0e56813f087e9` |
| `parakeet-tdt-0.6b-v3-coreml/Encoder.mlmodelc/model.mil` | 959769 | `ed7b19156ca29fa7dfd6891deb9fda4b0e8893f68597c985d135736546a43808` |
| `parakeet-tdt-0.6b-v3-coreml/Encoder.mlmodelc/weights/weight.bin` | 445187200 | `e2020f323703477a5b21d7c2d282c403e371afb5962e79877e3033e73ba6f421` |
| `parakeet-tdt-0.6b-v3-coreml/JointDecisionv3.mlmodelc/analytics/coremldata.bin` | 243 | `26def4bf73dd56d29dee21c8ef97cb8969e62f6120ed1adc91e46828e2737b6c` |
| `parakeet-tdt-0.6b-v3-coreml/JointDecisionv3.mlmodelc/coremldata.bin` | 521 | `f5fc08b741400f0088492c9e839418b1e18522f19cba28d361dd030c5f398342` |
| `parakeet-tdt-0.6b-v3-coreml/JointDecisionv3.mlmodelc/metadata.json` | 3453 | `d9307211b9a37e0f0ac260c7660b1571a3de25841035cfdf9b58fd40425f890f` |
| `parakeet-tdt-0.6b-v3-coreml/JointDecisionv3.mlmodelc/model.mil` | 11775 | `be60732943389a047175111a83f8839f3eb39d4803adafa828a0871b2f39818d` |
| `parakeet-tdt-0.6b-v3-coreml/JointDecisionv3.mlmodelc/weights/weight.bin` | 12642764 | `4e0e63d840032f7f07ddb1d64446051166281e5491bf22da8a945c41f6eedb3e` |
| `parakeet-tdt-0.6b-v3-coreml/Preprocessor.mlmodelc/analytics/coremldata.bin` | 243 | `c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d` |
| `parakeet-tdt-0.6b-v3-coreml/Preprocessor.mlmodelc/coremldata.bin` | 486 | `dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d` |
| `parakeet-tdt-0.6b-v3-coreml/Preprocessor.mlmodelc/metadata.json` | 2841 | `2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf` |
| `parakeet-tdt-0.6b-v3-coreml/Preprocessor.mlmodelc/model.mil` | 28181 | `4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93` |
| `parakeet-tdt-0.6b-v3-coreml/Preprocessor.mlmodelc/weights/weight.bin` | 491072 | `129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea` |
| `parakeet-tdt-0.6b-v3-coreml/parakeet_vocab.json` | 151122 | `7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735` |

  The first row, as it must read in the file:

```json
  {
    "name": "parakeet-tdt-0.6b-v3-coreml/Decoder.mlmodelc/analytics/coremldata.bin",
    "url": "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml/resolve/7dd20fe6b1797d35f5e3307e8b1732d9a178edfe/Decoder.mlmodelc/analytics/coremldata.bin",
    "sha256": "4238c4e81ecd0dc94bd7dfbb60f7e2cc824107c1ffe0387b8607b72833dba350",
    "size": 243,
    "license": "CC-BY-4.0",
    "origin": "parakeet-tdt-0.6b-v3 by NVIDIA, https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3, converted to Core ML by FluidInference, https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml, the encoder palettized to 6 bits",
    "allowedRedirectHosts": [
      "huggingface.co",
      "*.hf.co"
    ]
  }
```

  Every Ultra row has `"license": "CC-BY-4.0"`, `"origin": "Parakeet Ultra by moondream, https://huggingface.co/moondream/parakeet-ultra, a full-precision post-training of parakeet-tdt-0.6b-v3 by NVIDIA, converted to Core ML by FluidInference, https://huggingface.co/FluidInference/parakeet-ultra-coreml, the encoder quantized to int8"` and the same hosts, and its `url` is `https://huggingface.co/FluidInference/parakeet-ultra-coreml/resolve/95eaa59a39d4394f047a4dc5cce480388a60d1b6/<path>`:

| `name` | `size` | `sha256` |
|---|---|---|
| `parakeet-ultra-coreml/Decoder.mlmodelc/analytics/coremldata.bin` | 243 | `fe92b6cfaa012abd5248c0bc877832f19807015abffc60d87b8ccc8ccb48b3b5` |
| `parakeet-ultra-coreml/Decoder.mlmodelc/coremldata.bin` | 560 | `3b06e66768f0df7e21795f50e2b29300e33eeb1a2579dc42c695279c2d308497` |
| `parakeet-ultra-coreml/Decoder.mlmodelc/model.mil` | 13110 | `956f600207f88396017ca5c96cfa3acd5bfee60835a5b44b762e033a8fb28955` |
| `parakeet-ultra-coreml/Decoder.mlmodelc/weights/weight.bin` | 23604992 | `02a0d219f281b9665bc10c8768649403b2eebbbf4b44c627041d948e0de11bb4` |
| `parakeet-ultra-coreml/Encoder.mlmodelc/analytics/coremldata.bin` | 243 | `d87101d824d6723cf95304da33755c3c60e762663b9ef2b0c4bd0aa166a09a0d` |
| `parakeet-ultra-coreml/Encoder.mlmodelc/coremldata.bin` | 514 | `397a84a4062f563cbc5f56077c674f09a61d85be5090f61d2f1932afb92ac0fe` |
| `parakeet-ultra-coreml/Encoder.mlmodelc/model.mil` | 1002653 | `f5d601568a4171d99a314c0fe3f6bc67715da2623732a3fb566e050ea83e5848` |
| `parakeet-ultra-coreml/Encoder.mlmodelc/weights/weight.bin` | 594211328 | `315ba01f33cadbf601d43ac7f5c86208b7aa75fdaa34705c9869d5abe3521c9b` |
| `parakeet-ultra-coreml/JointDecisionv3.mlmodelc/analytics/coremldata.bin` | 243 | `68d38ca646aebafa7a9329e2efda50f5767c49e89fdb5f77f212072bb66f97c4` |
| `parakeet-ultra-coreml/JointDecisionv3.mlmodelc/coremldata.bin` | 592 | `5e3af5a4ce686f6c237cadbd9284e10d333bc0e1546633cd0e430e6194044bc4` |
| `parakeet-ultra-coreml/JointDecisionv3.mlmodelc/model.mil` | 11777 | `791b3c3cf3eb2079c84623fc880f6bba008d1366e5f8b03e9a8ed8bd4d7194a0` |
| `parakeet-ultra-coreml/JointDecisionv3.mlmodelc/weights/weight.bin` | 12642764 | `3f310b85b82341c53ec383025ab094a4e462ee1c592e1ad7c6bfe39cff66ca25` |
| `parakeet-ultra-coreml/Preprocessor.mlmodelc/analytics/coremldata.bin` | 243 | `c9beeb989c8d66f8be11df59bc6df277ec76cee404f6865b46243835ef562f6d` |
| `parakeet-ultra-coreml/Preprocessor.mlmodelc/coremldata.bin` | 486 | `dbde3f2300842c1fd51ef3ff948a0bcffe65ffd2dca10707f2509f32c1d65b1d` |
| `parakeet-ultra-coreml/Preprocessor.mlmodelc/metadata.json` | 2841 | `2a98699e22d279dd37fa1d238aeb1c6db1df0d6fad687775324157689d8f3acf` |
| `parakeet-ultra-coreml/Preprocessor.mlmodelc/model.mil` | 28181 | `4b8518a956450fec57f06c2a21bdffc26973f7f1fa6842fb38fe917f896b6b93` |
| `parakeet-ultra-coreml/Preprocessor.mlmodelc/weights/weight.bin` | 491072 | `129b76e3aeafa8afa3ea76d995b964b145fe83700d579f6ff42c4c38fa0968ea` |
| `parakeet-ultra-coreml/parakeet_vocab.json` | 151122 | `7ec60e05f1b24480736ec0eed40900f4626bce1fa9a60fd700ec7e2a59198735` |

  Then `python3 tools/delia.py notice` writes `NOTICE.md` with a `## Models (Mac)` section of 39 `###` entries after the Windows models, and `python3 -I -c 'import json; r = json.load(open("shared/config/models-mac.json")); print(len(r), sum(x["size"] for x in r if x["name"].startswith("parakeet-tdt")), sum(x["size"] for x in r if x["name"].startswith("parakeet-ultra")))'` prints `39 483105645 632162964`. `shared/config/models.json` is unchanged: `git diff --stat shared/config/models.json` prints nothing.
- [ ] **Step 6: Write the specs.**
  - `docs/specs/speech.md`:
    - In What the user sees, the third bullet becomes:

```markdown
- A recording is transcribed by Parakeet TDT 0.6B v3, which knows 25 European languages, English and Russian among them, or by GigaAM v3 e2e_rnnt when the meeting language is Russian, or when it is Auto, GigaAM is installed and Parakeet writes the first microphone speech mostly in Cyrillic ([Recording and transcription](recording.md) R29). On Windows Parakeet runs on the CPU through sherpa-onnx; on the Mac it runs through Core ML, on the Neural Engine where macOS places it.
```

    - R1 becomes:

```markdown
- **R1** On Windows, speech runs on the CPU through sherpa-onnx, with `threads` threads but never more than the logical processors. On the Mac, Parakeet runs through FluidAudio's Core ML model with the compute units Core ML picks, in the variant `engines.mac.parakeet.version` names; GigaAM, where the Mac keeps it (R8), runs as on Windows.
```

    - R8 becomes:

```markdown
- **R8** On Windows, Russian uses GigaAM v3 e2e_rnnt through sherpa-onnx, like Parakeet, in chunks of at most 20 s. On the Mac, Russian uses Parakeet when the gate's Russian rule allows it (Mac design 4), else GigaAM the same way.
```

    - R9 becomes:

```markdown
- **R9** On the Russian reference (`shared/fixtures/speech/fleurs-ru.wav`), the Russian engine's word error rate is at most 12 %: GigaAM's on Windows, and on the Mac the engine R8 gives Russian.
```

    - In Settings and defaults, the `lastWordSeconds` row goes after the `minDecodeSeconds` row and the four `engines.mac` rows after the `engines.gigaam.maxChunkSeconds` row:

```markdown
| `lastWordSeconds` | 0.25 | How long the last word of a chunk lasts after its last token, at most (R5), on the Mac; Windows keeps the same value in code until its follow-up. |
| `engines.mac.parakeet.version` | `v3` | The Mac's Parakeet variant, a key of `engines.mac.parakeetVariants`, passed to FluidAudio as its model version (Mac design 4). |
| `engines.mac.parakeet.maxChunkSeconds` | 14.96 | The longest chunk Parakeet on Core ML takes at once (R2): 239,360 samples, 187 encoder frames, under FluidAudio's 15 s pass, so each chunk is exactly one pass and FluidAudio's own chunker never runs. |
| `engines.mac.parakeet.minDecodeSeconds` | 0.3 | The Core ML engine's own floor (R4): FluidAudio rejects shorter audio. The top-level `minDecodeSeconds` stays the sherpa engines' floor. |
| `engines.mac.parakeetVariants.<version>.set` | `v3`: `parakeet-tdt-0.6b-v3-coreml`, `ultra`: `parakeet-ultra-coreml` | The Core ML set of each variant in `shared/config/models-mac.json`; the gate keeps one (Mac design 4). |
| `engines.mac.gigaam.set`, `engines.mac.gigaam.maxChunkSeconds` | `gigaam-v3-e2e-rnnt`, 20 | The Mac's GigaAM, where the Mac keeps it (R8): the same set and chunks as Windows. |
```

    - The paragraph that starts `The recognizer is sherpa-onnx's `nemo_transducer`` becomes:

```markdown
On Windows the recognizer is sherpa-onnx's `nemo_transducer` on the provider `cpu`, with the set's encoder, decoder, joiner and tokens: for Parakeet `encoder.int8.onnx`, `decoder.int8.onnx`, `joiner.int8.onnx` and `tokens.txt`; for GigaAM `encoder.int8.onnx`, `decoder.onnx`, `joiner.onnx` and `tokens.txt`. On the Mac, Parakeet is FluidAudio's `AsrModels.loadLocal` of the variant's `Preprocessor.mlmodelc`, `Encoder.mlmodelc`, `Decoder.mlmodelc`, `JointDecisionv3.mlmodelc` and `parakeet_vocab.json`, with FluidAudio's model hub offline so it never downloads and its logger silenced so it never writes a path; the words come from R5 over FluidAudio's token times, whose token text carries a leading space in place of `▁`. GigaAM on the Mac, where kept, is the same recognizer as on Windows.
```

  - `docs/specs/models.md`:
    - The scope line becomes: `Which model files Delia downloads and how it checks them: the manifests `shared/config/models.json` (Windows) and `shared/config/models-mac.json` (Mac), the client settings in `shared/config/net.json` and the code in `apps/windows/crates/delia-net`.`
    - In Manifest, the first paragraph becomes: `Each platform has its own manifest with one row per file, `{"name", "url", "sha256", "size", "license", "origin", "allowedRedirectHosts"}`: `shared/config/models.json` for Windows and `shared/config/models-mac.json` for the Mac. Model files and their formats never move between the platforms (Mac design 1), so a set may exist in one manifest only, and a set in both is two pins. `python tools/delia.py check` validates both.`, and the `name` bullet becomes:

```markdown
- `name` is `<set>/<path>`, a canonical relative path: no empty, `.` or `..` part, no leading `/` or `\`, no drive letter (`C:`), no backslash, and no two rows with one name; the check refuses anything else on every platform. A set's files are saved under `models/<set>/` in the data folder ([Storage](../architecture/storage.md)); `<path>` may have several parts, since a Core ML model is a folder (`Encoder.mlmodelc/weights/weight.bin`), and each file of it is its own row.
```

    - The table gets a `Manifest` column first (`models.json` for the three Windows rows) and these rows after `diarizer-pyannote3-campplus`:

```markdown
| `models-mac.json` | `parakeet-tdt-0.6b-v3-coreml` | `Preprocessor.mlmodelc`, `Encoder.mlmodelc`, `Decoder.mlmodelc`, `JointDecisionv3.mlmodelc` (each a folder) and `parakeet_vocab.json`, 21 rows | 483105645 | CC-BY-4.0, from the card of `nvidia/parakeet-tdt-0.6b-v3`; the Core ML conversion by FluidInference | the Mac: `python3 tools/delia.py models` until plan 3's setup step |
| `models-mac.json` | `parakeet-ultra-coreml` | the same five, 18 rows | 632162964 | CC-BY-4.0, from the cards of `moondream/parakeet-ultra` and `FluidInference/parakeet-ultra-coreml` | the Mac: the same |
```

    - In Code, add: `- Mac: `shared/config/models-mac.json` is read by `apps/mac/Packages/DeliaKit` (Task 5's `ModelManifest`) and fetched by `python tools/delia.py models` ([The delia.py tool](../development/tools.md)); Delia's own Mac downloads come with plan 3.` (write the `DeliaKit` path only once Task 5 exists; here write the `tools` half, and Task 5 adds its own).

  - `docs/architecture/storage.md`, the `models/<set>/` bullet becomes:

```markdown
- `models/<set>/`: the files of each model set of the platform's manifest, `shared/config/models.json` on Windows, downloaded by `apps/windows/crates/delia-net/src/download.rs`, and `shared/config/models-mac.json` on the Mac ([Model downloads](../specs/models.md)); a row's path may have several parts under the set, as the Core ML model folders of the Mac's Parakeet do. A file being downloaded is `<file>.part` until its size and sha256 match.
```

  - `docs/development/tools.md`, section The notice check: after the sentence that names the three manifests' sections, add `When `shared/config/models-mac.json` exists, its rows are validated the same way and listed under a `## Models (Mac)` section.`

  - `python3 tools/delia.py docs --write` regenerates `docs/README.md` after the scope change. Then `python3 tools/delia.py check` exits 0.
- [ ] **Step 7: Commit, including the regenerated `docs/README.md`.** Message: `Add the Mac engine keys and the Mac model manifest with both Core ML Parakeet sets`. Push.

### Task 3 [Mac]: `python3 tools/delia.py models`, with every row's name validated

**Rules for this task:** the command reads `--manifest FILE`, defaulting to the Mac manifest `shared/config/models-mac.json`; the option selects a model manifest, not a meeting manifest; a row's name is validated before any filesystem operation, by the shared check and by the command (no `..`, `.` or empty part, no leading `/` or `\`, no drive letter such as `C:`, no backslash, no duplicate destination, on every host); a body goes to `<file>.part`, never past the manifest size, renamed only when size and sha256 match, else deleted with an error; a file already present with its size and sha256 is not fetched again; tests are written failing-first; `python3 tools/delia.py check` exits 0 at the commit.

**Files:**
- Create: `tools/delialib/models.py`, `tools/tests/test_models.py`
- Modify: `tools/delia.py`, `tools/delialib/notice.py` (if Task 2 did not already add `path_error`), `tools/tests/test_notice.py`, `docs/development/tools.md`, `docs/architecture/storage.md`

**Interfaces:**
- **Consumes:** `shared/config/models-mac.json` through `notice._load`, the one reader of the manifests in the tools, which validates every name; `shared/config/app.json` for the identifier.
- **Produces:**

```python
notice.path_error(name) -> str | None            # why a name is not <set>/<path>, canonical
models.default_dir(root) -> Path                 # DELIA_MODELS_DIR, else <data folder>/models
models.fetch(root, models_dir, set_name, opener=urllib.request.urlopen, out=None) -> list[str]  # error lines
```

  `fetch` also takes the optional keyword `manifest`, defaulting to `notice.MODELS_MAC`. The command is `python3 tools/delia.py models <set> [--dir DIR] [--manifest FILE]`, exit 0 when every file of the set is in place, 1 with one error line per file otherwise. The redirect host rule (R2) is the app's: the tool follows redirects as `urllib` does, since it only serves the owner's Mac. It runs on Windows too, with the data folder under `%LOCALAPPDATA%`.

- [ ] **Step 1: Write the failing tests.** At the end of `tools/tests/test_notice.py` add:

```python


class ModelNames(NoticeTree):
    def test_a_model_name_is_a_canonical_relative_path_and_names_one_file(self):
        bad = ("a-set/../x.bin", "/a-set/x.bin", "a-set//x.bin", "a-set/./x.bin", "a-set\\x.bin", "x.bin", "C:/escape/x.bin", "c:\\escape\\x.bin", "\\\\server\\x.bin")
        rows = [dict(MODEL, name=name) for name in bad + ("a-set/Encoder.mlmodelc/weights/weight.bin", "a-set/Encoder.mlmodelc/weights/weight.bin")]
        self.manifests(models=rows)
        _, errors = notice.render(self.root)
        self.assertEqual(len(errors), len(bad) + 1, errors)
        for i in range(len(bad)):
            self.assertTrue(errors[i].startswith(f"{notice.MODELS}[{i}]: name "), errors[i])
        self.assertIn("is already row 9", errors[-1])
        for name in bad:
            self.assertIsNotNone(notice.path_error(name), name)
        self.assertEqual(notice.path_error("a-set/Encoder.mlmodelc/weights/weight.bin"), None)
```

  And `tools/tests/test_models.py`:

```python
import hashlib
import http.server
import io
import json
import sys
import tempfile
import threading
import unittest
from unittest import mock
from pathlib import Path

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import delia  # noqa: E402
from delialib import models, notice  # noqa: E402

BODY = b"model bytes " * 1000


def row(name, url, body=BODY):
    return {
        "name": name,
        "url": url,
        "sha256": hashlib.sha256(body).hexdigest(),
        "size": len(body),
        "license": "MIT",
        "origin": "a test model",
        "allowedRedirectHosts": ["127.0.0.1"],
    }


class Server(http.server.ThreadingHTTPServer):
    """Serves BODY at every path and counts the requests."""

    def __init__(self):
        self.requests = 0
        server = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                server.requests += 1
                self.send_response(200)
                self.send_header("Content-Length", str(len(BODY)))
                self.end_headers()
                self.wfile.write(BODY)

            def log_message(self, *args):
                pass

        super().__init__(("127.0.0.1", 0), Handler)
        threading.Thread(target=self.serve_forever, daemon=True).start()

    @property
    def url(self):
        return f"http://127.0.0.1:{self.server_address[1]}"


class Models(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.models = self.root / "models"
        self.server = Server()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)

    def manifest(self, rows):
        path = self.root / notice.MODELS_MAC
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(rows) + "\n", encoding="utf-8")

    def test_fetches_nested_rows_and_checks_size_and_sha256(self):
        self.manifest([
            row("a-set/Encoder.mlmodelc/weights/weight.bin", self.server.url + "/weight.bin"),
            row("a-set/vocab.json", self.server.url + "/vocab.json"),
            row("other-set/x.bin", self.server.url + "/x.bin"),
        ])
        out = io.StringIO()
        self.assertEqual(models.fetch(self.root, self.models, "a-set", out=out), [])
        self.assertEqual((self.models / "a-set/Encoder.mlmodelc/weights/weight.bin").read_bytes(), BODY)
        self.assertEqual((self.models / "a-set/vocab.json").read_bytes(), BODY)
        self.assertFalse((self.models / "other-set").exists(), "only the named set")
        self.assertEqual(self.server.requests, 2)
        self.assertEqual(sorted(p.name for p in (self.models / "a-set").rglob("*.part")), [])
        # R4: a file already in place with its size and sha256 is not fetched again.
        self.assertEqual(models.fetch(self.root, self.models, "a-set", out=out), [])
        self.assertEqual(self.server.requests, 2)
        self.assertIn("a-set/vocab.json: present", out.getvalue())

    def test_a_wrong_sha256_or_size_leaves_no_file(self):
        bad = row("a-set/x.bin", self.server.url + "/x.bin")
        bad["sha256"] = "0" * 64
        short = row("a-set/y.bin", self.server.url + "/y.bin", BODY[:-1])
        self.manifest([bad, short])
        errors = models.fetch(self.root, self.models, "a-set", out=io.StringIO())
        self.assertEqual(len(errors), 2, errors)
        self.assertTrue(errors[0].startswith("a-set/x.bin: size or sha256 differs"), errors)
        self.assertTrue(errors[1].startswith("a-set/y.bin: size or sha256 differs"), errors)
        self.assertEqual(sorted(p.name for p in (self.models / "a-set").iterdir()), [])

    def test_a_row_that_escapes_the_models_folder_is_refused_before_anything_is_fetched(self):
        self.manifest([row("a-set/../x.bin", self.server.url + "/x.bin"), row("C:/escape/x.bin", self.server.url + "/x.bin"), row("a-set/x.bin", self.server.url + "/x.bin")])
        errors = models.fetch(self.root, self.models, "a-set", out=io.StringIO())
        self.assertEqual(len(errors), 2, errors)
        self.assertIn("name 'a-set/../x.bin'", errors[0])
        self.assertIn("name 'C:/escape/x.bin'", errors[1])
        self.assertEqual(self.server.requests, 0, "nothing is fetched while a row is invalid")
        self.assertFalse(self.models.exists())

    def test_an_unknown_set_and_a_bad_manifest_are_errors(self):
        self.manifest([row("a-set/x.bin", self.server.url + "/x.bin")])
        self.assertEqual(models.fetch(self.root, self.models, "no-such", out=io.StringIO()), [f"{notice.MODELS_MAC}: no rows for the set no-such"])
        (self.root / notice.MODELS_MAC).write_text("[{}]\n", encoding="utf-8")
        errors = models.fetch(self.root, self.models, "a-set", out=io.StringIO())
        self.assertEqual(len(errors), 1)
        self.assertIn("must be an object with exactly", errors[0])

    def test_the_command_fetches_into_the_given_folder(self):
        self.manifest([row("a-set/x.bin", self.server.url + "/x.bin")])
        out, err = io.StringIO(), io.StringIO()
        with mock.patch("sys.stdout", out), mock.patch("sys.stderr", err):
            code = delia.main(["models", "a-set", "--dir", str(self.models)], root=self.root)
        self.assertEqual((code, err.getvalue()), (0, ""))
        self.assertEqual((self.models / "a-set/x.bin").read_bytes(), BODY)

    def test_the_manifest_option_selects_the_windows_reference_without_changing_the_mac_manifest(self):
        self.manifest([row("mac-only/x.bin", self.server.url + "/mac")])
        before = (self.root / notice.MODELS_MAC).read_bytes()
        reference = self.root / notice.MODELS
        reference.write_text(json.dumps([row("gigaam-reference/x.bin", self.server.url + "/ru")]))
        out, err = io.StringIO(), io.StringIO()
        with mock.patch("sys.stdout", out), mock.patch("sys.stderr", err):
            code = delia.main(["models", "gigaam-reference", "--manifest", notice.MODELS, "--dir", str(self.models)], root=self.root)
        self.assertEqual((code, err.getvalue()), (0, ""))
        self.assertEqual((self.models / "gigaam-reference/x.bin").read_bytes(), BODY)
        self.assertEqual((self.root / notice.MODELS_MAC).read_bytes(), before)

    def test_default_folder_follows_the_variable(self):
        (self.root / "shared/config").mkdir(parents=True)
        (self.root / models.APP).write_text('{"identifier": "x.example.app", "displayName": "X", "repo": "x/x"}', encoding="utf-8")
        with mock.patch.dict("os.environ", {"DELIA_MODELS_DIR": str(self.models)}):
            self.assertEqual(models.default_dir(self.root), self.models)
        with mock.patch.dict("os.environ", {"DELIA_MODELS_DIR": ""}):
            self.assertEqual(models.default_dir(self.root).parts[-2:], ("x.example.app", "models"))


if __name__ == "__main__":
    unittest.main()
```

- [ ] **Step 2: Run them; they fail.** `python3 -m unittest discover -s tools/tests -p "test_*.py" 2>&1 | tail -3`. Expected: `ImportError: cannot import name 'models' from 'delialib'` from `test_models.py`; if Task 2 did not add `path_error` yet, `AttributeError: module 'delialib.notice' has no attribute 'path_error'` from `test_notice.py` too.
- [ ] **Step 3: Implement.** In `tools/delialib/notice.py`, `import re` joins the imports; before `_load`, `path_error`, which rejects Windows drive and root paths on every host; and `_load` validates each model row's name and rejects a duplicate:

```python
def path_error(name):
    """Why a model row's name is not a canonical relative path <set>/<path>, or None (docs/specs/models.md)."""
    if "\\" in name:
        return "must not hold a backslash"
    if name.startswith("/") or re.match(r"[A-Za-z]:", name):
        return "must not be absolute, on any platform"
    parts = name.split("/")
    if len(parts) < 2:
        return "must be <set>/<path>"
    if any(p in ("", ".", "..") for p in parts):
        return "must not hold an empty, . or .. part"
    return None
```

  In `_load`, the docstring becomes `"""(entries, error lines) for a manifest: a JSON list of objects with exactly these fields. A model row's name is also a canonical relative path, and no two rows name one file."""`, `errors = []` becomes `errors, names = [], {}`, and after the `for key, kind in fields.items():` loop, inside the `for i, entry` loop, add:

```python
        if fields is MODEL_FIELDS and type(entry.get("name")) is str:
            problem = path_error(entry["name"])
            if problem:
                errors.append(f"{rel}[{i}]: name {entry['name']!r} {problem}")
            elif entry["name"] in names:
                errors.append(f"{rel}[{i}]: name {entry['name']!r} is already row {names[entry['name']]}")
            names.setdefault(entry["name"], i)
```

  `tools/delialib/models.py`:

```python
"""The models command: fetch a model set of the Mac's manifest, shared/config/models-mac.json by default, into a models folder,
checking each file's size and sha256 (docs/specs/models.md R3, R4), so the hardware tests and the bench have models
before the app's own downloads exist."""
import hashlib
import os
import sys
import urllib.request
from pathlib import Path

from . import notice

APP = "shared/config/app.json"
CHUNK = 1 << 20


def default_dir(root):
    """The models folder of the data folder (docs/architecture/storage.md), or the one DELIA_MODELS_DIR names."""
    if os.environ.get("DELIA_MODELS_DIR"):
        return Path(os.environ["DELIA_MODELS_DIR"])
    import json

    identifier = json.loads((Path(root) / APP).read_text(encoding="utf-8"))["identifier"]
    if sys.platform == "win32":
        return Path(os.environ["LOCALAPPDATA"]) / identifier / "models"
    return Path.home() / "Library" / "Application Support" / identifier / "models"


def _sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(CHUNK), b""):
            digest.update(block)
    return digest.hexdigest()


def _present(path, row):
    """R4: a file already there with its manifest size and sha256 is not fetched again."""
    return path.is_file() and path.stat().st_size == row["size"] and _sha256(path) == row["sha256"]


def _fetch(row, target, opener):
    """Writes the body to <target>.part, never past the manifest size, and renames it over target when the size and
    sha256 match (R3, R4). Returns an error line, or None."""
    part = target.with_name(target.name + ".part")
    target.parent.mkdir(parents=True, exist_ok=True)
    digest = hashlib.sha256()
    size = 0
    try:
        with opener(row["url"]) as response, open(part, "wb") as out:
            while size <= row["size"]:
                block = response.read(min(CHUNK, row["size"] + 1 - size))
                if not block:
                    break
                size += len(block)
                if size > row["size"]:
                    break
                digest.update(block)
                out.write(block)
    except OSError as e:
        part.unlink(missing_ok=True)
        return f"{row['name']}: {getattr(e, 'reason', None) or getattr(e, 'strerror', None) or e}"
    if size != row["size"] or digest.hexdigest() != row["sha256"]:
        part.unlink(missing_ok=True)
        return f"{row['name']}: size or sha256 differs from the selected model manifest (got {size} bytes)"
    os.replace(part, target)
    return None


def fetch(root, models_dir, set_name, opener=urllib.request.urlopen, out=None, manifest=notice.MODELS_MAC):
    """Fetch every file of the set into models_dir/<set>/...; return the error lines."""
    out = out or sys.stdout
    rows, errors = notice._load(Path(root), manifest, notice.MODEL_FIELDS)
    if errors:
        return errors
    rows = [r for r in rows if r["name"].split("/", 1)[0] == set_name]
    if not rows:
        return [f"{manifest}: no rows for the set {set_name}"]
    errors = []
    for row in rows:
        target = Path(models_dir) / row["name"]
        if _present(target, row):
            print(f"{row['name']}: present", file=out)
            continue
        print(f"{row['name']}: fetching {row['size']} bytes", file=out)
        error = _fetch(row, target, opener)
        if error:
            errors.append(error)
    return errors
```

  In `tools/delia.py`: the import becomes `from delialib import config, docs, fixtures, models, notice, rules, strings`; before `commands.add_parser("check", …)` add:

```python
    cmd = commands.add_parser("models", help="fetch a model set from the selected model manifest, checking size and sha256")
    cmd.add_argument("set")
    cmd.add_argument("--manifest", default=notice.MODELS_MAC, help="model manifest; default: shared/config/models-mac.json")
    cmd.add_argument("--dir", help="the models folder; default: DELIA_MODELS_DIR, else models/ in the data folder")
```

  and after the `notice` branch of `main` add:

```python
    if args.command == "models":
        return _report(models.fetch(root, args.dir or models.default_dir(root), args.set, manifest=args.manifest))
```

- [ ] **Step 4: Run them; they pass.** `python3 -m unittest discover -s tools/tests`. Expected: `OK`, including the model-manifest option test. Then `python3 tools/delia.py check` exits 0.
- [ ] **Step 5: Fetch the two Parakeet sets,** from the repository root. Each command prints one `fetching` or `present` line per row and exits 0; a second run prints only `present` lines:

```
python3 tools/delia.py models parakeet-tdt-0.6b-v3-coreml
python3 tools/delia.py models parakeet-ultra-coreml
```

  Expected afterwards: `du -sh "$HOME/Library/Application Support/cloud.lazarev.delia/models/"*` prints about 461M for `parakeet-tdt-0.6b-v3-coreml` and 603M for `parakeet-ultra-coreml`. Task 8 fetches the GigaAM reference from `shared/config/models.json` with `--manifest`, without product integration. Task 9 fetches product GigaAM and sherpa Parakeet only if the Russian rule keeps GigaAM.
- [ ] **Step 6: Write the docs.**
  - `docs/development/tools.md`, in the Commands table, after the `notice` row:

```markdown
| `python tools/delia.py models <set> [--dir DIR] [--manifest FILE]` | Fetches every file of one model set from `FILE`, defaulting to the Mac manifest `shared/config/models-mac.json` into `DIR`, else the folder `DELIA_MODELS_DIR` names, else `models/` in the data folder: each file to a `.part` that is renamed into place only when its size and sha256 match the manifest, and skipped when it is already there with both. A file that differs is deleted and reported; a row with a name that is not a canonical relative path stops the command before anything is fetched. For the hardware tests and the bench on a Mac before the app downloads its own models ([Hardware tests](hardware-tests.md)). |
```

    and in The notice check section, add: `A model row's `name` in either manifest is a canonical relative path `<set>/<path>`: no empty, `.` or `..` part, no leading `/` or `\`, no drive letter, no backslash, and no name twice; the check and the `models` command refuse anything else before touching a file, on every host.`
  - `docs/architecture/storage.md`, after the `models/<set>/` bullet's last sentence, add: `On the Mac, until plan 3, `python tools/delia.py models` fills the same folder the same way ([The delia.py tool](../development/tools.md)).`
  - `python3 tools/delia.py docs --write && python3 tools/delia.py check`. Expected: exit 0.
- [ ] **Step 7: Commit.** Message: `Add a models command that fetches a model set with its sizes, hashes and names checked`. Push.

### Task 4 [Mac]: The WAV reader in `DeliaAudio`

**Rules for this task:** the reader reads to the physical end whatever the header says, drops a partial last sample, and gives `CocoaError(.fileReadCorruptFile)` for a file under 44 bytes or not starting with `RIFF` (recording R14); the sample rate is `DeliaCore`'s `sampleRate`, declared once; tests first; the new target is named in `docs/architecture/overview.md` in the same commit.

**Files:**
- Create: `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/Wav.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/WavTests.swift`
- Modify: `apps/mac/Packages/DeliaKit/Package.swift`, `docs/architecture/overview.md`, `docs/specs/recording.md` (Code), `docs/platforms/mac.md`, `docs/README.md` (generated).

**Interfaces:**
- **Consumes:** the Windows reader `read_wav`, `read_wav_range` and `wav_len` in `apps/windows/crates/delia-audio/src/wav.rs`; `DeliaCore.sampleRate`.
- **Produces:**

```swift
public func readWav(_ url: URL) throws -> [Float]
public func readWav(_ url: URL, offset: Int, count: Int) throws -> [Float]   // fewer where the data ends sooner
public func wavSampleCount(_ url: URL) throws -> Int
```

- [ ] **Step 1: Add the target and write the failing tests.**
  - `apps/mac/Packages/DeliaKit/Package.swift` becomes:

```swift
// swift-tools-version: 6.4
// The Mac modules with I/O, one target each; the target dependencies are the module rules of
// docs/architecture/overview.md.
import PackageDescription

let package = Package(
    name: "DeliaKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "DeliaStore", targets: ["DeliaStore"]),
        .library(name: "DeliaAudio", targets: ["DeliaAudio"]),
    ],
    dependencies: [.package(path: "../DeliaCore")],
    targets: [
        .target(name: "DeliaStore", dependencies: ["DeliaCore"]),
        .target(name: "DeliaAudio", dependencies: ["DeliaCore"]),
        .testTarget(name: "DeliaStoreTests", dependencies: ["DeliaStore", "DeliaCore"]),
        .testTarget(name: "DeliaAudioTests", dependencies: ["DeliaAudio"]),
    ]
)
```

  - `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/Wav.swift` with only its first three lines, the header comment of Step 3.
  - `apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/WavTests.swift`:

```swift
// The WAV reader (docs/specs/recording.md R14): to the physical end, whatever the header says.

import DeliaAudio
import Foundation
import Testing

/// A 16 kHz mono PCM16 WAV whose header claims `claimed` samples, followed by `samples` and `extra` bytes.
private func wav(claimed: UInt32, samples: [Int16], extra: [UInt8] = []) -> Data {
    var data = Data("RIFF".utf8)
    func u32(_ v: UInt32) { data += withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    func u16(_ v: UInt16) { data += withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    u32(36 + claimed * 2)
    data += Data("WAVEfmt ".utf8)
    u32(16)
    u16(1)
    u16(1)
    u32(16_000)
    u32(32_000)
    u16(2)
    u16(16)
    data += Data("data".utf8)
    u32(claimed * 2)
    for s in samples {
        u16(UInt16(bitPattern: s))
    }
    return data + Data(extra)
}

private func tempFile(_ name: String, _ data: Data) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "delia-audio-\(getpid())-\(UUID().uuidString)-\(name)")
    try data.write(to: url)
    return url
}

@Test func aWavReadsBackWhatWasWritten() throws {
    let url = try tempFile("back.wav", wav(claimed: 4, samples: [0, 16_384, -16_384, 32_767]))
    defer { try? FileManager.default.removeItem(at: url) }
    let back = try readWav(url)
    #expect(back.count == 4)
    #expect(abs(back[1] - 0.5) < 1e-3 && abs(back[2] + 0.5) < 1e-3 && back[0] == 0)
    #expect(try wavSampleCount(url) == 4)
    #expect(try readWav(url, offset: 1, count: 2) == Array(back[1..<3]))
    #expect(try readWav(url, offset: 3, count: 10) == [back[3]], "fewer where the data ends sooner")
    #expect(try readWav(url, offset: 9, count: 1).isEmpty)
}

// spec: recording R14
@Test func aWavCutShortByACrashReadsToTheEndOfTheFile() throws {
    // Never finished: the header still says no data, and half a sample follows the three whole ones.
    let url = try tempFile("crash.wav", wav(claimed: 0, samples: [8192, 8192, 8192], extra: [0x7f]))
    defer { try? FileManager.default.removeItem(at: url) }
    let back = try readWav(url)
    #expect(back.count == 3)
    #expect(back.allSatisfy { abs($0 - 0.25) < 1e-3 })
    #expect(try wavSampleCount(url) == 3)
    try Data("RIFF".utf8).write(to: url)
    #expect(throws: CocoaError.self) { try readWav(url) }
    #expect(throws: CocoaError.self) { try wavSampleCount(url) }
}

// spec: recording R14
@Test func aStaleHeaderThatClaimsMoreThanTheFileHoldsIsIgnored() throws {
    let url = try tempFile("stale.wav", wav(claimed: 1_000_000, samples: [100, 200]))
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(try readWav(url).count == 2)
    #expect(try wavSampleCount(url) == 2)
}
```

- [ ] **Step 2: Run them; they fail.** `swift test --package-path apps/mac/Packages/DeliaKit`. Expected: the build fails with `error: cannot find 'readWav' in scope` and `error: cannot find 'wavSampleCount' in scope`.
- [ ] **Step 3: Implement.** `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/Wav.swift`:

```swift
// The 16 kHz mono 16-bit WAV files a recording is kept in (docs/specs/recording.md R13, R14): the reader. A file
// cut short by a crash is read to the end of its data, whatever the header says; a partial last sample is dropped.
// The writer comes with capture.

import DeliaCore
import Foundation


private let headerBytes = 44

/// Every sample of the WAV at `url`, as `Float` in −1...1.
public func readWav(_ url: URL) throws -> [Float] {
    try readWav(url, offset: 0, count: .max)
}

/// `count` samples from sample `offset`, fewer where the data ends sooner. Decoded as it is read, so a long call
/// never holds its bytes and its samples at once.
public func readWav(_ url: URL, offset: Int, count: Int) throws -> [Float] {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let available = try open(file)
    let start = min(offset, available)
    let wanted = min(count, available - start)
    try file.seek(toOffset: UInt64(headerBytes + 2 * start))
    var samples: [Float] = []
    samples.reserveCapacity(wanted)
    while samples.count < wanted {
        guard let data = try file.read(upToCount: min(2 * (wanted - samples.count), 1 << 20)), !data.isEmpty else {
            break
        }
        data.withUnsafeBytes { raw in
            var i = 0
            while i + 1 < raw.count {
                let v = Int16(bitPattern: UInt16(raw[i]) | UInt16(raw[i + 1]) << 8)
                samples.append(Float(v) / 32768)
                i += 2
            }
        }
    }
    return samples
}

/// How many whole samples the WAV at `url` holds: to the end of its data, whatever the header says (R14).
public func wavSampleCount(_ url: URL) throws -> Int {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    return try open(file)
}

/// Checks the header and returns how many whole samples follow it.
private func open(_ file: FileHandle) throws -> Int {
    let size = try file.seekToEnd()
    try file.seek(toOffset: 0)
    guard size >= headerBytes, let header = try file.read(upToCount: 4), header == Data("RIFF".utf8) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    return Int((size - UInt64(headerBytes)) / 2)
}
```

- [ ] **Step 4: Run them; they pass.** `swift test --package-path apps/mac/Packages/DeliaKit`. Expected: one test run per target, `✔ Test run with 14 tests in 0 suites passed` (store) and `✔ Test run with 3 tests in 0 suites passed` (audio), with no warning.
- [ ] **Step 5: Write the docs.**
  - `docs/architecture/overview.md`: in the scope line, replace `` `apps/mac/Packages/DeliaKit` and `apps/mac/App`. `` with `` `apps/mac/Packages/DeliaKit` with its targets `DeliaStore` and `DeliaAudio`, and `apps/mac/App`. ``. After the `apps/mac/Packages/DeliaKit` bullet's last sentence, add: `Its target `DeliaAudio` is the Mac `audio` module so far as it exists: the WAV reader (`apps/mac/Packages/DeliaKit/Sources/DeliaAudio/Wav.swift`) of [Recording and transcription](../specs/recording.md) R14, which reads a file to its physical end whatever the header says; capture and the writer come with plan 2 of Mac Phase 1.` In Dependency rules, the Mac line becomes: `- On the Mac the target graph enforces them, one Swift target per module: `DeliaCore` depends on nothing, `DeliaStore` and `DeliaAudio` on `DeliaCore`, and the app on `DeliaCore` and `DeliaStore`. Only the app imports SwiftUI or AppKit. No Mac target uses a third-party package.`
  - `docs/specs/recording.md`, section Code, add as the first line: `- Mac: `apps/mac/Packages/DeliaKit`: the WAV reader (R14) in `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/Wav.swift`, its tests in `apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/WavTests.swift`.`
  - `docs/platforms/mac.md`, the `swift test --package-path apps/mac/Packages/DeliaKit` row becomes `| `swift test --package-path apps/mac/Packages/DeliaKit` | Runs the store and audio tests. |`.
  - `python3 tools/delia.py docs --write && python3 tools/delia.py check`. Expected: exit 0.
- [ ] **Step 6: Commit.** Message: `Add the Mac WAV reader, which reads to the end of the file whatever the header says`. Push.

### Task 5 [Mac]: `DeliaSpeech`: the config, the manifest, the engine interface, the transcription and the warm-up

**Rules for this task:** `DeliaSpeech` uses `DeliaCore` only (its tests may use `DeliaAudio` and `DeliaStore`); the interface is the design's `SpeechEngine.decode(samples, at:) -> [TimedWord]?`, and each engine carries its `ChunkPlan`; a set is present only when every row of it in `shared/config/models-mac.json` is a regular file of its manifest size (speech R6, models R6); a recording is transcribed through a reader, one chunk's worth in memory at a time, every chunk's length checked again before it is decoded, and a failed chunk or a short decode-time read gives `nil`; `transcribe` on a whole array is a convenience over the reader; the warm-up decodes 0.3 s once and fails on `nil`; the Parakeet variant comes from `engines.mac.parakeet.version` and `engines.mac.parakeetVariants`; tests first, with fakes; the engine comes in Task 6.

**Files:**
- Create:
  - `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/SpeechConfig.swift`, `Engine.swift`
  - `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SpeechTests.swift`
- Modify: `apps/mac/Packages/DeliaKit/Package.swift`, `docs/architecture/overview.md`, `docs/specs/speech.md` (Code), `docs/platforms/mac.md`, `docs/README.md` (generated).

**Interfaces:**
- **Consumes:** Task 1 (`ChunkPlan`, `planChunks`, `padded`, `TimedWord`, `wordsFromTokens`, `samples`, `seconds`), Task 2 (`engines.mac` and `lastWordSeconds` of `speech.json`, the rows of `models-mac.json`).
- **Produces:**

```swift
public enum EngineKind: String, Sendable, CaseIterable { case parakeet, gigaam }
public struct SpeechConfig: Decodable, Sendable {
    public struct Cut { public let quietWindowSeconds: Double; public let searchSeconds: Double }
    public struct Engine { public let set: String?; public let version: String?; public let maxChunkSeconds: Double; public let minDecodeSeconds: Double?; public init(set:version:maxChunkSeconds:minDecodeSeconds:) }
    public struct Variant { public let set: String }
    public let threads: Int; public let minDecodeSeconds: Double; public let lastWordSeconds: Double; public let cut: Cut
    public init(json: Data) throws
    public func engine(_ kind: EngineKind) -> Engine
    public var parakeetVariant: (version: String, set: String)? { get }   // engines.mac.parakeet.version and its set
    public func withParakeet(version: String) -> SpeechConfig             // the same config with another variant selected
    public func chunkPlan(_ kind: EngineKind) -> ChunkPlan      // R2, in samples
    public func minDecodeSamples(_ kind: EngineKind) -> Int     // R4
}
public struct ModelFile: Equatable, Sendable { public let path: String; public let size: Int }
public struct ModelManifest: Sendable { public init(json: Data) throws; public func files(of set: String) -> [ModelFile] }
public func threads(configured: Int, available: Int) -> Int    // R1
public protocol SpeechEngine: Sendable {
    var chunkPlan: ChunkPlan { get }
    func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]?
}
public enum SpeechError: Error, Equatable { case modelMissing(String), loadFailed(String) }
public func transcribe(_ samples: [Float], with engine: some SpeechEngine) async -> [TimedWord]?                                   // R3
public func transcribe(total: Int, with engine: some SpeechEngine, read: (Int, Int) throws -> [Float]) async throws -> [TimedWord]?  // R3, through a reader
public func warmUp(_ engine: some SpeechEngine) async throws(SpeechError)                                                            // one 0.3 s decode; loadFailed on nil
func setDir(_ modelsDir: URL, set: String, manifest: ModelManifest) throws(SpeechError) -> URL                                        // R6, internal
```

- [ ] **Step 1: Add the target and write the failing tests.** The tests of this step name `ParakeetEngine` of Task 6 too; for this task's commit, `missingModelIsModelMissing`, `fluidAudioLoggingIsSilenced`, `theParakeetVariantComesFromTheConfig` and the `ParakeetEngine.files` lines of `theEngineFilesAreInTheModelManifest` are written but kept out with a leading `//` on each of their lines, and uncommented in Task 6.
  - `apps/mac/Packages/DeliaKit/Package.swift`: the products gain `.library(name: "DeliaSpeech", targets: ["DeliaSpeech"]),`; the targets gain `.target(name: "DeliaSpeech", dependencies: ["DeliaCore"]),` and `.testTarget(name: "DeliaSpeechTests", dependencies: ["DeliaSpeech", "DeliaAudio", "DeliaStore", "DeliaCore"]),` (the full file is written in Task 6).
  - `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/Engine.swift` with only its first two lines, the header comment of Step 3.
  - `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SpeechTests.swift`:

```swift
// The Mac speech module without models: the config, the manifest, the thread cap, a set that is not present and the
// transcription of a recording through a fake engine (docs/specs/speech.md R1, R2, R3, R4, R6, R8).

import DeliaCore
import Foundation
import Testing
@testable import DeliaSpeech

/// The checkout: this file is `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SpeechTests.swift`.
let checkout = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }

/// `shared/config/speech.json` of the checkout.
func speechConfig() throws -> SpeechConfig {
    try SpeechConfig(json: Data(contentsOf: checkout.appending(path: "shared/config/speech.json")))
}

/// `shared/config/models.json` of the checkout.
func modelManifest() throws -> ModelManifest {
    try ModelManifest(json: Data(contentsOf: checkout.appending(path: "shared/config/models-mac.json")))
}

func tempDir(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "delia-speech-\(getpid())-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Writes every file of `set` under `dir` with its manifest size, as empty space: `truncate` costs no write.
func writeSet(_ set: String, in dir: URL, manifest: ModelManifest) throws {
    for file in manifest.files(of: set) {
        let url = dir.appending(path: set).appending(path: file.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        guard truncate(url.path(percentEncoded: false), off_t(file.size)) == 0 else { throw POSIXError(.EIO) }
    }
}

// spec: speech R2 R4 R8
@Test func theConfigReadsTheMacEngineKeys() throws {
    let config = try speechConfig()
    #expect(config.parakeetVariant?.version == "v3" && config.parakeetVariant?.set == "parakeet-tdt-0.6b-v3-coreml")
    #expect(config.withParakeet(version: "ultra").parakeetVariant?.set == "parakeet-ultra-coreml")
    #expect(config.withParakeet(version: "v2").parakeetVariant == nil)
    #expect(config.engine(.gigaam).set == "gigaam-v3-e2e-rnnt")
    // One FluidAudio pass is 15 s; 14.96 s is 187 encoder frames of 1280 samples, so nothing is cut twice.
    #expect(config.chunkPlan(.parakeet).maxSamples == 239_360)
    #expect(config.chunkPlan(.gigaam).maxSamples == 320_000)
    #expect(config.chunkPlan(.parakeet).quietWindow == 1_600 && config.chunkPlan(.parakeet).search == 128_000)
    #expect(config.minDecodeSamples(.parakeet) == 4_800, "FluidAudio rejects audio under 0.3 s")
    #expect(config.minDecodeSamples(.gigaam) == 4_000, "the shared minDecodeSeconds")
    #expect(config.threads == 4)
    #expect(config.lastWordSeconds == 0.25)
    #expect(config.engine(.gigaam).set == "gigaam-v3-e2e-rnnt" && config.engine(.gigaam).version == nil)
}

/// The Parakeet variant comes from the config: only `v3` and `ultra` are FluidAudio versions, and the version must
/// name a variant with a set.
@Test func theParakeetVariantComesFromTheConfig() throws {
    let config = try speechConfig()
    #expect(try ParakeetEngine.variant(config.withParakeet(version: "v3")) == (.v3, "parakeet-tdt-0.6b-v3-coreml"))
    #expect(try ParakeetEngine.variant(config.withParakeet(version: "ultra")) == (.ultra, "parakeet-ultra-coreml"))
    #expect(throws: SpeechError.loadFailed("engines.mac.parakeet.version names no entry of engines.mac.parakeetVariants")) {
        try ParakeetEngine.variant(config.withParakeet(version: "v2"))
    }
}

// spec: speech R1
@Test func threadsAreCappedByTheCpu() {
    #expect(threads(configured: 4, available: 8) == 4)
    #expect(threads(configured: 4, available: 2) == 2)
    #expect(threads(configured: 0, available: 2) == 1)
    #expect(threads(configured: 4, available: 0) == 1)
}

/// Every file each engine loads is a row, or a folder of rows, of `shared/config/models.json`, under its set, and
/// every row of the set is one the engine loads.
@Test func theEngineFilesAreInTheModelManifest() throws {
    let manifest = try modelManifest()
    let config = try speechConfig()
    for (version, variant) in config.engines.mac.parakeetVariants {
        let parakeet = manifest.files(of: variant.set).map(\.path)
        #expect(parakeet.count == (version == "v3" ? 21 : 18), "\(version) has \(parakeet.count) rows")
        for file in ParakeetEngine.files {
            #expect(parakeet.contains { $0 == file || $0.hasPrefix(file + "/") }, "\(version): \(file) has no row")
        }
        for path in parakeet {
            #expect(ParakeetEngine.files.contains { path == $0 || path.hasPrefix($0 + "/") }, "\(path) is a row the engine never loads")
        }
    }
    #expect(manifest.files(of: "no-such-set").isEmpty)
}

// spec: speech R6
@Test func aSetIsPresentOnlyWithEveryFileAtItsManifestSize() throws {
    let tmp = try tempDir("present")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let manifest = try modelManifest()
    let config = try speechConfig()
    let set = try #require(config.parakeetVariant?.set)
    #expect(throws: SpeechError.modelMissing(set), "an empty folder") {
        try setDir(tmp, set: set, manifest: manifest)
    }
    try writeSet(set, in: tmp, manifest: manifest)
    #expect(try setDir(tmp, set: set, manifest: manifest).lastPathComponent == set)
    // A missing nested file.
    let weights = tmp.appending(path: set).appending(path: "Encoder.mlmodelc/weights/weight.bin")
    try FileManager.default.removeItem(at: weights)
    #expect(throws: SpeechError.modelMissing(set), "a missing nested file") { try setDir(tmp, set: set, manifest: manifest) }
    // The wrong size.
    try Data("x".utf8).write(to: weights)
    #expect(throws: SpeechError.modelMissing(set), "a wrong size") { try setDir(tmp, set: set, manifest: manifest) }
    // A folder in place of a file.
    try FileManager.default.removeItem(at: weights)
    try FileManager.default.createDirectory(at: weights, withIntermediateDirectories: true)
    #expect(throws: SpeechError.modelMissing(set), "a folder in place of a file") { try setDir(tmp, set: set, manifest: manifest) }
    #expect(throws: SpeechError.modelMissing("no-such-set"), "a set with no rows") {
        try setDir(tmp, set: "no-such-set", manifest: manifest)
    }
}

// spec: speech R6
@Test func missingModelIsModelMissing() throws {
    let tmp = try tempDir("missing")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let config = try speechConfig()
    let manifest = try modelManifest()
    #expect(throws: SpeechError.modelMissing("parakeet-tdt-0.6b-v3-coreml")) {
        try ParakeetEngine.load(modelsDir: tmp, config: config, manifest: manifest)
    }
    #expect(throws: SpeechError.modelMissing("parakeet-ultra-coreml")) {
        try ParakeetEngine.load(modelsDir: tmp, config: config.withParakeet(version: "ultra"), manifest: manifest)
    }
}

/// FluidAudio's logger is silenced before any FluidAudio call, and stays so.
@Test func fluidAudioLoggingIsSilenced() {
    ParakeetEngine.silenceFluidAudio()
    #expect(ParakeetEngine.fluidAudioIsSilenced)
}

/// An engine that answers from a closure and records where each chunk starts.
private struct FakeEngine: SpeechEngine {
    let chunkPlan: ChunkPlan
    let answer: @Sendable ([Float], Double) -> [TimedWord]?

    func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]? {
        answer(samples, offset)
    }
}

// spec: speech R3
@Test func transcribeSkipsSilentChunksAndFailsOnAFailedChunk() async throws {
    // 2 s chunks: speech, silence, speech.
    var samples = [Float](repeating: 0.1, count: 32_000)
    samples += [Float](repeating: 0, count: 32_000)
    samples += [Float](repeating: 0.1, count: 16_000)
    // No search before the limit, so the chunks fall exactly at 2 s and 4 s.
    let plan = ChunkPlan(maxSamples: 32_000, quietWindow: 1_600, search: 0)
    let engine = FakeEngine(chunkPlan: plan) { chunk, offset in
        [TimedWord(text: "\(chunk.count)", start: offset, end: offset + Double(chunk.count) / 16_000)]
    }
    let words = await transcribe(samples, with: engine)
    #expect(words?.map(\.text) == ["32000", "16000"], "the silent chunk is never decoded")
    #expect(words?.map(\.start) == [0, 4])
    let failing = FakeEngine(chunkPlan: plan) { _, offset in offset == 0 ? [] : nil }
    #expect(await transcribe(samples, with: failing) == nil, "a failed chunk fails the whole transcription")
    #expect(await transcribe([], with: failing) == [])
    // Through a reader: the same words, the audio read one chunk at a time and never whole, a short read an error.
    var reads: [Int] = []
    let through = try await transcribe(total: samples.count, with: engine) { offset, count in
        reads.append(count)
        return Array(samples[offset..<offset + count])
    }
    #expect(through == words)
    #expect(reads.allSatisfy { $0 <= 32_000 } && reads.count >= 3, "\(reads)")
    await #expect(throws: ShortReadError.self) {
        try await transcribe(total: samples.count, with: engine) { offset, count in Array(samples[offset..<offset + count / 2]) }
    }
    // A read that is whole while planning but short when the chunk is read again for decoding: no transcript.
    var calls: [Int: Int] = [:]
    let shrinking = try await transcribe(total: samples.count, with: engine) { offset, count in
        calls[offset, default: 0] += 1
        return Array(samples[offset..<offset + (calls[offset] == 1 ? count : count / 2)])
    }
    #expect(shrinking == nil, "a recording that shrank between planning and decoding gives nil")
}

// spec: speech R3
@Test func warmUpFailsWhenTheFirstDecodeGivesNoResult() async {
    let plan = ChunkPlan(maxSamples: 32_000, quietWindow: 1_600, search: 0)
    let ready = FakeEngine(chunkPlan: plan) { chunk, _ in [TimedWord(text: "\(chunk.count)", start: 0, end: 0)] }
    await #expect(throws: Never.self) { try await warmUp(ready) }
    let broken = FakeEngine(chunkPlan: plan) { _, _ in nil }
    await #expect(throws: SpeechError.loadFailed("the first decode gave no result")) { try await warmUp(broken) }
}
```

- [ ] **Step 2: Run them; they fail.** `swift test --package-path apps/mac/Packages/DeliaKit`. Expected: the build fails with `error: cannot find 'SpeechConfig' in scope`, and the same for `ModelManifest`, `threads`, `setDir`, `SpeechEngine`, `SpeechError`, `transcribe` and `warmUp`.
- [ ] **Step 3: Implement.**

`apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/SpeechConfig.swift`:

```swift
// The Mac's reading of `shared/config/speech.json` (docs/specs/speech.md, Settings and defaults): the thread count,
// the chunk cut and the Mac engines' keys; and of `shared/config/models.json`, the rows of each model set, so a set
// counts as present only with every file at its manifest size (docs/specs/models.md R6). The app passes both files'
// bytes from its bundle; tests read the checkout.

import DeliaCore
import Foundation

public enum EngineKind: String, Sendable, CaseIterable {
    case parakeet, gigaam
}

public struct SpeechConfig: Decodable, Sendable {
    public struct Cut: Decodable, Sendable {
        public let quietWindowSeconds: Double
        public let searchSeconds: Double
    }

    public struct Engine: Decodable, Sendable {
        /// The model set in `shared/config/models-mac.json`. Parakeet's comes from its variant.
        public let set: String?
        /// For Parakeet on Core ML, the FluidAudio model version in use: a key of `parakeetVariants` (Mac design 4).
        public let version: String?
        public let maxChunkSeconds: Double
        /// The engine's own floor, where it has one: Parakeet on Core ML rejects audio under 0.3 s.
        public let minDecodeSeconds: Double?

        public init(set: String?, version: String?, maxChunkSeconds: Double, minDecodeSeconds: Double?) {
            self.set = set
            self.version = version
            self.maxChunkSeconds = maxChunkSeconds
            self.minDecodeSeconds = minDecodeSeconds
        }
    }

    /// One Parakeet variant: `v3` (parakeet-tdt-0.6b-v3, the 6-bit palettized encoder) or `ultra` (moondream's
    /// Parakeet Ultra, the int8-linear encoder), each its own model set.
    public struct Variant: Decodable, Sendable {
        public let set: String
    }

    public struct MacEngines: Decodable, Sendable {
        public var parakeet: Engine
        public let parakeetVariants: [String: Variant]
        public let gigaam: Engine
    }

    public struct Engines: Decodable, Sendable {
        public var mac: MacEngines
    }

    public let threads: Int
    public let minDecodeSeconds: Double
    /// R5: how long the last word of a chunk lasts after its last token, at most.
    public let lastWordSeconds: Double
    public let cut: Cut
    public var engines: Engines

    public init(json: Data) throws {
        self = try JSONDecoder().decode(SpeechConfig.self, from: json)
    }

    public func engine(_ kind: EngineKind) -> Engine {
        switch kind {
        case .parakeet: engines.mac.parakeet
        case .gigaam: engines.mac.gigaam
        }
    }

    /// The Parakeet variant in use, `engines.mac.parakeet.version`, and its set; `nil` when the version names no
    /// variant.
    public var parakeetVariant: (version: String, set: String)? {
        guard let version = engines.mac.parakeet.version, let variant = engines.mac.parakeetVariants[version] else { return nil }
        return (version, variant.set)
    }

    /// The same config with another Parakeet variant selected, for the gate's comparison of the variants.
    public func withParakeet(version: String) -> SpeechConfig {
        var copy = self
        copy.engines.mac.parakeet = Engine(
            set: nil, version: version, maxChunkSeconds: engines.mac.parakeet.maxChunkSeconds,
            minDecodeSeconds: engines.mac.parakeet.minDecodeSeconds)
        return copy
    }

    /// R2: the chunks the engine takes at once, cut at the quietest window.
    public func chunkPlan(_ kind: EngineKind) -> ChunkPlan {
        ChunkPlan(
            maxSamples: samples(engine(kind).maxChunkSeconds),
            quietWindow: samples(cut.quietWindowSeconds),
            search: samples(cut.searchSeconds))
    }

    /// R4: the shortest chunk the engine is given; a shorter one is padded with silence.
    public func minDecodeSamples(_ kind: EngineKind) -> Int {
        samples(engine(kind).minDecodeSeconds ?? minDecodeSeconds)
    }
}

/// One row of `shared/config/models.json`: the path under the set and the size the file must have.
public struct ModelFile: Equatable, Sendable {
    public let path: String
    public let size: Int
}

/// The model manifest, `shared/config/models.json`, as far as the engines need it (models R6).
public struct ModelManifest: Sendable {
    private struct Row: Decodable {
        let name: String
        let size: Int
    }

    private let rows: [Row]

    public init(json: Data) throws {
        rows = try JSONDecoder().decode([Row].self, from: json)
    }

    /// The files of `set`, each as its path under `models/<set>/` and its manifest size, in manifest order.
    public func files(of set: String) -> [ModelFile] {
        rows.compactMap { row in
            let parts = row.name.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0] == set else { return nil }
            return ModelFile(path: String(parts[1]), size: row.size)
        }
    }
}

/// R1: the configured thread count, but never more than the `available` logical processors, and at least one.
public func threads(configured: Int, available: Int) -> Int {
    max(min(configured, available), 1)
}
```

`apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/Engine.swift`:

```swift
// The Mac `speech` module (Mac design 4): one interface over Parakeet on Core ML and GigaAM through sherpa-onnx,
// and a recording transcribed chunk by chunk (docs/specs/speech.md R3, R4, R5, R6).

import DeliaCore
import Foundation

/// A speech engine. Each holds its loaded model and decodes one chunk at a time.
public protocol SpeechEngine: Sendable {
    /// R2: how a recording is cut into the chunks this engine takes at once.
    var chunkPlan: ChunkPlan { get }
    /// The words of one chunk of 16 kHz mono audio that starts `offset` seconds into the recording, padded to the
    /// engine's floor (R4) and timed on the recording (R5). `nil` when the engine gives no result.
    func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]?
}

public enum SpeechError: Error, Equatable {
    /// A file of the set is missing, or not a regular file of its manifest size: `model-missing`. Holds the set.
    case modelMissing(String)
    /// The engine could not be created: `decode-failed`. Holds the reason.
    case loadFailed(String)
}

/// Every chunk of `samples` decoded in order, the silent ones skipped (R3). `nil` if any chunk fails: a failed chunk
/// never becomes a complete transcript.
public func transcribe(_ samples: [Float], with engine: some SpeechEngine) async -> [TimedWord]? {
    // A slice reads whole, so the read never throws.
    try! await transcribe(total: samples.count, with: engine) { offset, count in Array(samples[offset..<offset + count]) }
}

/// The same over a reader, so a long recording is never held whole: `read(offset, count)` gives that stretch of the
/// recording, as `readWav(_:offset:count:)` does. A read that comes back short while planning throws
/// `ShortReadError`; one that comes back short when the chunk is read again for decoding, as from a WAV that shrank
/// meanwhile, gives `nil`, never a shorter transcript.
public func transcribe(
    total: Int, with engine: some SpeechEngine, read: (_ offset: Int, _ count: Int) throws -> [Float]
) async throws -> [TimedWord]? {
    var words: [TimedWord] = []
    for chunk in try planChunks(total: total, plan: engine.chunkPlan, read: read) where !chunk.silent {
        let part = try read(chunk.offset, chunk.count)
        guard part.count == chunk.count, let more = await engine.decode(part, at: seconds(chunk.offset)) else {
            return nil
        }
        words += more
    }
    return words
}

/// Loads nothing more, but makes the engine decode 0.3 s of near-silence once, so its first real chunk finds it ready
/// (Mac design 4: Record preloads the live engine). A first decode that gives no result is `loadFailed`.
public func warmUp(_ engine: some SpeechEngine) async throws(SpeechError) {
    guard await engine.decode([Float](repeating: 0.001, count: samples(0.3)), at: 0) != nil else {
        throw .loadFailed("the first decode gave no result")
    }
}

/// R6: `modelsDir/<set>` when every file of the set in the manifest is a regular file of its manifest size, else
/// `modelMissing`. A set with no rows is missing too.
func setDir(_ modelsDir: URL, set: String, manifest: ModelManifest) throws(SpeechError) -> URL {
    let dir = modelsDir.appending(path: set, directoryHint: .isDirectory)
    let files = manifest.files(of: set)
    guard !files.isEmpty else { throw .modelMissing(set) }
    for file in files {
        let path = dir.appending(path: file.path).path(percentEncoded: false)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
            attributes[.type] as? FileAttributeType == .typeRegular,
            (attributes[.size] as? NSNumber)?.intValue == file.size
        else {
            throw .modelMissing(set)
        }
    }
    return dir
}
```

- [ ] **Step 4: Run them; they pass.** `swift test --package-path apps/mac/Packages/DeliaKit`. Expected: the speech run prints `✔ Test run with 6 tests in 0 suites passed` (`theConfigReadsTheMacEngineKeys`, `threadsAreCappedByTheCpu`, `theEngineFilesAreInTheModelManifest` without its engine lines, `aSetIsPresentOnlyWithEveryFileAtItsManifestSize`, `transcribeSkipsSilentChunksAndFailsOnAFailedChunk`, `warmUpFailsWhenTheFirstDecodeGivesNoResult`), the store and audio runs as before, with no warning from Delia's sources.
  - Prove the presence test bites: in `Engine.swift` change `(attributes[.size] as? NSNumber)?.intValue == file.size` to `true` and run again. Expected: `aSetIsPresentOnlyWithEveryFileAtItsManifestSize()` records `Expectation failed … a wrong size`. Undo the change and run once more: it passes.
  - Prove the silent-chunk test bites: in `Engine.swift` change `where !chunk.silent {` to `{` and run again. Expected: `transcribeSkipsSilentChunksAndFailsOnAFailedChunk()` records `Expectation failed: words?.map(\.text) == ["32000", "16000"]`. Undo the change and run once more.
  - Prove the decode-time length check bites: change `guard part.count == chunk.count, let more = ` to `guard let more = ` and run again. Expected: `Expectation failed: shrinking == nil`. Undo the change and run once more.
- [ ] **Step 5: Write the docs.**
  - `docs/architecture/overview.md`: in the scope line, replace `` with its targets `DeliaStore` and `DeliaAudio`, `` with `` with its targets `DeliaStore`, `DeliaAudio` and `DeliaSpeech`, ``. After the `DeliaAudio` sentence of the `apps/mac/Packages/DeliaKit` bullet, add: `Its target `DeliaSpeech` is the Mac `speech` module: the Mac's reading of `shared/config/speech.json` and of the rows of `shared/config/models-mac.json` (`apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/SpeechConfig.swift`), the engine interface, the presence check of a set by the manifest's sizes, the transcription of a recording chunk by chunk through a reader and the warm-up (`Engine.swift`); the rules are in [Speech to text](../specs/speech.md).` In Dependency rules, the Mac line becomes: `- On the Mac the target graph enforces them, one Swift target per module: `DeliaCore` depends on nothing; `DeliaStore`, `DeliaAudio` and `DeliaSpeech` on `DeliaCore`; the app on `DeliaCore` and `DeliaStore`. `DeliaSpeech`'s tests alone also use `DeliaStore`, to find the models folder, and `DeliaAudio`, to read the references as a recording's WAV is read; that never reaches the app. Only the app imports SwiftUI or AppKit. No Mac target uses a third-party package yet.`
  - `docs/specs/speech.md`, section Code, after the Mac `DeliaCore` line, add: `- Mac: `apps/mac/Packages/DeliaKit`: the config and the manifest rows in `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/SpeechConfig.swift`, the engine interface, the presence check (R6), the transcription of a recording (R3, R4) and the warm-up in `Engine.swift`; the tests in `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SpeechTests.swift`.`
  - `docs/specs/models.md`, section Code, the Mac line's `(Task 5's `ModelManifest`)` becomes `(`ModelManifest` in `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/SpeechConfig.swift`, with R6's presence check in `Engine.swift`)`.
  - `docs/platforms/mac.md`, the `swift test --package-path apps/mac/Packages/DeliaKit` row becomes `| `swift test --package-path apps/mac/Packages/DeliaKit` | Runs the store, audio and speech tests. |`.
  - `python3 tools/delia.py docs --write && python3 tools/delia.py check`. Expected: exit 0.
- [ ] **Step 6: Commit.** Message: `Add the Mac speech config, the engine interface, the transcription through a reader and the warm-up`. Push.

### Task 6 [Mac]: Parakeet through FluidAudio, in two variants, with FluidAudio's logger silenced

**Rules for this task:** the variant (`v3` or `ultra`) and its set come from the config and go to `AsrModels.loadLocal(…, version:)`; nothing else differs between the variants; FluidAudio's `AsrModels.download` is never called; `ModelHub.offlineMode = true` before `loadLocal`, never `loadWithAutoRecovery`; `AppLogger.minimumLevel = .fault` and `AppLogger.mirrorsToConsole = false` before the first FluidAudio call, pinned by a test; a chunk is padded to 0.3 s and decoded in one FluidAudio pass with a fresh `TdtDecoderState`, its `tokenTimings` through R5 with the chunk's offset once and the real length; a chunk longer than one pass gives `nil`; `buildWordTimings` is never called; FluidAudio is pinned `exact: "0.18.2"` with `traits: []`, its `Package.resolved` committed, its row in `dependencies.md` and its notice in `libraries.json`; `NOTICE.md` regenerated.

**Files:**
- Create: `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/ParakeetEngine.swift`, `apps/mac/Packages/DeliaKit/Package.resolved` (written by SwiftPM, committed)
- Modify: `apps/mac/Packages/DeliaKit/Package.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SpeechTests.swift` (uncomment), `shared/config/libraries.json`, `NOTICE.md` (generated), `docs/architecture/overview.md`, `docs/architecture/dependencies.md`, `docs/specs/speech.md` (Code), `docs/README.md` (generated).

**Interfaces:**
- **Consumes:** FluidAudio 0.18.2: `ModelHub.offlineMode`, `AppLogger.minimumLevel`, `AppLogger.mirrorsToConsole`, `AsrModels.loadLocal(from:version:encoderPrecision:)`, `AsrManager(config:models:)`, `AsrManager.transcribe(_:decoderState:)`, `AsrModelVersion.v3` and `.ultra`, `TdtDecoderState.make()`, `ASRResult.tokenTimings`; Task 5.
- **Produces:**

```swift
public actor ParakeetEngine: SpeechEngine {
    public static let files: [String]   // the five names FluidAudio loads, in both variants' sets
    public static func silenceFluidAudio()
    public static var fluidAudioIsSilenced: Bool { get }
    static func variant(_ config: SpeechConfig) throws -> (version: AsrModelVersion, set: String)   // internal
    public static func load(modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) throws -> ParakeetEngine
}
```

- [ ] **Step 1: Uncomment the tests and add the dependency.** In `SpeechTests.swift`, uncomment `fluidAudioLoggingIsSilenced`, `theParakeetVariantComesFromTheConfig`, `missingModelIsModelMissing` and the `ParakeetEngine.files` lines of `theEngineFilesAreInTheModelManifest`. `apps/mac/Packages/DeliaKit/Package.swift` becomes (the `delia-speech-bench` product, the `DeliaSpeechBench` target and `DeliaSpeechBenchTests` come in Task 8; leave those three lines out here):

```swift
// swift-tools-version: 6.4
// The Mac modules with I/O, one target each; the target dependencies are the module rules of
// docs/architecture/overview.md.
import PackageDescription

let package = Package(
    name: "DeliaKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "DeliaStore", targets: ["DeliaStore"]),
        .library(name: "DeliaAudio", targets: ["DeliaAudio"]),
        .library(name: "DeliaSpeech", targets: ["DeliaSpeech"]),
        // The engine stage's measurements; never linked by the app.
        .executable(name: "delia-speech-bench", targets: ["DeliaSpeechBench"]),
    ],
    dependencies: [
        .package(path: "../DeliaCore"),
        // Pinned exactly (docs/architecture/dependencies.md). No trait: Parakeet only, without FluidAudio's TTS,
        // diarizer and text normalization.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.2", traits: []),
    ],
    targets: [
        .target(name: "DeliaStore", dependencies: ["DeliaCore"]),
        .target(name: "DeliaAudio", dependencies: ["DeliaCore"]),
        .target(name: "DeliaSpeech", dependencies: ["DeliaCore", .product(name: "FluidAudio", package: "FluidAudio")]),
        .executableTarget(name: "DeliaSpeechBench", dependencies: ["DeliaSpeech", "DeliaAudio", "DeliaCore"]),
        .testTarget(name: "DeliaStoreTests", dependencies: ["DeliaStore", "DeliaCore"]),
        .testTarget(name: "DeliaAudioTests", dependencies: ["DeliaAudio"]),
        // The speech tests read the references as a recording's WAV is read and find the models folder, as the
        // Windows crate's dev-dependencies do; the app never links speech to audio or store this way.
        .testTarget(name: "DeliaSpeechTests", dependencies: ["DeliaSpeech", "DeliaAudio", "DeliaStore", "DeliaCore"]),
        .testTarget(name: "DeliaSpeechBenchTests", dependencies: ["DeliaSpeechBench"]),
    ]
)
```

  Then `swift package --package-path apps/mac/Packages/DeliaKit resolve`. Expected: `Fetching https://github.com/FluidInference/FluidAudio.git`, then `Computed https://github.com/FluidInference/FluidAudio.git at 0.18.2 (e396cf780c4abf8e395087467c0585d3b0d17f68)`, several minutes the first time: the repository is about 300 MB, and SwiftPM also downloads FluidAudio's binary artifact `NemoTextProcessing.xcframework.zip` (87 MB, checked against the checksum in FluidAudio's manifest) although no trait links it. `apps/mac/Packages/DeliaKit/Package.resolved` holds this one pin (SwiftPM writes the `originHash` for the manifest):

```json
{
  "originHash" : "fae48f0b44d0b69ccb6cfd1f5c0f510724982b639c752049321ec6808a28c7d6",
  "pins" : [
    {
      "identity" : "fluidaudio",
      "kind" : "remoteSourceControl",
      "location" : "https://github.com/FluidInference/FluidAudio.git",
      "state" : {
        "revision" : "e396cf780c4abf8e395087467c0585d3b0d17f68",
        "version" : "0.18.2"
      }
    }
  ],
  "version" : 3
}
```

  Then `swift test --package-path apps/mac/Packages/DeliaKit`. Expected: FluidAudio compiles (several minutes), then the build fails with `error: cannot find 'ParakeetEngine' in scope`.
- [ ] **Step 2: Implement.** `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/ParakeetEngine.swift`:

```swift
// Parakeet TDT 0.6B v3 through FluidAudio's Core ML model (Mac design 4): one FluidAudio pass per chunk of at most
// `maxChunkSeconds`, so FluidAudio's own chunker and seam repair never run, and the words timed by R5 over the
// tokens' start times, never by FluidAudio's `buildWordTimings`.

import DeliaCore
import FluidAudio
import Foundation
import os

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "speech")

public actor ParakeetEngine: SpeechEngine {
    /// The Core ML components and the vocabulary FluidAudio 0.18.2 loads for v3 with the `int8` encoder; each
    /// `.mlmodelc` is a folder whose files are rows of the manifest.
    public static let files = [
        "Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc", "parakeet_vocab.json",
    ]

    public nonisolated let chunkPlan: ChunkPlan
    private let minDecodeSamples: Int
    private let lastWord: Double
    private let manager: AsrManager

    /// FluidAudio's own logger writes model paths at info level to the unified log and, in Debug builds, to stderr.
    /// Delia keeps paths out of logs (Mac design 8), so before any FluidAudio call its logger is raised to `.fault`
    /// and its console mirror turned off. Delia's own error codes are logged as usual.
    public static func silenceFluidAudio() {
        AppLogger.minimumLevel = .fault
        AppLogger.mirrorsToConsole = false
    }

    /// Whether FluidAudio's logger is silenced as `silenceFluidAudio` leaves it.
    public static var fluidAudioIsSilenced: Bool {
        AppLogger.minimumLevel == .fault && !AppLogger.mirrorsToConsole
    }

    /// The FluidAudio model version `engines.mac.parakeet.version` names: `v3` (parakeet-tdt-0.6b-v3, the 6-bit
    /// palettized encoder) or `ultra` (moondream's Parakeet Ultra, the int8-linear encoder). Both share the
    /// tokenizer, the 15 s window and the decoder and joint contract, so nothing else differs.
    static func variant(_ config: SpeechConfig) throws -> (version: AsrModelVersion, set: String) {
        guard let variant = config.parakeetVariant else {
            throw SpeechError.loadFailed("engines.mac.parakeet.version names no entry of engines.mac.parakeetVariants")
        }
        switch variant.version {
        case "v3": return (.v3, variant.set)
        case "ultra": return (.ultra, variant.set)
        default: throw SpeechError.loadFailed("engines.mac.parakeet.version must be v3 or ultra")
        }
    }

    /// Parakeet from `modelsDir/<set>/`, after the set's presence check (R6), loaded with `loadLocal` and
    /// FluidAudio's hub offline, so FluidAudio never downloads.
    public static func load(modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) throws -> ParakeetEngine {
        let (version, set) = try variant(config)
        let dir = try setDir(modelsDir, set: set, manifest: manifest)
        silenceFluidAudio()
        ModelHub.offlineMode = true
        let models: AsrModels
        do {
            models = try AsrModels.loadLocal(from: dir, version: version, encoderPrecision: .int8)
        } catch {
            throw SpeechError.loadFailed("FluidAudio could not load the models from \(dir.path(percentEncoded: false)): \(error)")
        }
        return ParakeetEngine(
            manager: AsrManager(config: .default, models: models), chunkPlan: config.chunkPlan(.parakeet),
            minDecodeSamples: config.minDecodeSamples(.parakeet), lastWord: config.lastWordSeconds)
    }

    private init(manager: AsrManager, chunkPlan: ChunkPlan, minDecodeSamples: Int, lastWord: Double) {
        self.manager = manager
        self.chunkPlan = chunkPlan
        self.minDecodeSamples = minDecodeSamples
        self.lastWord = lastWord
    }

    public func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]? {
        guard samples.count <= chunkPlan.maxSamples else {
            // Longer audio would make FluidAudio cut it with its own chunker.
            log.error("a chunk is longer than one Parakeet pass")
            return nil
        }
        // A fresh decoder state per chunk: each chunk stands alone, as it does on Windows.
        var state = TdtDecoderState.make()
        let result: ASRResult
        do {
            result = try await manager.transcribe(padded(samples, to: minDecodeSamples), decoderState: &state)
        } catch {
            log.error("Parakeet gave no result for a chunk")
            return nil
        }
        let timings = result.tokenTimings ?? []
        // The real length, not the padded one: no word starts or ends after the audio does.
        return wordsFromTokens(timings.map(\.token), times: timings.map(\.startTime), offset: offset, length: seconds(samples.count), lastWord: lastWord)
    }
}
```

- [ ] **Step 3: Run them; they pass.** `swift test --package-path apps/mac/Packages/DeliaKit`. Expected: the speech run prints `✔ Test run with 9 tests in 0 suites passed`, `fluidAudioLoggingIsSilenced`, `theParakeetVariantComesFromTheConfig` and `missingModelIsModelMissing` among them, with no warning from Delia's sources.
- [ ] **Step 4: The library notice.** In `shared/config/libraries.json`, after the `onnxruntime` object add `{"name": "FluidAudio", "version": "0.18.2", "license": "Apache-2.0", "url": "https://github.com/FluidInference/FluidAudio"}`; the file stays one line. `python3 tools/delia.py notice` regenerates `NOTICE.md` with a `### FluidAudio 0.18.2` section; the Ported code section stays as it was.
- [ ] **Step 5: Write the docs.**
  - `docs/architecture/overview.md`: in the `DeliaSpeech` sentence, after `the warm-up (`Engine.swift`)` add `, and Parakeet TDT 0.6B v3 through FluidAudio's Core ML models, in the variant the config selects (`ParakeetEngine.swift`), with FluidAudio's hub offline and its logger silenced, the words timed by `DeliaCore`'s R5 over the tokens' start times`. In section Mac packages, replace `Neither has a third-party dependency, so neither has a `Package.resolved`.` with `` `DeliaKit` depends on FluidAudio, pinned exactly in `apps/mac/Packages/DeliaKit/Package.swift` and locked in `apps/mac/Packages/DeliaKit/Package.resolved` ([Build](../operations/build.md)). `` In Dependency rules, the Mac line's `No Mac target uses a third-party package yet.` becomes `` `DeliaSpeech` alone links a library, FluidAudio. ``
  - `docs/architecture/dependencies.md`: in the scope line, after `` `apps/mac/Packages/DeliaKit/Package.swift`, `` add `` `apps/mac/Packages/DeliaKit/Package.resolved`, ``; before the `Xcode` row add:

```markdown
| FluidAudio | 0.18.2 | Dependency of `DeliaSpeech`: runs Parakeet through its Core ML models (`AsrModels.loadLocal`, `AsrManager.transcribe`), as `AsrModelVersion.v3` (NVIDIA's parakeet-tdt-0.6b-v3, converted by FluidInference) or `.ultra` (moondream's Parakeet Ultra, converted by FluidInference), with its model hub offline so it never downloads and its `AppLogger` raised to `.fault` with the console mirror off so it never writes a model path. Pinned `exact: "0.18.2"` with no trait, so its text normalization, TTS and diarizer are not built; locked in `apps/mac/Packages/DeliaKit/Package.resolved`; listed in `shared/config/libraries.json` for `NOTICE.md`. Apache-2.0. The latest release on 2026-11-04. | 2026-11-04 |
```

  - `docs/specs/speech.md`, in the Mac `DeliaKit` Code line, after `the warm-up in `Engine.swift`` add `, Parakeet through FluidAudio (R1, R5) in `ParakeetEngine.swift``.
  - `python3 tools/delia.py docs --write && python3 tools/delia.py check`. Expected: exit 0.
- [ ] **Step 6: Commit.** `git status --short` shows `Package.resolved` among the added files and no `.build`. Message: `Add Parakeet through FluidAudio on the Mac, in two variants, with FluidAudio's logger silenced`. Push.

### Task 7 [Mac]: The references and the accuracy tests for both Parakeet variants

**Rules for this task:** the hardware tests are `.enabled(if:)` on `DELIA_HW_TESTS=1`, in a `@Suite(.serialized)`, parameterized over the keys of `engines.mac.parakeetVariants` (`v3`, `ultra`), and measure nothing but accuracy; each variant loads with FluidAudio's default `encoderPrecision: .int8`, which names each set's `Encoder.mlmodelc` (v3's 6-bit palettized encoder, Ultra's int8-linear one), with `ModelHub.offlineMode` on and `AppLogger` silenced as Task 6 does it; the limits are speech R7 (English at most 6 %), R10 (Spanish at most 10 %), R9 (Russian at most 12 %) and R11 (word times), on normalized words (R7) through Delia's 14.96 s chunks; if both variants fail a limit, the first remedy is v3's `.int8V2` encoder with its rows in the Mac manifest, before anything else changes; the speech fixtures are reached through a joined path, never the whole name in one string, because `speech` stays in `pending.json` until plan 3; the fixture decoders are strict (unknown keys and an empty list rejected, the expected content checked); thresholds are integer-safe (`matched * 10 >= count * 9`); R10 and R11 are new rules pinned by these tests, with the Windows tests a follow-up named in the spec; the Russian reference is measured by both variants here with `DELIA_RUSSIAN_ENGINE=pending`; its 12 % guard is applied to the selected variant in Task 8, and R9 is enforced for the final Russian engine; every download goes in its own folder under `_prive/`.

**Files:**
- Create:
  - `shared/fixtures/speech/fleurs-es.wav`, `shared/fixtures/speech/fleurs-es.txt`, `shared/fixtures/speech/librispeech-6930-75918.words.json`
  - `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/HardwareTests.swift`
- Modify: `shared/fixtures/speech/source.json`, `docs/specs/speech.md`, `docs/development/hardware-tests.md`, `docs/README.md` (generated). `shared/fixtures/pending.json` is not touched.

**Interfaces:**
- **Consumes:** Tasks 5 and 6; the two Parakeet sets of Task 3; the FLEURS `es_419` test split and the LibriSpeech Alignments.
- **Produces:** two fixtures, two rules (R10, R11) and four hardware tests, each run once per variant: `parakeetReadsTheReference` (R7, at most 6 %), `parakeetReadsTheSpanishReference` (R10, at most 10 %), `parakeetReadsTheRussianReference` (the FLEURS guard; R9 at most 12 % only when Parakeet handles Russian), `parakeetTimesTheWords` (R11).

**The fixtures:**
- `fleurs-es.wav`: the FLEURS `es_419` test clips of sentences `1770`, `1870`, `1941` and `1748`, one recording each (`10084850086754329587.wav`, `5539777671848636280.wav`, `7946325407015007317.wav`, `10931675615482490825.wav`), in that order, each followed by 0.3 s of digital silence; the FLEURS files are 16 kHz float32 and are converted to PCM16 with `afconvert`. 615,360 samples, 38.46 s, 51 words as written and 52 normalized words (`11:35` is two). `fleurs-es.txt` is their four raw transcriptions joined by one space, as FLEURS writes them, like `fleurs-ru.txt`.
- `librispeech-6930-75918.words.json`: `{"source", "words": [{"text", "startMs", "endMs"}]}`, the 126 words of the English reference with their times on the fixture's timeline, from the LibriSpeech Alignments (Zenodo record 2619474, CC-BY-4.0, Montreal Forced Aligner TextGrids): the words tier of `6930-75918-0000` to `-0003`, each utterance moved by the lengths of the ones before it plus 0.3 s of silence each (56,080, 227,600, 80,400 and 373,040 samples, as the FLAC files of LibriSpeech test-clean hold them).

- [ ] **Step 1: Build the Spanish reference.** From the repository root:

```
mkdir -p _prive/fleurs-es && cd _prive/fleurs-es
curl -fsSL "https://huggingface.co/datasets/google/fleurs/resolve/70bb2e84b976b7e960aa89f1c648e09c59f894dd/data/es_419/test.tsv" -o test.tsv
curl -fsSL "https://huggingface.co/datasets/google/fleurs/resolve/70bb2e84b976b7e960aa89f1c648e09c59f894dd/data/es_419/audio/test.tar.gz" -o test.tar.gz
shasum -a 256 test.tsv test.tar.gz
```

  Expected: `d107a93a4f54a18ac25cd470bb4cdadce14fb075b0c1d1542258e274d209ec09  test.tsv` and `981802f6c828fd214fcf8bfc1036d80c9184b6eeb5650b3f7882f8affec046c9  test.tar.gz` (582,112,372 bytes). Then:

```
tar xzf test.tar.gz test/10084850086754329587.wav test/5539777671848636280.wav test/7946325407015007317.wav test/10931675615482490825.wav
mkdir -p pcm
for f in 10084850086754329587 5539777671848636280 7946325407015007317 10931675615482490825; do afconvert -f WAVE -d LEI16@16000 -c 1 test/$f.wav pcm/$f.wav; done
python3 -I - <<'EOF'
import csv, wave
files = ["10084850086754329587", "5539777671848636280", "7946325407015007317", "10931675615482490825"]
rows = {r[1]: r for r in csv.reader(open("test.tsv", encoding="utf-8"), delimiter="\t", quoting=csv.QUOTE_NONE)}
out = wave.open("../../shared/fixtures/speech/fleurs-es.wav", "wb")
out.setnchannels(1); out.setsampwidth(2); out.setframerate(16000)
total, texts = 0, []
for f in files:
    w = wave.open(f"pcm/{f}.wav", "rb")
    assert (w.getnchannels(), w.getsampwidth(), w.getframerate()) == (1, 2, 16000), w.getparams()
    out.writeframes(w.readframes(w.getnframes()) + b"\0" * 9600)
    total += w.getnframes() + 4800
    print(f, rows[f + ".wav"][0], w.getnframes())
    texts.append(rows[f + ".wav"][2])
out.close()
open("../../shared/fixtures/speech/fleurs-es.txt", "w", encoding="utf-8").write(" ".join(texts) + "\n")
print(total, "samples", total / 16000, "s", sum(len(t.split()) for t in texts), "words")
EOF
cd ../.. && shasum -a 256 shared/fixtures/speech/fleurs-es.wav shared/fixtures/speech/fleurs-es.txt
```

  Expected: `10084850086754329587 1770 137280`, `5539777671848636280 1870 188160`, `7946325407015007317 1941 132480`, `10931675615482490825 1748 138240`, then `615360 samples 38.46 s 51 words`, and `6ae9fae7fa641abe8c7eab1e740c3dd66bd831917a870b304b1d62a3895f4e46  shared/fixtures/speech/fleurs-es.wav` and `cf39b6a6ad2e83cc9f805edba9d8b7e9090e884320e3cd34eb6f2cbdb1ecbb1f  shared/fixtures/speech/fleurs-es.txt`. `cat shared/fixtures/speech/fleurs-es.txt` prints:

```
Esto parece tener sentido, ya que en la Tierra no se percibe su movimiento, ¿cierto? Las escenas se proyectan en las pirámides y todas ellas son iluminadas. Estas parejas podrían elegir planificar la adopción de un bebé. Los equipos de rescate antincendios lograron extinguir el fuego a las 11:35 p. m.
```

- [ ] **Step 2: Build the word-time fixture.** From the repository root:

```
mkdir -p _prive/librispeech-alignments && cd _prive/librispeech-alignments
curl -fsSL -C - -o librispeech_alignments.zip "https://zenodo.org/api/records/2619474/files/librispeech_alignments.zip/content"
shasum -a 256 librispeech_alignments.zip
```

  Expected: `6ac1d003cf54dbf7968adc8f3a0ce59e0345d8458847477bb70d57f49c577b16  librispeech_alignments.zip` (623,023,332 bytes; Zenodo closes long transfers now and then, so run the `curl` line again until the hash matches: `-C -` resumes). Then:

```
unzip -o -j librispeech_alignments.zip "test-clean/6930/75918/6930-75918-0000.TextGrid" "test-clean/6930/75918/6930-75918-0001.TextGrid" "test-clean/6930/75918/6930-75918-0002.TextGrid" "test-clean/6930/75918/6930-75918-0003.TextGrid" -d tg
python3 -I - <<'EOF'
# The words tier of each utterance's TextGrid, moved onto the fixture's timeline: each utterance is followed by
# 0.3 s of silence.
import json, re
lengths = [56080, 227600, 80400, 373040]  # samples of 6930-75918-0000 to -0003
words, offset = [], 0
for i, length in enumerate(lengths):
    text = open(f"tg/6930-75918-{i:04d}.TextGrid", encoding="utf-8").read()
    tier = text.split('name = "words"')[1].split("item [2]")[0]
    for xmin, xmax, word in re.findall(r'xmin = ([\d.]+)\s+xmax = ([\d.]+)\s+text = "([^"]*)"', tier):
        if word:
            words.append({"text": word, "startMs": round(offset * 1000 / 16000 + float(xmin) * 1000), "endMs": round(offset * 1000 / 16000 + float(xmax) * 1000)})
    offset += length + 4800
fixture = {"source": "LibriSpeech Alignments (Zenodo record 2619474, CC-BY-4.0), the words tier of the TextGrids of 6930-75918-0000 to -0003, moved onto this file's timeline", "words": words}
open("../../shared/fixtures/speech/librispeech-6930-75918.words.json", "w", encoding="utf-8").write(json.dumps(fixture, indent=2, ensure_ascii=False) + "\n")
ref = open("../../shared/fixtures/speech/librispeech-6930-75918.txt", encoding="utf-8").read().split()
print(len(words), words[0], words[-1], [w["text"] for w in words] == [r.lower() for r in ref])
EOF
cd ../.. && shasum -a 256 shared/fixtures/speech/librispeech-6930-75918.words.json
```

  Expected: `126 {'text': 'concord', 'startMs': 530, 'endMs': 1190} {'text': 'france', 'startMs': 45985, 'endMs': 46625} True` and `e8e964708962eec0a078e74ccec1fe86fab51b2382336738177ce0721026acec  shared/fixtures/speech/librispeech-6930-75918.words.json`.
- [ ] **Step 3: Record the sources.** `shared/fixtures/speech/source.json` gains two entries; it stays one line with its final newline. After the `ami-es2004a.wav` entry, before the closing `}`:

```json
, "fleurs-es.wav": {"dataset": "google/fleurs", "config": "es_419", "split": "test", "utterances": ["es_419-test-1770/10084850086754329587.wav", "es_419-test-1870/5539777671848636280.wav", "es_419-test-1941/7946325407015007317.wav", "es_419-test-1748/10931675615482490825.wav"], "license": "CC-BY-4.0", "attribution": "FLEURS corpus, Google, huggingface.co/datasets/google/fleurs"}, "librispeech-6930-75918.words.json": {"dataset": "LibriSpeech Alignments", "config": "Montreal Forced Aligner TextGrids, words tier", "split": "test-clean", "utterances": ["6930-75918-0000", "6930-75918-0001", "6930-75918-0002", "6930-75918-0003"], "license": "CC-BY-4.0", "attribution": "LibriSpeech Alignments, zenodo.org/records/2619474 (CC BY 4.0), over the LibriSpeech ASR corpus, Panayotov et al., openslr.org/12"}
```

- [ ] **Step 4: Write the hardware tests.** `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/HardwareTests.swift`:

```swift
// The engine stage's accuracy (Mac design 4), as opt-in hardware tests: each loads a model from the models folder
// and reads a reference of the speech fixtures (docs/development/hardware-tests.md). They run only with
// DELIA_HW_TESTS=1 and are skipped otherwise. Timing, memory and energy come from delia-speech-bench, never from
// a test.

import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import Testing
@testable import DeliaSpeech

private let environment = ProcessInfo.processInfo.environment
private let hardware = environment["DELIA_HW_TESTS"] == "1"
/// The speech fixtures. The path is joined, not written whole, because the family stays pending for the Mac until
/// plan 3 replays its diarization fixtures too; the fixtures check reads the whole name from a test only then.
private let fixtures = checkout.appending(path: "shared/fixtures").appending(path: "speech")

/// `DELIA_MODELS_DIR`, else `models/` in the data folder, whose identifier is the one in `shared/config/app.json`.
private func modelsDir() throws -> URL {
    if let dir = environment["DELIA_MODELS_DIR"], !dir.isEmpty {
        return URL(filePath: dir, directoryHint: .isDirectory)
    }
    struct App: Decodable {
        let identifier: String
    }
    let app = try JSONDecoder().decode(App.self, from: Data(contentsOf: checkout.appending(path: "shared/config/app.json")))
    return try DataDir.system(identifier: app.identifier).root.appending(path: "models", directoryHint: .isDirectory)
}

private func text(_ words: [TimedWord]) -> String {
    words.map(\.text).joined(separator: " ")
}

/// Transcribes the reference `name` with `engine`, prints the text and the rate, and returns the WER.
private func wer(_ name: String, with engine: some SpeechEngine) async throws -> Double {
    let samples = try readWav(fixtures.appending(path: name + ".wav"))
    let referenceText = try String(contentsOf: fixtures.appending(path: name + ".txt"), encoding: .utf8)
    let reference = normalizedWords(referenceText)
    try #require(!reference.isEmpty, "\(name).txt holds the reference")
    let words = try #require(await transcribe(samples, with: engine), "every chunk decodes")
    let errors = wordDistance(reference, normalizedWords(text(words)))
    let wer = Double(errors) / Double(reference.count)
    print(text(words))
    print("\(words.count) words, \(errors) errors against \(reference.count) reference words: WER \(String(format: "%.2f", wer * 100)) %")
    return wer
}

/// The Parakeet variants the gate compares: the keys of `engines.mac.parakeetVariants`, sorted.
private let variants = (try? speechConfig().engines.mac.parakeetVariants.keys.sorted()) ?? []

private func loadParakeet(_ version: String) throws -> ParakeetEngine {
    try ParakeetEngine.load(modelsDir: try modelsDir(), config: try speechConfig().withParakeet(version: version), manifest: try modelManifest())
}

/// The word-time fixture, read strictly: a key the format does not define is an error, and so is an empty list.
private struct WordFixture: Decodable {
    struct Word: Decodable {
        let text: String
        let startMs: Int
        let endMs: Int

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            try c.rejectUnknownKeys(["text", "startMs", "endMs"])
            text = try c.decode(String.self, forKey: "text")
            startMs = try c.decode(Int.self, forKey: "startMs")
            endMs = try c.decode(Int.self, forKey: "endMs")
        }
    }
    let source: String
    let words: [Word]

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        try c.rejectUnknownKeys(["source", "words"])
        source = try c.decode(String.self, forKey: "source")
        words = try c.decode([Word].self, forKey: "words")
        guard !words.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: "words", in: c, debugDescription: "no words")
        }
    }
}

/// A coding key for any name, so a decoder can list every key an object holds.
private struct Key: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    init(stringValue: String) { self.stringValue = stringValue }
    init(stringLiteral value: String) { stringValue = value }
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
}

extension KeyedDecodingContainer<Key> {
    fileprivate func rejectUnknownKeys(_ defined: Set<String>) throws {
        if let key = allKeys.first(where: { !defined.contains($0.stringValue) }) {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "unknown key \(key.stringValue)")
        }
    }
}

/// One at a time: two Core ML loads at once would share the machine.
@Suite(.serialized)
struct HardwareTests {
    // spec: speech R7
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and transcribes the 47 s English reference; DELIA_HW_TESTS=1"), arguments: variants)
    func parakeetReadsTheReference(version: String) async throws {
        print("Parakeet \(version):")
        let wer = try await wer("librispeech-6930-75918", with: try loadParakeet(version))
        #expect(wer <= 0.06, "\(version): WER \(wer * 100) % is over 6 %")
    }

    // spec: speech R9
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and transcribes the 40 s Russian reference, for the gate's Russian rule; DELIA_HW_TESTS=1"), arguments: variants)
    func parakeetReadsTheRussianReference(version: String) async throws {
        print("Parakeet \(version):")
        let wer = try await wer("fleurs-ru", with: try loadParakeet(version))
        let russian = ProcessInfo.processInfo.environment["DELIA_RUSSIAN_ENGINE"] ?? "pending"
        #expect(["pending", "parakeet", "gigaam"].contains(russian), "the evidence index supplies the Russian branch")
        if russian == "parakeet" {
            #expect(wer <= 0.12, "\(version): WER \(wer * 100) % is over 12 %")
        }
    }

    // spec: speech R10
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and transcribes the 38 s Spanish reference; DELIA_HW_TESTS=1"), arguments: variants)
    func parakeetReadsTheSpanishReference(version: String) async throws {
        let reference = normalizedWords(try String(contentsOf: fixtures.appending(path: "fleurs-es.txt"), encoding: .utf8))
        #expect(reference.count == 52 && reference.first == "esto" && reference.last == "m", "the Spanish reference as built")
        print("Parakeet \(version):")
        let wer = try await wer("fleurs-es", with: try loadParakeet(version))
        #expect(wer <= 0.10, "\(version): WER \(wer * 100) % is over 10 %")
    }

    // spec: speech R11
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and checks the word times of the English reference; DELIA_HW_TESTS=1"), arguments: variants)
    func parakeetTimesTheWords(version: String) async throws {
        let fixture = try JSONDecoder().decode(WordFixture.self, from: Data(contentsOf: fixtures.appending(path: "librispeech-6930-75918.words.json")))
        let reference = fixture.words.map { (text: normalizedWords($0.text).joined(), start: Double($0.startMs) / 1000) }
        #expect(reference.count == 126 && reference.first?.text == "concord" && reference.last?.text == "france", "the fixture as built")
        let samples = try readWav(fixtures.appending(path: "librispeech-6930-75918.wav"))
        let words = try #require(await transcribe(samples, with: try loadParakeet(version)), "every chunk decodes")
        // Each decoded word is matched to the next reference word with the same text, looking at most three words
        // ahead, so an inserted or missed word moves the match on instead of losing the rest.
        var next = 0
        var matched = 0
        var within = 0
        var worst = 0.0
        for word in words {
            let text = normalizedWords(word.text).joined()
            guard !text.isEmpty, let k = (next..<min(next + 4, reference.count)).first(where: { reference[$0].text == text }) else { continue }
            matched += 1
            let off = abs(word.start - reference[k].start)
            worst = max(worst, off)
            if off <= 0.5 {
                within += 1
            }
            next = k + 1
        }
        for (a, b) in zip(words, words.dropFirst()) {
            #expect(a.start <= a.end && a.end <= b.start + 1e-9, "words are in order: \(a) then \(b)")
        }
        #expect(words.last.map { $0.end <= seconds(samples.count) + 1e-9 } == true, "the last word ends within the audio")
        print("Parakeet \(version): \(matched) of \(reference.count) reference words matched, \(within) within 0.5 s, worst \(String(format: "%.2f", worst)) s")
        #expect(matched * 10 >= reference.count * 9, "at least 90 % of the reference words are found in order")
        #expect(within == matched, "every matched word starts within 0.5 s of the reference")
    }
}
```

- [ ] **Step 5: Run the checks; the rules check names the two new tags.** `python3 tools/delia.py check; echo "exit $?"`. Expected, exactly, with `<n>` the line of each tag, and `exit 1`:

```
apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/HardwareTests.swift:<n>: R10 is not a rule of docs/specs/speech.md
apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/HardwareTests.swift:<n>: R11 is not a rule of docs/specs/speech.md
```

  No line names `pending.json`: the fixtures check sees no whole `fixtures/speech` string in a Mac test, so `speech` stays listed for the Mac, as intended until plan 3.
- [ ] **Step 6: Run the tests without the variable; the hardware tests are skipped.** `swift test --package-path apps/mac/Packages/DeliaKit`. Expected: the speech run prints four `➜ Test … skipped:` lines with their reasons and `✔ Test run with 13 tests in 1 suite passed`; `swift test --package-path apps/mac/Packages/DeliaKit 2>&1 | grep -E "Test run with [1-9][0-9]* tests? .*passed"; echo "exit $?"` prints the three runs' lines and `exit 0`.
- [ ] **Step 7: Write the spec rules and the docs.**
  - `docs/specs/speech.md`:
    - R9 was rewritten in Task 2. After it, add:

```markdown
- **R10** On the Spanish reference (`shared/fixtures/speech/fleurs-es.wav`), Parakeet's word error rate is at most 10 %.
- **R11** On the English reference's word times (`shared/fixtures/speech/librispeech-6930-75918.words.json`), at least 90 % of the reference words are found in the decoded words in order, and every one of them starts within 0.5 s of its reference start. The decoded words are in time order, each ending no later than the next starts, and the last ends within the audio (R5).
```

    - In Fixtures, after the `fleurs-ru.txt` bullet, add:

```markdown
- `fleurs-es.wav`: the FLEURS es_419 test clips of sentences `1770`, `1870`, `1941` and `1748`, one recording each, in that order, each followed by 0.3 s of digital silence, converted from FLEURS's float32 to PCM16. 16 kHz mono PCM16, 38.46 s, 51 words (52 normalized), CC-BY-4.0. `fleurs-es.txt` is the four raw transcriptions joined by one space, as FLEURS writes them.
- `librispeech-6930-75918.words.json`: the 126 words of the English reference with their times on its timeline, `{"source", "words": [{"text", "startMs", "endMs"}]}`, from the LibriSpeech Alignments (Montreal Forced Aligner TextGrids, CC-BY-4.0), each utterance moved by the ones before it and their 0.3 s of silence. The hardware test `parakeetTimesTheWords` reads it (R11).
```

    - The `source.json` bullet becomes: `- `source.json`: for each WAV, and for the word-time fixture, by file name, where it comes from: `{"dataset", "config", "split", "utterances", "license", "attribution"}`; for the AMI clip, `split` holds the part of the meeting it is cut from; for a FLEURS clip, each utterance names the sentence id and the recording. The LibriSpeech, FLEURS and AMI clips are CC-BY-4.0.`
    - The paragraph `R7 allows 7 word errors in 126, …` becomes: `R7 allows 7 word errors in 126, about twice the 2.65 % Parakeet scored on LibriSpeech test-clean in the NPU spike (design 7.8); R10 allows 5 in 52 normalized words; R9 allows 7 in 60. The hardware tests `parakeet_reads_the_reference` and `gigaam_reads_the_russian_reference` (Windows) and `parakeetReadsTheReference`, `parakeetReadsTheSpanishReference`, `parakeetReadsTheRussianReference` and `parakeetTimesTheWords` (Mac, once per Parakeet variant) read the references ([Hardware tests](../development/hardware-tests.md)). R10 and R11 are pinned by the Mac tests; the Windows tests for them are a Windows follow-up (Mac design 11).`
    - In Code, the Mac `DeliaKit` line gains at its end: `; the hardware tests of R7, R9, R10 and R11, once per Parakeet variant, in `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/HardwareTests.swift` ([Hardware tests](../development/hardware-tests.md))`.
  - `docs/development/hardware-tests.md`:
    - The scope line's code list gains `, `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/HardwareTests.swift`` at its end.
    - After the first paragraph (`These tests are marked …`), add:

```markdown
On the Mac the accuracy tests are Swift Testing tests enabled only with `DELIA_HW_TESTS=1`; `swift test` skips them otherwise, so `apps/mac/scripts/check-all.sh` never runs them. Before selection use `DELIA_RUSSIAN_ENGINE=pending` to collect both FLEURS scores. For final acceptance set it from the evidence index to `parakeet` or `gigaam`; R9 is checked only on that engine. They run from the repository root with `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter <name>`, once per Parakeet variant of `engines.mac.parakeetVariants`, and need the models in `DELIA_MODELS_DIR`, else in `~/Library/Application Support/cloud.lazarev.delia/models`, which `python3 tools/delia.py models <set>` fills ([The delia.py tool](tools.md)); without them they fail with `modelMissing` naming the set. The sets: `parakeet-tdt-0.6b-v3-coreml` and `parakeet-ultra-coreml`; and, only where the gate's Russian rule keeps GigaAM, `gigaam-v3-e2e-rnnt` and `parakeet-tdt-0.6b-v3-int8` for the bench's sherpa Parakeet adapter. Timing, memory, placement and energy never come from a test: `delia-speech-bench` measures them (below). The accuracy tests together with the bench's measurements are the engine stage of the Mac design's speech gate.
```

    - At the end of the table, add the Mac rows:

```markdown
| `parakeetReadsTheReference` in `DeliaSpeechTests` | For each Parakeet variant, loads it from the models folder and transcribes the English reference `shared/fixtures/speech/librispeech-6930-75918.wav` (47 s) through Delia's own 14.96 s chunks; it plays and records nothing. It passes when every chunk decodes and the word error rate on the normalized words is at most 6 % ([Speech to text](../specs/speech.md) R7). It prints the variant, the text, the word errors and the WER. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter parakeetReadsTheReference` |
| `parakeetReadsTheSpanishReference` in `DeliaSpeechTests` | The same on the Spanish reference `shared/fixtures/speech/fleurs-es.wav` (38 s); at most 10 % ([Speech to text](../specs/speech.md) R10): at most 5 errors on 52 normalized words. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter parakeetReadsTheSpanishReference` |
| `parakeetReadsTheRussianReference` in `DeliaSpeechTests` | The same on the Russian reference `shared/fixtures/speech/fleurs-ru.wav` (40 s); at most 12 % ([Speech to text](../specs/speech.md) R9): at most 7 errors on 60 words. It reports the FLEURS guard before selection. It enforces R9 only with `DELIA_RUSSIAN_ENGINE=parakeet`; on the GigaAM branch, `gigaamReadsTheRussianReference` enforces R9. The relative Russian comparison uses the real meetings (Mac design 4). | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter parakeetReadsTheRussianReference` |
| `parakeetTimesTheWords` in `DeliaSpeechTests` | For each Parakeet variant, transcribes the English reference and compares each decoded word's start with `shared/fixtures/speech/librispeech-6930-75918.words.json`. It passes when at least 90 % of the reference words are found in order, every one of them starts within 0.5 s of the reference, the words are in time order and the last ends within the audio ([Speech to text](../specs/speech.md) R11). It prints how many matched, how many were within 0.5 s and the worst offset. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter parakeetTimesTheWords` |
```

  - `python3 tools/delia.py docs --write && python3 tools/delia.py check`. Expected: exit 0.
- [ ] **Step 8: Commit the measuring implementation before running it.** Commit the fixtures, tests, spec and command docs with the message `Add the Spanish and word-time references and the Mac accuracy tests for both Parakeet variants`. Push. Require a clean tree. Create `_prive/gate/evidence.json` with an empty measurement list and a pending decision. Use `tested_sha="$(git rev-parse HEAD)"` and `gate="$PWD/_prive/gate/$tested_sha"`; make that folder. With the sets in place, run `set -o pipefail; DELIA_HW_TESTS=1 DELIA_RUSSIAN_ENGINE=pending swift test --package-path apps/mac/Packages/DeliaKit --filter HardwareTests 2>&1 | tee "$gate/accuracy.txt"`. Preserve the test exit status. Index the artifact under this tested SHA. R7, R10 and R11 failures make that variant ineligible; a Russian result over 12 % triggers GigaAM if that variant is selected, not a rejection of the GigaAM branch. On the owner's Mac on 2026-11-04 (the models in a scratch folder): v3 `127 words, 1 errors against 126 reference words: WER 0.79 %`, Spanish `51 words, 1 errors against 52 reference words: WER 1.92 %`, Russian `60 words, 2 errors against 60 reference words: WER 3.33 %`, `126 of 126 reference words matched, 126 within 0.5 s, worst 0.29 s`; Ultra English `126 words, 0 errors … WER 0.00 %`, Spanish `WER 1.92 %`, Russian `60 words, 0 errors … WER 0.00 %`, all 126 words within 0.5 s.
- [ ] **Step 9: Record the results in a later documentation commit.** Add the measured hard-reference rates and word times with their tested SHA and artifact path to `docs/platforms/mac.md`. The Russian decision is still pending. Regenerate `docs/README.md`, run the shared check, and commit with the message `Record the Mac speech reference measurements`. Push. The next task reads the index, not the new documentation commit's SHA as if it were measured.

### Task 8 [Mac] + [Owner]: `delia-speech-bench`, the measurements of both variants, and the Russian rule

**Rules for this task:** the bench is a SwiftPM executable product the app never links; it validates its raw arguments before any URL is made and takes only absolute paths; it transcribes through the reader-based entry point, never holding the audio whole; its work runs in one detached `.utility` task that nothing awaits, with a synchronous `main` and `dispatchMain()`, and it records the priority seen while decoding (`qos_class_self()` and `Task.currentPriority`) and fails unless both are utility; an hour run refuses a WAV under 3,600 s; a first decode that gives no result and a swap reading that fails both fail the run, which then writes no JSON; it writes JSON with wall time, CPU time from `getrusage`, peak memory from `phys_footprint` (saying so), the swap in use before and after from `sysctl vm.swapusage`, load time, first-decode readiness, WER when a reference is given, the real-time factor, and, in placement mode, per model the assigned operations, their share per device in percent and the unassigned operations apart; it is built once in Release and run as the binary; cold means the bench's own Core ML cache, `~/Library/Caches/delia-speech-bench/com.apple.e5rt.e5bundlecache`, removed first, and nothing else is touched; every run writes a named artifact under `_prive/gate/`, with the full tested SHA in the folder name; every measuring command and the hour recipes live in `docs/development/hardware-tests.md`; read `_prive/gate/evidence.json` first; add the meeting-set mode and isolated GigaAM reference runner of ruling 18; after Task 10 measures Core ML energy, select the variant by the English/Spanish/Russian meeting mean, then apply the relative meeting Russian rule and FLEURS guard to that variant; only then may Task 9 run.

**Files:**
- Create: `tools/gigaam-meetings.py`, `tools/tests/test_gigaam_meetings.py`, `shared/config/gigaam-reference-requirements.txt`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench/main.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechBenchTests/BenchTests.swift`
- Modify: `apps/mac/Packages/DeliaKit/Package.swift`, `docs/development/hardware-tests.md`, `docs/architecture/overview.md`, `docs/platforms/mac.md`, `docs/architecture/dependencies.md`, `docs/README.md` (generated).

**Interfaces:**
- **Consumes:** Tasks 4 to 7 and `_prive/gate/evidence.json`; Core ML's `MLComputePlan`; the hour-long WAVs below and `_prive/meetings/manifest.json`.
- **Produces:** `delia-speech-bench <engine> <mode> <wav> <models folder> <checkout> <output.json> [--reference <txt>] [--hour] [--variant <v3|ultra>]`, engine `parakeet-coreml` (Task 9 adds `parakeet-sherpa` and `gigaam`), modes `transcribe`, `load` and `placement`; JSON keys `engine`, `parakeetVariant`, `mode`, `wav`, `date`, `priority` (`qos`, `task`), `wallSeconds`, `cpuSeconds`, `peakFootprintBytes`, `footprintBytes`, `footprintSource`, `swapUsedBefore`, `swapUsedAfter`, `loadSeconds`, `readySeconds`, and per mode `audioSeconds`, `decodeSeconds`, `decodeCpuSeconds`, `realTimeFactor`, `words`, `referenceWords`, `wordErrors`, `wer`, `secondLoadSeconds`, `secondReadySeconds`, `placement` (per model: `assignedOperations`, `operations`, `percentOfAssigned`, `unassignedOperations`). The bench's failing helpers are unit-tested in `DeliaSpeechBenchTests`.

- [ ] **Step 1: Write the failing bench tests and add the executable.** `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechBenchTests/BenchTests.swift`:

```swift
// The bench's measurement helpers that can fail: a swap reading that fails, and the engine list.

import DeliaSpeech
import Foundation
import Testing
@testable import DeliaSpeechBench

@Test func aFailedSwapReadingFailsTheRun() throws {
    #expect(try swapUsed() > 0 || (try swapUsed()) == 0, "the real sysctl answers")
    #expect(throws: BenchError.self, "a failed sysctl is an error, never 0") {
        try swapUsed { _, _ in -1 }
    }
    #expect(throws: BenchError.self, "a short answer is an error too") {
        try swapUsed { _, size in
            size.pointee = 0
            return 0
        }
    }
}

@Test func anUnknownEngineIsRefused() throws {
    let config = try SpeechConfig(json: Data(#"{"threads": 4, "minDecodeSeconds": 0.25, "lastWordSeconds": 0.25, "cut": {"quietWindowSeconds": 0.1, "searchSeconds": 8}, "engines": {"mac": {"parakeet": {"version": "v3", "maxChunkSeconds": 14.96, "minDecodeSeconds": 0.3}, "parakeetVariants": {"v3": {"set": "p"}}, "gigaam": {"set": "g", "maxChunkSeconds": 20}}}}"#.utf8))
    let manifest = try ModelManifest(json: Data("[]".utf8))
    #expect(throws: BenchError.self) { try load("whisper", modelsDir: URL(filePath: "/tmp"), config: config, manifest: manifest) }
}
```

  In `apps/mac/Packages/DeliaKit/Package.swift`, after the `DeliaSpeech` library product add `.executable(name: "delia-speech-bench", targets: ["DeliaSpeechBench"]),` with the comment `// The engine stage's measurements; never linked by the app.`, before `DeliaStoreTests` add `.executableTarget(name: "DeliaSpeechBench", dependencies: ["DeliaSpeech", "DeliaAudio", "DeliaCore"]),`, and after `DeliaSpeechTests` add `.testTarget(name: "DeliaSpeechBenchTests", dependencies: ["DeliaSpeechBench"]),`. The file then equals the one of Task 6, Step 1, with those three lines. `swift test --package-path apps/mac/Packages/DeliaKit --filter DeliaSpeechBenchTests` fails to build: `error: cannot find 'swapUsed' in scope`. Then `apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench/main.swift`:

```swift
// delia-speech-bench: the engine stage's measurements (Mac design 4, 7), one run per process, written as JSON.
// It never ships: the app does not link it, and the sherpa Parakeet benchmark adapter lives only here. Built in
// Release and run as the binary, so no test host, no rebuild and no Debug code is measured
// (docs/development/hardware-tests.md).
//
// delia-speech-bench <engine> <mode> <wav> <models folder> <checkout> <output.json> [--reference <txt>] [--hour] [--variant <v3|ultra>]
//   engine: parakeet-coreml
//   mode:   transcribe   load the engine, warm it up, transcribe the WAV through a reader, one chunk in memory
//           load         load the engine twice and warm it up after each load, nothing else
//           placement    for parakeet-coreml: the preferred compute device of each operation of each model
// Every path is absolute. An hour run (`--hour`) refuses a WAV shorter than 3,600 s. A run that fails writes no
// JSON and exits 1. The work runs in one detached task at the `.utility` priority of the run after Stop
// (Mac design 4); nothing awaits it, so nothing can raise its priority, and the JSON records the priority seen
// while decoding, which must be utility.

import CoreML
import Darwin
import DeliaAudio
import DeliaCore
import DeliaSpeech
import Foundation

struct BenchError: Error, CustomStringConvertible {
    let description: String
}

/// The process's memory footprint in bytes, as Activity Monitor counts it: `phys_footprint` now and its lifetime
/// peak, from `proc_pid_rusage`.
func footprint() throws -> (now: UInt64, peak: UInt64) {
    var info = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    guard ok == 0 else { throw BenchError(description: "proc_pid_rusage failed; no memory numbers") }
    return (info.ri_phys_footprint, info.ri_lifetime_max_phys_footprint)
}

/// The process's CPU time so far, user plus system, in seconds, from `getrusage`.
func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
    return seconds(usage.ru_utime) + seconds(usage.ru_stime)
}

/// Swap in use in bytes, from `sysctl vm.swapusage`; a failed read fails the run.
func swapUsed(read: (UnsafeMutableRawPointer, UnsafeMutablePointer<Int>) -> Int32 = { sysctlbyname("vm.swapusage", $0, $1, nil, 0) }) throws -> UInt64 {
    var usage = xsw_usage()
    var size = MemoryLayout<xsw_usage>.size
    guard withUnsafeMutablePointer(to: &usage, { read($0, &size) }) == 0, size == MemoryLayout<xsw_usage>.size else {
        throw BenchError(description: "sysctl vm.swapusage failed; no swap numbers")
    }
    return usage.xsu_used
}

/// The priority the current task runs at: the QoS class of the thread and Swift's task priority. The measurement
/// is valid only at utility.
func priority() -> (qos: String, task: String) {
    let qos: String = switch qos_class_self() {
    case QOS_CLASS_USER_INTERACTIVE: "userInteractive"
    case QOS_CLASS_USER_INITIATED: "userInitiated"
    case QOS_CLASS_DEFAULT: "default"
    case QOS_CLASS_UTILITY: "utility"
    case QOS_CLASS_BACKGROUND: "background"
    default: "unspecified"
    }
    let task: String = switch Task.currentPriority {
    case .userInitiated: "userInitiated"
    case .utility: "utility"
    case .background: "background"
    default: "other(\(Task.currentPriority.rawValue))"
    }
    return (qos, task)
}

func now() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1e9
}

func load(_ engine: String, modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) throws -> any SpeechEngine {
    switch engine {
    case "parakeet-coreml": try ParakeetEngine.load(modelsDir: modelsDir, config: config, manifest: manifest)
    default: throw BenchError(description: "the engine is parakeet-coreml, not \(engine)")
    }
}

/// Loads the engine and warms it up: the load time, and the time until the first decode answers, which is when a
/// live transcript could start (first-decode readiness). A first decode that gives no result fails the run.
func loadAndWarm(_ engine: String, modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) async throws
    -> (engine: any SpeechEngine, loadSeconds: Double, readySeconds: Double)
{
    let started = now()
    let loaded = try load(engine, modelsDir: modelsDir, config: config, manifest: manifest)
    let loadSeconds = now() - started
    try await warmUp(loaded)
    return (loaded, loadSeconds, now() - started)
}

/// Per Parakeet Core ML model, from `MLComputePlan` with the compute units FluidAudio's `loadLocal` gives it (the
/// preprocessor CPU only, the rest CPU and Neural Engine): the operations with a preferred device, the share of
/// those on each device in percent, and the unassigned operations (constants and the like) counted apart.
func placement(modelsDir: URL, config: SpeechConfig) async throws -> [String: Any] {
    var out: [String: Any] = [:]
    for file in ParakeetEngine.files where file.hasSuffix(".mlmodelc") {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = file == "Preprocessor.mlmodelc" ? .cpuOnly : .cpuAndNeuralEngine
        guard let set = config.parakeetVariant?.set else { throw BenchError(description: "no Parakeet variant") }
        let url = modelsDir.appending(path: set).appending(path: file)
        let plan = try await MLComputePlan.load(contentsOf: url, configuration: configuration)
        guard case .program(let program) = plan.modelStructure else {
            throw BenchError(description: "\(file) is not an ML program; MLComputePlan gives no placement for it: use the Instruments Core ML template (docs/development/hardware-tests.md)")
        }
        var counts = ["neuralEngine": 0, "gpu": 0, "cpu": 0]
        var unassigned = 0
        for (_, function) in program.functions {
            for operation in function.block.operations {
                switch plan.deviceUsage(for: operation)?.preferred {
                case .cpu: counts["cpu"]! += 1
                case .gpu: counts["gpu"]! += 1
                case .neuralEngine: counts["neuralEngine"]! += 1
                default: unassigned += 1
                }
            }
        }
        let assigned = counts.values.reduce(0, +)
        var percent: [String: Double] = [:]
        for (device, n) in counts {
            percent[device] = assigned == 0 ? 0 : (Double(n) * 1000 / Double(assigned)).rounded() / 10
        }
        out[file] = ["assignedOperations": assigned, "unassignedOperations": unassigned, "operations": counts, "percentOfAssigned": percent] as [String: Any]
    }
    return out
}

func run() async throws {
    // The raw arguments first: a path that is not absolute is refused before any URL is made.
    var arguments = Array(CommandLine.arguments.dropFirst())
    var energyReady: String?
    if let i = arguments.firstIndex(of: "--energy-ready") {
        guard i + 1 < arguments.count else { throw BenchError(description: "--energy-ready needs an absolute path") }
        energyReady = arguments[i + 1]
        arguments.removeSubrange(i...i + 1)
    }
    var referencePath: String?
    var variant: String?
    var hour = false
    if let i = arguments.firstIndex(of: "--variant") {
        guard i + 1 < arguments.count else { throw BenchError(description: "--variant needs v3 or ultra") }
        variant = arguments[i + 1]
        arguments.removeSubrange(i...i + 1)
    }
    if let i = arguments.firstIndex(of: "--reference") {
        guard i + 1 < arguments.count else { throw BenchError(description: "--reference needs a path") }
        referencePath = arguments[i + 1]
        arguments.removeSubrange(i...i + 1)
    }
    if let i = arguments.firstIndex(of: "--hour") {
        hour = true
        arguments.remove(at: i)
    }
    guard arguments.count == 6 else {
        throw BenchError(description: "delia-speech-bench <engine> <mode> <wav> <models folder> <checkout> <output.json> [--reference <txt>] [--hour] [--variant <v3|ultra>]")
    }
    let (engine, mode) = (arguments[0], arguments[1])
    for path in arguments[2...5] + (referencePath.map { [$0] } ?? []) + (energyReady.map { [$0] } ?? []) where !path.hasPrefix("/") {
        throw BenchError(description: "every path is absolute: \(path)")
    }
    let (wav, modelsDir, checkout, output) = (URL(filePath: arguments[2]), URL(filePath: arguments[3]), URL(filePath: arguments[4]), URL(filePath: arguments[5]))
    var config = try SpeechConfig(json: Data(contentsOf: checkout.appending(path: "shared/config/speech.json")))
    if let variant {
        config = config.withParakeet(version: variant)
    }
    guard let parakeet = config.parakeetVariant else { throw BenchError(description: "the Parakeet variant must be v3 or ultra") }
    let manifest = try ModelManifest(json: Data(contentsOf: checkout.appending(path: "shared/config/models-mac.json")))

    var result: [String: Any] = [
        "engine": engine, "mode": mode, "parakeetVariant": parakeet.version, "wav": wav.path(percentEncoded: false), "footprintSource": "phys_footprint",
        "swapUsedBefore": try swapUsed(), "date": ISO8601DateFormatter().string(from: Date()),
    ]
    let wallStart = now()
    switch mode {
    case "transcribe":
        let total = try wavSampleCount(wav)
        if hour && seconds(total) < 3600 {
            throw BenchError(description: "the hour run needs at least 3600 s of audio; the WAV holds \(seconds(total)) s")
        }
        let loaded = try await loadAndWarm(engine, modelsDir: modelsDir, config: config, manifest: manifest)
        let decodeStart = now()
        let cpuStart = cpuSeconds()
        var seen: (qos: String, task: String)?
        guard let words = try await transcribe(total: total, with: loaded.engine, read: { offset, count in
            // The priority seen while the audio is read for decoding, on the task that decodes.
            seen = priority()
            return try readWav(wav, offset: offset, count: count)
        })
        else { throw BenchError(description: "a chunk gave no result") }
        let decodeSeconds = now() - decodeStart
        guard let seen, seen.qos == "utility", seen.task == "utility" else {
            throw BenchError(description: "the decode ran at \(String(describing: seen)), not at utility; the measurement is invalid")
        }
        result["priority"] = ["qos": seen.qos, "task": seen.task]
        result["audioSeconds"] = seconds(total)
        result["loadSeconds"] = loaded.loadSeconds
        result["readySeconds"] = loaded.readySeconds
        result["decodeSeconds"] = decodeSeconds
        result["decodeCpuSeconds"] = cpuSeconds() - cpuStart
        result["realTimeFactor"] = seconds(total) / decodeSeconds
        result["words"] = words.count
        if let referencePath {
            let expected = normalizedWords(try String(contentsOf: URL(filePath: referencePath), encoding: .utf8))
            guard !expected.isEmpty else { throw BenchError(description: "the reference holds no words") }
            let errors = wordDistance(expected, normalizedWords(words.map(\.text).joined(separator: " ")))
            result["referenceWords"] = expected.count
            result["wordErrors"] = errors
            result["wer"] = Double(errors) / Double(expected.count)
        }
    case "load":
        let first = try await loadAndWarm(engine, modelsDir: modelsDir, config: config, manifest: manifest)
        let second = try await loadAndWarm(engine, modelsDir: modelsDir, config: config, manifest: manifest)
        let seen = priority()
        guard seen.qos == "utility", seen.task == "utility" else {
            throw BenchError(description: "the loads ran at \(seen), not at utility; the measurement is invalid")
        }
        result["priority"] = ["qos": seen.qos, "task": seen.task]
        result["loadSeconds"] = first.loadSeconds
        result["readySeconds"] = first.readySeconds
        result["secondLoadSeconds"] = second.loadSeconds
        result["secondReadySeconds"] = second.readySeconds
    case "placement":
        guard engine == "parakeet-coreml" else { throw BenchError(description: "placement is for parakeet-coreml") }
        result["placement"] = try await placement(modelsDir: modelsDir, config: config)
    default:
        throw BenchError(description: "the mode is transcribe, load or placement, not \(mode)")
    }
    let memory = try footprint()
    result["wallSeconds"] = now() - wallStart
    result["cpuSeconds"] = cpuSeconds()
    result["peakFootprintBytes"] = memory.peak
    result["footprintBytes"] = memory.now
    result["swapUsedAfter"] = try swapUsed()
    let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
    // Flush the result before reporting completion. The sampler still needs this PID for its last interval.
    FileHandle.standardOutput.write(data + Data("\n".utf8))
    if let energyReady {
        try Data("ready\n".utf8).write(to: URL(filePath: energyReady), options: .atomic)
        guard readLine() == "sampled" else {
            throw BenchError(description: "no terminal-sample acknowledgement; no measurement")
        }
    }
    try (data + Data("\n".utf8)).write(to: output, options: .atomic)
}

// A synchronous entry: the work runs in one detached utility task that nothing awaits, so no task can escalate its
// priority, and the process exits from inside it. `dispatchMain()` parks the main thread.
Task.detached(priority: .utility) {
    do {
        try await run()
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("delia-speech-bench: \(error)\n".utf8))
        exit(1)
    }
}
dispatchMain()
```

- [ ] **Step 1a: Add the meeting-set mode (controller ruling 18).** Extend the bench above before its implementation commit. The input is `_prive/meetings/manifest.json`, built by the agent on this Mac. Its object has `items`; each item has `id`, `language`, `title`, `sourceUrl`, `license`, `attribution`, `startSeconds`, `endSeconds`, `speakers`, `referenceKind`, `words` and `seconds`. Beside it are `<id>.wav` (16 kHz mono PCM16), `<id>.txt` (plain reference text) and `fetch.sh`. The WAV is already the stated excerpt; do not trim it again. Russian, English and Spanish each have about 3,000 or more reference words. German and French, when present, are reported too. No owner action is added.
  - Add `delia-speech-bench <engine> transcribe <models folder> <checkout> <output.json> --manifest <path> [--variant <v3|ultra>]`. With `--manifest`, omit the positional WAV. Reject its use with `--reference`, `--hour`, `--energy-ready`, `load` or `placement`. Check absolute paths before making URLs, as in the single-file mode. Refuse an existing output. Write the final JSON atomically only after every item succeeds.
  - Read every item in manifest order. Reject an empty list, duplicate or unsafe ids, missing metadata, a missing WAV or text, a WAV of another format, an empty normalized reference, or a duration that differs from the WAV beyond one sample. Record the manifest's `words` as metadata and use the count from `normalizedWords` as the WER denominator. Store the manifest, WAV and reference sha256 values with the artifact. Retain the source, license, attribution, speaker count and `referenceKind` so the limits of the references are visible. Use one stable language key per language in the output (`en`, `es`, `ru`, optionally `de` and `fr`); reject an unknown language spelling rather than silently dropping it.
  - Load and warm the selected engine once. For every item call the reader-based `transcribe(total:with:read:)` from Delia, with the engine's own chunk plan. Keep one chunk in memory. Check utility priority on every read. Score the joined decoded words against the reference with DeliaCore's `normalizedWords` and `wordDistance`. Each item records its id, language, reference word count, word distance and WER. Each language records the sum of the word distances divided by the sum of the reference word counts, not the mean of the item percentages. The variant mean is the arithmetic mean of the three language WERs for English, Spanish and Russian. German and French never change that mean. JSON WERs are fractions; displayed percentages and the 0.5- and 2-point comparisons multiply them by 100.
  - Add two bench-only modes for the GigaAM reference. `--export-chunks <jobs.json>` with `--manifest` uses `config.chunkPlan(.gigaam)` and `planChunks(total:plan:read:)` on the Russian items only, without loading any engine. Write each non-silent chunk as PCM16 in a folder beside the jobs file, and include its item id, sequence, offset, real sample count and `config.minDecodeSamples(.gigaam)` in the jobs. Include silent items with an empty chunk list. Hash the manifest, each WAV, each text and the speech config in the jobs file. `--hypotheses <json>` with `--manifest` reads one result per Russian item from the reference runner and scores it with the same Swift `normalizedWords` and `wordDistance`. It loads no engine. Reject duplicate, missing or extra ids, failed chunks and a hash mismatch against the export. Both switches are exclusive with each other, with `--variant` and with non-meeting options. Their engine argument is `gigaam-reference`; it is a bench-only name, never a `SpeechEngine` or a product dependency.
  - Before Step 4a, create `shared/config/gigaam-reference-requirements.txt` with `sherpa-onnx==2.0.1`, all its dependencies pinned exactly and the selected wheel sha256 values. Verify the wheel supports the installed Python and Apple Silicon. List the versions, purpose and checked date in `docs/architecture/dependencies.md`. This is a reference-only environment, not a SwiftPM dependency.
  - Add `tools/gigaam-meetings.py`, a bench-only runner. It takes `--jobs`, `--models`, `--set` and `--output`. Read the exported chunks in order, verify their hashes, pad only to their recorded minimum, and decode each through the PyPI wheel `sherpa-onnx==2.0.1`, `OfflineRecognizer.from_transducer`, `model_type="nemo_transducer"`, `provider="cpu"`, `decoding_method="greedy_search"`, with threads from the shared speech config capped by the logical processors. Use a new stream per chunk. Join the chunks' text per item, including an empty result for a silent item, and write the complete hypotheses atomically. A decode or validation error exits nonzero with no final artifact. Carry the jobs' hashes, model set, wheel version and tested SHA into the result. This runner never scores text itself; the Swift scorer owns normalization and word distance.
  - Fetch the reference `gigaam-v3-e2e-rnnt` from the unchanged Windows `shared/config/models.json` through Task 3's `models --manifest` option. No XCFramework, binary target or product GigaAM engine is built for this reference run. Also measure GigaAM v3 `rnnt`, without punctuation, for information only. Before its run, pin that set's URLs, revision, sizes and sha256 values in `_prive/gate/gigaam-rnnt-models.json`, in the model manifest's row shape, and fetch it with the same models command. Record that manifest's hash and the upstream source in the evidence index. It does not enter the app's manifest and never decides the Russian branch.
  - For the energy handshake, test that ready is written after the result is flushed, the process stays alive without acknowledgement, `sampled` allows an atomic output and clean exit, and EOF or a wrong acknowledgement fails with no artifact. The script test covers a failed child, a dead sampler, a truncated terminal sample and acknowledgement only after a complete sample.
  - Failing tests cover a fake engine receiving Delia's exact chunk sequence; every item being scored; two unequal-length items yielding a word-weighted language WER; an equal-weight three-language mean; optional German and French; Unicode normalization; bad ids, metadata, WAVs and empty references; failed decode with no output; the exported GigaAM chunk plan and padding; and missing, extra or mismatched hypothesis ids and hashes. The Python runner has fake-recognizer tests for chunk order, silence and failure. These run without a wheel or models in the ordinary checks. Preserve these extensions when Task 9 adds the sherpa engines to the bench; its single-file listing below is not a replacement for this mode.

- [ ] **Step 2: Run the bench tests and build it in Release.** `swift test --package-path apps/mac/Packages/DeliaKit --filter DeliaSpeechBenchTests`. Expected: all bench tests pass, including the meeting-mode cases of Step 1a. Then `swift build --package-path apps/mac/Packages/DeliaKit -c release --product delia-speech-bench`. Expected: `Build complete!` with no warning from Delia's sources. `bench="$(swift build --package-path apps/mac/Packages/DeliaKit -c release --show-bin-path)/delia-speech-bench"; ls -l "$bench"` shows the binary. Every command below uses `$bench`, `root="$PWD"` (the repository root), `models="$HOME/Library/Application Support/cloud.lazarev.delia/models"` and `gate="$root/_prive/gate/$(git rev-parse HEAD)"`, with `mkdir -p "$gate"` done once: the artifacts of one tested SHA live together, and a later SHA gets its own folder.
- [ ] **Step 3: Build the hour of English,** from LibriSpeech test-clean (CC-BY-4.0): its utterances in order, each followed by 0.3 s of silence, until an hour is reached:

```
mkdir -p _prive/hour _prive/librispeech && cd _prive/librispeech
curl -fsSL -o test-clean.tar.gz "https://www.openslr.org/resources/12/test-clean.tar.gz"
shasum -a 256 test-clean.tar.gz
tar xzf test-clean.tar.gz
cd ../hour && python3 -I - <<'EOF'
import pathlib, subprocess, wave
root = pathlib.Path("../librispeech/LibriSpeech/test-clean")
out = wave.open("english-hour.wav", "wb")
out.setnchannels(1); out.setsampwidth(2); out.setframerate(16000)
total, n = 0, 0
for flac in sorted(root.rglob("*.flac")):
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(flac), "one.wav"], check=True)
    w = wave.open("one.wav", "rb")
    out.writeframes(w.readframes(w.getnframes()) + b"\0" * 9600)
    total += w.getnframes() + 4800
    n += 1
    if total >= 3600 * 16000:
        break
out.close()
print(n, "utterances,", total, "samples,", total / 16000, "s")
EOF
rm one.wav && cd ../..
```

  Expected: `39fde525e59672dc6d1551919b1478f724438a95aa55f874b576be21967e6c23  test-clean.tar.gz` (346,663,984 bytes) and `452 utterances, 57657123 samples, 3603.5701875 s`; `_prive/hour/english-hour.wav` is 115,314,290 bytes. About 15 s.
- [ ] **Step 4: Build the hour of Russian,** from the FLEURS `ru_ru` test split (CC-BY-4.0), the same way; its WAVs are float32 at 16 kHz:

```
mkdir -p _prive/fleurs-ru && cd _prive/fleurs-ru
curl -fsSL "https://huggingface.co/datasets/google/fleurs/resolve/70bb2e84b976b7e960aa89f1c648e09c59f894dd/data/ru_ru/audio/test.tar.gz" -o test.tar.gz
shasum -a 256 test.tar.gz
tar xzf test.tar.gz
cd ../hour && python3 -I - <<'EOF'
import pathlib, subprocess, wave
root = pathlib.Path("../fleurs-ru/test")
out = wave.open("russian-hour.wav", "wb")
out.setnchannels(1); out.setsampwidth(2); out.setframerate(16000)
total, n = 0, 0
for clip in sorted(root.glob("*.wav")):
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(clip), "one.wav"], check=True)
    w = wave.open("one.wav", "rb")
    out.writeframes(w.readframes(w.getnframes()) + b"\0" * 9600)
    total += w.getnframes() + 4800
    n += 1
    if total >= 3600 * 16000:
        break
out.close()
print(n, "clips,", total, "samples,", total / 16000, "s")
EOF
rm one.wav && cd ../..
```

  Expected: `8a0d6a0d23c3421f50c575bcf65d875cd19dadae2f7cabb415024f81b65178b1  test.tar.gz` (433,142,634 bytes), and a line with a few hundred clips and a little over 3600 s; `_prive/hour/russian-hour.wav` is about 115 MB.
- [ ] **Step 4a: Commit before any engine measurement.** Write the command docs of Step 9 now, including the meeting modes, the venv recipe, the dependency lock and fetch instructions. No measured result goes into this commit. Regenerate the docs index and run the checks. Commit with the message `Add the Mac speech bench and meeting reference tools`, then push. Require `git status --porcelain` to be empty, rebuild in Release and check again. Set `tested_sha="$(git rev-parse HEAD)"` and `gate="$root/_prive/gate/$tested_sha"` now; the earlier build was only a compile check. Read the evidence index from Task 7 and preserve its accuracy SHA. All following measurements name this implementation SHA.
- [ ] **Step 5: The load runs,** for each variant. One process each, on battery, nothing else running:

```
for variant in v3 ultra; do
  rm -rf ~/Library/Caches/delia-speech-bench/com.apple.e5rt.e5bundlecache
  "$bench" parakeet-coreml load "$root/shared/fixtures/speech/librispeech-6930-75918.wav" "$models" "$root" "$gate/parakeet-$variant-load-cold.json" --variant "$variant"
  ls ~/Library/Caches/delia-speech-bench/
  "$bench" parakeet-coreml load "$root/shared/fixtures/speech/librispeech-6930-75918.wav" "$models" "$root" "$gate/parakeet-$variant-load-cached.json" --variant "$variant"
done
```

  Expected: each prints its JSON with `"priority" : { "qos" : "utility", "task" : "utility" }`; `ls` shows `com.apple.e5rt.e5bundlecache`, the cache the cold run made. On the owner's Mac on 2026-11-04 the cold runs gave `loadSeconds` 17.10 and `readySeconds` 17.16 for v3 and 10.94 and 11.00 for Ultra (Core ML compiling the model), the cached runs 0.12 and 0.16 (v3) and 0.10 and 0.15 (Ultra), the same-process second loads 0.11 and 0.10.
- [ ] **Step 6: The reference, placement and hour runs,** for each variant. The references through the bench give the same WER as Task 7 and the speed; the hour runs give speed, CPU time, peak memory and swap:

```
for variant in v3 ultra; do
  for name in librispeech-6930-75918 fleurs-es fleurs-ru; do
    "$bench" parakeet-coreml transcribe "$root/shared/fixtures/speech/$name.wav" "$models" "$root" "$gate/parakeet-$variant-$name.json" --variant "$variant" --reference "$root/shared/fixtures/speech/$name.txt"
  done
  "$bench" parakeet-coreml placement "$root/shared/fixtures/speech/fleurs-ru.wav" "$models" "$root" "$gate/parakeet-$variant-placement.json" --variant "$variant"
  for run in 1 2 3; do "$bench" parakeet-coreml transcribe "$root/_prive/hour/english-hour.wav" "$models" "$root" "$gate/parakeet-$variant-en-hour-run$run.json" --variant "$variant" --hour; done
  for run in 1 2 3; do "$bench" parakeet-coreml transcribe "$root/_prive/hour/russian-hour.wav" "$models" "$root" "$gate/parakeet-$variant-ru-hour-run$run.json" --variant "$variant" --hour; done
done
"$bench" parakeet-coreml transcribe "$root/shared/fixtures/speech/fleurs-ru.wav" "$models" "$root" "$gate/refused.json" --hour; echo "exit $?"
"$bench" parakeet-coreml transcribe relative.wav "$models" "$root" "$gate/refused.json"; echo "exit $?"
ls "$gate/refused.json"
```

  Expected: JSON for each; the two refused commands print `delia-speech-bench: the hour run needs at least 3600 s of audio; the WAV holds 39.84 s` and `delia-speech-bench: every path is absolute: relative.wav`, `exit 1` each, and `ls` finds no `refused.json`. On the owner's Mac on 2026-11-04: v3 `wer` 0.0079 (English), 0.0192 (Spanish), 0.0333 (Russian) at 116 to 142 × real time on the references; Ultra 0 (English), 0.0192 (Spanish), 0 (Russian) at 132 to 161 ×; the hour of English in 25.9 s (139 ×, 31.9 s CPU, 222 MB peak) for v3 and 26.7 s (135 ×, 32.6 s CPU, 217 MB peak) for Ultra, with no swap delta. Placement with FluidAudio's compute units, both variants: `Encoder.mlmodelc` 1,385 assigned operations, 99.5 % on the Neural Engine and 0.5 % on the CPU, 2,013 unassigned (constants and the like); `Preprocessor.mlmodelc` 51 assigned, 100 % CPU, 68 unassigned; `Decoder.mlmodelc` and `JointDecisionv3.mlmodelc` 24 assigned each, 100 % CPU.
- [ ] **Step 6a: Measure the real meetings and the two GigaAM references.** Read `_prive/gate/evidence.json` first. Use the implementation commit made in Step 4a, with a clean tree, and its own `$gate` folder. Run `_prive/meetings/fetch.sh` from the repository root with `bash _prive/meetings/fetch.sh`; it rebuilds the set from pinned URLs and verifies sha256. Verify the manifest's provenance, all WAV/text pairs and the reference word totals before measuring. Keep its manifest, fetch script and input hashes with the evidence. If the set is still being built, finish that agent work before this step; a short committed reference is not a substitute. The venv stays under `_prive/`; no activation or owner action is needed. From the repository root:

```bash
set -euo pipefail
root="$PWD"
test -z "$(git status --porcelain)"
tested_sha="$(git rev-parse HEAD)"
gate="$root/_prive/gate/$tested_sha"
mkdir -p "$gate"
python3 -I -m json.tool _prive/gate/evidence.json > /dev/null
bash _prive/meetings/fetch.sh
swift build --package-path apps/mac/Packages/DeliaKit -c release --product delia-speech-bench
bench="$(swift build --package-path apps/mac/Packages/DeliaKit -c release --show-bin-path)/delia-speech-bench"
models="${DELIA_MODELS_DIR:-$HOME/Library/Application Support/cloud.lazarev.delia/models}"
test -z "$(git status --porcelain)"
for variant in v3 ultra; do
  "$bench" parakeet-coreml transcribe "$models" "$root" "$gate/meetings-$variant.json" --manifest "$root/_prive/meetings/manifest.json" --variant "$variant"
done
python3 -m venv _prive/gigaam-venv
# This committed lock pins sherpa-onnx==2.0.1 and every dependency, with wheel sha256 values.
_prive/gigaam-venv/bin/python -m pip install --only-binary=:all: --require-hashes -r shared/config/gigaam-reference-requirements.txt
_prive/gigaam-venv/bin/python -m pip freeze > "$gate/gigaam-venv.txt"
python3 tools/delia.py models gigaam-v3-e2e-rnnt --manifest shared/config/models.json --dir "$models"
python3 tools/delia.py models gigaam-v3-rnnt --manifest _prive/gate/gigaam-rnnt-models.json --dir "$models"
"$bench" gigaam-reference transcribe "$models" "$root" "$gate/russian-chunks.json" --manifest "$root/_prive/meetings/manifest.json" --export-chunks "$gate/russian-jobs.json"
for set in gigaam-v3-e2e-rnnt gigaam-v3-rnnt; do
  _prive/gigaam-venv/bin/python tools/gigaam-meetings.py --jobs "$gate/russian-jobs.json" --models "$models" --set "$set" --output "$gate/$set-hypotheses.json"
  "$bench" gigaam-reference transcribe "$models" "$root" "$gate/meetings-$set.json" --manifest "$root/_prive/meetings/manifest.json" --hypotheses "$gate/$set-hypotheses.json"
done
```

  Record the per-item and per-language WER, the three-language means, the input hashes, the venv's Python and package versions, and every artifact path and tested SHA in the evidence index. The dependency lock was committed before measurement in Step 4a; keep the exact install recipe in `docs/development/hardware-tests.md` and its reason and checked date in `docs/architecture/dependencies.md`. A later rerun uses that lock. All non-silent Russian chunks, including a last partial chunk, must appear in each runner output. The only Russian comparator is the `gigaam-v3-e2e-rnnt` meeting artifact. The old 3.33 % FLEURS result is historical, not this comparator.

- [ ] **Step 7 [Owner], only if `placement` fails:** when `MLComputePlan` cannot read a model (`is not an ML program`), the owner profiles one `transcribe` run of the English reference with Instruments' Core ML template (Xcode, Product → Profile, the Core ML instrument), reads the compute unit of each model's run from its track, and writes the shares into the baseline of Task 10 by hand, saying so.
- [ ] **Step 8: Select the variant, then apply the Russian rule.** Read `_prive/gate/evidence.json`. First run Task 10 Steps 1–6a for the two Core ML variants only; record its implementation SHA and energy artifacts in the index. Among variants passing R7, R10 and R11, choose the lower mean meeting-set WER over English, Spanish and Russian; within 0.5 percentage points, the lower median net energy on the hour of English wins. If energy is exactly tied too, retain v3 and record the exact tie. Apply the Russian rule only to this selected variant: its Russian meeting WER must be at most the measured GigaAM v3 e2e_rnnt meeting WER plus 2 percentage points, and its FLEURS Russian WER at most 12 %. Write the selected variant, the operands, the evidence entries and `parakeet` or `gigaam` into the index's decision object. Never substitute the other variant's Russian score. No valid candidate means stop and apply the encoder remedy of Task 7. Task 9 runs only when this decision is `gigaam`; otherwise skip it. The complete gate still needs R9 from the resulting Russian engine. The old short-reference means (Ultra 0.96 %, v3 1.36 %) were within 0.5 points under the old rule; they do not select a variant under ruling 18.
- [ ] **Step 9: Finish the result docs.** The command docs below were committed in Step 4a. Now record the meeting measurements and decision, with each actual tested SHA, as results. Copy every Step 1a mode and validation rule, every Step 6a command, the exact venv lock and the `_prive/meetings/fetch.sh` recipe into `docs/development/hardware-tests.md`; no doc points to this plan. Explain the provenance and reference kinds, the word-weighted language rates, the three-language mean and the two Russian conditions. Link the evidence map from the baseline.

  - `docs/development/hardware-tests.md`: in the scope line, add `, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench/main.swift``; after the Mac paragraph of Task 7, add:

```markdown
`delia-speech-bench`, the executable product of `apps/mac/Packages/DeliaKit` (`apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench/main.swift`), measures what a test must not: it is built once in Release (`swift build --package-path apps/mac/Packages/DeliaKit -c release --product delia-speech-bench`; `--show-bin-path` names its folder) and run as the binary, one run per process. Its work runs in one detached task at the `.utility` priority of the run after Stop, which nothing awaits, and the JSON records the priority seen while decoding; a run at another priority fails. The meeting-mode commands, isolated GigaAM runner, venv lock and fetch recipe below are also part of this bench; single-file mode keeps its original arguments. `delia-speech-bench <engine> <mode> <wav> <models folder> <checkout> <output.json> [--reference <txt>] [--hour] [--variant <v3|ultra>]`, every path absolute and checked before anything else; engine `parakeet-coreml` (and, where the gate kept GigaAM, `parakeet-sherpa`, the Windows set through sherpa-onnx with 28 s chunks, and `gigaam`); modes `transcribe` (load, warm up with 0.3 s of near-silence, then transcribe the WAV through a reader, one chunk in memory at a time; `--hour` refuses a WAV under 3,600 s; `--reference` adds the WER), `load` (load twice and warm up after each: load time, first-decode readiness, and the same-process second load) and `placement` (`parakeet-coreml` only: per Core ML model, from `MLComputePlan` with FluidAudio's compute units, the operations with a preferred device, their share per device in percent, and the unassigned operations apart). `--variant` selects the Parakeet variant over `engines.mac.parakeet.version`. The JSON holds the wall time, the CPU time from `getrusage`, the peak and current footprint from `proc_pid_rusage` (`footprintSource` says `phys_footprint`), the swap in use from `sysctl vm.swapusage` before and after, the load and readiness times, the words, the real-time factor, and the WER when a reference is given; a first decode that gives no result, a memory or swap reading that fails, or a decode at another priority fails the run, and a failed run writes no JSON. Cold load means the bench's own Core ML cache removed first: `rm -rf ~/Library/Caches/delia-speech-bench/com.apple.e5rt.e5bundlecache` (that folder only; macOS keys the compiled-model cache by the executable's name); cached means a new process with that cache present; the same-process load is the second one in a `load` run. Every run writes its JSON under `_prive/gate/<full tested SHA>/`, named by variant, input and run number; the baseline in [Mac](../platforms/mac.md) reads those files and names the SHA. When `MLComputePlan` cannot read a model, the owner profiles a run with Instruments' Core ML template instead and the baseline says so.

The engine stage's runs, from the repository root with `bench`, `root`, `models` and `gate="$root/_prive/gate/$(git rev-parse HEAD)"` set as above and the hour-long WAVs below built:

```
for variant in v3 ultra; do
  rm -rf ~/Library/Caches/delia-speech-bench/com.apple.e5rt.e5bundlecache
  "$bench" parakeet-coreml load "$root/shared/fixtures/speech/librispeech-6930-75918.wav" "$models" "$root" "$gate/parakeet-$variant-load-cold.json" --variant "$variant"
  "$bench" parakeet-coreml load "$root/shared/fixtures/speech/librispeech-6930-75918.wav" "$models" "$root" "$gate/parakeet-$variant-load-cached.json" --variant "$variant"
  for name in librispeech-6930-75918 fleurs-es fleurs-ru; do
    "$bench" parakeet-coreml transcribe "$root/shared/fixtures/speech/$name.wav" "$models" "$root" "$gate/parakeet-$variant-$name.json" --variant "$variant" --reference "$root/shared/fixtures/speech/$name.txt"
  done
  "$bench" parakeet-coreml placement "$root/shared/fixtures/speech/fleurs-ru.wav" "$models" "$root" "$gate/parakeet-$variant-placement.json" --variant "$variant"
  for run in 1 2 3; do "$bench" parakeet-coreml transcribe "$root/_prive/hour/english-hour.wav" "$models" "$root" "$gate/parakeet-$variant-en-hour-run$run.json" --variant "$variant" --hour; done
  for run in 1 2 3; do "$bench" parakeet-coreml transcribe "$root/_prive/hour/russian-hour.wav" "$models" "$root" "$gate/parakeet-$variant-ru-hour-run$run.json" --variant "$variant" --hour; done
done
```

The hour-long audio of the speed and energy runs lives in `_prive/hour/`, which git ignores. `english-hour.wav` is LibriSpeech test-clean (CC-BY-4.0): download `https://www.openslr.org/resources/12/test-clean.tar.gz` (346,663,984 bytes, sha256 `39fde525e59672dc6d1551919b1478f724438a95aa55f874b576be21967e6c23`) into `_prive/librispeech/`, unpack it, and write the utterances in sorted order, each converted with `afconvert -f WAVE -d LEI16@16000 -c 1` and followed by 0.3 s of silence, until 3600 s are reached: 452 utterances, 3603.57 s. `russian-hour.wav` is the FLEURS ru_ru test split (CC-BY-4.0): `https://huggingface.co/datasets/google/fleurs/resolve/70bb2e84b976b7e960aa89f1c648e09c59f894dd/data/ru_ru/audio/test.tar.gz` (433,142,634 bytes, sha256 `8a0d6a0d23c3421f50c575bcf65d875cd19dadae2f7cabb415024f81b65178b1`) into `_prive/fleurs-ru/`, its float32 clips converted the same way and joined in sorted order with 0.3 s of silence each until 3600 s. Both are built by this Python, with the standard library's `wave` module, run in `_prive/hour/`:

```
import pathlib, subprocess, wave
root = pathlib.Path("../librispeech/LibriSpeech/test-clean")   # or "../fleurs-ru/test", with "*.wav" below
out = wave.open("english-hour.wav", "wb")                       # or "russian-hour.wav"
out.setnchannels(1); out.setsampwidth(2); out.setframerate(16000)
total = 0
for clip in sorted(root.rglob("*.flac")):
    subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(clip), "one.wav"], check=True)
    w = wave.open("one.wav", "rb")
    out.writeframes(w.readframes(w.getnframes()) + b"\0" * 9600)
    total += w.getnframes() + 4800
    if total >= 3600 * 16000:
        break
out.close()
```
```

  - `docs/architecture/overview.md`: in the `apps/mac/Packages/DeliaKit` bullet, after the `DeliaSpeech` sentence, add: `Its executable target `DeliaSpeechBench`, the product `delia-speech-bench` (`apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench/main.swift`), measures the engines for the speech gate; the app never links it ([Hardware tests](../development/hardware-tests.md)).` In Dependency rules, the Mac line gains: `` The bench uses `DeliaSpeech`, `DeliaAudio` and `DeliaCore`. ``
  - `docs/platforms/mac.md`, in the Build and run table, after the `swift test --package-path apps/mac/Packages/DeliaKit` row, add: `| `swift build --package-path apps/mac/Packages/DeliaKit -c release --product delia-speech-bench` | Builds the speech bench in Release ([Hardware tests](../development/hardware-tests.md)). |`
  - `python3 tools/delia.py docs --write && python3 tools/delia.py check`. Expected: exit 0.
- [ ] **Step 10: Commit the results only.** Message: `Record the meeting speech measurements and the Russian decision`. Push.

### Task 9 [Mac], only if the evidence index says `gigaam`: sherpa-onnx, GigaAM for Russian, and the sherpa Parakeet benchmark adapter

**This task first reads `_prive/gate/evidence.json`. It runs only after Task 8 selected the Core ML variant, applied the Russian rule to it and recorded `decision.russian` as `gigaam`.** The earlier short-reference results predict no branch. If the decision is pending, do not start. If it is `parakeet`, skip this task: no product sherpa pin, script, binary target or GigaAM engine enters the repository; plan 3 removes `engines.mac.gigaam` with Auto's engine switch. Task 8's reference-only wheel and ignored reference model files are not product integration.

**Part A: sherpa-onnx as an XCFramework, pinned in `shared/config/` and checked for real.**

**Rules for this part:** the archive coordinates live in `shared/config/sherpa-onnx-mac.json`, never in the script; the header is pinned by sha256 and a mismatch fails; `--check` verifies the slice, the library, the header, the module map and a stamp made of the version plus the sha256 of the script and of the header; every failure message names the script; `check-all.sh` runs the script before the package tests; the config check keeps the pin's version equal to `libraries.json`'s; tests failing-first; the folder is git-ignored and never written as a backticked `apps/` path in docs.

**Files:**
- Create: `shared/config/sherpa-onnx-mac.json`, `apps/mac/scripts/sherpa-xcframework.sh`
- Modify: `.gitignore`, `apps/mac/scripts/check-all.sh`, `tools/delialib/config.py`, `tools/tests/test_config.py`, `docs/operations/build.md`, `docs/architecture/dependencies.md`, `docs/platforms/mac.md`, `docs/development/tools.md`

**Interfaces:**
- **Consumes:** the release asset `sherpa-onnx-v2.0.1-osx-arm64-static-lib.tar.bz2` of sherpa-onnx v2.0.1: 20,829,454 bytes, sha256 `d7a9b14f337958e7373c8c650f046df33d210bbaff2f33cb8322dda663ee5e1c`, one folder `sherpa-onnx-v2.0.1-osx-arm64-static-lib/lib/` with 14 arm64 static archives (`libsherpa-onnx-c-api.a`, `libsherpa-onnx-cxx-api.a`, `libsherpa-onnx-core.a`, `libsherpa-onnx-fst.a`, `libsherpa-onnx-fstfar.a`, `libsherpa-onnx-kaldifst-core.a`, `libkaldi-decoder-core.a`, `libkaldi-native-fbank-core.a`, `libkissfft-float.a`, `libutf8proc.a`, `libssentencepiece_core.a`, `libonnxruntime.a` with onnxruntime 1.28.2, `libsherpa-onnx-portaudio_static.a`); the header `sherpa-onnx/c-api/c-api.h` at tag `v2.0.1`, sha256 `5698f38ba09ad2bdf085c56a6cbbd7741acf15e25f4ce5c7097b9702cadf437f`.
- **Produces:** `apps/mac/Vendor/SherpaOnnx.xcframework`, git-ignored, with one `macos-arm64` slice: `libsherpa-onnx.a` (every archive the C API needs, merged; 95.6 MB) and `Headers/c-api.h` with a `module.modulemap` naming the Clang module `SherpaOnnx`; the stamp `delia-stamp` inside it. `libsherpa-onnx-c-api.a` holds only `c-api.cc.o` and calls into the others, so the design's "two archives" are not enough.

- [ ] **Step 1: Write the failing config test.** At the end of `tools/tests/test_config.py` add:

```python


class SherpaPin(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def write(self, rel, text):
        path = self.root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def test_the_mac_pin_matches_the_library_version_and_has_its_shape(self):
        pin = {"version": "2.0.1", "archive": {"url": "https://example.org/a.tar.bz2", "size": 1, "sha256": "a" * 64}, "header": {"url": "https://example.org/c-api.h", "sha256": "b" * 64}}
        self.write(config.LIBRARIES, json.dumps([{"name": "sherpa-onnx", "version": "2.0.1", "license": "Apache-2.0", "url": "https://example.org"}]))
        self.write(config.SHERPA_MAC, json.dumps(pin))
        self.assertEqual(config.check(self.root), [])
        self.write(config.SHERPA_MAC, json.dumps(dict(pin, version="2.0.0")))
        errors = config.check(self.root)
        self.assertEqual(len(errors), 1, errors)
        self.assertIn('version is "2.0.0" but', errors[0])
        self.write(config.SHERPA_MAC, json.dumps(dict(pin, header={"url": "http://example.org/c-api.h", "sha256": "b" * 64})))
        self.assertIn("header needs an https url", config.check(self.root)[0])
        self.write(config.SHERPA_MAC, json.dumps(dict(pin, extra=1)))
        self.assertIn("exactly version, archive and header", config.check(self.root)[0])
```

  Run `python3 -m unittest discover -s tools/tests -p test_config.py`. Expected: `AttributeError: module 'delialib.config' has no attribute 'LIBRARIES'`.
- [ ] **Step 2: The pin and the config check.** `shared/config/sherpa-onnx-mac.json`, one line with its final newline:

```json
{"version": "2.0.1", "archive": {"url": "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.1/sherpa-onnx-v2.0.1-osx-arm64-static-lib.tar.bz2", "size": 20829454, "sha256": "d7a9b14f337958e7373c8c650f046df33d210bbaff2f33cb8322dda663ee5e1c"}, "header": {"url": "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.1/sherpa-onnx/c-api/c-api.h", "sha256": "5698f38ba09ad2bdf085c56a6cbbd7741acf15e25f4ce5c7097b9702cadf437f"}}
```

  In `tools/delialib/config.py`, after `APP = "shared/config/app.json"` add `LIBRARIES = "shared/config/libraries.json"` and `SHERPA_MAC = "shared/config/sherpa-onnx-mac.json"`; before `check` add:

```python
def _sherpa_pin(root):
    """Error lines for shared/config/sherpa-onnx-mac.json: its shape, and its version equal to sherpa-onnx's in
    shared/config/libraries.json, so the Mac and Windows link one sherpa-onnx."""
    if not (root / SHERPA_MAC).exists():
        return []
    pin, errors = _json(root, SHERPA_MAC)
    if pin is None:
        return errors
    for key in ("archive", "header"):
        part = pin.get(key)
        fields = {"url": str, "size": int, "sha256": str} if key == "archive" else {"url": str, "sha256": str}
        if not isinstance(part, dict) or set(part) != set(fields) or any(type(part[k]) is not kind for k, kind in fields.items()):
            errors.append(f"{SHERPA_MAC}: {key} must be an object with exactly {', '.join(fields)}")
        elif not part["url"].startswith("https://") or not re.fullmatch(r"[0-9a-f]{64}", part["sha256"]):
            errors.append(f"{SHERPA_MAC}: {key} needs an https url and a lowercase hex sha256")
    if not isinstance(pin.get("version"), str) or set(pin) != {"version", "archive", "header"}:
        return errors + [f"{SHERPA_MAC}: must hold exactly version, archive and header"]
    try:
        libraries = json.loads((root / LIBRARIES).read_text(encoding="utf-8"))
    except (OSError, ValueError) as e:
        return errors + [f"{LIBRARIES}: {getattr(e, 'strerror', None) or e}"]
    versions = [l.get("version") for l in libraries if isinstance(l, dict) and l.get("name") == "sherpa-onnx"]
    if versions != [pin["version"]]:
        errors.append(f"{SHERPA_MAC}: version is {json.dumps(pin['version'])} but {LIBRARIES} pins sherpa-onnx {json.dumps(versions)}")
    return errors
```

  `check`'s docstring becomes `"""Return the error lines for the app identity and the Mac's sherpa-onnx pin; a config file that does not exist yet is skipped."""`, its early `return []` (when neither `tauri.conf.json` nor `project.yml` exists) becomes `return _sherpa_pin(root)`, and its last line becomes `return errors + _sherpa_pin(root)`. Run the test again: `OK`. `python3 tools/delia.py check` exits 0.
- [ ] **Step 3: Write the script,** `apps/mac/scripts/sherpa-xcframework.sh`, made executable with `chmod +x`:

```bash
#!/bin/bash
# Builds Vendor/SherpaOnnx.xcframework in apps/mac from sherpa-onnx's Apple Silicon static archives (Mac design 2,
# docs/operations/build.md). The archive and the C header are pinned by sha256 in shared/config/sherpa-onnx-mac.json;
# every archive the C API needs is merged into one static library with libtool, and the header is wrapped as the
# Clang module SherpaOnnx. A stamp inside the XCFramework holds the version and the sha256 of this script and of the
# header. Without an argument the XCFramework is verified and rebuilt whenever anything of it is wrong, the stamp
# included; `--check` only verifies, reads nothing from the network and writes nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
script="scripts/sherpa-xcframework.sh"
pin=../../shared/config/sherpa-onnx-mac.json
out=Vendor/SherpaOnnx.xcframework
slice="$out/macos-arm64"
stamp="$out/delia-stamp"
modulemap='module SherpaOnnx {
    header "c-api.h"
    export *
}'

read -r version archive_url archive_size archive_sha header_url header_sha < <(python3 -I -c '
import json, sys
p = json.load(open(sys.argv[1]))
print(p["version"], p["archive"]["url"], p["archive"]["size"], p["archive"]["sha256"], p["header"]["url"], p["header"]["sha256"])
' "$pin")
want="$version $(shasum -a 256 "$script" | cut -d" " -f1) $header_sha"

sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

# Why the XCFramework is not the one the pin, this script and the header describe, or nothing when it is.
problem() {
    [ -d "$out" ] || { echo "$out is missing"; return; }
    [ -f "$out/Info.plist" ] || { echo "$out has no Info.plist"; return; }
    python3 -I - "$out" <<'PYPLIST' || { echo "$out/Info.plist has invalid library metadata"; return; }
import plistlib, sys
from pathlib import Path
root = Path(sys.argv[1])
try:
    with (root / "Info.plist").open("rb") as stream:
        records = plistlib.load(stream)["AvailableLibraries"]
    assert isinstance(records, list) and len(records) == 1
    record = records[0]
    assert record["LibraryIdentifier"] == "macos-arm64"
    assert record["SupportedPlatform"] == "macos"
    assert record["SupportedArchitectures"] == ["arm64"]
    assert "SupportedPlatformVariant" not in record
    # Match the paths the package imports and the checks below inspect.
    assert record["LibraryPath"] == "libsherpa-onnx.a"
    assert record["HeadersPath"] == "Headers"
    slice_dir = root / record["LibraryIdentifier"]
    assert (slice_dir / record["LibraryPath"]).is_file()
    assert (slice_dir / record["HeadersPath"]).is_dir()
except (OSError, ValueError, KeyError, TypeError, AssertionError, plistlib.InvalidFileException):
    sys.exit(1)
PYPLIST
    [ -d "$slice" ] || { echo "$out has no macos-arm64 slice"; return; }
    [ -f "$slice/libsherpa-onnx.a" ] || { echo "$out has no libsherpa-onnx.a"; return; }
    lipo -info "$slice/libsherpa-onnx.a" 2> /dev/null | grep -q "architecture: arm64" || { echo "libsherpa-onnx.a is not arm64"; return; }
    [ -f "$slice/Headers/c-api.h" ] || { echo "$out has no c-api.h"; return; }
    [ "$(sha "$slice/Headers/c-api.h")" = "$header_sha" ] || { echo "c-api.h in $out does not match the pinned sha256"; return; }
    [ -f "$slice/Headers/module.modulemap" ] || { echo "$out has no module map"; return; }
    [ "$(cat "$slice/Headers/module.modulemap")" = "$modulemap" ] || { echo "the module map in $out is not the expected one"; return; }
    [ -f "$stamp" ] || { echo "$out has no stamp"; return; }
    [ "$(cat "$stamp")" = "$want" ] || { echo "$out was built for another version, script or header"; return; }
}

if [ "${1:-}" = "--check" ]; then
    found="$(problem)"
    if [ -n "$found" ]; then
        echo "sherpa-xcframework.sh: $found; run apps/mac/scripts/sherpa-xcframework.sh" >&2
        exit 1
    fi
    echo "sherpa-xcframework.sh: $out is sherpa-onnx $version"
    exit 0
fi
found="$(problem)"
if [ -z "$found" ]; then
    echo "sherpa-xcframework.sh: $out is sherpa-onnx $version"
    exit 0
fi
echo "sherpa-xcframework.sh: $found; building it"

fail() {
    echo "sherpa-xcframework.sh: $1; fix that and run apps/mac/scripts/sherpa-xcframework.sh again" >&2
    exit 1
}
mkdir -p Vendor
cd Vendor
archive="$(basename "$archive_url")"
name="${archive%.tar.bz2}"
if [ ! -f "$archive" ] || [ "$(sha "$archive")" != "$archive_sha" ]; then
    curl -fsSL "$archive_url" -o "$archive"
fi
[ "$(stat -f %z "$archive")" = "$archive_size" ] && [ "$(sha "$archive")" = "$archive_sha" ] || {
    rm -f "$archive"
    fail "$archive does not have the pinned size and sha256"
}
rm -rf "$name" SherpaOnnx.xcframework build
tar xjf "$archive"
mkdir -p build/Headers
curl -fsSL "$header_url" -o build/Headers/c-api.h
[ "$(sha build/Headers/c-api.h)" = "$header_sha" ] || fail "the downloaded c-api.h does not match the pinned sha256"
# The C API archive is not self-contained: it calls into the core, fst, feature, decoder, utf8proc and
# sentencepiece archives and onnxruntime. The portaudio and C++ API archives are not needed.
libtool -static -o build/libsherpa-onnx.a \
    "$name/lib/libsherpa-onnx-c-api.a" \
    "$name/lib/libsherpa-onnx-core.a" \
    "$name/lib/libsherpa-onnx-fst.a" \
    "$name/lib/libsherpa-onnx-fstfar.a" \
    "$name/lib/libsherpa-onnx-kaldifst-core.a" \
    "$name/lib/libkaldi-decoder-core.a" \
    "$name/lib/libkaldi-native-fbank-core.a" \
    "$name/lib/libkissfft-float.a" \
    "$name/lib/libutf8proc.a" \
    "$name/lib/libssentencepiece_core.a" \
    "$name/lib/libonnxruntime.a" 2> >(grep -v "has no symbols" >&2 || true)
printf '%s\n' "$modulemap" > build/Headers/module.modulemap
xcodebuild -create-xcframework -library build/libsherpa-onnx.a -headers build/Headers -output SherpaOnnx.xcframework
echo "$want" > SherpaOnnx.xcframework/delia-stamp
rm -rf "$name" build
cd ..
found="$(problem)"
[ -z "$found" ] || fail "after the build, $found"
echo "sherpa-xcframework.sh: built $out from $archive"
```

  In `.gitignore`, after `DerivedData/`, add the line `apps/mac/Vendor/`.
- [ ] **Step 4: Run it.** `apps/mac/scripts/sherpa-xcframework.sh --check; echo "exit $?"`. Expected: `sherpa-xcframework.sh: Vendor/SherpaOnnx.xcframework has no macos-arm64 slice; run apps/mac/scripts/sherpa-xcframework.sh` and `exit 1`. Then `apps/mac/scripts/sherpa-xcframework.sh`. Expected: the download, `xcframework successfully written out to: …/apps/mac/Vendor/SherpaOnnx.xcframework` and `sherpa-xcframework.sh: built Vendor/SherpaOnnx.xcframework from sherpa-onnx-v2.0.1-osx-arm64-static-lib.tar.bz2`. `apps/mac/scripts/sherpa-xcframework.sh --check` prints `sherpa-xcframework.sh: Vendor/SherpaOnnx.xcframework is sherpa-onnx 2.0.1`; `git status --short` shows no `Vendor`.
  - Prove the checks bite: `mv apps/mac/Vendor/SherpaOnnx.xcframework/macos-arm64/Headers/c-api.h /tmp/c-api.keep && apps/mac/scripts/sherpa-xcframework.sh --check; echo "exit $?"` prints `… has no c-api.h; run apps/mac/scripts/sherpa-xcframework.sh` and `exit 1`; `mv /tmp/c-api.keep apps/mac/Vendor/SherpaOnnx.xcframework/macos-arm64/Headers/c-api.h`. Then `printf '\n' >> apps/mac/scripts/sherpa-xcframework.sh && apps/mac/scripts/sherpa-xcframework.sh --check; echo "exit $?"` prints `… was built for another version, script or header; …` and `exit 1`; `git checkout -- apps/mac/scripts/sherpa-xcframework.sh`.
  - Damage the single library record one field at a time: identifier, `LibraryPath`, `HeadersPath`, platform and architecture. Test nonexistent and escaping paths, absent files/directories, a second library record, and an unexpected platform variant too. For each case, `--check` exits 1 and names the script; normal mode detects the same damage, rebuilds, then `--check` exits 0. The checks all read the same record, not independent strings elsewhere in the plist. Restore a clean copy between cases. Keep these damage cases in `tools/tests/test_sherpa_xcframework.py`, using a temporary tree and a stub rebuild for the no-network test; run the real rebuild damage checks once in this task.
- [ ] **Step 5: `check-all.sh` builds or checks it first.** In `apps/mac/scripts/check-all.sh`, after the line `python3 tools/delia.py check` add:

```bash
# DeliaKit's speech target links sherpa-onnx from the git-ignored XCFramework; a missing or stale one is built here.
apps/mac/scripts/sherpa-xcframework.sh
```

  Run `apps/mac/scripts/check-all.sh; echo "exit $?"`. Expected: `sherpa-xcframework.sh: Vendor/SherpaOnnx.xcframework is sherpa-onnx 2.0.1` after the Python checks, then the package tests, the XcodeGen version check, the generation and the build, and `exit 0`.
- [ ] **Step 6: Write the docs.**
  - `docs/operations/build.md`, section Mac, after the sentence that ends `names another version.` and before the `apps/mac/scripts/check-all.sh` block, add:

```markdown
`DeliaKit`'s speech target links sherpa-onnx statically, from `Vendor/SherpaOnnx.xcframework` in `apps/mac`, which git ignores. `apps/mac/scripts/sherpa-xcframework.sh` builds it from `shared/config/sherpa-onnx-mac.json`: it downloads the pinned release archive into `Vendor/`, checks its size and sha256, downloads the pinned C header and checks its sha256, merges every static archive the C API needs into one with `libtool`, wraps it with the header as the Clang module `SherpaOnnx`, and writes a stamp (the version, the script's sha256 and the header's) inside the XCFramework. `check-all.sh` runs it first, so a fresh clone builds it on the first run and a change to the pin, the script or the header rebuilds it; `apps/mac/scripts/sherpa-xcframework.sh --check` verifies the slice, the library, the header, the module map and the stamp without downloading. Every failure names the script to run. A new sherpa-onnx version changes `shared/config/sherpa-onnx-mac.json` together with `shared/config/libraries.json` and the Windows archive; `python tools/delia.py check` keeps the two versions equal.
```

    and in the list of what `check-all.sh` runs, after `python tools/delia.py check`, add the line `apps/mac/scripts/sherpa-xcframework.sh`.
  - `docs/architecture/dependencies.md`: in the scope line, after `` `apps/mac/scripts/check-all.sh`, `` add `` `apps/mac/scripts/sherpa-xcframework.sh`, `shared/config/sherpa-onnx-mac.json`, ``; after the `sherpa-onnx static archive` row add:

```markdown
| sherpa-onnx static archive (Mac) | v2.0.1 | The prebuilt Apple Silicon static libraries of the same sherpa-onnx release, `sherpa-onnx-v2.0.1-osx-arm64-static-lib.tar.bz2` from the k2-fsa GitHub release, 20,829,454 bytes, sha256 `d7a9b14f337958e7373c8c650f046df33d210bbaff2f33cb8322dda663ee5e1c`, with onnxruntime 1.28.2 inside, and the C header `c-api.h` at tag v2.0.1, sha256 `5698f38ba09ad2bdf085c56a6cbbd7741acf15e25f4ce5c7097b9702cadf437f`, both pinned in `shared/config/sherpa-onnx-mac.json`. `apps/mac/scripts/sherpa-xcframework.sh` downloads them, checks the hashes and merges the archives into the git-ignored `Vendor/SherpaOnnx.xcframework`, the binary target of `DeliaKit` ([Build](../operations/build.md)). The Mac runs GigaAM through it on the GigaAM Russian branch. Plan 3 chooses the diarizer and voice prints by measurement; Windows compatibility does not choose them. | 2026-11-04 |
```

  - `docs/platforms/mac.md`: in the scope line, after `` `apps/mac/scripts/check-all.sh` `` add `` , `apps/mac/scripts/sherpa-xcframework.sh` ``; in the Build and run table, before the `swift test --package-path apps/mac/Packages/DeliaCore` row, add:

```markdown
| `apps/mac/scripts/sherpa-xcframework.sh` | Builds `Vendor/SherpaOnnx.xcframework` in `apps/mac` from the archive and header pinned in `shared/config/sherpa-onnx-mac.json`, once; `--check` only verifies it; `check-all.sh` runs it first ([Build](../operations/build.md)). |
```

  - `docs/development/tools.md`, section The config check, add: `It also reads `shared/config/sherpa-onnx-mac.json` when it exists: exactly `version`, `archive` (`url`, `size`, `sha256`) and `header` (`url`, `sha256`), https URLs and lowercase hex hashes, and a `version` equal to the one `shared/config/libraries.json` pins for `sherpa-onnx`.`
  - `python3 tools/delia.py docs --write && python3 tools/delia.py check`. Expected: exit 0.
- [ ] **Step 7: Commit.** Message: `Build sherpa-onnx into an XCFramework from a shared pin, with a real check`. Push.

**Part B: GigaAM through sherpa-onnx, with the link smoke test, and the sherpa Parakeet benchmark adapter.**


**Rules for this part:** the GigaAM rows (`gigaam-v3-e2e-rnnt`, the same four files Windows pins) join `shared/config/models-mac.json`, and the sherpa Parakeet set `parakeet-tdt-0.6b-v3-int8` too, both fetched with `python3 tools/delia.py models`; `engines.mac.gigaam.set` names the GigaAM set; the C API as Windows' `Recognizer::load` and `decode`: `nemo_transducer`, provider `cpu`, `greedy_search`, the threads capped by the logical processors (R1); the recognizer is created only after the presence check of Task 6 (R6); the real, unpadded length bounds the words (R5); the engine is an actor; no path reaches the unified log; the link smoke test runs in `check-all.sh` through `swift test` and compares the linked version with `shared/config/sherpa-onnx-mac.json`; the benchmark adapter `parakeet-sherpa` lives only in the bench; the accuracy test `gigaamReadsTheRussianReference` (R9) joins the hardware tests; every sherpa engine is measured from its own committed implementation and clean tree, with its tested SHA and artifact paths added to the evidence index.

**Files:**
- Create: `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/SherpaEngine.swift`
- Modify: `shared/config/models-mac.json` (the 4 GigaAM rows and the 4 `parakeet-tdt-0.6b-v3-int8` rows, copied from `shared/config/models.json` verbatim; `NOTICE.md` regenerated), `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SpeechTests.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/HardwareTests.swift`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench/main.swift`, `docs/architecture/overview.md`, `docs/architecture/dependencies.md`, `docs/specs/speech.md` (Code), `docs/development/hardware-tests.md`, `docs/README.md` (generated).

**Interfaces:**
- **Consumes:** Part A (the `SherpaOnnx` module), Tasks 5 to 8.
- **Produces:**

```swift
public func sherpaOnnxVersion() -> String
public struct TransducerFiles: Sendable { encoder, decoder, joiner, tokens; public static let gigaam }
public actor SherpaTransducerEngine: SpeechEngine {
    public static func gigaam(modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) throws(SpeechError) -> SherpaTransducerEngine
    public init(modelsDir: URL, set: String, manifest: ModelManifest, files: TransducerFiles, threads: Int, chunkPlan: ChunkPlan, minDecodeSamples: Int, lastWord: Double) throws(SpeechError)
}
```

- [ ] **Step 1: The sets, the failing tests and the binary target.** Append the 4 `gigaam-v3-e2e-rnnt` rows and the 4 `parakeet-tdt-0.6b-v3-int8` rows of `shared/config/models.json` to `shared/config/models-mac.json`, verbatim (the same pins), run `python3 tools/delia.py notice`, and fetch them: `python3 tools/delia.py models gigaam-v3-e2e-rnnt` and `python3 tools/delia.py models parakeet-tdt-0.6b-v3-int8` (about 222M and 640M). `SpeechTests.swift` becomes the file below, which adds `theLinkedSherpaOnnxIsThePinnedVersion`, the GigaAM lines of `missingModelIsModelMissing` and `theEngineFilesAreInTheModelManifest`, and `theConfigReadsTheMacEngineKeys`'s GigaAM line; `HardwareTests.swift` becomes the file below, which adds `gigaamReadsTheRussianReference` (R9); the bench's `main.swift` becomes the file below, which adds the engines `parakeet-sherpa` (the benchmark adapter: the Windows set through sherpa-onnx with the Windows 28 s chunks) and `gigaam`:

```swift
// The Mac speech module without models: the config, the manifest, the thread cap, a set that is not present and the
// transcription of a recording through a fake engine (docs/specs/speech.md R1, R2, R3, R4, R6, R8).

import DeliaCore
import Foundation
import Testing
@testable import DeliaSpeech

/// The checkout: this file is `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SpeechTests.swift`.
let checkout = (0..<7).reduce(URL(filePath: #filePath)) { url, _ in url.deletingLastPathComponent() }

/// `shared/config/speech.json` of the checkout.
func speechConfig() throws -> SpeechConfig {
    try SpeechConfig(json: Data(contentsOf: checkout.appending(path: "shared/config/speech.json")))
}

/// `shared/config/models.json` of the checkout.
func modelManifest() throws -> ModelManifest {
    try ModelManifest(json: Data(contentsOf: checkout.appending(path: "shared/config/models-mac.json")))
}

func tempDir(_ name: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "delia-speech-\(getpid())-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// Writes every file of `set` under `dir` with its manifest size, as empty space: `truncate` costs no write.
func writeSet(_ set: String, in dir: URL, manifest: ModelManifest) throws {
    for file in manifest.files(of: set) {
        let url = dir.appending(path: set).appending(path: file.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url)
        guard truncate(url.path(percentEncoded: false), off_t(file.size)) == 0 else { throw POSIXError(.EIO) }
    }
}

// spec: speech R2 R4 R8
@Test func theConfigReadsTheMacEngineKeys() throws {
    let config = try speechConfig()
    #expect(config.parakeetVariant?.version == "v3" && config.parakeetVariant?.set == "parakeet-tdt-0.6b-v3-coreml")
    #expect(config.withParakeet(version: "ultra").parakeetVariant?.set == "parakeet-ultra-coreml")
    #expect(config.withParakeet(version: "v2").parakeetVariant == nil)
    #expect(config.engine(.gigaam).set == "gigaam-v3-e2e-rnnt")
    // One FluidAudio pass is 15 s; 14.96 s is 187 encoder frames of 1280 samples, so nothing is cut twice.
    #expect(config.chunkPlan(.parakeet).maxSamples == 239_360)
    #expect(config.chunkPlan(.gigaam).maxSamples == 320_000)
    #expect(config.chunkPlan(.parakeet).quietWindow == 1_600 && config.chunkPlan(.parakeet).search == 128_000)
    #expect(config.minDecodeSamples(.parakeet) == 4_800, "FluidAudio rejects audio under 0.3 s")
    #expect(config.minDecodeSamples(.gigaam) == 4_000, "the shared minDecodeSeconds")
    #expect(config.threads == 4)
    #expect(config.lastWordSeconds == 0.25)
    #expect(config.engine(.gigaam).set == "gigaam-v3-e2e-rnnt" && config.engine(.gigaam).version == nil)
}

/// The Parakeet variant comes from the config: only `v3` and `ultra` are FluidAudio versions, and the version must
/// name a variant with a set.
@Test func theParakeetVariantComesFromTheConfig() throws {
    let config = try speechConfig()
    #expect(try ParakeetEngine.variant(config.withParakeet(version: "v3")) == (.v3, "parakeet-tdt-0.6b-v3-coreml"))
    #expect(try ParakeetEngine.variant(config.withParakeet(version: "ultra")) == (.ultra, "parakeet-ultra-coreml"))
    #expect(throws: SpeechError.loadFailed("engines.mac.parakeet.version names no entry of engines.mac.parakeetVariants")) {
        try ParakeetEngine.variant(config.withParakeet(version: "v2"))
    }
}

// spec: speech R1
@Test func threadsAreCappedByTheCpu() {
    #expect(threads(configured: 4, available: 8) == 4)
    #expect(threads(configured: 4, available: 2) == 2)
    #expect(threads(configured: 0, available: 2) == 1)
    #expect(threads(configured: 4, available: 0) == 1)
}

/// Every file each engine loads is a row, or a folder of rows, of `shared/config/models.json`, under its set, and
/// every row of the set is one the engine loads.
@Test func theEngineFilesAreInTheModelManifest() throws {
    let manifest = try modelManifest()
    let config = try speechConfig()
    for (version, variant) in config.engines.mac.parakeetVariants {
        let parakeet = manifest.files(of: variant.set).map(\.path)
        #expect(parakeet.count == (version == "v3" ? 21 : 18), "\(version) has \(parakeet.count) rows")
        for file in ParakeetEngine.files {
            #expect(parakeet.contains { $0 == file || $0.hasPrefix(file + "/") }, "\(version): \(file) has no row")
        }
        for path in parakeet {
            #expect(ParakeetEngine.files.contains { path == $0 || path.hasPrefix($0 + "/") }, "\(path) is a row the engine never loads")
        }
    }
    let files = TransducerFiles.gigaam
    #expect(manifest.files(of: try #require(config.engine(.gigaam).set)).map(\.path).sorted() == [files.decoder, files.encoder, files.joiner, files.tokens].sorted())
    #expect(manifest.files(of: "no-such-set").isEmpty)
}

// spec: speech R6
@Test func aSetIsPresentOnlyWithEveryFileAtItsManifestSize() throws {
    let tmp = try tempDir("present")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let manifest = try modelManifest()
    let config = try speechConfig()
    let set = try #require(config.parakeetVariant?.set)
    #expect(throws: SpeechError.modelMissing(set), "an empty folder") {
        try setDir(tmp, set: set, manifest: manifest)
    }
    try writeSet(set, in: tmp, manifest: manifest)
    #expect(try setDir(tmp, set: set, manifest: manifest).lastPathComponent == set)
    // A missing nested file.
    let weights = tmp.appending(path: set).appending(path: "Encoder.mlmodelc/weights/weight.bin")
    try FileManager.default.removeItem(at: weights)
    #expect(throws: SpeechError.modelMissing(set), "a missing nested file") { try setDir(tmp, set: set, manifest: manifest) }
    // The wrong size.
    try Data("x".utf8).write(to: weights)
    #expect(throws: SpeechError.modelMissing(set), "a wrong size") { try setDir(tmp, set: set, manifest: manifest) }
    // A folder in place of a file.
    try FileManager.default.removeItem(at: weights)
    try FileManager.default.createDirectory(at: weights, withIntermediateDirectories: true)
    #expect(throws: SpeechError.modelMissing(set), "a folder in place of a file") { try setDir(tmp, set: set, manifest: manifest) }
    #expect(throws: SpeechError.modelMissing("no-such-set"), "a set with no rows") {
        try setDir(tmp, set: "no-such-set", manifest: manifest)
    }
}

// spec: speech R6
@Test func missingModelIsModelMissing() throws {
    let tmp = try tempDir("missing")
    defer { try? FileManager.default.removeItem(at: tmp) }
    let config = try speechConfig()
    let manifest = try modelManifest()
    #expect(throws: SpeechError.modelMissing("gigaam-v3-e2e-rnnt")) {
        try SherpaTransducerEngine.gigaam(modelsDir: tmp, config: config, manifest: manifest)
    }
    #expect(throws: SpeechError.modelMissing("parakeet-tdt-0.6b-v3-coreml")) {
        try ParakeetEngine.load(modelsDir: tmp, config: config, manifest: manifest)
    }
    #expect(throws: SpeechError.modelMissing("parakeet-ultra-coreml")) {
        try ParakeetEngine.load(modelsDir: tmp, config: config.withParakeet(version: "ultra"), manifest: manifest)
    }
}

/// The link smoke test: the sherpa-onnx the XCFramework holds answers through its C API with the pinned version
/// of `shared/config/sherpa-onnx-mac.json`.
@Test func theLinkedSherpaOnnxIsThePinnedVersion() throws {
    struct Pin: Decodable {
        let version: String
    }
    let pin = try JSONDecoder().decode(Pin.self, from: Data(contentsOf: checkout.appending(path: "shared/config/sherpa-onnx-mac.json")))
    #expect(sherpaOnnxVersion() == pin.version, "run apps/mac/scripts/sherpa-xcframework.sh")
}

/// FluidAudio's logger is silenced before any FluidAudio call, and stays so.
@Test func fluidAudioLoggingIsSilenced() {
    ParakeetEngine.silenceFluidAudio()
    #expect(ParakeetEngine.fluidAudioIsSilenced)
}

/// An engine that answers from a closure and records where each chunk starts.
private struct FakeEngine: SpeechEngine {
    let chunkPlan: ChunkPlan
    let answer: @Sendable ([Float], Double) -> [TimedWord]?

    func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]? {
        answer(samples, offset)
    }
}

// spec: speech R3
@Test func transcribeSkipsSilentChunksAndFailsOnAFailedChunk() async throws {
    // 2 s chunks: speech, silence, speech.
    var samples = [Float](repeating: 0.1, count: 32_000)
    samples += [Float](repeating: 0, count: 32_000)
    samples += [Float](repeating: 0.1, count: 16_000)
    // No search before the limit, so the chunks fall exactly at 2 s and 4 s.
    let plan = ChunkPlan(maxSamples: 32_000, quietWindow: 1_600, search: 0)
    let engine = FakeEngine(chunkPlan: plan) { chunk, offset in
        [TimedWord(text: "\(chunk.count)", start: offset, end: offset + Double(chunk.count) / 16_000)]
    }
    let words = await transcribe(samples, with: engine)
    #expect(words?.map(\.text) == ["32000", "16000"], "the silent chunk is never decoded")
    #expect(words?.map(\.start) == [0, 4])
    let failing = FakeEngine(chunkPlan: plan) { _, offset in offset == 0 ? [] : nil }
    #expect(await transcribe(samples, with: failing) == nil, "a failed chunk fails the whole transcription")
    #expect(await transcribe([], with: failing) == [])
    // Through a reader: the same words, the audio read one chunk at a time and never whole, a short read an error.
    var reads: [Int] = []
    let through = try await transcribe(total: samples.count, with: engine) { offset, count in
        reads.append(count)
        return Array(samples[offset..<offset + count])
    }
    #expect(through == words)
    #expect(reads.allSatisfy { $0 <= 32_000 } && reads.count >= 3, "\(reads)")
    await #expect(throws: ShortReadError.self) {
        try await transcribe(total: samples.count, with: engine) { offset, count in Array(samples[offset..<offset + count / 2]) }
    }
    // A read that is whole while planning but short when the chunk is read again for decoding: no transcript.
    var calls: [Int: Int] = [:]
    let shrinking = try await transcribe(total: samples.count, with: engine) { offset, count in
        calls[offset, default: 0] += 1
        return Array(samples[offset..<offset + (calls[offset] == 1 ? count : count / 2)])
    }
    #expect(shrinking == nil, "a recording that shrank between planning and decoding gives nil")
}

// spec: speech R3
@Test func warmUpFailsWhenTheFirstDecodeGivesNoResult() async {
    let plan = ChunkPlan(maxSamples: 32_000, quietWindow: 1_600, search: 0)
    let ready = FakeEngine(chunkPlan: plan) { chunk, _ in [TimedWord(text: "\(chunk.count)", start: 0, end: 0)] }
    await #expect(throws: Never.self) { try await warmUp(ready) }
    let broken = FakeEngine(chunkPlan: plan) { _, _ in nil }
    await #expect(throws: SpeechError.loadFailed("the first decode gave no result")) { try await warmUp(broken) }
}
```

```swift
// The engine stage's accuracy (Mac design 4), as opt-in hardware tests: each loads a model from the models folder
// and reads a reference of the speech fixtures (docs/development/hardware-tests.md). They run only with
// DELIA_HW_TESTS=1 and are skipped otherwise. Timing, memory and energy come from delia-speech-bench, never from
// a test.

import DeliaAudio
import DeliaCore
import DeliaStore
import Foundation
import Testing
@testable import DeliaSpeech

private let environment = ProcessInfo.processInfo.environment
private let hardware = environment["DELIA_HW_TESTS"] == "1"
/// The speech fixtures. The path is joined, not written whole, because the family stays pending for the Mac until
/// plan 3 replays its diarization fixtures too; the fixtures check reads the whole name from a test only then.
private let fixtures = checkout.appending(path: "shared/fixtures").appending(path: "speech")

/// `DELIA_MODELS_DIR`, else `models/` in the data folder, whose identifier is the one in `shared/config/app.json`.
private func modelsDir() throws -> URL {
    if let dir = environment["DELIA_MODELS_DIR"], !dir.isEmpty {
        return URL(filePath: dir, directoryHint: .isDirectory)
    }
    struct App: Decodable {
        let identifier: String
    }
    let app = try JSONDecoder().decode(App.self, from: Data(contentsOf: checkout.appending(path: "shared/config/app.json")))
    return try DataDir.system(identifier: app.identifier).root.appending(path: "models", directoryHint: .isDirectory)
}

private func text(_ words: [TimedWord]) -> String {
    words.map(\.text).joined(separator: " ")
}

/// Transcribes the reference `name` with `engine`, prints the text and the rate, and returns the WER.
private func wer(_ name: String, with engine: some SpeechEngine) async throws -> Double {
    let samples = try readWav(fixtures.appending(path: name + ".wav"))
    let referenceText = try String(contentsOf: fixtures.appending(path: name + ".txt"), encoding: .utf8)
    let reference = normalizedWords(referenceText)
    try #require(!reference.isEmpty, "\(name).txt holds the reference")
    let words = try #require(await transcribe(samples, with: engine), "every chunk decodes")
    let errors = wordDistance(reference, normalizedWords(text(words)))
    let wer = Double(errors) / Double(reference.count)
    print(text(words))
    print("\(words.count) words, \(errors) errors against \(reference.count) reference words: WER \(String(format: "%.2f", wer * 100)) %")
    return wer
}

/// The Parakeet variants the gate compares: the keys of `engines.mac.parakeetVariants`, sorted.
private let variants = (try? speechConfig().engines.mac.parakeetVariants.keys.sorted()) ?? []

private func loadParakeet(_ version: String) throws -> ParakeetEngine {
    try ParakeetEngine.load(modelsDir: try modelsDir(), config: try speechConfig().withParakeet(version: version), manifest: try modelManifest())
}

/// The word-time fixture, read strictly: a key the format does not define is an error, and so is an empty list.
private struct WordFixture: Decodable {
    struct Word: Decodable {
        let text: String
        let startMs: Int
        let endMs: Int

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: Key.self)
            try c.rejectUnknownKeys(["text", "startMs", "endMs"])
            text = try c.decode(String.self, forKey: "text")
            startMs = try c.decode(Int.self, forKey: "startMs")
            endMs = try c.decode(Int.self, forKey: "endMs")
        }
    }
    let source: String
    let words: [Word]

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        try c.rejectUnknownKeys(["source", "words"])
        source = try c.decode(String.self, forKey: "source")
        words = try c.decode([Word].self, forKey: "words")
        guard !words.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: "words", in: c, debugDescription: "no words")
        }
    }
}

/// A coding key for any name, so a decoder can list every key an object holds.
private struct Key: CodingKey, ExpressibleByStringLiteral {
    let stringValue: String
    init(stringValue: String) { self.stringValue = stringValue }
    init(stringLiteral value: String) { stringValue = value }
    var intValue: Int? { nil }
    init?(intValue: Int) { nil }
}

extension KeyedDecodingContainer<Key> {
    fileprivate func rejectUnknownKeys(_ defined: Set<String>) throws {
        if let key = allKeys.first(where: { !defined.contains($0.stringValue) }) {
            throw DecodingError.dataCorruptedError(forKey: key, in: self, debugDescription: "unknown key \(key.stringValue)")
        }
    }
}

/// One at a time: two Core ML loads at once would share the machine.
@Suite(.serialized)
struct HardwareTests {
    // spec: speech R7
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and transcribes the 47 s English reference; DELIA_HW_TESTS=1"), arguments: variants)
    func parakeetReadsTheReference(version: String) async throws {
        print("Parakeet \(version):")
        let wer = try await wer("librispeech-6930-75918", with: try loadParakeet(version))
        #expect(wer <= 0.06, "\(version): WER \(wer * 100) % is over 6 %")
    }

    // spec: speech R9
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and transcribes the 40 s Russian reference, for the gate's Russian rule; DELIA_HW_TESTS=1"), arguments: variants)
    func parakeetReadsTheRussianReference(version: String) async throws {
        print("Parakeet \(version):")
        let wer = try await wer("fleurs-ru", with: try loadParakeet(version))
        let russian = ProcessInfo.processInfo.environment["DELIA_RUSSIAN_ENGINE"] ?? "pending"
        #expect(["pending", "parakeet", "gigaam"].contains(russian), "the evidence index supplies the Russian branch")
        if russian == "parakeet" {
            #expect(wer <= 0.12, "\(version): WER \(wer * 100) % is over 12 %")
        }
    }

    // spec: speech R10
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and transcribes the 38 s Spanish reference; DELIA_HW_TESTS=1"), arguments: variants)
    func parakeetReadsTheSpanishReference(version: String) async throws {
        let reference = normalizedWords(try String(contentsOf: fixtures.appending(path: "fleurs-es.txt"), encoding: .utf8))
        #expect(reference.count == 52 && reference.first == "esto" && reference.last == "m", "the Spanish reference as built")
        print("Parakeet \(version):")
        let wer = try await wer("fleurs-es", with: try loadParakeet(version))
        #expect(wer <= 0.10, "\(version): WER \(wer * 100) % is over 10 %")
    }

    // spec: speech R9
    @Test(.enabled(if: hardware, "loads the GigaAM model and transcribes the 40 s Russian reference on the CPU; DELIA_HW_TESTS=1"))
    func gigaamReadsTheRussianReference() async throws {
        let engine = try SherpaTransducerEngine.gigaam(modelsDir: try modelsDir(), config: try speechConfig(), manifest: try modelManifest())
        let wer = try await wer("fleurs-ru", with: engine)
        #expect(wer <= 0.12, "WER \(wer * 100) % is over 12 %")
    }

    // spec: speech R11
    @Test(.enabled(if: hardware, "loads each Parakeet Core ML variant and checks the word times of the English reference; DELIA_HW_TESTS=1"), arguments: variants)
    func parakeetTimesTheWords(version: String) async throws {
        let fixture = try JSONDecoder().decode(WordFixture.self, from: Data(contentsOf: fixtures.appending(path: "librispeech-6930-75918.words.json")))
        let reference = fixture.words.map { (text: normalizedWords($0.text).joined(), start: Double($0.startMs) / 1000) }
        #expect(reference.count == 126 && reference.first?.text == "concord" && reference.last?.text == "france", "the fixture as built")
        let samples = try readWav(fixtures.appending(path: "librispeech-6930-75918.wav"))
        let words = try #require(await transcribe(samples, with: try loadParakeet(version)), "every chunk decodes")
        // Each decoded word is matched to the next reference word with the same text, looking at most three words
        // ahead, so an inserted or missed word moves the match on instead of losing the rest.
        var next = 0
        var matched = 0
        var within = 0
        var worst = 0.0
        for word in words {
            let text = normalizedWords(word.text).joined()
            guard !text.isEmpty, let k = (next..<min(next + 4, reference.count)).first(where: { reference[$0].text == text }) else { continue }
            matched += 1
            let off = abs(word.start - reference[k].start)
            worst = max(worst, off)
            if off <= 0.5 {
                within += 1
            }
            next = k + 1
        }
        for (a, b) in zip(words, words.dropFirst()) {
            #expect(a.start <= a.end && a.end <= b.start + 1e-9, "words are in order: \(a) then \(b)")
        }
        #expect(words.last.map { $0.end <= seconds(samples.count) + 1e-9 } == true, "the last word ends within the audio")
        print("Parakeet \(version): \(matched) of \(reference.count) reference words matched, \(within) within 0.5 s, worst \(String(format: "%.2f", worst)) s")
        #expect(matched * 10 >= reference.count * 9, "at least 90 % of the reference words are found in order")
        #expect(within == matched, "every matched word starts within 0.5 s of the reference")
    }
}
```

```swift
// delia-speech-bench: the engine stage's measurements (Mac design 4, 7), one run per process, written as JSON.
// It never ships: the app does not link it, and the sherpa Parakeet benchmark adapter lives only here. Built in
// Release and run as the binary, so no test host, no rebuild and no Debug code is measured
// (docs/development/hardware-tests.md).
//
// delia-speech-bench <engine> <mode> <wav> <models folder> <checkout> <output.json> [--reference <txt>] [--hour] [--variant <v3|ultra>]
//   engine: parakeet-coreml | parakeet-sherpa | gigaam
//   mode:   transcribe   load the engine, warm it up, transcribe the WAV through a reader, one chunk in memory
//           load         load the engine twice and warm it up after each load, nothing else
//           placement    for parakeet-coreml: the preferred compute device of each operation of each model
// Every path is absolute. An hour run (`--hour`) refuses a WAV shorter than 3,600 s. A run that fails writes no
// JSON and exits 1. The work runs in one detached task at the `.utility` priority of the run after Stop
// (Mac design 4); nothing awaits it, so nothing can raise its priority, and the JSON records the priority seen
// while decoding, which must be utility.

import CoreML
import Darwin
import DeliaAudio
import DeliaCore
import DeliaSpeech
import Foundation

struct BenchError: Error, CustomStringConvertible {
    let description: String
}

/// The process's memory footprint in bytes, as Activity Monitor counts it: `phys_footprint` now and its lifetime
/// peak, from `proc_pid_rusage`.
func footprint() throws -> (now: UInt64, peak: UInt64) {
    var info = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    guard ok == 0 else { throw BenchError(description: "proc_pid_rusage failed; no memory numbers") }
    return (info.ri_phys_footprint, info.ri_lifetime_max_phys_footprint)
}

/// The process's CPU time so far, user plus system, in seconds, from `getrusage`.
func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
    return seconds(usage.ru_utime) + seconds(usage.ru_stime)
}

/// Swap in use in bytes, from `sysctl vm.swapusage`; a failed read fails the run.
func swapUsed(read: (UnsafeMutableRawPointer, UnsafeMutablePointer<Int>) -> Int32 = { sysctlbyname("vm.swapusage", $0, $1, nil, 0) }) throws -> UInt64 {
    var usage = xsw_usage()
    var size = MemoryLayout<xsw_usage>.size
    guard withUnsafeMutablePointer(to: &usage, { read($0, &size) }) == 0, size == MemoryLayout<xsw_usage>.size else {
        throw BenchError(description: "sysctl vm.swapusage failed; no swap numbers")
    }
    return usage.xsu_used
}

/// The priority the current task runs at: the QoS class of the thread and Swift's task priority. The measurement
/// is valid only at utility.
func priority() -> (qos: String, task: String) {
    let qos: String = switch qos_class_self() {
    case QOS_CLASS_USER_INTERACTIVE: "userInteractive"
    case QOS_CLASS_USER_INITIATED: "userInitiated"
    case QOS_CLASS_DEFAULT: "default"
    case QOS_CLASS_UTILITY: "utility"
    case QOS_CLASS_BACKGROUND: "background"
    default: "unspecified"
    }
    let task: String = switch Task.currentPriority {
    case .userInitiated: "userInitiated"
    case .utility: "utility"
    case .background: "background"
    default: "other(\(Task.currentPriority.rawValue))"
    }
    return (qos, task)
}

func now() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1e9
}

/// The sherpa Parakeet benchmark adapter: the Windows set through sherpa-onnx with the Windows 28 s chunks, built
/// for the energy comparison only.
func sherpaParakeet(modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) throws -> SherpaTransducerEngine {
    try SherpaTransducerEngine(
        modelsDir: modelsDir, set: "parakeet-tdt-0.6b-v3-int8", manifest: manifest,
        files: TransducerFiles(encoder: "encoder.int8.onnx", decoder: "decoder.int8.onnx", joiner: "joiner.int8.onnx", tokens: "tokens.txt"),
        threads: config.threads,
        chunkPlan: ChunkPlan(maxSamples: samples(28), quietWindow: samples(config.cut.quietWindowSeconds), search: samples(config.cut.searchSeconds)),
        minDecodeSamples: samples(config.minDecodeSeconds), lastWord: config.lastWordSeconds)
}

func load(_ engine: String, modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) throws -> any SpeechEngine {
    switch engine {
    case "parakeet-coreml": try ParakeetEngine.load(modelsDir: modelsDir, config: config, manifest: manifest)
    case "parakeet-sherpa": try sherpaParakeet(modelsDir: modelsDir, config: config, manifest: manifest)
    case "gigaam": try SherpaTransducerEngine.gigaam(modelsDir: modelsDir, config: config, manifest: manifest)
    default: throw BenchError(description: "the engine is parakeet-coreml, parakeet-sherpa or gigaam, not \(engine)")
    }
}

/// Loads the engine and warms it up: the load time, and the time until the first decode answers, which is when a
/// live transcript could start (first-decode readiness). A first decode that gives no result fails the run.
func loadAndWarm(_ engine: String, modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) async throws
    -> (engine: any SpeechEngine, loadSeconds: Double, readySeconds: Double)
{
    let started = now()
    let loaded = try load(engine, modelsDir: modelsDir, config: config, manifest: manifest)
    let loadSeconds = now() - started
    try await warmUp(loaded)
    return (loaded, loadSeconds, now() - started)
}

/// Per Parakeet Core ML model, from `MLComputePlan` with the compute units FluidAudio's `loadLocal` gives it (the
/// preprocessor CPU only, the rest CPU and Neural Engine): the operations with a preferred device, the share of
/// those on each device in percent, and the unassigned operations (constants and the like) counted apart.
func placement(modelsDir: URL, config: SpeechConfig) async throws -> [String: Any] {
    var out: [String: Any] = [:]
    for file in ParakeetEngine.files where file.hasSuffix(".mlmodelc") {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = file == "Preprocessor.mlmodelc" ? .cpuOnly : .cpuAndNeuralEngine
        guard let set = config.parakeetVariant?.set else { throw BenchError(description: "no Parakeet variant") }
        let url = modelsDir.appending(path: set).appending(path: file)
        let plan = try await MLComputePlan.load(contentsOf: url, configuration: configuration)
        guard case .program(let program) = plan.modelStructure else {
            throw BenchError(description: "\(file) is not an ML program; MLComputePlan gives no placement for it: use the Instruments Core ML template (docs/development/hardware-tests.md)")
        }
        var counts = ["neuralEngine": 0, "gpu": 0, "cpu": 0]
        var unassigned = 0
        for (_, function) in program.functions {
            for operation in function.block.operations {
                switch plan.deviceUsage(for: operation)?.preferred {
                case .cpu: counts["cpu"]! += 1
                case .gpu: counts["gpu"]! += 1
                case .neuralEngine: counts["neuralEngine"]! += 1
                default: unassigned += 1
                }
            }
        }
        let assigned = counts.values.reduce(0, +)
        var percent: [String: Double] = [:]
        for (device, n) in counts {
            percent[device] = assigned == 0 ? 0 : (Double(n) * 1000 / Double(assigned)).rounded() / 10
        }
        out[file] = ["assignedOperations": assigned, "unassignedOperations": unassigned, "operations": counts, "percentOfAssigned": percent] as [String: Any]
    }
    return out
}

func run() async throws {
    // The raw arguments first: a path that is not absolute is refused before any URL is made.
    var arguments = Array(CommandLine.arguments.dropFirst())
    var energyReady: String?
    if let i = arguments.firstIndex(of: "--energy-ready") {
        guard i + 1 < arguments.count else { throw BenchError(description: "--energy-ready needs an absolute path") }
        energyReady = arguments[i + 1]
        arguments.removeSubrange(i...i + 1)
    }
    var referencePath: String?
    var variant: String?
    var hour = false
    if let i = arguments.firstIndex(of: "--variant") {
        guard i + 1 < arguments.count else { throw BenchError(description: "--variant needs v3 or ultra") }
        variant = arguments[i + 1]
        arguments.removeSubrange(i...i + 1)
    }
    if let i = arguments.firstIndex(of: "--reference") {
        guard i + 1 < arguments.count else { throw BenchError(description: "--reference needs a path") }
        referencePath = arguments[i + 1]
        arguments.removeSubrange(i...i + 1)
    }
    if let i = arguments.firstIndex(of: "--hour") {
        hour = true
        arguments.remove(at: i)
    }
    guard arguments.count == 6 else {
        throw BenchError(description: "delia-speech-bench <engine> <mode> <wav> <models folder> <checkout> <output.json> [--reference <txt>] [--hour] [--variant <v3|ultra>]")
    }
    let (engine, mode) = (arguments[0], arguments[1])
    for path in arguments[2...5] + (referencePath.map { [$0] } ?? []) + (energyReady.map { [$0] } ?? []) where !path.hasPrefix("/") {
        throw BenchError(description: "every path is absolute: \(path)")
    }
    let (wav, modelsDir, checkout, output) = (URL(filePath: arguments[2]), URL(filePath: arguments[3]), URL(filePath: arguments[4]), URL(filePath: arguments[5]))
    var config = try SpeechConfig(json: Data(contentsOf: checkout.appending(path: "shared/config/speech.json")))
    if let variant {
        config = config.withParakeet(version: variant)
    }
    guard let parakeet = config.parakeetVariant else { throw BenchError(description: "the Parakeet variant must be v3 or ultra") }
    let manifest = try ModelManifest(json: Data(contentsOf: checkout.appending(path: "shared/config/models-mac.json")))

    var result: [String: Any] = [
        "engine": engine, "mode": mode, "parakeetVariant": parakeet.version, "wav": wav.path(percentEncoded: false), "footprintSource": "phys_footprint",
        "swapUsedBefore": try swapUsed(), "date": ISO8601DateFormatter().string(from: Date()),
    ]
    let wallStart = now()
    switch mode {
    case "transcribe":
        let total = try wavSampleCount(wav)
        if hour && seconds(total) < 3600 {
            throw BenchError(description: "the hour run needs at least 3600 s of audio; the WAV holds \(seconds(total)) s")
        }
        let loaded = try await loadAndWarm(engine, modelsDir: modelsDir, config: config, manifest: manifest)
        let decodeStart = now()
        let cpuStart = cpuSeconds()
        var seen: (qos: String, task: String)?
        guard let words = try await transcribe(total: total, with: loaded.engine, read: { offset, count in
            // The priority seen while the audio is read for decoding, on the task that decodes.
            seen = priority()
            return try readWav(wav, offset: offset, count: count)
        })
        else { throw BenchError(description: "a chunk gave no result") }
        let decodeSeconds = now() - decodeStart
        guard let seen, seen.qos == "utility", seen.task == "utility" else {
            throw BenchError(description: "the decode ran at \(String(describing: seen)), not at utility; the measurement is invalid")
        }
        result["priority"] = ["qos": seen.qos, "task": seen.task]
        result["audioSeconds"] = seconds(total)
        result["loadSeconds"] = loaded.loadSeconds
        result["readySeconds"] = loaded.readySeconds
        result["decodeSeconds"] = decodeSeconds
        result["decodeCpuSeconds"] = cpuSeconds() - cpuStart
        result["realTimeFactor"] = seconds(total) / decodeSeconds
        result["words"] = words.count
        if let referencePath {
            let expected = normalizedWords(try String(contentsOf: URL(filePath: referencePath), encoding: .utf8))
            guard !expected.isEmpty else { throw BenchError(description: "the reference holds no words") }
            let errors = wordDistance(expected, normalizedWords(words.map(\.text).joined(separator: " ")))
            result["referenceWords"] = expected.count
            result["wordErrors"] = errors
            result["wer"] = Double(errors) / Double(expected.count)
        }
    case "load":
        let first = try await loadAndWarm(engine, modelsDir: modelsDir, config: config, manifest: manifest)
        let second = try await loadAndWarm(engine, modelsDir: modelsDir, config: config, manifest: manifest)
        let seen = priority()
        guard seen.qos == "utility", seen.task == "utility" else {
            throw BenchError(description: "the loads ran at \(seen), not at utility; the measurement is invalid")
        }
        result["priority"] = ["qos": seen.qos, "task": seen.task]
        result["loadSeconds"] = first.loadSeconds
        result["readySeconds"] = first.readySeconds
        result["secondLoadSeconds"] = second.loadSeconds
        result["secondReadySeconds"] = second.readySeconds
    case "placement":
        guard engine == "parakeet-coreml" else { throw BenchError(description: "placement is for parakeet-coreml") }
        result["placement"] = try await placement(modelsDir: modelsDir, config: config)
    default:
        throw BenchError(description: "the mode is transcribe, load or placement, not \(mode)")
    }
    let memory = try footprint()
    result["wallSeconds"] = now() - wallStart
    result["cpuSeconds"] = cpuSeconds()
    result["peakFootprintBytes"] = memory.peak
    result["footprintBytes"] = memory.now
    result["swapUsedAfter"] = try swapUsed()
    let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
    // Flush the result before reporting completion. Keep this PID alive for the terminal sample.
    FileHandle.standardOutput.write(data + Data("\n".utf8))
    if let energyReady {
        try Data("ready\n".utf8).write(to: URL(filePath: energyReady), options: .atomic)
        guard readLine() == "sampled" else {
            throw BenchError(description: "no terminal-sample acknowledgement; no measurement")
        }
    }
    try (data + Data("\n".utf8)).write(to: output, options: .atomic)
}

// A synchronous entry: the work runs in one detached utility task that nothing awaits, so no task can escalate its
// priority, and the process exits from inside it. `dispatchMain()` parks the main thread.
Task.detached(priority: .utility) {
    do {
        try await run()
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("delia-speech-bench: \(error)\n".utf8))
        exit(1)
    }
}
dispatchMain()
```

  `apps/mac/Packages/DeliaKit/Package.swift` becomes:

```swift
// swift-tools-version: 6.4
// The Mac modules with I/O, one target each; the target dependencies are the module rules of
// docs/architecture/overview.md.
import PackageDescription

let package = Package(
    name: "DeliaKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "DeliaStore", targets: ["DeliaStore"]),
        .library(name: "DeliaAudio", targets: ["DeliaAudio"]),
        .library(name: "DeliaSpeech", targets: ["DeliaSpeech"]),
        // The engine stage's measurements; never linked by the app.
        .executable(name: "delia-speech-bench", targets: ["DeliaSpeechBench"]),
    ],
    dependencies: [
        .package(path: "../DeliaCore"),
        // Pinned exactly (docs/architecture/dependencies.md). No trait: Parakeet only, without FluidAudio's TTS,
        // diarizer and text normalization.
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.2", traits: []),
    ],
    targets: [
        .target(name: "DeliaStore", dependencies: ["DeliaCore"]),
        .target(name: "DeliaAudio", dependencies: ["DeliaCore"]),
        // sherpa-onnx's static archives as one XCFramework, built into the git-ignored Vendor folder by
        // apps/mac/scripts/sherpa-xcframework.sh (docs/operations/build.md).
        .binaryTarget(name: "SherpaOnnx", path: "../../Vendor/SherpaOnnx.xcframework"),
        .target(
            name: "DeliaSpeech",
            dependencies: ["DeliaCore", "SherpaOnnx", .product(name: "FluidAudio", package: "FluidAudio")],
            linkerSettings: [.linkedLibrary("c++")]),
        .executableTarget(name: "DeliaSpeechBench", dependencies: ["DeliaSpeech", "DeliaAudio", "DeliaCore"]),
        .testTarget(name: "DeliaStoreTests", dependencies: ["DeliaStore", "DeliaCore"]),
        .testTarget(name: "DeliaAudioTests", dependencies: ["DeliaAudio"]),
        // The speech tests read the references as a recording's WAV is read and find the models folder, as the
        // Windows crate's dev-dependencies do; the app never links speech to audio or store this way.
        .testTarget(name: "DeliaSpeechTests", dependencies: ["DeliaSpeech", "DeliaAudio", "DeliaStore", "DeliaCore"]),
        .testTarget(name: "DeliaSpeechBenchTests", dependencies: ["DeliaSpeechBench"]),
    ]
)
```

  (the merged archive is C++, so the target that links it links `libc++`). Run `swift test --package-path apps/mac/Packages/DeliaKit`. Expected: the build fails with `error: cannot find 'SherpaTransducerEngine' in scope`, `error: cannot find 'TransducerFiles' in scope` and `error: cannot find 'sherpaOnnxVersion' in scope`.
- [ ] **Step 2: Implement.** `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/SherpaEngine.swift`:

```swift
// A sherpa-onnx `nemo_transducer` recognizer on the CPU (docs/specs/speech.md R1, R6, R8): GigaAM in the app.

import DeliaCore
import Foundation
import SherpaOnnx
import os

private let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "", category: "speech")

/// The version of the sherpa-onnx library linked in, as it reports it: the link smoke test compares it with the
/// pin in `shared/config/sherpa-onnx-mac.json`.
public func sherpaOnnxVersion() -> String {
    String(cString: SherpaOnnxGetVersionStr())
}

/// The four files of a transducer set, as sherpa-onnx's `nemo_transducer` takes them.
public struct TransducerFiles: Sendable {
    public let encoder: String
    public let decoder: String
    public let joiner: String
    public let tokens: String

    public init(encoder: String, decoder: String, joiner: String, tokens: String) {
        self.encoder = encoder
        self.decoder = decoder
        self.joiner = joiner
        self.tokens = tokens
    }

    /// GigaAM v3 e2e: the decoder and joiner ship unquantized (R8).
    public static let gigaam = TransducerFiles(
        encoder: "encoder.int8.onnx", decoder: "decoder.onnx", joiner: "joiner.onnx", tokens: "tokens.txt")
}

/// The recognizer handle, destroyed with its last owner; an actor cannot free a pointer in its own deinit.
private final class Recognizer: @unchecked Sendable {
    let pointer: OpaquePointer

    init(_ pointer: OpaquePointer) {
        self.pointer = pointer
    }

    deinit {
        SherpaOnnxDestroyOfflineRecognizer(pointer)
    }
}

public actor SherpaTransducerEngine: SpeechEngine {
    public nonisolated let chunkPlan: ChunkPlan
    private let minDecodeSamples: Int
    private let lastWord: Double
    private let recognizer: Recognizer

    /// GigaAM from `modelsDir/<set>/`, on the CPU with the configured threads (R1, R6, R8).
    public static func gigaam(modelsDir: URL, config: SpeechConfig, manifest: ModelManifest) throws(SpeechError)
        -> SherpaTransducerEngine
    {
        guard let set = config.engine(.gigaam).set else { throw SpeechError.loadFailed("engines.mac.gigaam.set is missing") }
        return try SherpaTransducerEngine(
            modelsDir: modelsDir, set: set, manifest: manifest, files: .gigaam,
            threads: config.threads, chunkPlan: config.chunkPlan(.gigaam), minDecodeSamples: config.minDecodeSamples(.gigaam),
            lastWord: config.lastWordSeconds)
    }

    /// A `nemo_transducer` recognizer from `modelsDir/<set>/`, after the set's presence check (R1, R6). `threads` is
    /// capped by the logical processors.
    public init(
        modelsDir: URL, set: String, manifest: ModelManifest, files: TransducerFiles, threads: Int, chunkPlan: ChunkPlan,
        minDecodeSamples: Int, lastWord: Double
    ) throws(SpeechError) {
        let dir = try setDir(modelsDir, set: set, manifest: manifest)
        func path(_ file: String) -> UnsafeMutablePointer<CChar> {
            strdup(dir.appending(path: file).path(percentEncoded: false))
        }
        // sherpa-onnx copies the strings while it creates the recognizer, so they are freed right after.
        let strings = [
            path(files.encoder), path(files.decoder), path(files.joiner), path(files.tokens),
            strdup("nemo_transducer"), strdup("cpu"), strdup("greedy_search"),
        ]
        defer { strings.forEach { free($0) } }
        var config = SherpaOnnxOfflineRecognizerConfig()
        config.model_config.transducer.encoder = UnsafePointer(strings[0])
        config.model_config.transducer.decoder = UnsafePointer(strings[1])
        config.model_config.transducer.joiner = UnsafePointer(strings[2])
        config.model_config.tokens = UnsafePointer(strings[3])
        config.model_config.model_type = UnsafePointer(strings[4])
        config.model_config.provider = UnsafePointer(strings[5])
        config.model_config.num_threads = Int32(DeliaSpeech.threads(configured: threads, available: ProcessInfo.processInfo.activeProcessorCount))
        config.decoding_method = UnsafePointer(strings[6])
        guard let recognizer = SherpaOnnxCreateOfflineRecognizer(&config) else {
            // sherpa-onnx gives no reason, so the reason names the model folder (R6).
            throw .loadFailed("sherpa-onnx could not create the recognizer from \(dir.path(percentEncoded: false))")
        }
        self.recognizer = Recognizer(recognizer)
        self.chunkPlan = chunkPlan
        self.minDecodeSamples = minDecodeSamples
        self.lastWord = lastWord
    }

    public func decode(_ samples: [Float], at offset: Double) async -> [TimedWord]? {
        let stream = SherpaOnnxCreateOfflineStream(recognizer.pointer)
        defer { SherpaOnnxDestroyOfflineStream(stream) }
        let input = padded(samples, to: minDecodeSamples)
        input.withUnsafeBufferPointer {
            SherpaOnnxAcceptWaveformOffline(stream, Int32(sampleRate), $0.baseAddress, Int32($0.count))
        }
        SherpaOnnxDecodeOfflineStream(recognizer.pointer, stream)
        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else {
            log.error("sherpa-onnx gave no result for a chunk")
            return nil
        }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
        let count = Int(result.pointee.count)
        var tokens: [String] = []
        var times: [Double] = []
        for i in 0..<count {
            tokens.append(String(cString: result.pointee.tokens_arr[i]!))
            times.append(result.pointee.timestamps == nil ? 0 : Double(result.pointee.timestamps[i]))
        }
        // The real length, not the padded one: no word starts or ends after the audio does.
        return wordsFromTokens(tokens, times: times, offset: offset, length: seconds(samples.count), lastWord: lastWord)
    }
}
```

- [ ] **Step 3: Run them; they pass.** `swift test --package-path apps/mac/Packages/DeliaKit`. Expected: the speech run prints `✔ Test run with 15 tests in 1 suite passed` (5 hardware tests skipped), `theLinkedSherpaOnnxIsThePinnedVersion` among them, and the bench run `✔ Test run with 2 tests`. Then `apps/mac/scripts/check-all.sh` exits 0: the link smoke test now runs in it. After the implementation commit in Step 3a, with `DELIA_HW_TESTS=1 DELIA_RUSSIAN_ENGINE=gigaam`, `gigaamReadsTheRussianReference` prints `60 words, 2 errors against 60 reference words: WER 3.33 %` on the owner's Mac (2026-11-04).
  - Prove the smoke test bites: change `"version": "2.0.1"` in `shared/config/sherpa-onnx-mac.json` to `"2.0.0"` and run `swift test --package-path apps/mac/Packages/DeliaKit --filter theLinkedSherpaOnnxIsThePinnedVersion`. Expected: `Expectation failed: sherpaOnnxVersion() == pin.version … run apps/mac/scripts/sherpa-xcframework.sh`. Undo with `git checkout -- shared/config/sherpa-onnx-mac.json`.
- [ ] **Step 3a: Commit the implementation and command docs.** Write Step 5's behaviour and command docs now, regenerate the index and run the checks. Preserve Task 8's meeting modes and Task 10's handshake when applying this task's source listings. Commit with the message `Add GigaAM through sherpa-onnx on the Mac with a link smoke test and the sherpa benchmark adapter`. Push. Require a clean tree. Read the evidence index, set the new full tested SHA and its `$gate` folder, and rebuild the bench in Release. Run the Russian accuracy test with `DELIA_RUSSIAN_ENGINE=gigaam`; R9 must pass. Record its artifact and SHA.
- [ ] **Step 4: Measure the sherpa engines,** as Task 8 measured Parakeet, under this new tested SHA. Add the GigaAM production run on the same Russian meeting items with `--manifest`, and compare it with the wheel reference; investigate a material disagreement before accepting the branch. Add every artifact to the evidence index. The single-file runs:

```
"$bench" gigaam load "$root/shared/fixtures/speech/fleurs-ru.wav" "$models" "$root" "$gate/gigaam-load.json"
"$bench" parakeet-sherpa load "$root/shared/fixtures/speech/librispeech-6930-75918.wav" "$models" "$root" "$gate/parakeet-sherpa-load.json"
"$bench" gigaam transcribe "$root/shared/fixtures/speech/fleurs-ru.wav" "$models" "$root" "$gate/gigaam-fleurs-ru.json" --reference "$root/shared/fixtures/speech/fleurs-ru.txt"
"$bench" parakeet-sherpa transcribe "$root/shared/fixtures/speech/librispeech-6930-75918.wav" "$models" "$root" "$gate/parakeet-sherpa-librispeech-6930-75918.json" --reference "$root/shared/fixtures/speech/librispeech-6930-75918.txt"
for run in 1 2 3; do "$bench" gigaam transcribe "$root/_prive/hour/russian-hour.wav" "$models" "$root" "$gate/gigaam-ru-hour-run$run.json" --hour; done
for run in 1 2 3; do "$bench" parakeet-sherpa transcribe "$root/_prive/hour/english-hour.wav" "$models" "$root" "$gate/parakeet-sherpa-en-hour-run$run.json" --hour; done
```

  Expected: JSON for each; the sherpa Parakeet `wer` at most 0.06. On the owner's Mac on 2026-11-04 GigaAM gave `wer` 0.033 at 15.7 × real time with a 383 MB peak on the reference. These commands join `docs/development/hardware-tests.md` in Step 5 as the second-branch runs.
- [ ] **Step 5: Write the docs.**
  - `docs/architecture/overview.md`: in the `DeliaSpeech` sentence, after `(`Engine.swift`)` add `, and GigaAM through sherpa-onnx's C API on the CPU (`SherpaEngine.swift`), with the words timed by `DeliaCore`'s R5 over the tokens' start times`. In Dependency rules, the Mac line's `No Mac target uses a third-party package yet.` becomes `` `DeliaSpeech` alone links a library: the `SherpaOnnx` binary target, the git-ignored `Vendor/SherpaOnnx.xcframework` that `apps/mac/scripts/sherpa-xcframework.sh` builds ([Build](../operations/build.md)); its test `theLinkedSherpaOnnxIsThePinnedVersion` is the link smoke test `check-all.sh` runs. ``
  - `docs/architecture/dependencies.md`, after the `sherpa-onnx static archive (Mac)` row:

```markdown
| sherpa-onnx (Mac) | 2.0.1 | `DeliaSpeech` calls the C API of the XCFramework above directly from Swift (`import SherpaOnnx`), for GigaAM as a `nemo_transducer` on the CPU, and links `libc++` for it. No Swift wrapper package: the C API is small and a wrapper would be another pin. The test `theLinkedSherpaOnnxIsThePinnedVersion` checks the linked version against `shared/config/sherpa-onnx-mac.json`. | 2026-11-04 |
```

  - `docs/specs/speech.md`, in the Mac `DeliaKit` Code line, after `in `Engine.swift`` add `, GigaAM through sherpa-onnx (R1, R8) in `SherpaEngine.swift``.
  - `python3 tools/delia.py docs --write && python3 tools/delia.py check`. Expected: exit 0.
  - `docs/development/hardware-tests.md`: after the engine stage's runs block, add the Step 4 block under the sentence `When the gate's Russian rule kept GigaAM, the sherpa engines are measured the same way:`; in the table, add the row `| `gigaamReadsTheRussianReference` in `DeliaSpeechTests` | Only where the gate kept GigaAM: loads it through sherpa-onnx and transcribes `shared/fixtures/speech/fleurs-ru.wav` (40 s) on the CPU; at most 12 % ([Speech to text](../specs/speech.md) R9). | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter gigaamReadsTheRussianReference` |`.
- [ ] **Step 6: Commit the measured results separately.** Message: `Record the Mac sherpa speech measurements`. Push.

### Task 10 [Mac] + [Owner]: Energy per hour of audio, and the baseline

**Rules for this task:** energy is the median of three bench runs per engine and variant on battery, each with its own 60 s quiet baseline taken right before it and subtracted, sampled by `powermetrics --samplers cpu_power,gpu_power,ane_power,tasks --show-process-samp-norm -b 0 -i 0`; the script requests samples about one second apart and awaits each complete sample, so a periodic timer cannot race the terminal request; the bench flushes its result, writes its ready file and blocks on a FIFO; the script requests the terminal sample with `SIGINFO`, waits for the complete tasks and power sample, then acknowledges the bench and checks its exit status before accepting the capture; the sampler is cleaned up on every exit path, a failed bench run included; `powermetrics` needs root, so the owner runs `sudo -v` first and the script only ever calls `sudo -n`; the parser lives in `tools/delialib/energy.py`, reached through `python3 tools/delia.py energy`, tested failing-first against powermetrics-format text with a partial last interval, a failed run with a bench row, a zero `samp ms/s` row, an incomplete terminal sample and a missing subsystem; it reads the `samp ms/s` column, not the preceding `CPU ms/s` column, and integrates power over each sample's actual elapsed time, the last partial sample included, names the baseline it subtracted, and fails when a capture has no sample, a subsystem is missing or the bench's row is missing from the `tasks` sampler; every capture is named by engine, variant and run and nothing is overwritten across engines; the baseline goes into `docs/platforms/mac.md` with each tested SHA and swap stated; the sherpa engines are measured only where Task 9 ran.

**Files:**
- Create: `tools/delialib/energy.py`, `tools/tests/test_energy.py`, `apps/mac/scripts/speech-energy.sh`
- Modify: `tools/delia.py`, `docs/development/tools.md`, `docs/development/hardware-tests.md`, `docs/platforms/mac.md`, `docs/README.md` (generated).

**Interfaces:**
- **Consumes:** Task 8 (`delia-speech-bench`, the hour WAVs and `_prive/gate/evidence.json`), Task 9 only on the later GigaAM pass; `powermetrics`. Read and validate the index first. The first pass measures only Core ML before selection; the second adds sherpa only after the recorded Russian decision.
- **Produces:**

```python
energy.parse(text) -> ({subsystem: joules}, elapsed seconds, {process: cpu seconds})   # ValueError on a bad capture
energy.report(run_path, baseline_path, process="delia-speech-bench") -> (lines, errors)     # names the baseline
energy.medians(pairs, process="delia-speech-bench") -> (lines, errors)                      # [(run, its baseline), ...]
```

  the command `python3 tools/delia.py energy <run capture> <its baseline> [<run> <baseline>...]`, and `apps/mac/scripts/speech-energy.sh <engine> <hour.wav> [models folder]` with `engine` `parakeet-coreml-v3`, `parakeet-coreml-ultra`, `parakeet-sherpa` or `gigaam`, which writes, under `_prive/gate/<full tested SHA>/`, `baseline-<engine>-run<n>.txt`, `powermetrics-<engine>-run<n>.txt`, `<engine>-hour-run<n>.json` and `energy-<engine>.txt`.

- [ ] **Step 1: Write the failing tests.** `tools/tests/test_energy.py`; its `RUN` and `BASELINE` are powermetrics' format on Apple Silicon (the `*** Sampled system activity … (NNNN.NNms elapsed) ***` header, the `tasks` table with `Name`, `ID` and `CPU ms/s` columns, then `CPU Power`, `GPU Power` and `ANE Power` in mW):

```python
import io
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

TOOLS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOLS))

import delia  # noqa: E402
from delialib import energy  # noqa: E402

# Two samples as powermetrics prints them on Apple Silicon with the cpu_power, gpu_power, ane_power and tasks
# samplers: the elapsed time in the header, a tasks table, then the power lines. The second sample is a partial one.
RUN = """*** Sampled system activity (Tue Nov  4 21:00:00 2026 +0100) (1003.12ms elapsed) ***

*** Running tasks ***

Name                               ID     CPU ms/s  samp ms/s  User%  Deadlines (<2 ms, 2-5 ms)  Wakeups (Intr, Pkg idle)  GPU ms/s
delia-speech-bench                 4242   980.50    800.00       95.10  0.00    0.00               12.00    3.00              0.00
WindowServer                       150    20.10     0.00       40.00  0.00    0.00               100.00   50.00             5.00
ALL_TASKS                          -2     1100.00   0.00       90.00  0.00    0.00               200.00   60.00             5.00

**** Processor usage ****

CPU Power: 4000 mW
GPU Power: 100 mW
ANE Power: 1000 mW
Combined Power (CPU + GPU + ANE): 5100 mW

*** Sampled system activity (Tue Nov  4 21:00:01 2026 +0100) (500.00ms elapsed) ***

*** Running tasks ***

Name                               ID     CPU ms/s  samp ms/s  User%  Deadlines (<2 ms, 2-5 ms)  Wakeups (Intr, Pkg idle)  GPU ms/s
delia-speech-bench                 4242   1000.00   300.00       95.10  0.00    0.00               12.00    3.00              0.00
ALL_TASKS                          -2     1100.00   0.00       90.00  0.00    0.00               200.00   60.00             5.00

**** Processor usage ****

CPU Power: 2000 mW
GPU Power: 0 mW
ANE Power: 500 mW
Combined Power (CPU + GPU + ANE): 2500 mW
DELIA_CAPTURE_OK
"""

BASELINE = """*** Sampled system activity (Tue Nov  4 20:58:00 2026 +0100) (1000.00ms elapsed) ***

*** Running tasks ***

Name                               ID     CPU ms/s  samp ms/s  User%  Deadlines (<2 ms, 2-5 ms)  Wakeups (Intr, Pkg idle)  GPU ms/s
WindowServer                       150    20.10     0.00       40.00  0.00    0.00               100.00   50.00             5.00

**** Processor usage ****

CPU Power: 300 mW
GPU Power: 10 mW
ANE Power: 0 mW
Combined Power (CPU + GPU + ANE): 310 mW

*** Sampled system activity (Tue Nov  4 20:58:01 2026 +0100) (1000.00ms elapsed) ***

**** Processor usage ****

CPU Power: 100 mW
GPU Power: 10 mW
ANE Power: 0 mW
Combined Power (CPU + GPU + ANE): 110 mW
DELIA_CAPTURE_OK
"""


class Energy(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def write(self, name, text):
        path = self.root / name
        path.write_text(text, encoding="utf-8")
        return path

    def test_power_is_integrated_over_each_samples_elapsed_time_with_the_last_partial_one(self):
        joules, elapsed, cpu = energy.parse(RUN)
        self.assertAlmostEqual(elapsed, 1.50312)
        self.assertAlmostEqual(joules["CPU"], 4.0 * 1.00312 + 2.0 * 0.5)
        self.assertAlmostEqual(joules["GPU"], 0.1 * 1.00312)
        self.assertAlmostEqual(joules["ANE"], 1.0 * 1.00312 + 0.5 * 0.5)
        self.assertAlmostEqual(cpu["delia-speech-bench"], 0.8 * 1.00312 + 0.3 * 0.5)

    def test_a_capture_without_samples_or_without_a_subsystem_is_an_error(self):
        with self.assertRaises(ValueError) as e:
            energy.parse("")
        self.assertIn("did not start", str(e.exception))
        with self.assertRaises(ValueError) as e:
            energy.parse(RUN.replace("ANE Power: 500 mW\n", ""))
        self.assertIn("sample 2 has no ANE Power line", str(e.exception))

    def test_the_report_subtracts_the_baseline_scaled_to_the_runs_length(self):
        run, baseline = self.write("run.txt", RUN), self.write("baseline.txt", BASELINE)
        lines, errors = energy.report(run, baseline)
        self.assertEqual(errors, [])
        self.assertEqual(lines[0], "run 1.5 s, baseline baseline.txt 2.0 s, delia-speech-bench CPU time 1.0 s")
        # Baseline CPU: 0.4 J over 2 s, scaled to 1.50312 s = 0.30062 J.
        self.assertEqual(lines[1], "CPU: raw 5.0 J, baseline 0.3 J, net 4.7 J")
        self.assertEqual(lines[-1], "total: raw 6.4 J, baseline 0.3 J, net 6.1 J")

    def test_a_run_without_the_bench_in_the_tasks_sampler_is_an_error(self):
        run = self.write("run.txt", RUN.replace("delia-speech-bench", "other-process"))
        baseline = self.write("baseline.txt", BASELINE)
        lines, errors = energy.report(run, baseline)
        self.assertEqual(lines, [])
        self.assertIn("no tasks row for delia-speech-bench", errors[0])

    def test_zero_sample_normalized_cpu_is_zero_even_when_ordinary_cpu_is_nonzero(self):
        zero = RUN.replace("800.00", "0.00").replace("300.00", "0.00")
        self.assertEqual(energy.parse(zero)[2]["delia-speech-bench"], 0)

    def test_a_failed_run_with_a_bench_row_is_not_a_measurement(self):
        failed = RUN.replace("DELIA_CAPTURE_OK", "DELIA_CAPTURE_FAILED")
        with self.assertRaises(ValueError):
            energy.parse(failed)
        run, baseline = self.write("failed.txt", failed), self.write("baseline.txt", BASELINE)
        self.assertTrue(energy.medians([(run, baseline)])[1])

    def test_a_truncated_terminal_sample_and_a_missing_handshake_fail(self):
        partial = RUN[:RUN.rindex("ANE Power:")]
        with self.assertRaises(ValueError):
            energy.parse(partial)
        for capture in (partial, RUN.replace("DELIA_CAPTURE_OK", "")):
            run = self.write("partial.txt", capture)
            self.assertTrue(energy.report(run, self.write("baseline.txt", BASELINE))[1])

    def test_the_command_prints_the_median_of_three_runs_each_against_its_own_baseline(self):
        pairs = []
        for i in range(3):
            run = self.write(f"run{i}.txt", RUN.replace("CPU Power: 4000 mW", f"CPU Power: {4000 + i * 1000} mW"))
            pairs += [str(run), str(self.write(f"baseline{i}.txt", BASELINE))]
        out, err = io.StringIO(), io.StringIO()
        with mock.patch("sys.stdout", out), mock.patch("sys.stderr", err):
            code = delia.main(["energy", *pairs], root=self.root)
        self.assertEqual((code, err.getvalue()), (0, ""))
        self.assertIn("baseline baseline1.txt", out.getvalue())
        self.assertTrue(out.getvalue().rstrip().endswith("median of 3 net totals: 7.1 J"), out.getvalue())
        with mock.patch("sys.stdout", io.StringIO()), mock.patch("sys.stderr", err):
            self.assertEqual(delia.main(["energy", pairs[0]], root=self.root), 1)
            self.assertEqual(delia.main(["energy", pairs[0], str(self.root / "missing.txt")], root=self.root), 1)
        self.assertIn("pairs", err.getvalue())
        self.assertIn("missing.txt", err.getvalue())


if __name__ == "__main__":
    unittest.main()
```

  Run `python3 -m unittest discover -s tools/tests -p test_energy.py`. Expected: `ImportError: cannot import name 'energy' from 'delialib'`.
- [ ] **Step 2: Implement.** `tools/delialib/energy.py`:

```python
"""The energy command: joules per subsystem from a powermetrics capture of one delia-speech-bench run, with the quiet
baseline captured for that run subtracted, and the median over the runs (Mac design 7,
docs/development/hardware-tests.md)."""
import json
import re
from pathlib import Path

SUBSYSTEMS = ("CPU", "GPU", "ANE")
SAMPLE = re.compile(r"\*\*\* Sampled system activity .*?\((\d+(?:\.\d+)?)ms elapsed\) \*\*\*")
POWER = {part: re.compile(part + r" Power: (\d+(?:\.\d+)?) mW") for part in SUBSYSTEMS}


def parse(text):
    """({subsystem: joules}, elapsed seconds, {process name: cpu seconds}) from a powermetrics capture with the
    cpu_power, gpu_power, ane_power and tasks samplers. Each sample's power is integrated over the elapsed time
    powermetrics prints for it, the last partial sample included. Raises ValueError when a sample lacks a subsystem,
    or the capture has no sample."""
    if "DELIA_CAPTURE_FAILED" in text:
        raise ValueError("the run failed; not a measurement")
    heads = list(SAMPLE.finditer(text))
    if not heads:
        raise ValueError("no powermetrics sample: the sampler did not start or wrote nothing")
    joules = dict.fromkeys(SUBSYSTEMS, 0.0)
    elapsed = 0.0
    cpu = {}
    for i, head in enumerate(heads):
        sample = text[head.end():heads[i + 1].start() if i + 1 < len(heads) else len(text)]
        seconds = float(head.group(1)) / 1000
        if seconds <= 0:
            raise ValueError(f"sample {i + 1} has no positive elapsed time")
        elapsed += seconds
        for part in SUBSYSTEMS:
            m = POWER[part].search(sample)
            if not m:
                raise ValueError(f"sample {i + 1} has no {part} Power line; the capture needs cpu_power, gpu_power and ane_power")
            joules[part] += float(m.group(1)) / 1000 * seconds
        # With --show-process-samp-norm the columns are CPU ms/s, then samp ms/s.
        # Only samp ms/s is normalized to this sample's actual interval.
        header = re.search(r"^Name\s+ID\s+CPU ms/s\s+samp ms/s\s", sample, re.MULTILINE)
        if "*** Running tasks ***" in sample and not header:
            raise ValueError(f"sample {i + 1} has no sample-normalized tasks header")
        if header:
            table = sample[header.end():].split("**** Processor usage ****", 1)[0]
            for row in re.finditer(r"^(\S+)\s+(-?\d+)\s+\d+(?:\.\d+)?\s+(\d+(?:\.\d+)?)\s", table, re.MULTILINE):
                cpu[row.group(1)] = cpu.get(row.group(1), 0.0) + float(row.group(3)) / 1000 * seconds
    return joules, elapsed, cpu


def report(run_path, baseline_path, process="delia-speech-bench"):
    """(lines, error lines) for one run: raw, baseline and baseline-subtracted joules per subsystem and in total,
    plus the bench process's CPU time from the tasks sampler. The baseline's power per second is scaled to the run's
    elapsed time."""
    try:
        texts = [Path(path).read_text(encoding="utf-8") for path in (run_path, baseline_path)]
        for text in texts:
            if not text.rstrip().endswith("DELIA_CAPTURE_OK"):
                raise ValueError("capture has no successful completion handshake; not a measurement")
        run, run_seconds, cpu = parse(texts[0])
        baseline, baseline_seconds, _ = parse(texts[1])
    except OSError as e:
        return [], [f"{e.filename}: {e.strerror}"]
    except ValueError as e:
        return [], [str(e)]
    if process not in cpu:
        return [], [f"{run_path}: no tasks row for {process}; the capture needs the tasks sampler, and the bench must have run"]
    lines = [f"run {run_seconds:.1f} s, baseline {Path(baseline_path).name} {baseline_seconds:.1f} s, {process} CPU time {cpu[process]:.1f} s"]
    totals = {"raw": 0.0, "baseline": 0.0, "net": 0.0}
    for part in SUBSYSTEMS:
        scaled = baseline[part] / baseline_seconds * run_seconds
        net = run[part] - scaled
        totals["raw"] += run[part]
        totals["baseline"] += scaled
        totals["net"] += net
        lines.append(f"{part}: raw {run[part]:.1f} J, baseline {scaled:.1f} J, net {net:.1f} J")
    lines.append(f"total: raw {totals['raw']:.1f} J, baseline {totals['baseline']:.1f} J, net {totals['net']:.1f} J")
    return lines, []


def median(values):
    values = sorted(values)
    n = len(values)
    return values[n // 2] if n % 2 else (values[n // 2 - 1] + values[n // 2]) / 2


def medians(pairs, process="delia-speech-bench"):
    """(lines, error lines) for [(run capture, its baseline capture), ...]: the per-run reports, each against its own
    baseline, then the median of the net totals."""
    lines, nets = [], []
    for path, baseline_path in pairs:
        run_lines, errors = report(path, baseline_path, process)
        if errors:
            return [], errors
        lines += [f"{path}:"] + ["  " + line for line in run_lines]
        nets.append(float(re.search(r"net (-?\d+\.\d+) J$", run_lines[-1]).group(1)))
    lines.append(f"median of {len(nets)} net totals: {median(nets):.1f} J")
    return lines, []
```

  In `tools/delia.py`: the import becomes `from delialib import config, docs, energy, fixtures, models, notice, rules, strings`; before `commands.add_parser("check", …)` add:

```python
    cmd = commands.add_parser("energy", help="joules per subsystem of delia-speech-bench runs from powermetrics captures, each run's quiet baseline subtracted, and the median of the runs")
    cmd.add_argument("capture", nargs="+", help="pairs: a bench run's capture, then its baseline capture")
```

  and before the `models` branch of `main` add:

```python
    if args.command == "energy":
        if len(args.capture) % 2:
            return _report(["energy takes pairs: a run's capture, then its baseline capture"])
        lines, errors = energy.medians(list(zip(args.capture[::2], args.capture[1::2])))
        print("\n".join(lines))
        return _report(errors)
```

- [ ] **Step 3: Run them; they pass.** `python3 -m unittest discover -s tools/tests`. Expected: `OK`, including all eight energy tests and the models manifest-option test; Task 9 adds its tests only on the second branch. `python3 tools/delia.py check` exits 0.
- [ ] **Step 4: Write the script,** `apps/mac/scripts/speech-energy.sh`, made executable with `chmod +x`:

```bash
#!/bin/bash
# Release speech runs, each with a quiet baseline. The owner authenticates before this script; it never prompts.
# Usage: speech-energy.sh <parakeet-coreml-v3|parakeet-coreml-ultra|parakeet-sherpa|gigaam> <hour.wav> [models folder]
set -euo pipefail
cd "$(dirname "$0")/../../.."
root="$PWD"
[ -z "$(git status --porcelain)" ] || { echo "speech-energy.sh: commit the implementation and start from a clean tree" >&2; exit 1; }
engine=$1
case "$engine" in
    parakeet-coreml-v3) bench_engine=parakeet-coreml; variant=(--variant v3) ;;
    parakeet-coreml-ultra) bench_engine=parakeet-coreml; variant=(--variant ultra) ;;
    parakeet-sherpa | gigaam) bench_engine=$engine; variant=() ;;
    *) echo "speech-energy.sh: unknown engine $engine" >&2; exit 1 ;;
esac
# Every later task reads the evidence index. Only the Russian decision permits a product sherpa run.
python3 -I - "$root/_prive/gate/evidence.json" "$engine" <<'PY'
import json, sys
with open(sys.argv[1]) as stream:
    evidence = json.load(stream)
if sys.argv[2] in ("parakeet-sherpa", "gigaam"):
    assert evidence["decision"]["russian"] == "gigaam", "Task 9 is not authorized by the Russian rule"
PY
wav="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
gate="$root/_prive/gate/$(git rev-parse HEAD)"
models="${3:-${DELIA_MODELS_DIR:-$HOME/Library/Application Support/cloud.lazarev.delia/models}}"
runs=3
seconds_baseline=60
samplers=cpu_power,gpu_power,ane_power,tasks
if ! sudo -n true 2> /dev/null; then
    echo "speech-energy.sh: powermetrics needs root; run 'sudo -v' first, then this script within its grace period" >&2
    exit 1
fi
[ -d "$models" ] || { echo "speech-energy.sh: no models folder $models" >&2; exit 1; }
models="$(cd "$models" && pwd)"
swift build --package-path apps/mac/Packages/DeliaKit -c release --product delia-speech-bench
bench="$(swift build --package-path apps/mac/Packages/DeliaKit -c release --show-bin-path)/delia-speech-bench"
[ -x "$bench" ] || { echo "speech-energy.sh: the bench was not built" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "speech-energy.sh: the build changed the tree" >&2; exit 1; }
mkdir -p "$gate"
pm=""; worker=""; active_capture=""; ready=""; release=""
cleanup() {
    if [ -n "$worker" ]; then
        kill "$worker" 2> /dev/null || true
        wait "$worker" 2> /dev/null || true
    fi
    if [ -n "$pm" ]; then
        sudo -n kill -INT "$pm" 2> /dev/null || true
        wait "$pm" 2> /dev/null || true
    fi
    if [ -n "$active_capture" ]; then printf '\nDELIA_CAPTURE_FAILED\n' >> "$active_capture"; fi
    [ -z "$ready" ] || rm -f "$ready" "$release"
}
trap cleanup EXIT
trap 'exit 1' INT TERM HUP
fail() { echo "speech-energy.sh: $*" >&2; exit 1; }
# No periodic sampler races: -i 0 disables its timer. We request each sample, about one second apart.
# The Combined line closes the tasks + CPU/GPU/ANE sample; a header alone is not a complete sample.
complete_samples() { grep -c '^Combined Power (CPU + GPU + ANE):' "$1" 2> /dev/null || true; }
take_sample() {
    local before waited=0
    before=$(complete_samples "$active_capture")
    sudo -n kill -INFO "$pm" || fail "cannot request a sample"
    while [ "$(complete_samples "$active_capture")" -le "$before" ]; do
        kill -0 "$pm" 2> /dev/null || fail "sampler died before a complete sample"
        sleep 0.1
        waited=$((waited + 1))
        [ "$waited" -lt 100 ] || fail "no complete sample after SIGINFO"
    done
}
sample() {
    local kind=$1 capture=$2
    shift 2
    [ ! -e "$capture" ] || fail "capture already exists: $capture"
    active_capture=$capture
    : > "$capture"
    sudo -n powermetrics --samplers "$samplers" --show-process-samp-norm -b 0 -i 0 -o "$capture" &
    pm=$!
    sleep 1
    kill -0 "$pm" 2> /dev/null || fail "powermetrics did not start"
    if [ "$kind" = bench ]; then
        ready="$capture.ready"; release="$capture.release"
        [ ! -e "$ready" ] && [ ! -e "$release" ] || fail "stale handshake files"
        mkfifo "$release"
        exec 3<> "$release"
        "$@" --energy-ready "$ready" < "$release" &
        worker=$!
        while [ ! -f "$ready" ]; do
            kill -0 "$worker" 2> /dev/null || fail "bench exited before its ready signal"
            sleep 1
            if [ ! -f "$ready" ]; then take_sample; fi
        done
        # The bench has flushed its result and is blocked on the FIFO. Its PID remains attributable.
        kill -0 "$worker" 2> /dev/null || fail "bench died before its terminal sample"
        take_sample
        printf 'sampled\n' >&3
        exec 3>&-
        wait "$worker" || fail "bench failed after its terminal sample"
        worker=""
        rm -f "$ready" "$release"
        ready=""; release=""
    else
        "$@" &
        worker=$!
        while kill -0 "$worker" 2> /dev/null; do sleep 1; take_sample; done
        wait "$worker" || fail "baseline command failed"
        worker=""
        take_sample
    fi
    sudo -n kill -INT "$pm" || fail "cannot stop sampler"
    wait "$pm" || fail "powermetrics exited with an error"
    pm=""
    # Parsing also rejects a truncated sample, a missing subsystem or a missing normalized header.
    python3 - "$capture" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, "tools")
from delialib.energy import parse
parse(Path(sys.argv[1]).read_text())
PY
    printf '\nDELIA_CAPTURE_OK\n' >> "$capture"
    active_capture=""
}
pairs=()
for run in $(seq 1 "$runs"); do
    baseline="$gate/baseline-$engine-run$run.txt"
    capture="$gate/powermetrics-$engine-run$run.txt"
    echo "speech-energy.sh: quiet baseline $run of $runs for $seconds_baseline s; touch nothing"
    sample baseline "$baseline" sleep "$seconds_baseline"
    sample bench "$capture" "$bench" "$bench_engine" transcribe "$wav" "$models" "$root" "$gate/$engine-hour-run$run.json" --hour "${variant[@]}"
    pairs+=("$capture" "$baseline")
done
python3 tools/delia.py energy "${pairs[@]}" | tee "$gate/energy-$engine.txt"
```

  After Step 4a, with a clean tree, an initialized evidence index and no cached sudo authorization, run `apps/mac/scripts/speech-energy.sh parakeet-coreml-v3 _prive/hour/english-hour.wav; echo "exit $?"`. Expected: `speech-energy.sh: powermetrics needs root; run 'sudo -v' first, then this script within its grace period` and `exit 1`.
- [ ] **Step 4a: Commit the measuring implementation first.** Write the energy command docs from Step 7 now, with no measured numbers. Regenerate the docs index, run the tests and shared check, and commit with the message `Capture complete speech energy samples and parse normalized CPU time`. Push. Require a clean tree before every run; the script checks it again after building. Read the evidence index and preserve the earlier accuracy and meeting SHAs. Set `tested_sha="$(git rev-parse HEAD)"` and `gate="$PWD/_prive/gate/$tested_sha"` now. The energy runs use this implementation's full SHA. A later parser, script or bench change needs another implementation commit and a rerun, before a result commit.
- [ ] **Step 5 [Owner]: `sudo -v`.** The owner types the password once in the terminal the next step runs in: `sudo -v`. Each engine's run takes three times a 60 s baseline plus a bench run; the grace period is 5 minutes by default, so the owner runs `sudo -v` again before each engine, or runs the lines of Step 6 themselves. The owner's first capture also confirms powermetrics' output format against the parser's tests: `head -60 "$gate/baseline-parakeet-coreml-v3-run1.txt"` shows the `*** Sampled system activity … (…ms elapsed) ***` header, the `tasks` table with `Name`, `ID` and `CPU ms/s` columns, and the `samp ms/s` column and all three `… Power: … mW` lines, ending with `Combined Power`; if a line differs, the parser's regular expressions and `test_energy.py` are corrected, failing-test-first, before any number is recorded. Save a real partial-interval capture and a deliberately failed bench capture. Add sanitized excerpts as parser fixtures, including a zero `samp ms/s` row, and prove zero CPU, the actual partial interval and rejection of failure. The synthetic fixtures in Step 1 are not a claim that a root capture was already made.
- [ ] **Step 6: The energy runs,** on battery, with nothing else running, each within the grace period; the last two only where Task 9 ran:

```
apps/mac/scripts/speech-energy.sh parakeet-coreml-v3 _prive/hour/english-hour.wav
apps/mac/scripts/speech-energy.sh parakeet-coreml-ultra _prive/hour/english-hour.wav
# Only on the later pass, after Task 9 and decision.russian == gigaam:
if python3 -I -c 'import json; raise SystemExit(json.load(open("_prive/gate/evidence.json"))["decision"]["russian"] != "gigaam")'; then
  apps/mac/scripts/speech-energy.sh parakeet-sherpa _prive/hour/english-hour.wav
  apps/mac/scripts/speech-energy.sh gigaam _prive/hour/russian-hour.wav
fi
```

  Expected per engine: the Release build, then three times `speech-energy.sh: quiet baseline <n> of 3 for 60 s; touch nothing` and a bench JSON print, then the report: for each run `run <s> s, baseline baseline-<engine>-run<n>.txt <baseline s> s, delia-speech-bench CPU time <s> s`, the `CPU`, `GPU` and `ANE` lines with raw, baseline and net joules, the `total` line, and last `median of 3 net totals: <J> J`, also saved in `$gate/energy-<engine>.txt`.
- [ ] **Step 6a: Index the results and commit their documentation.** Add each energy capture, baseline, bench JSON and median report with its actual tested SHA and hash to `_prive/gate/evidence.json`. During the first pass the Russian decision remains pending. Record the Core ML energy results and evidence map in `docs/platforms/mac.md` in a later documentation commit, then return to Task 8 Step 8 for selection and the Russian rule. Do not repeat these captures under the new documentation SHA. After Task 9, measure only the sherpa engines on its current clean implementation, index them, and continue below.
- [ ] **Step 7: Write the baseline.** In `docs/platforms/mac.md`, before `## Build and run`, add a section with the measured numbers from the files under `_prive/gate/` in place of each `<…>` (the median of the three hour runs for speed, CPU time and peak memory; the swap delta as the largest of the three):

```markdown
## Speech baseline

Measured on the owner's Mac (Apple M3, 16 GB, macOS 27.0.1) on battery with nothing else running, by the accuracy tests, `delia-speech-bench` and `apps/mac/scripts/speech-energy.sh` ([Hardware tests](../development/hardware-tests.md)), on <date>, from the tested SHAs and artifact paths in `_prive/gate/evidence.json`, copied in the evidence table below. The documentation commit is not a tested implementation. Accuracy, meeting WER, bench and energy may have different tested SHAs; each row names its source entry. A later change may not make a number more than 20 % worse without a recorded reason (Mac design 7). Energy is `powermetrics`' estimate for the whole machine over the whole bench run, that run's quiet baseline subtracted, the median of three runs. Swap is `vm.swapusage` after the run minus before, the largest of the three runs; a positive delta means the run pushed something to swap. The product sherpa measurements are filled only where the Russian rule kept GigaAM; otherwise they say `not built`. The two reference-only GigaAM meeting WERs are always recorded and are labelled as venv results.

| What | Parakeet v3 on Core ML | Parakeet Ultra on Core ML | Parakeet through sherpa-onnx (benchmark only) | GigaAM through sherpa-onnx |
|---|---|---|---|---|
| Meeting WER: English / Spanish / Russian; three-language mean | <n> / <n> / <n> %; <n> % | <n> / <n> / <n> %; <n> % | | e2e_rnnt <n> % Russian; rnnt <n> %, informational |
| Evidence: kind, tested SHA, artifact path and hash | <entries> | <entries> | <entries or not built> | <reference and product entries> |
| Russian decision after variant selection | <selected variant, FLEURS guard, meeting comparator and branch> | | | |
| English WER, 47 s reference (R7, at most 6 %) | <n> % | <n> % | <n> % | |
| Spanish WER, 38 s reference (R10, at most 10 %) | <n> % | <n> % | | |
| Russian WER, 40 s reference (R9: at most 12 % for the final Russian engine) | <n> % | <n> % | | <n> % |
| Word times (R11): matched, within 0.5 s, worst | <n> of 126, <n>, <s> s | <n> of 126, <n>, <s> s | | |
| Load: cold, cached new process, same process | <s> s, <s> s, <s> s | <s> s, <s> s, <s> s | <s> s | <s> s |
| First-decode readiness, cached | <s> s | <s> s | <s> s | <s> s |
| Speed on an hour of English | <x> × real time | <x> × real time | <x> × real time | |
| Speed on an hour of Russian | <x> × real time | <x> × real time | | <x> × real time |
| CPU time on an hour of English | <s> s | <s> s | <s> s | |
| Peak memory on an hour of audio (`phys_footprint`) | <MB> MB | <MB> MB | <MB> MB | <MB> MB |
| Swap delta on an hour of audio | <MB> MB | <MB> MB | <MB> MB | <MB> MB |
| Core ML placement, share of assigned operations on the Neural Engine / GPU / CPU (assigned, unassigned) | encoder <n> / <n> / <n> % (<n>, <n>), preprocessor …, decoder …, joint … | the same four | | |
| Energy for an hour of English, net of the baseline: total (CPU + GPU + ANE) | <J> J (<CPU> + <GPU> + <ANE>) | <J> J (<CPU> + <GPU> + <ANE>) | <J> J (<CPU> + <GPU> + <ANE>) | |
| Energy for an hour of Russian, net of the baseline | | | | <J> J (<CPU> + <GPU> + <ANE>) |
```

  In `docs/development/hardware-tests.md`, in the scope line add `, `apps/mac/scripts/speech-energy.sh``, and after the bench paragraph add:

```markdown
The energy of one engine over an hour is measured by `apps/mac/scripts/speech-energy.sh <parakeet-coreml-v3|parakeet-coreml-ultra|parakeet-sherpa|gigaam> <hour.wav> [models folder]`: it builds the bench in Release, and three times takes a 60 s quiet baseline with `powermetrics --samplers cpu_power,gpu_power,ane_power,tasks --show-process-samp-norm -b 0 -i 0` and then samples one bench run of the hour. Periodic sampling is disabled; the script requests complete samples about one second apart. The bench writes its result through an unbuffered file handle, signals ready and blocks on a FIFO. The script requests the terminal sample with `SIGINFO`, awaits all tasks and power fields through the `Combined Power` line, and only then acknowledges the bench; the sampler is stopped on every exit path. It then prints `python3 tools/delia.py energy <run> <its baseline> ...`: per run, which baseline was subtracted, the raw, baseline and baseline-subtracted joules of the CPU, the GPU and the Neural Engine and the bench's CPU time from the `tasks` sampler's `samp ms/s` column, never its ordinary `CPU ms/s` column, each sample's power integrated over its own elapsed time, the last partial sample included, then the median of the three net totals. The parser fails when a capture has no sample, a sample lacks a subsystem or the normalized header, the bench's row is missing, or the successful completion marker is absent; a failed or truncated run cannot become a measurement even when it has a bench row; the script fails when the sampler did not start, wrote no terminal sample or exited with an error, or a bench run failed. `powermetrics` needs root: the owner runs `sudo -v` first; the script checks `sudo -n true` and never asks for a password. The captures and reports land in `_prive/gate/<full tested SHA>/`, named by engine and run, with their SHA, hashes and paths in `_prive/gate/evidence.json`, and the medians are the baseline in [Mac](../platforms/mac.md). The runs, from the repository root: `apps/mac/scripts/speech-energy.sh parakeet-coreml-v3 _prive/hour/english-hour.wav`, the same with `parakeet-coreml-ultra`, and, where the gate kept GigaAM, `parakeet-sherpa` on the hour of English and `gigaam` on `_prive/hour/russian-hour.wav`.
```

  In `docs/development/tools.md`, in the Commands table, after the `models` row: `| `python tools/delia.py energy <run capture> <its baseline capture>...` | Joules per subsystem of `delia-speech-bench` runs from `powermetrics` captures, in pairs: each run's own quiet baseline, scaled to the run's length, is subtracted and named, and the median of the runs' net totals is printed last ([Hardware tests](hardware-tests.md)). |`
  - `python3 tools/delia.py docs --write && python3 tools/delia.py check`. Expected: exit 0.
- [ ] **Step 8: Commit the completed baseline only.** Message: `Record the Mac speech energy baseline and its evidence map`. Push.

### Task 11 [Mac] + [Owner]: The engine stage's decisions, and finishing the branch

**Rules for this task:** the decisions first read `_prive/gate/evidence.json`, validate its hashes, then read the named artifacts and `docs/platforms/mac.md`, never an earlier agent's memory, and the SHA their evidence came from is written down; the stage passes only with R7, R10 and R11 met by the selected variant and R9 met by the engine that ends up handling Russian; the variant rule uses the lower mean meeting-set WER over English, Spanish and Russian, and within 0.5 points the lower net energy; selection precedes the Russian rule and Task 9; the sherpa 10 % rule compares the medians of the baseline-subtracted totals, only where Task 9 ran; the loser's set rows and its `parakeetVariants` entry leave the repository in the decision commit; if plain sherpa wins, the controller amends this plan with replacement tasks, reviewed like any other, and the whole engine stage runs again on sherpa Parakeet before the merge; after any review fix that touches speech code, shared config or the bench, the affected accuracy tests and bench runs are rerun at the new SHA; the merge needs evidence at the final SHA, or a listed reason why a rerun is not needed; the branch is merged into `main` with `--no-ff` and then deleted locally and on origin; the plan trim commits straight on `main`.

- [ ] **Step 1: The decisions,** written into this plan's Status line, `docs/platforms/mac.md`'s baseline (the chosen variant named) and the merge message, each with the tested SHAs and artifact paths from the evidence index:
  - **The stage passes** when the selected variant passes R7 (English at most 6 %), R10 (Spanish at most 10 %) and R11, the final Russian engine passes R9 (FLEURS at most 12 %), and every required meeting, bench and energy artifact is indexed. Parakeet need not pass R9 on the GigaAM branch. Missing real meetings cannot be replaced by the committed references. If no variant passes its required limits, do not merge: try the encoder remedy of Task 7 and amend the plan.
  - **The Russian rule** is `decision.russian` in `_prive/gate/evidence.json`, decided in Task 8 only after variant selection. Check the selected variant's meeting Russian WER against the same-item GigaAM e2e_rnnt reference plus 2 percentage points, and its FLEURS guard against 12 %. R9 belongs to the resulting Russian engine. Re-read the indexed artifacts; the historical 3.33 % is not the comparator.
  - **The variant:** confirm Task 8's selected variant against the indexed real-meeting mean over English, Spanish and Russian and the Core ML energy tie-break within 0.5 percentage points. The loser leaves in this commit: its rows in `shared/config/models-mac.json` (with `NOTICE.md` regenerated), its entry in `engines.mac.parakeetVariants`, and `engines.mac.parakeet.version` set to the winner. Update `theEngineFilesAreInTheModelManifest` and the docs of Tasks 2 and 7; hardware tests iterate the retained variant. In this same selection commit, update all three config tests: `theConfigReadsTheMacEngineKeys` exercises both version-to-set mappings using synthetic JSON containing both entries, while its separate repository-backed assertion reads and verifies the retained version and set; `theParakeetVariantComesFromTheConfig` tests `.v3`, `.ultra` and the invalid version against that synthetic configuration, with no dependency on the discarded model rows; `missingModelIsModelMissing` derives the version and set from the repository config, iterates only retained entries and still expects `modelMissing` in an empty folder. Keep the chunk, timing and missing-file assertions. Prove both possible selection outcomes in temporary copies: retain only v3, then only Ultra, and run these tests and the manifest test in each. The final repository has only the measured winner. Commit message: `Keep Parakeet <v3|ultra> on the Mac and drop the other variant`.
  - **Sherpa against FluidAudio,** only where Task 9 ran: FluidAudio stays when the median net joules of `parakeet-sherpa` for the hour of English are more than 1.1 times those of the chosen variant. When they are at most 1.1 times, plain sherpa wins: the controller amends this plan with the replacement tasks, which are reviewed like any other, and the whole engine stage (the accuracy tests, the word times and every bench and energy measurement) runs again on sherpa Parakeet before the merge. The scope of that amendment, not pre-written here: a production `SherpaTransducerEngine.parakeet(modelsDir:config:manifest:)` with the Windows files and `config.chunkPlan(.parakeet)`; `engines.mac.parakeet` pointing at `parakeet-tdt-0.6b-v3-int8` with 28 s chunks, no `minDecodeSeconds` and no variants; the removal of `ParakeetEngine.swift`, the FluidAudio dependency, its `Package.resolved` pin, its rows in `dependencies.md` and `libraries.json`, and the Core ML rows with `NOTICE.md` regenerated; the hardware tests, the bench and the docs of Tasks 2 and 5 to 10 reading Parakeet through sherpa; R1 as before, for both platforms.
- [ ] **Step 2: Run every check.** After the selection commit, require a clean tree. `apps/mac/scripts/check-all.sh` exits 0. Run the final accuracy suite with `DELIA_HW_TESTS=1` and `DELIA_RUSSIAN_ENGINE` set from the evidence decision, never `pending`; the repository now has only the retained variant. Index this run under the selection commit's full SHA. Keep both outputs for the merge message. Record the final acceptance results in a later documentation commit; list why earlier meeting or energy evidence still applies if no measured implementation changed.
- [ ] **Step 3: Whole-branch review** by a fresh reviewer that gets `git diff main...mac/phase-1-speech-gate`, `plans/delia-mac-design.md` §1 and §4, `docs/specs/speech.md`, `docs/specs/models.md` and this plan, not this session's conclusions. Each finding that changes behaviour is fixed failing-test-first, in its own commit; then Step 2 runs again, and, when a fix touched `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech`, `apps/mac/Packages/DeliaCore`, `shared/config/speech.json`, `shared/config/models-mac.json` or the bench, commit the measuring fix first, require a clean tree, then run the affected accuracy, meeting, bench and energy measurements again into `_prive/gate/<new full SHA>/`. Append their evidence entries and recompute selection and the Russian decision if their inputs changed. Update the baseline in a later documentation commit. The merge message lists, for the final SHA, which evidence was taken at it and, for any older evidence, why a rerun was not needed (for example, a doc-only fix).
- [ ] **Step 4: Merge, and leave no branch behind.** The owner gave a standing go-ahead to commit, push and merge (2026-11-04). With Steps 1–3 green: `git switch main && git pull --ff-only && git merge --no-ff mac/phase-1-speech-gate -m "Merge the Mac speech gate's engine stage"`, then `apps/mac/scripts/check-all.sh` on the merged tree, `git push origin main`, `git ls-remote origin refs/heads/main` to check the remote SHA, and then `git branch -d mac/phase-1-speech-gate && git push origin --delete mac/phase-1-speech-gate`; `git branch -a` shows no `mac/phase-1-speech-gate`. The merge message body carries the end of the `check-all.sh` output, the accuracy lines of both variants, the energy medians, the three decisions of Step 1 and the evidence SHA.
- [ ] **Step 5 [Owner]:** look at the merged `main` on GitHub; nothing is pending.
- [ ] **Step 6: Trim the plans,** straight on `main`, with no branch: remove this file, its line from `plans/README.md` and nothing else, run `python3 tools/delia.py check`, and commit with the message `Remove the Mac speech gate plan now that it has landed`, then push `main`. No doc names this plan, so nothing else changes.
