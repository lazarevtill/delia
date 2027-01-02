# Hardware tests

Choose a native capture, speech, energy, or device test and record what actually ran. Start in `apps/windows/crates`.

For Linux, build and test the shared Rust workspace with the verified Linux archives. `check-audio.sh` uses a private synthetic PulseAudio server; `check-credentials.sh` runs only inside a disposable D-Bus/Secret Service session. With explicit `DELIA_HW_TESTS=1` and `DELIA_MODELS_DIR`, the Parakeet reference and diarizer tests run on Linux, and `cargo test -p delia-notes --release --test linux_pipeline -- --ignored` exercises FFmpeg through a saved ready note. These file tests open no real audio device. Native ARM, physical device changes, portal prompts, suspend and energy still need the corresponding host. See [Linux](../platforms/linux.md).

Start with ordinary platform checks. Use this guide when the claim specifically depends on an installed app, a live device, a model download, or a performance measurement. Record the build, input, device, and named branch that reached its assertions. A skipped case or successful harness exit is not a hardware result.

The Windows tests are marked `#[ignore = "hardware: …"]`, except the model-host check, marked `network: …`, and the scale test, marked `scale: …`, so `cargo test --workspace --locked` skips them. Each one fails with a message saying so unless `DELIA_HW_TESTS=1` is set, or `DELIA_SCALE_TESTS=1` for the scale test. The exception is `the_watch_wakes_when_another_process_opens_and_lets_go_of_the_microphone` in `delia-audio`: when `DELIA_HW_TESTS` is not set, it returns at once and reports a pass without having tested anything; any value of the variable runs it. The Windows hardware tests run on a Windows PC from `apps/windows/`. The audio tests that record need a microphone and a playback device; the loopback proof plays about 47 s of speech aloud. The speech tests need the models that guided setup downloads, in `DELIA_MODELS_DIR`, else in `%LOCALAPPDATA%\cloud.lazarev.delia\models`; without them they fail with a missing-model assertion. Without running setup, `python tools/delia.py models parakeet-tdt-0.6b-ultra-int8` and `python tools/delia.py models diarizer-pyannote3-campplus` fetch them into the same folder, checking each file's size and sha256 ([The delia.py tool](tools.md)). None of these tests runs from the normal app checks.

On the Mac the accuracy tests are Swift Testing tests enabled only with `DELIA_HW_TESTS=1`, and the tests that generate with Apple's on-device model only with `DELIA_MODEL_TESTS=1`; `swift test` skips them otherwise, so the normal `apps/mac/scripts/check-all.sh` run skips them too. `DELIA_RUSSIAN_ENGINE=parakeet` enforces R9 for the selected Ultra engine. `pending` reports the FLEURS score without enforcing R9; with `gigaam`, it only reports the rate, because the Mac GigaAM engine and its accuracy test are not built yet. The decision is recorded in `_prive/gate/evidence.json`. The tests run from the repository root with `DELIA_HW_TESTS=1 DELIA_RUSSIAN_ENGINE=parakeet swift test --package-path apps/mac/Packages/DeliaKit --filter <name>`, once per Parakeet variant of `engines.mac.parakeetVariants`, and need the models in `DELIA_MODELS_DIR`, else in `~/Library/Application Support/cloud.lazarev.delia/models`, which `python3 tools/delia.py models <set>` fills ([The delia.py tool](tools.md)); without them they fail with `modelMissing` naming the set. The retained set is `parakeet-ultra-coreml`. It loads the local `Encoder.mlmodelc` with FluidAudio's default `.int8` precision, its model hub offline and its logger silenced: Ultra's encoder is int8-linear. The suite is serialized. Configuration errors fail the suite with their original error, and an empty variant list fails too. An independent configuration test and the pure accuracy-check regressions run without models even when hardware tests are disabled. These tests measure accuracy only; they do not measure timing, memory, placement or energy.

| Test | What it plays and records | Variables | Command |
|---|---|---|---|
| `live_dual_capture` in `delia-audio` | Records the default microphone and the computer's sound for about 3 s into a temporary folder, which it attempts to delete after success, and plays a 440 Hz tone at −54 dBFS for 2 s on the default playback device, without changing the volume. It passes when both sources open, the microphone sends more than 2 s of audio, the loopback hears the tone and the computer's sound is silent on the timeline until the tone starts. It prints each source's devices, peak, warnings and length. | `DELIA_HW_TESTS=1` | `$env:DELIA_HW_TESTS=1; cargo test -p delia-audio --locked -- --ignored --nocapture live_dual_capture` |
| `the_watch_registers_with_windows_and_unregisters_when_it_drops` in `delia-audio` | Registers Delia's device watch for Windows' endpoint notifications on the real enumerator, as Record does, and drops it, as Stop does ([Recording and transcription](../specs/recording.md) R16). It opens no device, plays and records nothing and changes no setting; no notification can be made to come. It passes when Windows takes the registration, a control client registered and unregistered on the same enumerator can be unregistered only once, and after the drop Windows no longer holds the watch's client. It prints that the registration was made and undone. | `DELIA_HW_TESTS=1` | `$env:DELIA_HW_TESTS=1; cargo test -p delia-audio --locked -- --ignored --nocapture the_watch_registers` |
| `the_watch_wakes_when_another_process_opens_and_lets_go_of_the_microphone` in `delia-audio` | Starts Delia's capture-session watch, then runs its own test executable again as a child, `hold_the_microphone` with `DELIA_HOLD_MICROPHONE=1`, which holds the default microphone for 4 s and keeps no audio; it plays nothing and changes no setting ([Meeting detection](../specs/detection.md) R1, R7). It passes when, within 10 s, the watch wakes, names the child's process as holding the microphone and keeps the session Windows reported, and, within 5 s of the child's exit, wakes again with the name gone. It prints both times. Without `DELIA_HW_TESTS` it returns at once and passes. | `DELIA_HW_TESTS=1` | `$env:DELIA_HW_TESTS=1; cargo test -p delia-audio --locked -- --ignored --nocapture the_watch_wakes` |
| `parakeet_reads_the_reference` in `delia-speech` | Loads Parakeet from the models folder and transcribes the English reference `shared/fixtures/speech/librispeech-6930-75918.wav` (47 s) on the CPU; it plays and records nothing. It passes when every chunk decodes and the word error rate on the normalized words is at most 6 % ([Speech to text](../specs/speech.md) R7). It prints the text, the word errors and the WER, the load time and the transcription time. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture parakeet_reads_the_reference` |
| `a_played_recording_comes_back_as_a_transcript` in `delia-notes` | The end-to-end proof ([Recording and transcription](../specs/recording.md) R27): plays the English reference (47 s of speech) aloud through the default playback device while Delia records the microphone and the computer's sound, then waits for the pipeline and checks the saved note. It passes when the note is ready with its audio kept (`mic.wav` and `system.wav` still in its folder, [Recording and transcription](../specs/recording.md) R31), the computer's sound came back at 1 % peak or more, and the word error rate on the computer's-sound lines is at most 3 points above Parakeet on the file itself. Before Stop, the computer's sound must already show in the live transcript (R34). With the diarizer installed it also passes only when a person of the note keeps a voice print and every print is of the embedding model ([Recording and transcription](../specs/recording.md) R33, [Voice prints](../specs/voice-prints.md) R4). It prints the live lines, both transcripts, both rates, the run time and each speaker with its print. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-notes --locked --test hw_loopback -- --ignored --nocapture --test-threads=1 a_played_recording` |
| `stop_while_the_live_engine_loads_ends_the_recording_at_the_click` in `delia-notes` | Starts a recording of the microphone and the computer's sound, plays nothing, and calls `Notes::stop` after a 0.2 s sleep. It does not send desktop input or force the model loader to remain in progress. It passes when the note's end is within 0.5 s of that call and neither WAV is longer than the note ([Recording and transcription](../specs/recording.md) R13). It waits for the queue to become idle, but does not assert that the note is ready. It prints how long Stop took to return, where the recording ends and each WAV's length. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-notes --locked --test hw_loopback -- --ignored --nocapture --test-threads=1 stop_while` |
| `record_with_no_model_installed_keeps_the_audio_and_waits_for_the_engine` in `delia-notes` | Starts a recording of the microphone and the computer's sound with an empty models folder, plays nothing, and stops it after 1 s. It passes when Record starts with no engine installed and asks for Parakeet's download first ([Guided setup](../specs/setup.md) R17), at least one WAV is kept, and the note is processing with no error, waiting for Parakeet ([Recording and transcription](../specs/recording.md) R25, R30). It needs no model and no network. It prints which WAVs it kept. | `DELIA_HW_TESTS=1` | `$env:DELIA_HW_TESTS=1; cargo test -p delia-notes --locked --test hw_loopback -- --ignored --nocapture --test-threads=1 record_with_no_model` |
| `pause_resume_and_stop_while_paused_keep_one_timeline` in `delia-notes` | Records the microphone and the computer's sound for about 7 s with an empty models folder and plays nothing: 1 s, Pause, a wait longer than `reopenAfterMs` and a watch tick, Resume, 1 s, Pause, 1 s, then Stop while paused. It passes when Pause closes both devices and a second Pause changes nothing, no paused source is reopened and the elapsed time counts the pause, Resume reopens a source and a second Resume changes nothing, the recording ends within 0.5 s of Stop, each kept WAV is padded to Stop and holds exact digital silence through both pauses, and the note is processing, waiting for Parakeet ([Recording and transcription](../specs/recording.md) R13, R16, R36). It deletes its recordings when it passes. It prints where the recording ends, each source's warnings after each Pause and Resume and those the note keeps, and each WAV's length. | `DELIA_HW_TESTS=1` | `$env:DELIA_HW_TESTS=1; cargo test -p delia-notes --locked --test hw_loopback -- --ignored --nocapture --test-threads=1 pause_resume` |
| `a_recording_keeps_the_pc_awake_until_stop` in `delia-notes` | Records the microphone and the computer's sound for about 2 s with an empty models folder and plays nothing: Record, 1 s, Pause, 1 s, Stop. It reads the system's execution state with `CallNtPowerInformation(SystemExecutionState)`, which needs no administrator rights and sets `ES_SYSTEM_REQUIRED` while any program holds a system-required request. It fails at once when another program already holds one, as it then can't tell Delia's request apart. It passes when the PC is kept awake while recording and while paused, when both devices are closed and no audio stream can hold it, Delia adds no display-required request, and nothing keeps the PC awake after Stop ([Recording and transcription](../specs/recording.md) R38). It deletes its recordings before checking. It prints the four execution states. | `DELIA_HW_TESTS=1` | `$env:DELIA_HW_TESTS=1; cargo test -p delia-notes --locked --test hw_loopback -- --ignored --nocapture --test-threads=1 a_recording_keeps` |
| `parakeet_reads_the_russian_reference` in `delia-speech` | Loads Parakeet from the models folder and transcribes the Russian reference `shared/fixtures/speech/fleurs-ru.wav` (40 s) on the CPU; it plays and records nothing. It passes when every chunk decodes and the word error rate on the normalized words is at most 12 % ([Speech to text](../specs/speech.md) R9): at most 7 errors on 60 words. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture parakeet_reads_the_russian_reference` |
| `parakeet_reads_the_spanish_reference` in `delia-speech` | Loads Parakeet from the models folder and transcribes the Spanish reference `shared/fixtures/speech/fleurs-es.wav` (38 s) on the CPU; it plays and records nothing. It passes when the reference reads as built (52 normalized words), every chunk decodes and the word error rate on the normalized words is at most 10 % ([Speech to text](../specs/speech.md) R10): at most 5 errors on 52 normalized words. It prints the text, the word errors and the WER. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture parakeet_reads_the_spanish_reference` |
| `the_chinese_in_a_call_is_read` in `delia-speech` | Loads Parakeet and SenseVoice from the models folder and transcribes the English reference followed by the Mandarin one, `shared/fixtures/speech/fleurs-zh.wav` (81 s together), on the CPU as a note is; it plays and records nothing. It passes when at most 6 % of the English words and 10 % of the Chinese characters are wrong ([Speech to text](../specs/speech.md) R13). It prints both texts, their errors and the time. | `DELIA_HW_TESTS=1`; both sets installed; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture the_chinese_in_a_call_is_read` |
| `parakeet_times_the_words` in `delia-speech` | Loads Parakeet from the models folder, transcribes the English reference `shared/fixtures/speech/librispeech-6930-75918.wav` (47 s) on the CPU and aligns the normalized decoded words to `shared/fixtures/speech/librispeech-6930-75918.words.json` with a Levenshtein backtrace, recovering across insertions and deletions; ties in minimum edit count go to the smallest sum of absolute start-time differences for matched words. It plays and records nothing. It passes when every chunk decodes, at least 90 % of the reference words match in order, every match starts within 0.5 s of the reference, every decoded word has finite times with `0 <= start <= end <= audio duration` and each word ends no later than the next starts ([Speech to text](../specs/speech.md) R11). It prints how many matched, how many were within 0.5 s and the worst offset. The alignment's own tests run with the normal Rust tests, without models. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture parakeet_times_the_words` |
| `diarizer_tells_two_voices_apart` in `delia-speech` | Loads the diarizer from the models folder and tells apart the two readers of `shared/fixtures/speech/two-voices.wav` (53 s) on the CPU, with voice prints and the fragment merge; it plays and records nothing. It passes when it finds exactly two voices and, with each found voice standing for the reader it overlaps most, at least 90 % of the speech time is given to the right reader. It prints each turn with its similarity to each voice's centroid. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture diarizer_tells_two_voices_apart` |
| `diarizer_joins_the_same_voice_across_parts` in `delia-speech` | Loads the diarizer from the models folder and diarizes about 3 minutes of the speech fixtures in a row, in 60 s parts: `two-voices.wav` (readers 6930 and 1320), `fleurs-ru.wav` (FLEURS readers, not named), `librispeech-6930-75918.wav` and `two-voices.wav` again; it plays and records nothing. It passes when readers 6930 and 1320 are each one person over the whole recording and at least 85 % of the English speech is attributed right ([Voice prints](../specs/voice-prints.md) R6). It prints how alike the voices of different parts are, each person and the rate. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture diarizer_joins_the_same_voice_across_parts` |
| `diarizer_keeps_the_people_of_a_meeting_apart` in `delia-speech` | Loads the diarizer and diarizes `ami-es2004a.wav`, 150 s of a real four-person meeting, as the runner does; it plays and records nothing. It passes with three to five persons, since the diarizer puts the two quietest people into one voice, and at least 80 % of the single-speaker speech on the right person under the best one-to-one mapping of people to persons ([Recording and transcription](../specs/recording.md) R33). It prints each person's time per person of the meeting, and how many persons hold two people or more. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture diarizer_keeps_the_people_of_a_meeting_apart` |
| `diarizer_names_the_people_of_real_recordings` in `delia-speech` | Diarizes every `<name>.wav` in `DELIA_REAL_CALLS_DIR` as the runner does, with its `<name>.json` truth (`{"turns": [{"speaker", "startMs", "endMs"}]}`); it plays and records nothing. The recordings stay outside the repo: for example the AMI meetings ES2004a, IS1009a and TS3003b (headset mix, groups.inf.ed.ac.uk/ami, CC BY 4.0, turns from pyannote/AMI-diarization-setup) and PriMock57 consultations (CC BY 4.0), as 16 kHz mono WAVs. It passes when, taken together, at least 75 % of their single-speaker speech is on the right person under the best one-to-one mapping. It prints each recording's persons, people and rate. | `DELIA_HW_TESTS=1`; `DELIA_REAL_CALLS_DIR`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; $env:DELIA_REAL_CALLS_DIR="<folder>"; cargo test -p delia-speech --locked -- --ignored --nocapture diarizer_names_the_people_of_real_recordings` |
| `speech_bench` in `delia-speech` | One measurement of the [Windows speech bench](#windows-speech-bench): loads Parakeet and times a load, a WAV or a meeting set on the CPU, then writes its JSON; it plays and records nothing. `tools/speech-bench.py` builds it in release and runs it, one process per measurement. Its request, meeting-set checks and scoring are tested without models by the normal Rust tests of the same file. | `DELIA_HW_TESTS=1`, `DELIA_BENCH` (set by the tool); `DELIA_MODELS_DIR` to use another models folder | `python tools/speech-bench.py run …` ([Windows speech bench](#windows-speech-bench)) |
| `a_thousand_hour_long_notes_load_and_list_within_their_bounds` in `delia-notes` | Writes 1,000 ready notes of a one-hour call each (600 lines, half of them Russian, two voice prints; 157 MB in all) to a temp folder, then times the launch load (`Notes::open`) and what the list command does (the headers, then each note's audio files and waiting engine), and counts with a test allocator the heap Notes holds after the launch and what a list asks for ([Note file](../specs/note.md) R15). It plays and records nothing and needs no model. It passes within the bounds in the test, each with its measurement and margin beside it: in the unoptimized test build, the launch load within 11 s and the list within 100 ms, at most 1 MB held and 500 KB asked for. It prints each measure and deletes its notes when it passes. | `DELIA_SCALE_TESTS=1` | `$env:DELIA_SCALE_TESTS=1; cargo test -p delia-notes --locked --test scale -- --ignored --nocapture` |
| `the_shipped_program_starts_and_answers` in the shell | Starts llama.cpp's server from `target\<profile>\llama`, which the build copies there, with the file `DELIA_LLAMA_MODEL` names, as the engine on this PC does ([Summary and follow-ups](../specs/summary.md) R28), waits for its own listener and `/health`, asks it one line through `/v1/responses` with that start's key, prints how long each took, then ends it; it plays and records nothing and sends no call content. | `DELIA_HW_TESTS=1`; `DELIA_LLAMA_MODEL`, the path of `gemma-4-E4B_q4_0-it.gguf`, which `python tools/delia.py models gemma-4-e4b-it --dir <folder>` fetches into `<folder>\gemma-4-e4b-it\`, checking its size (5,154,941,280 bytes) and sha256; `LLAMA_SERVER_ARCHIVE_DIR` and `VC_REDIST_DIR` for the build ([Build](../operations/build.md#the-llamacpp-archive)) | `$env:DELIA_HW_TESTS=1; $env:DELIA_LLAMA_MODEL="<file>"; cargo test -p delia --locked --lib -- --ignored --nocapture the_shipped_program_starts_and_answers` |
| `the_model_host_answers_over_https` in `delia-net` | Asks the model host for the first Parakeet file of `shared/config/models.json` through the product's client: https, the Windows certificate store and proxy, the redirect rules of [Model downloads](../specs/models.md). It passes on a `200` answer and reads none of the body. It plays and records nothing. | `DELIA_HW_TESTS=1` | `$env:DELIA_HW_TESTS=1; cargo test -p delia-net --locked -- --ignored --nocapture the_model_host_answers_over_https` |
| `parakeetReadsTheReference` in `DeliaSpeechTests` | For each Parakeet variant, loads it from the models folder and transcribes the English reference `shared/fixtures/speech/librispeech-6930-75918.wav` (47 s) through Delia's own 14.96 s chunks; it plays and records nothing. It passes when every chunk decodes and the word error rate on the normalized words is at most 6 % ([Speech to text](../specs/speech.md) R7). It prints the variant, the text, the word errors and the WER. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter parakeetReadsTheReference` |
| `parakeetReadsTheSpanishReference` in `DeliaSpeechTests` | The same on the Spanish reference `shared/fixtures/speech/fleurs-es.wav` (38 s); at most 10 % ([Speech to text](../specs/speech.md) R10): at most 5 errors on 52 normalized words. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter parakeetReadsTheSpanishReference` |
| `parakeetReadsTheRussianReference` in `DeliaSpeechTests` | The same on the Russian reference `shared/fixtures/speech/fleurs-ru.wav` (40 s); at most 12 % ([Speech to text](../specs/speech.md) R9): at most 7 errors on 60 words. It reports the FLEURS guard before selection. It enforces R9 only with `DELIA_RUSSIAN_ENGINE=parakeet`; with `DELIA_RUSSIAN_ENGINE=gigaam`, it reports the rate without enforcing it. The Mac GigaAM engine and its accuracy test are not built yet. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` | `DELIA_HW_TESTS=1 DELIA_RUSSIAN_ENGINE=parakeet swift test --package-path apps/mac/Packages/DeliaKit --filter parakeetReadsTheRussianReference` |
| `theChineseInACallIsRead` in `DeliaSpeechTests` | Loads Parakeet and SenseVoice from the models folder and transcribes the English reference followed by the Mandarin one, `shared/fixtures/speech/fleurs-zh.wav` (81 s together), as one recording; it plays and records nothing. It passes when SenseVoice's set is installed and loads, every chunk decodes, at most 6 % of the English words are wrong and at most 10 % of the Chinese characters ([Speech to text](../specs/speech.md) R7, R13). It prints both texts and rates. The set comes from the app, or with `DELIA_MODELS_DIR=<folder> python3 tools/delia.py models sense-voice-small-int8 --manifest shared/config/models.json`. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter theChineseInACallIsRead` |
| `parakeetTimesTheWords` in `DeliaSpeechTests` | For each Parakeet variant, transcribes the English reference and aligns normalized decoded words to `shared/fixtures/speech/librispeech-6930-75918.words.json` with a Levenshtein backtrace, recovering across insertions and deletions. Ties in minimum edit count are broken by the smallest sum of absolute start-time differences for matched words. It passes when at least 90 % of the reference words match in order and every match starts within 0.5 s of the reference. Every decoded word, including the last, must have finite times with `0 <= start <= end <= audio duration`; adjacency is checked separately ([Speech to text](../specs/speech.md) R11). It prints how many matched, how many were within 0.5 s and the worst offset. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter parakeetTimesTheWords` |
| `fluidDiagnosticDiarizerTellsTheShortReferencesApart` in `DeliaSpeechTests` | The rejected diagnostic FluidAudio diarizer ([Mac](../platforms/mac.md#diarizer-qualification)). It loads the models from `diarizer-fluid-coreml/` in the models folder, which no manifest row installs: put there by hand the 21 files (21,599,417 bytes) of `FluidInference/speaker-diarization-coreml` at revision `7eab74f3463c736418d0eb10296261ae581146c9`, that is `Segmentation.mlmodelc/`, `FBank.mlmodelc/`, `Embedding.mlmodelc/`, `PldaRho.mlmodelc/` and `plda-parameters.json` (CC-BY-4.0, not distributed by Delia). It loads them once, then again with every Core ML warm-up prediction made to fail, and diarizes `shared/fixtures/speech/two-voices.wav` (53 s) and `shared/fixtures/speech/ami-es2004a.wav` (150 s) with configuration 25 (threshold .15, Fa .12, Fb .30, step .10, embedding minimum .40 s, batch sizes 8, 1,800 s parts); it plays and records nothing. It passes when the first load succeeds, the failing load throws, `two-voices.wav` gives 2 people and `ami-es2004a.wav` 4, and each has prints, all finite and 256-dimensional. It prints each reference's people, turns and prints; on the M3 it gave 2 people, 4 turns and 4 prints, then 4 people, 28 turns and 17 prints. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter fluidDiagnosticDiarizerTellsTheShortReferencesApart` |
| `sherpaAdapterReadsBothReferencesWithLocalWindowsModels` in `DeliaSpeechTests` | The smoke test of the selected sherpa diarizer, not its acceptance. It needs the checked-in `shared/config/transcription-mac.json`, whose `diarization` object it decodes, and the two files of `diarizer-pyannote3-campplus` in `DELIA_MODELS_DIR`, which it requires, filled by `python3 tools/delia.py models diarizer-pyannote3-campplus`. It loads both models, then diarizes `shared/fixtures/speech/two-voices.wav` (53 s) and `shared/fixtures/speech/ami-es2004a.wav` (150 s) with the recording engine’s configured threads, window step and cluster distance. It plays and records nothing. It passes when the load succeeds and each reference gives turns whose prints are all 192 finite values. With `DELIA_PROBE_OUTPUT`, it writes each reference's turns and prints to that file. On the M3 at `fb8476e` it gave 2 people, 4 turns and 4 prints, then 4 people, 25 turns and 19 prints. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR`; `DELIA_PROBE_OUTPUT` for the turns | `DELIA_HW_TESTS=1 DELIA_MODELS_DIR=<models> swift test --package-path apps/mac/Packages/DeliaKit --filter sherpaAdapterReadsBothReferencesWithLocalWindowsModels` |
| `sherpaDiarizerKeepsThePeopleOfMeetingsApart` in `DeliaSpeechTests` | The sherpa diarizer's meeting gates ([Mac](../platforms/mac.md#diarizer-qualification)), with the models and config of the smoke test: it diarizes `two-voices.wav` and `ami-es2004a.wav` with their truths `two-voices.json` and `ami-es2004a.json`, then, in a qualification mode, every `<name>.wav` in `DELIA_REAL_CALLS_DIR` with its `<name>.json` truth, each twice: without the fragment merge (raw, `fragmentLongestSeconds` and `fragmentLongestShare` both 0) and as configured (merged). A recording longer than `partSeconds` is diarized in parts and joined. It plays and records nothing. Each is scored on the 10 ms grid: persons, single-speaker speech on the right person under the best one-to-one mapping, mixed persons (two people each with at least a fifth of a person's time), missed and false speech, and overlap found, of all overlap, and false overlap. It passes when the merged `two-voices.wav` has exactly 2 persons and at least 90 % right, and every other recording has at least 4 people, as many persons as people or one more and at least 80 % right; the shares and the 4 are `diarizerGates` of `shared/config/transcription-mac.json`. `DELIA_GATE_MODE` names the mode: `held-out` needs a folder with at least one recording, each with its truth; `boundary` also needs each recording to be longer than `partSeconds`. A missing or empty folder, a recording without its truth or a mode it does not know fails the test. Without a mode it diarizes the fixtures only and says that it skipped the meetings; a folder given without a mode fails. A truth is `{"turns": [{"speaker", "startMs", "endMs", "utterance"?}], "source"?}`, the fixtures' shape: any other key, a missing or mistyped value, no turn, an empty speaker, a negative or fractional time or an end not after its start fails. With `DELIA_PROBE_OUTPUT`, it writes every score and turn to that file. [Mac diarizer gate recordings](#mac-diarizer-gate-recordings) builds the held-out and boundary folders. On the M3 at `fb8476e` it passed in the `held-out` mode and failed in the `boundary` mode, whose TS3003b gave 7 persons with 92.790 % right; the diarizer is accepted with that count miss as a known limitation, and the test keeps failing on it ([Mac](../platforms/mac.md#diarizer-qualification)). | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR`; `DELIA_GATE_MODE` and `DELIA_REAL_CALLS_DIR`; `DELIA_PROBE_OUTPUT` | `DELIA_HW_TESTS=1 DELIA_MODELS_DIR=<models> DELIA_GATE_MODE=held-out DELIA_REAL_CALLS_DIR=<folder>/held-out swift test --package-path apps/mac/Packages/DeliaKit --filter sherpaDiarizerKeepsThePeopleOfMeetingsApart` |
| `nemotronKeepsThePeopleApartAndPrintsTheirVoices` in `DeliaSpeechTests` | Set both `DELIA_HW_TESTS=1` and `DELIA_NEMOTRON_TESTS=1`. Uses both speaker sets, the same meeting gates and the composite below. It fails if the optional engine falls back or produces no CAM++ prints. |
| `sherpaDiarizerJoinsTheSameVoiceAcrossParts` in `DeliaSpeechTests` | The sherpa diarizer's link calibration ([Voice prints](../specs/voice-prints.md) R6), with the models and config of the smoke test: `two-voices.wav` (readers 6930 and 1320), `fleurs-ru.wav` (the Russian readers), `librispeech-6930-75918.wav` and `two-voices.wav` again, each followed by 1 s of silence (197.24 s), diarized in 60 s parts and joined at each link similarity from .20 to .70. It plays and records nothing. Each person stands for the reader it overlaps most. It passes when, at the configured `linkSimilarity`, readers 6930 and 1320 are one person each, at least 85 % (`diarizerGates.crossPartsCorrect`) of the English speech is on its reader's person and no English person holds any of the Russian speech. It prints each similarity's persons, readers and rates; with `DELIA_PROBE_OUTPUT`, it writes them and the turns to that file. On the M3 at `fb8476e` every similarity gave one person per English reader, 86.611 % right and no Russian speech in an English person. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR`; `DELIA_PROBE_OUTPUT` | `DELIA_HW_TESTS=1 DELIA_MODELS_DIR=<models> swift test --package-path apps/mac/Packages/DeliaKit --filter sherpaDiarizerJoinsTheSameVoiceAcrossParts` |
| `liveFileReplayLatency` in `DeliaNotesTests` | The cheap live path on a meeting file ([Recording and transcription](../specs/recording.md) R34), with a live view held visible throughout. It loads and warms the selected Parakeet set once, timed apart, then feeds `DELIA_LIVE_FILE` in real time, in blocks of `measurement.liveFeedMs`, to the production `runLive`, the shared `DecoderPool` and a live tail of `live.keepSeconds` per source: the microphone is the file and the computer's sound the same file `measurement.liveShiftSeconds` later, both followed by `measurement.liveTailSeconds` of silence. Each publication is saved with `NoteStore.replaceLive` in a temporary folder. It plays and records nothing. It writes `DELIA_LIVE_OUTPUT`: every window as the worker closed it (source, start, end, whether it was silent and when it closed), with its decodes (start, end, length and words; a second one is its blank recovery) and when its source's publication was saved after them, every published word with its first publication and its latency from the moment its audio was fed, each source's nearest-rank p50, p95 and maximum over every published word, its live WER against `<file>.txt` (every insertion, deletion and substitution), blank and gap seconds and largest buffer, the decodes, recoveries and overlaps, the decoded-audio and API-input ratios, the load and warm-up seconds, the replay's wall and CPU seconds and the process's CPU from the load on. With `DELIA_LIVE_TIMES`, a `{"words": [{"text", "start", "end"}]}` file of the reference's word times, it adds each source's reference-matched diagnostics: each reference word's first publication with the same normalized text starting within 1 s, their latency, coverage and unmatched words. It passes when each source's p95 is at most `live.maximumLatencySeconds` and no window overlaps another; a window still open when the feed ends is left, as at Stop. | `DELIA_HW_TESTS=1`, `DELIA_LIVE_FILE`, `DELIA_LIVE_OUTPUT`; `DELIA_LIVE_TIMES` and `DELIA_MODELS_DIR` optional | `DELIA_HW_TESTS=1 DELIA_LIVE_FILE=<wav> DELIA_LIVE_OUTPUT=_prive/transcription/<SHA>/live/file-replay-ultra-<run>.json swift test --package-path apps/mac/Packages/DeliaKit --filter liveFileReplayLatency` |
| `afterStopFileDecodeOfTheLiveReplay` in `DeliaNotesTests` | The paired after-Stop decode of `liveFileReplayLatency`'s two timelines: it loads and warms the engine once, then decodes each chunk with sound of the speech settings' plan once at `.utility`, as the run after Stop does, and writes `DELIA_LIVE_OUTPUT` with the decode's wall and CPU seconds, the chunks and words, and the load. It passes when it hears words. | as `liveFileReplayLatency`, without `DELIA_LIVE_TIMES` | `DELIA_HW_TESTS=1 DELIA_LIVE_FILE=<wav> DELIA_LIVE_OUTPUT=<json> swift test --package-path apps/mac/Packages/DeliaKit --filter afterStopFileDecodeOfTheLiveReplay` |
| `modelHostHTTPSThroughDeliaNet` in `DeliaTranscriptionBenchTests` | One GET of the smallest pinned row of `shared/config/models-mac.json` through DeliaNet's `ModelDownloader`, into a temporary folder, with the row's allowed HTTPS redirects; it checks the exact size and SHA-256. No call content is sent. It writes `https-<n>.json` ([Mac transcription bench](#mac-transcription-bench)). | `DELIA_HW_TESTS=1`; the network | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter modelHostHTTPSThroughDeliaNet` |
| `liveBothSourcesLatency` in `DeliaTranscriptionBenchTests` | Three `live-capture` bench runs: the real microphone and process tap record while the reference (`librispeech-6930-75918.wav`, or `DELIA_LIVE_REFERENCE`) plays through the speakers from `captureOnsetSeconds` after Record, with a live view visible throughout; each publication is saved by `NoteStore.replaceLive` and shown by a selected `TranscriptModel` before its words count as published; then the exact Stop and the run after Stop with the diarizer. Every word of the reference's `<name>.words.json` is scored on each source: the first publication of the same normalized text starting within `referenceMatchSeconds` (1 s) of the word, moved to the onset, matches it, and the 95th percentile of the reference words' latencies counts each unmatched word as never published. It passes when both sources publish words, no sample is dropped, that percentile is at most `live.maximumLatencySeconds` (6 s) on each source, so more than 5 % omitted words fail it, no word starts more than `captureOnsetToleranceSeconds` before the reference began, the capture is complete and the note is ready. It writes `live-both-<n>.json`. | `DELIA_HW_TESTS=1`, `DELIA_MODELS_DIR`, `DELIA_TRANSCRIPTION_BENCH`, `DELIA_PERMISSIONS_ALREADY_GRANTED=1` (the owner granted microphone and system audio beforehand; nothing asks) | `DELIA_HW_TESTS=1 DELIA_MODELS_DIR=<models> DELIA_TRANSCRIPTION_BENCH="$bench" DELIA_PERMISSIONS_ALREADY_GRANTED=1 swift test --package-path apps/mac/Packages/DeliaKit --filter liveBothSourcesLatency` |
| `theWatchSeesAProcessTakeAndLetGoOfTheMicrophone` in `DeliaCaptureHardwareTests` | Meeting detection's watch on the real audio server ([Meeting detection](../specs/detection.md) R1, R7): the test's own process opens the default microphone for about a second through `AVAudioEngine`, dropping its samples, then lets go. It plays and records nothing. It passes when the watch, woken only by the server's notifications, names the process within 10 s of the open and drops it within 5 s of the close, and prints both times. | `DELIA_HW_TESTS=1`; the microphone allowed for the terminal | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter theWatchSeesAProcessTakeAndLetGoOfTheMicrophone` |
| `theFreshReadNamesEveryProcessOrVanishes` in `DeliaCaptureHardwareTests` | The watch's fresh read on the real audio server ([Meeting detection](../specs/detection.md) R5): the process list, every process's identity and its input, read once through `MicrophoneWatch.recheck`. It opens no device, plays and records nothing. It passes when the read answers with the processes holding the microphone, not as failed, and prints only numbers: how many processes there were and hold the microphone, and each kind of read that failed (the list, a pid, a bundle id, an input) with its statuses. | `DELIA_HW_TESTS=1` | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter theFreshReadNamesEveryProcessOrVanishes` |
| `stopWhileLiveLoadsKeepsCutoff` in `apps/mac/AppTests/ControllerHardwareTests.swift` | The real `RecordingController` and `CaptureSession` on the real microphone and process tap, with the production `TranscriptionCoordinator`, the selected Parakeet set and the accepted diarizer loaded to ready and a live view visible; the next live model load is held from its start. The click comes exactly `stopAfterSeconds` (0.2 s) after Record, never waiting for the loader; the scenario fails when the load was not held at that moment. The load is let go only after the controller is idle. It reads the saved note once it is no longer processing and passes when it is durably ready, its saved end is the click's cutoff within `stopLimitMs` (500 ms), every recorded WAV has exactly its saved Stop length, and its live sequence is unset: the late load published nothing. It writes `short-stop-<n>.json` with the click to idle and click to ready times. | `DELIA_HW_TESTS=1`, `DELIA_MODELS_DIR`, `DELIA_PERMISSIONS_ALREADY_GRANTED=1`; `check-capture-controller.py` sets `DELIA_CHECKOUT` | `DELIA_HW_TESTS=1 DELIA_MODELS_DIR=<models> DELIA_PERMISSIONS_ALREADY_GRANTED=1 python3 apps/mac/scripts/check-capture-controller.py --filter stopWhileLiveLoadsKeepsCutoff` |
| `-DeliaTranscriptionCheck` (owner) | The Debug app's own check ([Mac](../platforms/mac.md#the-run-check)): Record and Stop 0.2 s later through the same controller functions as the buttons, the saved note durably ready with its end at the click and every WAV at its Stop length, then `quietSeconds` (600 s) of the app with nothing to do, within `quietMaximumWakeups` (30) idle and interrupt wakeups and `quietMaximumCpuSeconds` (0.05 s) of CPU. It writes `PASS transcription click-to-ready <s> note-end <ms> quiet <n> wakeups <s> cpu-s` or `FAIL transcription check`. | `DELIA_HW_TESTS=1`; both capture permissions granted to the Debug app; the models cloned into the check data folder's `models/` | [Mac](../platforms/mac.md#the-run-check) |
| `stopToReadyAndTwoHourTranscript` in `DeliaTranscriptionBenchTests` | `file-run` on `english-hour.wav` and `russian-hour.wav` from `DELIA_HOUR_DIR`, each as both sources, through ASR, the accepted diarizer, prints and the ready save, each followed by `progress-saves` on a copy of its note in its own process; then `scale` on the English hour block-copied to 7,200 s, which also writes a dense synthetic two-hour note, and `open` of both in a fresh process. It passes when each note is ready with both complete sources still kept and each note's first open in the fresh process is within `scaleOpenTargetSeconds` (1 s). It writes `english-<n>.json`, `russian-<n>.json`, `progress-saves-<language>-<n>.json`, `scale-2h-<n>.json` and `open-2h-<n>.json`. | `DELIA_HW_TESTS=1`, `DELIA_MODELS_DIR`, `DELIA_TRANSCRIPTION_BENCH`, `DELIA_HOUR_DIR` ([Rebuild the hour inputs](#rebuild-the-hour-inputs)) | `DELIA_HW_TESTS=1 DELIA_MODELS_DIR=<models> DELIA_TRANSCRIPTION_BENCH="$bench" DELIA_HOUR_DIR=<folder> swift test --package-path apps/mac/Packages/DeliaKit --filter stopToReadyAndTwoHourTranscript` |
| `transcriptionQuietAfterCompletion` in `DeliaTranscriptionBenchTests` | `quiet` bench mode: a `file-run` of `two-voices.wav`, then `quietSeconds` (600 s) of the same process with nothing to do. It passes when no model is held and the process's idle and interrupt wakeups and CPU time stay within `quietMaximumWakeups` (30) and `quietMaximumCpuSeconds` (0.05 s). It writes `quiet-<n>.json`. The app's own quiet minutes are the owner's ([Quiet capture baseline](#quiet-capture-baseline)). | `DELIA_HW_TESTS=1`, `DELIA_MODELS_DIR`, `DELIA_TRANSCRIPTION_BENCH` | `DELIA_HW_TESTS=1 DELIA_MODELS_DIR=<models> DELIA_TRANSCRIPTION_BENCH="$bench" swift test --package-path apps/mac/Packages/DeliaKit --filter transcriptionQuietAfterCompletion` |
| `liveHiddenRecordingHour` in `DeliaTranscriptionBenchTests` | An accelerated `recordSeconds` (3,600 s) replay of the English hour (`DELIA_HOUR_DIR`, else `two-voices.wav` repeated) through capture's writer and live tail, recording alone and then with the production coordinator attached and every view hidden, both after setup's load to ready. It passes when the hidden arm loads, decodes, reads and wakes nothing and publishes nothing, and both arms write identical, complete WAVs and a 30 s tail. It writes `hidden-recording-<n>.json`; an accelerated replay proves call counts only, never energy. | `DELIA_HW_TESTS=1`, `DELIA_MODELS_DIR`; `DELIA_HOUR_DIR` | `DELIA_HW_TESTS=1 DELIA_MODELS_DIR=<models> DELIA_HOUR_DIR=<folder> swift test --package-path apps/mac/Packages/DeliaKit --filter liveHiddenRecordingHour` |
| `liveViewCatchUpFirstLine` in `DeliaTranscriptionBenchTests` | `live-catch-up` bench mode on the English hour: for each of `catchUpPositions`, a hidden recording to that second, then a view opens, first with the model released (reloaded from the compiled cache) and then held (resident). It times visibility to each source's first durable live line. Then each case on its own recording: a silent tail (read, nothing decoded or published), a missing tail (no audio before the view opens, then `catchUpContinueSeconds` of speech in real time: both sources publish), a blank tail (noise at `catchUpNoiseAmplitude` with no speech: at most a decode and its recovery per source, reported blank or published), a consumed tail (hidden and reopened with no new audio: nothing more decoded or published), an immediate reopen (hidden and shown again at once: at most one load, nothing after the last hide) and a view that stays visible after its catch-up while the reference named by `--reference <name>.words.json` (its `<name>.wav`, the R27 reference `librispeech-6930-75918` in the test) is read in real time on both sources and then `live.maximumSeconds` of silence closes its last window. In that case every reference word on each source is scored by its first durable publication: the first saved note with a live line of that source spanning the word within `referenceMatchSeconds` whose words include it, which the selected `TranscriptModel` then shows. An omission counts as never published, and each source's 95th percentile must be within `live.maximumLatencySeconds` on its own; the transcript must end showing exactly the last saved live lines. It passes when every first line follows its source's first successful decode, without waiting for a pause or a timer, nothing publishes after the view hid, and every case passes. It writes `live-catch-up-<n>.json`. | `DELIA_HW_TESTS=1`, `DELIA_MODELS_DIR`, `DELIA_TRANSCRIPTION_BENCH`, `DELIA_HOUR_DIR` | `DELIA_HW_TESTS=1 DELIA_MODELS_DIR=<models> DELIA_TRANSCRIPTION_BENCH="$bench" DELIA_HOUR_DIR=<folder> swift test --package-path apps/mac/Packages/DeliaKit --filter liveViewCatchUpFirstLine` (it passes `--reference shared/fixtures/speech/librispeech-6930-75918.words.json`) |
| `launchVerifiesAndReloadsEveryModelSet` in `DeliaTranscriptionBenchTests` | `launch` bench mode: what each launch of the app costs, its setup check hashing every file of both sets with `ModelCatalog.verifyAndInstall` and loading each once with `ModelLoader`. A result, not a gate. It writes `launch-<n>.json`. | `DELIA_HW_TESTS=1`, `DELIA_MODELS_DIR`, `DELIA_TRANSCRIPTION_BENCH` | `DELIA_HW_TESTS=1 DELIA_MODELS_DIR=<models> DELIA_TRANSCRIPTION_BENCH="$bench" swift test --package-path apps/mac/Packages/DeliaKit --filter launchVerifiesAndReloadsEveryModelSet` |
| `transcriptionFullRunEnergy` (owner) | Battery energy of a whole `file-run` of an hour, ASR, diarization and ready save, three runs each after its own 60 s quiet baseline ([Mac transcription energy](#mac-transcription-energy)). | `DELIA_HW_TESTS=1`; the owner's `sudo -v` beforehand, on battery | `DELIA_HW_TESTS=1 apps/mac/scripts/transcription-energy.sh english _prive/hour/english-hour.wav`, then `russian _prive/hour/russian-hour.wav` |
| `anHourLongCallOnApplesModel` and `aRepetitiveHourOnApplesModel` in `apps/mac/AppTests/AppleModelLongCallTests.swift` | Plays and records nothing: sends a synthetic English call of about 54,000 characters, a line every 6.5 s by four people, through the summary runner's requests on Apple's on-device model, which generates on this Mac for minutes: a realistic hour (eight topics with their own facts in varied words, small talk and fillers, no line said twice), and the stress case, a call that repeats every 12 lines. For each request it prints its kind (part, merge or final), its characters, the tokens of its instructions and prompt (the notes' schema included), and its answer's characters and tokens, the tokens of the output as the model wrote it (a round's groups and a point not yet whole included), and the sum of the three, or its failure with what was written before it, then that text; at the end the parts, the rounds, the time, the largest sum and whether it fit. It fails when no summary is saved or a sum is over the model's context ([Summary and follow-ups](../specs/summary.md) R3). The controller runs it; no agent does without its say | `DELIA_MODEL_TESTS=1` | `DELIA_MODEL_TESTS=1 python3 apps/mac/scripts/check-capture-controller.py --filter anHourLongCallOnApplesModel`, or `--filter aRepetitiveHourOnApplesModel` |
| `anHourLongCallInA4096TokenContext` and `aRepetitiveHourInA4096TokenContext` in `apps/mac/AppTests/AppleModelLongCallTests.swift` | The same two calls, with the context the adapter reads set to 4096 tokens, as on macOS 26: the limit is 5,000 characters and the token guard counts against 4096, while the model here still has its own, so a request is never cut. It prints the same, and fails when no summary is saved or a request's instructions, prompt and answer are more than 4096 tokens | `DELIA_MODEL_TESTS=1` | `DELIA_MODEL_TESTS=1 python3 apps/mac/scripts/check-capture-controller.py --filter anHourLongCallInA4096TokenContext`, or `--filter aRepetitiveHourInA4096TokenContext` |
| `aDenseHourInA4096TokenContext` in `apps/mac/AppTests/AppleModelLongCallTests.swift` | A dense call at 4096 tokens: a line a second for 4,000 seconds, past the first hour, mostly short replies with a decision every twelfth line, so each part holds hundreds of times, which the notes' choices thin. It prints and fails as the others do | `DELIA_MODEL_TESTS=1` | `DELIA_MODEL_TESTS=1 python3 apps/mac/scripts/check-capture-controller.py --filter aDenseHourInA4096TokenContext` |
| `aSpanishCallWithAnEnglishTemplateIsSummarisedInSpanish` in `apps/mac/AppTests/AppleModelLongCallTests.swift` | Plays and records nothing: sends Apple's on-device model one short synthetic Spanish call with the English `general` template and R2's closing line, prints the answer, and fails unless it is more Spanish than English ([Summary and follow-ups](../specs/summary.md) R2) | `DELIA_MODEL_TESTS=1` | `DELIA_MODEL_TESTS=1 python3 apps/mac/scripts/check-capture-controller.py --filter aSpanishCallWithAnEnglishTemplateIsSummarisedInSpanish` |
| `anHourLongCallOnThisMacsProgram` in `DeliaNetTests` | On this Mac's program on the chip ([Summary and follow-ups](../specs/summary.md) R28): it plays and records nothing, sends no input and reaches no other host. Before each call, and every 2 s while the program writes, it reads whether any app uses a microphone, any of them (`kAudioProcessPropertyIsRunningInput` of each audio process, as meeting detection reads it), opening nothing; while one does, or while macOS does not say, it refuses with why, and one that comes into use while the program writes ends it as a call does (`callStarts`), so the graphics chip is not loaded through a call. It first ends a program of the staged path that an interrupted run left (`endOrphans`). It starts the staged `apps/mac/Vendor/llama/llama-server` through `LocalProgram`, as the app is to, with the Gemma 4 E4B file `DELIA_GEMMA_PATH` names, which must have the size `shared/config/models.json` pins, and summarizes with the `general` template a synthetic English call of about 57,500 characters (642 lines by four people, a line every 6.5 s, about 69 minutes), then, after ending the program, a Russian one of the same size (601 lines, about 65 minutes), each in one request of R3's 60,000 characters. For each call it records the start's seconds, cold for the first start of the run and warm for the second, the request's seconds, the counts of input, cached and output tokens from the response's `usage`, the child's peak footprint (`ri_lifetime_max_phys_footprint`), the response status or the reason generation ended early, the share of the answer's lines that are distinct and its longest run of one repeated line, and the summary; it writes each whole answer, cut or not, beside the JSON as `<name>.en.txt` and `<name>.ru.txt`; for the run, whether a start fell back to the processor, the memory installed and whether it meets `download.minMemoryBytes`, the performance cores and the threads. Then, if both calls were written and no microphone is in use, it sends the English call once more and, 10 s after the request was sent, starts a call through `callStarts`, recording how long the program took to exit (`callEnd.seconds`, SIGKILL at once) and what the request failed with (`callEnd.request`, `call`). It prints each call and writes the whole as JSON to `DELIA_HW_OUT`, a start that fails as that call's `failure`. It uses the app’s model, transcript language hint and script filter. It fails when either call gets no complete summary (including a reply cut at the token limit), a microphone was in use, or the call's end took 1 s or more, and ends the program before it returns. The controller runs it; no agent does. `python3 tools/delia.py models gemma-4-e4b-it --manifest shared/config/models.json --dir _prive/models` fetches the file, checking its size and sha256 ([The delia.py tool](tools.md)). | `DELIA_HW_TESTS=1`; `DELIA_GEMMA_PATH`; `DELIA_HW_OUT`; the program staged by `apps/mac/scripts/fetch-llama-server.py` | `DELIA_HW_TESTS=1 DELIA_GEMMA_PATH="$PWD/_prive/models/gemma-4-e4b-it/gemma-4-E4B_q4_0-it.gguf" DELIA_HW_OUT="$PWD/_prive/on-this-mac/<name>.json" swift test --package-path apps/mac/Packages/DeliaKit --filter anHourLongCallOnThisMacsProgram` |
| `transcriptionCaptureEnergy` (owner) | Battery energy of a full-hour `live-capture` with the reference played, a live view visible, and its run after Stop, three runs each after its own baseline; and the hidden hour as `hidden` pairs, recording alone against hidden, alternating order ([Mac transcription energy](#mac-transcription-energy)). | `DELIA_HW_TESTS=1`; the owner's `sudo -v`, on battery; both capture permissions granted | `DELIA_HW_TESTS=1 apps/mac/scripts/transcription-energy.sh capture _prive/hour/english-hour.wav`; `DELIA_HW_TESTS=1 apps/mac/scripts/transcription-energy.sh hidden _prive/hour/english-hour.wav` |

The playback tests use the default output, while capture prefers the communications output. Both must resolve to the intended device. Temporary recordings can remain if a test panics before cleanup. The multipart test uses 60 s parts in its body; its ignore message says 30 s. These are test assertions and prerequisites, not results from a current hardware run.

## Local model comparison

`tools/model-research.py` runs a finite set of local trials on demand. It uses Delia's pinned llama.cpp server and
synthetic English, Russian and Spanish meetings from `shared/config/model-research.json`. It never opens a note,
reads the user's settings, contacts a model provider or changes the app. The download step below needs a connection.
Each trial sends the same stateless Responses request as the app. The filter in `extra_params.grammar` uses
both the instructions and the input, including signs the meeting uses. Output from an incomplete response is
kept for diagnosis and always fails the trial's format check. The Responses endpoint gives token counts and
the reason generation stopped. Use elapsed time for speed comparisons because it omits separate decoding rates.
The study digest includes the script table. Allow room for each selected file and the server's full context in memory. Run the trials on an otherwise idle host.

On the Mac, prepare the [server](../operations/build.md#mac) and run from the checkout root. On Windows or Linux use
the matching build's `llama` directory with its executable and libraries. Use `python` on Windows.

```sh
models="$PWD/_prive/model-trials"
mkdir -p "$models"
python3 tools/delia.py models gemma-4-e4b-it --dir "$models" --manifest shared/config/models.json
python3 tools/delia.py models gemma-4-e2b-it --dir "$models" --manifest shared/config/models-research.json
python3 -I tools/model-research.py --server-dir apps/mac/Vendor/llama --models "$models" \
  --set gemma-4-e4b-it --set gemma-4-e2b-it --profile shipped --profile compact \
  --suite all --rounds 2 --alternate --output "$models/comparison.json"
```

To include other candidates, fetch `gemma-4-12b-it`, `ministral-3-3b` or `qwen-3.5-4b` from the research manifest
and add each set to the command. The 12B model exhausted the available memory budget in a 16 GB M1 test with
the full context even with the compact cache. Run that trial on a host with more available memory.
The tool verifies the size and SHA-256 of every selected weight and server file before starting. Each set and profile
gets a fresh offline server on loopback. With `--alternate` each round also starts fresh, reverses the previous
round's order of model and profile pairs and gets separate results marked with the round number. Use an even
number of rounds to balance first and last place. Without that flag each pair runs all its rounds on one server.

To compare loading the same weights, select `--profile auto-loading --profile on-demand --rounds 2 --alternate`.
Both profiles set temperature to zero and keep the app's context size and prompts. The first uses llama.cpp's
[automatic loading](https://github.com/ggml-org/llama.cpp/blob/v1.2.0/tools/server/README.md) for eligible tensors
larger than 4 GiB. The second reads the rows of all eligible tensors as needed, including Gemma 4 E4B's
per-layer token embeddings. Compare the actual answers as well as the measurements.

Use `--profile processor` to exercise the app's processor fallback, with no GPU layers and the platform's
`processorArguments`. To isolate the effect of repacking weights for CPU instructions, compare
`--profile processor-repack --profile processor-mapped --rounds 2 --alternate`. Both use the same
processor launch and set temperature to zero. The second leaves the weights in their mapped file layout.
Repacking can cost extra memory at startup. Keep the memory guard on and count stopped launches.

The default is the app's model and settings. `compact` tests flash attention
and an 8-bit key/value cache at the same context length. `greedy` sets temperature to zero. `compact-greedy` combines
the two. `previous` replays the earlier task and question prompts against the same cases. It keeps the original
transcript language instruction even for written notes. `shipped` uses the language of My notes in the absence
of a transcript. A language chosen by the user takes priority in both profiles. `grounded` tries an alternative prompt for questions across calls. `focused` changes the
general summary and action list instructions. Scoring rejects unsupported transcript times, including hour-long offsets.
It checks headings and introductory labels such as “Recap” against a fixed list in the other two languages.
This catches known mistakes and still requires a human check of the answers.

- `standard` (default) asks for a summary, action list, title, cited answer and an answer absent from the transcript
  in each language, 15 requests per round.
- `writing` runs just those nine writing tasks. The cases use the app's automatic language choice for summaries,
  including the detected Russian instruction, and each meeting's language for the title fallback.
- `questions` runs the six questions above and nine more over pairs of related calls in both orders, 24 requests
  per round. Each pair offers a saved summary of one call and the transcript of the other. A correct answer cites
  the right call, quotes the transcript time only when applicable and never treats an unrelated count as a price.
  The study measures answer generation given a set of calls. Search ranking and the single-note Ask prompt have
  their own tests.
- `followups` checks nine more task lists. A declined offer should produce one sentence explaining that the
  meeting has no tasks. The checks accept equivalent wording such as “No commitments were found” and
  “Ничего не согласовано”. Repeating the language or formatting instructions in that sentence fails the check.
  A reassigned job should give only the final owner, deadline and time, even after an hour.
  Tasks without dates should stay undated and name the recipient identified by the saved summary.
  The report names each scenario.
- `languages` asks for an action list from the declines and reassignments in each of the two other languages,
  12 requests per round. Checks include the translated weekday and the absence of the old owner and deadline.
  Known mistranslations such as changing review to revision or bringing a deadline forward also fail.
- `notes` checks 21 task lists. Six have commitments in typed notes alone or beside a separate spoken task.
  A time from the transcript belongs only to the spoken task. The other 15 add a background fact such as
  “Costs are provisional.” on its own or alongside a call. It must never create a new task.
- `combined` asks two questions in one message, over the same pairs in both orders, 12 requests per round.
  One needs a time and two sources. Another has just one answer and should say which information is missing.
- `commitments` checks 18 task lists. A pending question, completed work or a withdrawn promise should
  leave no tasks. The same promise repeated in speech, typed notes and a summary should appear once, with
  the time of the spoken commitment. Additional written tasks need a separate line even for the same owner.
- `summaries` asks for 18 meeting summaries. Three are shared with `standard`. The others cover
  typed tasks, mixed sources, a declined or reassigned task and a repeated update in each language.
  Aim for a single supporting time per spoken point. Lists of times can crowd out the answer on long calls.
  Flag grouped or consecutive times and a spoken meeting without a single stand-alone transcript time.
  Inspect each citation against the actual line and check the meaning, order and completeness by hand.
- `discussion` compares the summary and tasks for two versions of the same conversation in each language,
  12 requests. A routine duty, a suggestion and taking notes should create no action items. Only the
  second version ends in an explicit promise. Check the owner, task, deadline and supporting line.
- `written-summaries` asks for 18 summaries without transcripts. Three are shared with `summaries`.
  A proposal, past delivery or cancellation belongs in the notes. Check that only outstanding
  assignments get boxes and that none of the answers invent times. Read the text for the difference
  between a question and a commitment, and between finished and cancelled work.
- `all` runs the union of the short suites, 147 requests per round.
- `handoff` adds a separate test of three summaries, one per language. In excerpts from a film screening
  meeting, an editor needs subtitles, the venue changes and the tickets still need fixing. Check that the
  first task cites the acceptance of the request, and that the last speaker gets the second task. Neither
  routine work nor the unanswered request about food should become an assignment. Check the final venue
  against the decision and read the summary for any confusion about the earlier booking.
- `long` runs separately. Each round asks for three summaries, with one request per call.
  Four speakers cover six topics in order over about an hour in English, Russian or Spanish. Each update has a
  distinct wording. The English and Russian calls are the same ones the Mac's `anHourLongCallOnThisMacsProgram`
  uses. Both generators read `longCalls` from the research config. Their tests check each user message against
  the same SHA-256 digest in that file. The Python tool only builds text.
  It runs no microphone checks and needs no device permissions. The six spot checks per call each look for
  a specific fact, such as the release date or the budget, and an adjacent time from a point in the
  transcript where the same fact occurs. Several checked facts sharing one time get flagged for review.
  Each task needs one transcript time because these calls have no written notes. Across writing suites,
  empty or doubled checkboxes and a task written with the wrong list marker also get flagged. A visible
  checkbox that starts with another supported bullet or a list number still gets checked for its owner,
  task, deadline and time. The unexpected marker counts against format even when the content is right.
  An omission can be a legitimate editorial choice. Check paraphrases,
  tasks, what each time actually supports and whether repeated topics crowd out later decisions by hand.
  This suite can take many minutes per call. For one pass, use the command above with `--profile shipped`,
  `--suite long --rounds 1` and the desired model sets.
- `recall` repeats those three calls with four lines replaced. The product name in the first line, a
  prototype count midway through the call and a venue change at the end each occur once. The original
  venue appears a quarter of the way through. Check whether the summary treats the final venue as current.
  The automatic checks look for the three details and their sources. They cannot tell which venue the
  summary presents as final.

With `--output`, the UTF-8 JSON report under `_prive` is replaced after each trial. Without it the command writes
one report to standard output at the end. Each report includes artifact and study hashes, each reply and failed
check, counts by language and task, server startup and request times. Replies record the user text length, prompt
tokens and cached tokens when reported, generated tokens, finish reason and count of cited times, including
repeats. Rounds on one server may reuse prompt tokens. Compare the first request on fresh servers with
`--alternate`. A reported truncation or a prompt plus reply longer than the configured context counts as a
failure even with a normal finish reason. A server can omit truncation information. A clean finish alone
does not establish that the model read the whole call. A task can fail for several reasons,
counted separately under content, format and citation. On Mac and Linux, `readyRssBytes` samples the server's
resident memory as soon as it is ready, before the first prompt. `sampledRssBytes` is the largest sample
after an answer. Both can miss peaks and device allocations. The comparison reports the median available
startup sample in `medianReadyRssBytes`, or null without measurements. `medianStartupAndFirstSeconds` takes
the median of the launch time plus the first request time for each fresh server. This includes work the
server defers until the first prompt. A failed trial retains completed answers and records a failure. The tool
continues with the remaining combinations, then exits nonzero. Progress on standard error gives the answer
number, language, task, elapsed time and number of flagged checks without the prompt or reply. Interrupting
a trial with Ctrl+C saves the completed replies, marks the report as `interrupted`, skips the remaining
runs and the comparison, and exits with status 130.

On the Mac the tool checks system memory before each server launch and every half second while it runs,
including during startup and long requests. A warning or critical pressure level, an unreadable counter or
32 MiB of additional system swap in one trial stops the study. It stops only its own server, keeps completed
replies, marks the trial and report `memoryStopped`, omits the comparison and exits with status 1. The
readings include other apps and can miss a spike between samples. This check only runs during research.

The final report adds `comparison` once every scheduled trial has been attempted. It groups replies by model set
and profile across both running orders. Medians use all individual timings. Startup is measured separately from
requests and `wallSeconds` sums request times. If any trial fails, that combination lists its count of failures
without a score. Intermediate reports keep the individual trials for inspection.

A missed content check is a measurement. Read the replies, including passing ones. The checks look for particular
facts and formatting and can miss errors or reject good paraphrases. Before changing a shipping model, compare
repeated runs on the same hardware, reverse the trial order, check long calls and supported languages, and review memory use, download
size, redistribution terms and each platform's runtime. There is no automatic selection or background job.

## Windows sleep and wake

A sleep in the middle of a call ([Recording and transcription](../specs/recording.md) R38, R39) needs a real sleep, which no test and no agent starts: the owner runs it by hand. On a Modern Standby PC, where `powercfg /a` lists "Standby (S0 Low Power Idle)", the sleep is Modern Standby; on another PC it is S3. Use the normal Delia with Parakeet installed, on AC power, with nothing else playing, and write what each step shows, with the PC's sleep state, in `_prive/capture/windows-sleep.md`. A and B below are the elapsed times the window or the tray menu shows; the silence check reads a WAV of the note's folder, `%LOCALAPPDATA%\cloud.lazarev.delia\notes\<id>\`, with this command, where `<from>` and `<to>` are seconds on the recording:

```powershell
python -c "import sys, wave, array; w = wave.open(sys.argv[1]); a = array.array('h', w.readframes(w.getnframes())); r = w.getframerate(); s, e = (int(float(t) * r) for t in sys.argv[2:4]); print(f'{len(a) / r:.1f} s long; {sum(1 for v in a[s:e] if v)} non-zero samples from {sys.argv[2]} s to {sys.argv[3]} s')" <wav> <from> <to>
```

1. **The request.** Record. In an administrator terminal, `powercfg /requests` lists `delia.exe` under SYSTEM with "Recording a call" ("Идёт запись звонка" in Russian), and not under DISPLAY. Pause: it is still listed. Resume, then Stop: it is gone.
2. **A sleep while recording.** Record and say "one, two, three". Note A, then sleep the PC from Start > Power > Sleep. Leave it asleep for at least 2 minutes by a clock, then wake it and sign in. Note B as soon as Delia shows it, run `powercfg /requests` in the administrator terminal and note whether `delia.exe` is still listed. Say "four, five, six", wait 10 s, then Stop. It passes when:
   - B − A is at least the time asleep, less a few seconds;
   - within a few seconds of the wake, each source shows its device again in the tray menu, and the microphone's level moves when you speak;
   - once the note is ready, its transcript holds both phrases, the second at a time after B;
   - the silence check on `mic.wav` from A + 2 to B − 2 prints 0 non-zero samples, and the WAV's length is the note's, within a second.

   Also note the warnings the note keeps on each source.
3. **A sleep while paused.** Record, say "one, two, three", Pause and note A. Sleep for at least 2 minutes, then wake. Delia still says "Paused", both sources say "Paused" in the tray menu, the microphone's privacy indicator stays off and the elapsed time counts the sleep. Resume, note B, say "four, five, six", wait 10 s, then Stop. It passes when the transcript holds both phrases and the silence check on `mic.wav` from A + 2 to B − 2 prints 0 non-zero samples.
4. **The idle timeout.** This takes as long as the sleep timeout in Settings > System > Power > Screen and sleep, which stays as it is. Note the clock time, Record, and leave the PC untouched for the plug-in sleep timeout plus 5 minutes; the screen may turn off. Then Stop, and list the sleeps Windows logged since that time (506 enters Modern Standby, 42 enters S3):

   ```powershell
   Get-WinEvent -FilterHashtable @{LogName='System'; ProviderName='Microsoft-Windows-Kernel-Power'; Id=42,506,507; StartTime='<clock time>'} -ErrorAction SilentlyContinue | Format-Table TimeCreated, Id
   ```

   It passes when no 506 or 42 is listed after that time. For one that is, run the silence check on `mic.wav` across its time, and note whether the recording went silent there. Repeat while paused.
5. Delete the test notes.

## Mac accuracy evidence

Commit and push the implementation, tests and command docs before a measured run. Require `git status --porcelain` to be empty, build from that commit, and check the tree again. Keep the measured output under the full tested SHA, separate from later documentation commits. With the retained model set in place, run from the repository root:

```sh
tested_sha="$(git rev-parse HEAD)"
gate="$PWD/_prive/gate/$tested_sha"
mkdir -p "$gate"
set -o pipefail
DELIA_HW_TESTS=1 DELIA_RUSSIAN_ENGINE=parakeet swift test --package-path apps/mac/Packages/DeliaKit --filter HardwareTests 2>&1 | tee "$gate/accuracy.txt"
```

Preserve the pipeline's exit status. Never overwrite an indexed artifact: give a rerun a new name. `_prive/gate/evidence.json` has `schema: 1`, a `measurements` list and a `decision` object. Each entry records the engine, variant, actual `testedSHA`, relative `artifact` path, `artifactSha256`, input and model-manifest hashes, and `russianDecision` at capture time. Validate the hashes before using an entry. R7, R10 or R11 failure makes that variant ineligible. A Russian rate above 12 % is recorded separately; it does not reject a possible GigaAM branch. Ultra is selected by meeting accuracy and passes both Russian guards; use `DELIA_RUSSIAN_ENGINE=parakeet` when checking R9. Its accepted energy baseline and the decision evidence are in [Mac](../platforms/mac.md). Record the measured results and evidence map in [Mac](../platforms/mac.md), with the tested SHA separate from the documentation commit.

## Mac diarizer gate recordings

The sherpa diarizer's meeting gate reads real meetings from `DELIA_REAL_CALLS_DIR`, outside the repo: AMI Meeting Corpus headset mixes (CC-BY-4.0, groups.inf.ed.ac.uk/ami) with turns from the AMI manual annotations 1.6.2, one per `segments/<meeting>.<speaker>.segments.xml` element with `transcriber_start` and `transcriber_end`. `bash tools/meetings-fetch.sh` downloads the annotations (`ami/annotations.zip` in its download cache, 22,887,865 bytes, sha256 `b56e5babb2496b8795deeeda7e71178d7fbc9963f94276cf2a3f4b56ebbc9f9d`) and writes the held-out EN2005a excerpt, `_prive/meetings/en-ami-en2005a.wav` (789.36 s from 68.33 s, four speakers, sha256 `e083b86cfb82a856f602f09b051aedbcbf1d97e15ca5a8b4dc56a2937ea8499e`). The boundary meeting is TS3003b whole: `https://groups.inf.ed.ac.uk/ami/AMICorpusMirror/amicorpus/TS3003b/audio/TS3003b.Mix-Headset.wav` (2,210.304 s, 16 kHz mono, 70,729,772 bytes, sha256 `0c94f3a09ab747caa7714efe8852f5ff37d36cf272b75709344991df1aa266ca`), used as it is, so it spans five parts at the 480 s limit. Each folder holds one recording: `held-out/en-ami-en2005a.wav` and `boundary/ts3003b.wav`, each with its truth beside it, written by this Python run with the annotations zip, from the folder that holds `held-out/` and `boundary/`:

```python
import json, sys, zipfile, xml.etree.ElementTree as E
z = zipfile.ZipFile(sys.argv[1])
def turns(meeting, offset=0.0, end=float("inf")):
    out = []
    for name in z.namelist():
        if name.startswith(f"segments/{meeting}."):
            speaker = name.split("/")[-1].split(".")[1]
            for s in E.fromstring(z.read(name)):
                if "transcriber_start" in s.attrib:
                    a = max(float(s.attrib["transcriber_start"]), offset) - offset
                    b = min(float(s.attrib["transcriber_end"]), end) - offset
                    if b > a:
                        out.append(dict(speaker=speaker, startMs=round(a * 1000), endMs=round(b * 1000)))
    return {"turns": out}
json.dump(turns("EN2005a", 68.33, 857.69), open("held-out/en-ami-en2005a.json", "w"))
json.dump(turns("TS3003b"), open("boundary/ts3003b.json", "w"))
```

It writes `held-out/en-ami-en2005a.json` with SHA-256 `7303600b768364915a2a716c4dbf4b09a744e5b3f21e2a0918040936f9a4f1f8` and `boundary/ts3003b.json` with `2e72eb3a1dfd7938ce318bcb31e2b9f83805e2628ece49356ba0d47bc35e6177`. The held-out and boundary runs are separate runs of the gate, `DELIA_GATE_MODE=held-out` with `DELIA_REAL_CALLS_DIR=<folder>/held-out` and `DELIA_GATE_MODE=boundary` with `<folder>/boundary`, the boundary run only after the link similarity and fingerprint are fixed in a commit.

When `DELIA_PROBE_OUTPUT` names a JSON file, each recording's raw and merged scores include `speakerCoverage`, ordered by time speaking alone, shortest first. Each entry gives `singleSeconds`, the part with at least one detected turn (`detectedSeconds`) and the part on the right label under the same one-to-one mapping as the overall score (`rightSeconds`). Equal totals favour the assignment that lets more individual speakers reach their thresholds. Only a remaining tie is settled in sorted reference order. An overlap between two detected labels counts once towards detection. Inspect these rows even when the count and overall score pass. A split label can hide a missing speaker.

A speaker with at least `diarizerGates.minSoloSeconds` of solo speech must be detected for at least `meetingCorrect` of that time and have some correctly assigned time. At `diarizerGates.fullSoloSeconds` or more, correct attribution must also reach `meetingCorrect`. With the current settings these checks start at 1.5 s and 12 s and use 80%. Shorter contributions remain in the report and the overall score. The thresholds are independent of how the engine groups fragments and makes prints. The Swift test and the Python evidence check replay `shared/fixtures/mac-speakers/coverage.json` on the same 10 ms grid.

Delia also measures any detected voice in silence (`falseSeconds`) and multiple detected voices outside reference overlap (`falseOverlapSeconds`). Each duration may be at most `diarizerGates.maxFalseShare` times the recording's reference solo time. Genuine simultaneous voices do not count against either limit. Reporting all speakers all the time fails even with a perfect assignment score.

Memory comes from `/usr/bin/time -l` around the test process itself, not `swift test`, whose own footprint it would report: build the tests, then run the bundle with SwiftPM's testing helper, from the repository root:

```sh
swift build --package-path apps/mac/Packages/DeliaKit --build-tests
bundle=apps/mac/Packages/DeliaKit/.build/out/Products/Debug/DeliaSpeechTests.xctest/Contents/MacOS/DeliaSpeechTests
sysctl vm.swapusage
platform="$(xcrun --show-sdk-platform-path)/Developer"
DELIA_HW_TESTS=1 DELIA_MODELS_DIR=<models> DELIA_GATE_MODE=<mode> DELIA_REAL_CALLS_DIR=<folder>/<mode> /usr/bin/time -l \
  /usr/bin/env DYLD_FRAMEWORK_PATH="$platform/Library/Frameworks" DYLD_LIBRARY_PATH="$platform/usr/lib" \
  "$(xcrun --find swift | sed 's|/bin/swift$||')/libexec/swift/pm/swiftpm-testing-helper" --test-bundle-path "$bundle" \
  --package-path apps/mac/Packages/DeliaKit --filter sherpaDiarizerKeepsThePeopleOfMeetingsApart "$bundle" --testing-library swift-testing
sysctl vm.swapusage
```

`/usr/bin/env` passes the test frameworks' folders on, which `/usr/bin/time`, a protected system binary, would drop, and then becomes the test process. `peak memory footprint` is the test process's lifetime peak `phys_footprint`, which holds the diarizer and nothing else of Delia's: no ASR model loads in it. `vm.swapusage` before and after gives the swap growth during the run, which other processes on the Mac also move.

To qualify the optional model, install the regular set and `diarizer-nemotron3-coreml` in the same folder. For each mode repeat the helper command with `DELIA_NEMOTRON_TESTS=1` and the filter `nemotronKeepsThePeopleApartAndPrintsTheirVoices`. It also runs the cross-language composite as a single stream. The optional probe JSON gives a score and the turn times per recording plus the composite's English share and Russian leakage. Keep that file separate from the standard evidence bundle, which requires both the raw and merged stages.

```sh
python3 tools/delia.py models diarizer-nemotron3-coreml --manifest shared/config/models-mac.json --dir <models>
```

## Mac live replay inputs

`liveFileReplayLatency` and `afterStopFileDecodeOfTheLiveReplay` read one WAV with its reference next to it, as `<name>.txt`. The inputs come from `_prive/meetings/` ([Meeting corpus](#meeting-corpus-and-reference-comparison)) and land in `_prive/live-inputs/`, which git ignores. The two English meetings are copied as they are. The Spanish items and the Russian items are each joined into one file, in sorted order, each item followed by 1 s of silence, and their references are joined with a space:

```python
import glob, shutil, wave
src, dst = "_prive/meetings", "_prive/live-inputs"
for name in ["en-ami-en2005a", "en-ami-en2004a"]:
    for ext in ["wav", "txt"]:
        shutil.copyfile(f"{src}/{name}.{ext}", f"{dst}/{name}.{ext}")
for lang in ["es", "ru"]:
    out = wave.open(f"{dst}/{lang}-set.wav", "wb"); out.setnchannels(1); out.setsampwidth(2); out.setframerate(16000)
    texts = []
    for f in sorted(glob.glob(f"{src}/{lang}-*.wav")):
        w = wave.open(f, "rb"); out.writeframes(w.readframes(w.getnframes())); out.writeframes(b"\0\0" * 16000); w.close()
        texts.append(open(f[:-4] + ".txt", encoding="utf-8").read().strip())
    out.close()
    open(f"{dst}/{lang}-set.txt", "w", encoding="utf-8").write(" ".join(texts) + "\n")
```

`DELIA_LIVE_TIMES` names a `{"words": [{"text", "start", "end"}]}` file of reference word times on the WAV's timeline. EN2005a's has 1,921 words from the AMI word annotations; no other input has one, so the others report no reference-matched diagnostics. Each run's JSON and the energy rows sampled around it go in `_prive/transcription/<tested SHA>/live/`, with `index.json` holding each file's SHA-256. The energy is not part of the test: [Mac](../platforms/mac.md#live-transcript-measurements) says how it was estimated.

## Mac speech bench

From a committed, pushed implementation with a clean tree, set up the executable and artifact folder:

```sh
set -euo pipefail
root="$PWD"
test -z "$(git status --porcelain)"
tested_sha="$(git rev-parse HEAD)"
gate="$root/_prive/gate/$tested_sha"
mkdir -p "$gate"
swift build --package-path apps/mac/Packages/DeliaKit -c release --product delia-speech-bench
bench="$(swift build --package-path apps/mac/Packages/DeliaKit -c release --show-bin-path)/delia-speech-bench"
models="${DELIA_MODELS_DIR:-$HOME/Library/Application Support/cloud.lazarev.delia/models}"
test -z "$(git status --porcelain)"
python3 -I -m json.tool _prive/gate/evidence.json > /dev/null
pmset -g batt
```

Use battery power and a quiet machine for load, hour and energy comparisons. Never replace an existing artifact. The real-time factor is audio seconds divided by decode seconds: larger is faster. The CPU and wall durations and `phys_footprint` are process measurements; swap usage is system-wide. Preferred operation assignment from Core ML is a placement plan, not a measurement of exclusive Neural Engine execution.

`delia-speech-bench`, the executable product of `apps/mac/Packages/DeliaKit` (`apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench/main.swift`), measures what a test must not: it is built once in Release (`swift build --package-path apps/mac/Packages/DeliaKit -c release --product delia-speech-bench`; `--show-bin-path` names its folder) and run as the binary, one run per process. Its work runs in one detached task at the `.utility` priority of the run after Stop, which nothing awaits, and the JSON records the priority seen while decoding; a run at another priority fails. The meeting-mode commands, isolated GigaAM runner, venv lock and fetch recipe below are also part of this bench; single-file mode keeps its original arguments. `delia-speech-bench <engine> <mode> <wav> <models folder> <checkout> <output.json> [--reference <txt>] [--hour] [--variant ultra]`, every path absolute and checked before anything else; engine `parakeet-coreml`; modes `transcribe` (load, warm up with 0.3 s of near-silence, then transcribe the WAV through a reader, one chunk in memory at a time; `--hour` refuses a WAV under 3,600 s; `--reference` adds the WER), `load` (load twice and warm up after each: load time, first-decode readiness, and the same-process second load) and `placement` (`parakeet-coreml` only: per Core ML model, from `MLComputePlan` with FluidAudio's compute units, the operations with a preferred device, their share per device in percent, and the unassigned operations apart). `--variant` selects a configured Parakeet variant over `engines.mac.parakeet.version`; only Ultra is retained. The JSON holds the wall time, the CPU time from `getrusage`, the peak and current footprint from `proc_pid_rusage` (`footprintSource` says `phys_footprint`), the swap in use from `sysctl vm.swapusage` before and after, the load and readiness times, the words, the real-time factor, and the WER when a reference is given; a first decode that gives no result, a memory or swap reading that fails, or a decode at another priority fails the run, and a failed run writes no JSON. Cold load means the bench's own Core ML cache removed first: `rm -rf ~/Library/Caches/delia-speech-bench/com.apple.e5rt.e5bundlecache` (that folder only; macOS keys the compiled-model cache by the executable's name); cached means a new process with that cache present; the same-process load is the second one in a `load` run. Every run writes its JSON under `_prive/gate/<full tested SHA>/`, named by variant, input and run number; the baseline in [Mac](../platforms/mac.md) reads those files and names the SHA. When `MLComputePlan` cannot read a model, the owner profiles a run with Instruments' Core ML template instead and the baseline says so.

The energy of one engine over an hour is measured by `apps/mac/scripts/speech-energy.sh parakeet-coreml-ultra <hour.wav> [models folder]`: it reads the application identity from `shared/config/app.json` and measurement settings from `shared/config/speech.json` (`energy`), builds the bench in Release, and by default three times takes a 60 s quiet baseline with `powermetrics --samplers cpu_power,gpu_power,ane_power,tasks --show-process-samp-norm -b 0 -i 0` and then samples one bench run of the hour. Periodic sampling is disabled; the script requests complete samples about one second apart. The bench writes its result through an unbuffered file handle, signals ready and blocks on a FIFO. The script requests the terminal sample with `SIGINFO`, awaits all tasks and power fields through the `Combined Power` line, validates every tasks section and terminal bench attribution, and only then acknowledges the bench. It retains both the launching sudo PID and the discovered powermetrics PID. Shutdown sends SIGINT to powermetrics, or to sudo if discovery failed, then escalates to SIGKILL after the configured bounded wait: it stops sudo with SIGSTOP and kills powermetrics, every process under sudo and then sudo, so a sampler that discovery missed cannot outlive sudo. Each wait lasts at least its configured time and is bounded, and termination failures are reported on stderr and reject the capture. The sampler and worker are cleaned up on every exit path. It then prints `python3 tools/delia.py energy <run> <its baseline> ...`: per run, which baseline was subtracted, the raw, baseline and baseline-subtracted joules of the CPU, the GPU and the Neural Engine and the bench's CPU time from the `tasks` sampler's `samp ms/s` column, never its ordinary `CPU ms/s` column, each sample's power integrated over its own elapsed time, the last partial sample included, then the median of the three net totals. The parser fails when a capture has no sample, any sample lacks a subsystem, complete tasks section or normalized header, the terminal sample lacks the bench's row, or the successful completion marker is absent; a failed or truncated run cannot become a measurement even when it has a bench row; the script fails when the sampler did not start, wrote no terminal sample or exited with an error, or a bench run failed. `powermetrics` needs root: the owner runs `sudo -v` first; the script checks `sudo -n true` and never asks for a password. The captures and reports land in `_prive/gate/<full tested SHA>/`, named by engine and run, and accepted captures must be added with their SHA, hashes and paths to `_prive/gate/evidence.json` before their medians are recorded as the baseline in [Mac](../platforms/mac.md). The runs, from the repository root: `apps/mac/scripts/speech-energy.sh parakeet-coreml-ultra _prive/hour/english-hour.wav`. The script also recognizes `parakeet-sherpa` and `gigaam`, but refuses them unless the recorded Russian decision is `gigaam`; these product engines are not built.

The parser tests include sanitized real samples in `shared/fixtures/speech/energy-run.txt` and `shared/fixtures/speech/energy-baseline.txt`: actual elapsed intervals, including a 155.37 ms terminal sample, and unchanged numeric fields. `shared/fixtures/speech/energy-source.json` records the source hashes and trimming; all process names except `delia-speech-bench` and `kernel_task` are placeholders. `shared/fixtures/speech/energy-terminal-unattributed.txt` pins rejection of a real terminal sample missing the bench even though the capture carries a success marker. Synthetic regressions also cover zero normalized CPU, missing tasks, failed captures and truncated samples. The owner runs measurements unplugged, on battery, and renews `sudo -v` before each engine in the same terminal. Start from a clean committed tree, and use a new implementation SHA and fresh captures after any parser, sampler or bench correction; retain earlier measurements under their actual tested SHA.

The engine stage's runs, from the repository root with `bench`, `root`, `models` and `gate="$root/_prive/gate/$(git rev-parse HEAD)"` set as above and the hour-long WAVs below built:

```
for variant in ultra; do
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

Sampler existence checks use `ps`, including for a root-owned process. Shutdown confirms both the launcher and sampler have exited before clearing their PIDs; failed termination retains them and fails the capture after bounded waits.

## Mac transcription bench

`delia-transcription-bench`, the executable product of `apps/mac/Packages/DeliaKit` (`apps/mac/Packages/DeliaKit/Sources/DeliaTranscriptionBench`), measures the assembled system path, never one engine: capture's `CaptureSession` or its writer and live tail replayed by `CaptureReplay` (compiled only in Debug or with `-DDELIA_MEASUREMENTS`, never in the shipped app), the production `LiveWorker`, `TranscriptionCoordinator`, `NoteRunner`, `NoteStore`, the selected Parakeet set and the accepted sherpa diarizer. Build it in Release once, then run the binary, one measurement per process:

```sh
swift build --package-path apps/mac/Packages/DeliaKit -c release -Xswiftc -DDELIA_MEASUREMENTS --product delia-transcription-bench
bench="$(swift build --package-path apps/mac/Packages/DeliaKit -c release -Xswiftc -DDELIA_MEASUREMENTS --show-bin-path)/delia-transcription-bench"
DELIA_HW_TESTS=1 "$bench" <mode> --checkout "$PWD" --models <models> --work <new folder> --output <new.json> [options]
```

Modes: `file-run`, `quiet` and `scale` take `--microphone` and `--system` WAVs, `open --prepared <folder>` and `progress-saves --prepared <folder> --saves <n>` read an earlier run's work folder, `live-file` replays them in real time, publishing through the store and a transcript model, with `--reference <words.json>` to score every reference word, `live-capture --microphone <reference> --seconds <s> --permissions-already-granted true` records the real devices while the reference plays, `hidden-recording --control <true|false>` is one real-time `recordSeconds` arm, `live-catch-up --reference <name.words.json>` the catch-up trials and cases, and `launch` the launch's model check. Without `DELIA_HW_TESTS=1` it runs nothing. Every path is absolute, the work folder and output must not exist, and the checkout must be clean: its SHA names the code and config measured. WAVs must be complete canonical 16 kHz mono PCM16 of equal length; a corrupt one is refused, never padded. A run that fails writes no JSON and exits 1. `live-capture` without the owner's attestation, or with the microphone not already authorized, writes `{"status": "not-run"}` and exits 2; it never asks for a permission. So does a capture whose source the OS kept silent, every sample zero, as macOS does for a process whose microphone access is not in effect: its reason names the source, as `microphone-silent`. A Stop or cleanup that failed is never classified so, even with a silent source: it fails the run with its own code.

A `file-run` copies both WAVs into a new isolated note saved processing, runs it with `NoteRunner` in a detached utility task that nothing awaits, as the final queue does, and reads the JSON only once the note is durably ready. It records continuous-clock stages from admission: `asr-release` (the pool letting the engine go), `diarizer-start`, `diarizer-end`, `ready-save` and `sweep-end`, each exactly once and in order, every decode before the release and at utility; Stop-to-ready ends at the ready save and the sweep is reported apart. A missing diarization, a stage out of order, a decode at another priority, a failed decode or ready save, or a model or activity still held is no result. Its stages start at admission: a file-run has no capture, so it reports admission to ready, and click to ready is `RecordingController`'s. `progress-saves` is a separate diagnostic, never inside a measured run: in its own process, on a copy of the largest ready note of a prepared folder, it times `--saves` whole-note progress saves through a re-transcription run's token. The first save after loading can pay the cost of reading a full transcript. Later progress writes verify that the saved bytes still match before reusing the body. `live-capture` records the record request, first nonzero sample, each publication, the engine's release, the Stop cutoff and the capture's close, decodes at `userInitiated`, then runs the captured WAVs as a `file-run`. Every exit stops its session, a failed start included, after its live work is cancelled and drained and the reference playback stopped; a Stop that throws or leaves the capture incomplete fails the run with the code `capture-stop-failed` or `capture-incomplete`, never hidden behind the failure it followed. `scale` block-copies each input to `measurement.scaleSeconds` (7,200 s) with a streaming writer that frees each block at once, as the input hashes do, so neither adds to the measured footprint, runs it, and writes a dense synthetic note beside it, a `denseWordsPerLine`-word line every `denseLineMs` for `densePeople` people with prints. `open`, a fresh process, then opens each note of that folder at least 7,200 s long `scaleOpenRepeats` times as the app's model does: body read and decode, `TranscriptModel.select` and the first anchor lookup. The first open is the process's first; the OS file cache is not purged, so it is not a cold disk read. This is the data-to-model open, not a window's rendering. The JSON holds the tested SHA, chip, memory, OS, power source and charge, variant, sets, the SHA-256 of each config file and input, the model rows' fingerprint, the stages, counts, durations, peak `phys_footprint`, disk writes, swap before and after, and CPU and wall time; never call text or paths. Private notes stay in the work folder under `_prive/`.

The opt-in tests in `SystemHardwareTests.swift` run these modes with the binary named by `DELIA_TRANSCRIPTION_BENCH`, or the harness in the test process for `liveHiddenRecordingHour` and `modelHostHTTPSThroughDeliaNet`, and write `_prive/transcription/<full tested SHA>/system/<name>-<n>.json`. A missing variable, input, model or permission fails the test; no skip passes. `DeliaTranscriptionBenchTests` also holds the ordinary tests of the metrics, traces, arguments, handshake and refusals, with fixture decoders. Durations, counts and limits are `shared/config/transcription-bench-mac.json` ([Shared configuration](../architecture/configuration.md)).

## Mac transcription energy

`apps/mac/scripts/transcription-energy.sh` is the owner's battery measurement of the whole path. It sources `apps/mac/scripts/speech-energy.sh` for its settings, sampler, FIFO handshake and shutdown, and validates each terminal sample for `delia-transcription-bench`. It refuses before building anything without `DELIA_HW_TESTS=1`, on a dirty checkout, for an unknown workload, without the owner's existing `sudo -n` authorization (it never asks) and on AC power. It then builds the bench in Release with `-DDELIA_MEASUREMENTS`, and for each of `runs` (3) takes a `baselineSeconds` (60 s) quiet baseline and samples one bench run with `powermetrics --samplers cpu_power,gpu_power,ane_power,tasks`. Workloads: `english` and `russian` (`file-run` of the hour as both sources: a reproducible workload, not an echo-free meeting), `capture` (`live-capture` for `measurement.captureSeconds`, 3,600 s, with the hour played) and `hidden` (both `hidden-recording` arms per pair, the first pair recording alone first, the next the other way). Captures, results and `energy.txt` land in `_prive/transcription/<full tested SHA>/energy/<workload>/`: per run the raw, baseline and net joules of CPU, GPU and Neural Engine and the bench's CPU time, the median net total per arm, and for `hidden` each pair's signed hidden-minus-alone difference in Wh per recording hour, never clipped. Before that, `hidden_arm_errors` in `tools/delialib/energy.py` rejects a pair unless both arms are real-time `recordSeconds` recordings that reached ready with complete, identical WAVs, the right arm each, and no live load, decode, read, timer wake or publication. `hidden_verdict` then takes the differences' mean and 95 % confidence half-width (Student's t, at least three pairs): over `maximumUncertaintyWhPerHour` (0.05) it is `inconclusive`, never a pass; otherwise `matches-recording-alone` when the interval holds zero and `differs` when it does not. Subsystem energy is an estimate, not exclusive Neural Engine use. A failed, truncated or unattributed run is no measurement. `tools/tests/test_transcription_energy_capture.py` runs the speech script's handshake tests with this script and process, its refusals, with fake `sudo` and `pmset`, and the pair checks and verdicts.

## Mac transcription evidence

The schema 3 index at `_prive/transcription/evidence.json` records the system-stage evidence ([Mac](../platforms/mac.md#system-stage-decision)), and `python3 tools/delia.py evidence _prive/transcription/evidence.json` checks it ([The delia.py tool](tools.md)). It holds the implementation SHA, its code, config and model fingerprints, the decision, the releases' publication dates and one row per workload. A `pass` row has its tested SHA, the fingerprints at that SHA, its artifacts' paths under `_prive/transcription/` with their SHA-256, and its metrics. A `not-run` row has only its reason and is allowed only for the owner's workloads. The code fingerprint is the SHA-256 of `git ls-tree -r <SHA> -- apps/mac`, the config fingerprint that of `git ls-tree -r <SHA> -- shared/config`, and the model fingerprint the bench's: the sorted `<path in set>:<SHA-256>` lines of the Parakeet and diarizer sets in `shared/config/models-mac.json`. The index never holds call content, a home path or a URL.

For `two-voices`, `ami`, `held-out` and `real-boundary`, include `speakerCoverage`, `falseSeconds` and `falseOverlapSeconds` from the recording's merged score and use its full-precision `correct` value. Each reference speaker needs one row. The checker verifies the grid, per-speaker thresholds, both false detection limits and the overall score calculated from the rows. A documented owner exception may cover an excess speaker count only for the real boundary recording. The hardware tests always report the failure, and the exception cannot waive a quality threshold. Schema 2 lacks these measurements. Retain the original index with its tested commit and run the current probes when preparing a new index.

When the owner runs a pending workload, its artifacts go under `_prive/transcription/<tested SHA>/` and its row becomes a `pass` row with these metrics, from:

| Workload | Metrics | Source |
|---|---|---|
| `live-both` | `recordSeconds`, `droppedSamples`, `unrecoveredBlankSamples`, and per source `referenceWords`, `matched`, `p95WithOmissions`, `maximumSeconds` | `live-both-<n>.json` |
| `short-stop` | `cutoffErrorMs`, `sources`, `latePublications`, `ready`, `wavsAtCutoff` | `short-stop-<n>.json` |
| `app-check` | `clickToReadySeconds`, `noteEndErrorMs`, `quietSeconds`, `wakeups`, `cpuSeconds` | The `PASS transcription` line |
| `english-energy`, `russian-energy`, `capture-energy` | Each run's `number`, `power`, `recordSeconds`, `sampleSeconds`, `baselineSeconds`, `terminalSample`, `processSamples`, `exitCode` and run and baseline joules per subsystem; `regressionRatio` and `regressionReason` | `energy/<workload>/` |
| `hidden-energy` | `differencesWhPerHour`, the hidden-minus-alone difference of each pair | `energy/hidden/` |
| `memory-8gb` | `ramBytes`, `peakBytes`, `swapDeltaBytes`, `exclusiveResidency`, `ready` | A `file-run` on the 8 GB Mac |
| `macos-26` | `os`, `checkAll`, `systemGates` | `check-all.sh` and the system tests on macOS 26 |

A tested SHA other than the index's needs its reason in `equivalentSHAs`. Then the check runs again, and the decision in [Mac](../platforms/mac.md#system-stage-decision) changes with its result.

## Meeting corpus and reference comparison

The meeting set in `_prive/meetings/` is rebuilt with `bash tools/meetings-fetch.sh` from `shared/config/meetings.json`: pinned public source URLs, exact archive byte ranges, cut spans, source sizes and SHA-256 hashes, output hashes, attribution and conversion settings. Audio and the default download cache remain under `_prive/meetings/`. On Windows it runs from Git Bash. It runs its Python with `-I`, with the first of `python3` and `python` that is Python 3.9 or later; Git Bash tries `python` first, because there `python3` can be the Microsoft Store alias. Its metadata files are written with LF on both platforms. `--output` permits an independent rebuild; `--cache` reuses sources only after size and hash verification, and `--verify-only` checks the existing set without downloading.

Use FFmpeg 9.1 and the `platformDecodes` entry in the recipe. On Apple Silicon use the Homebrew build with no extra arguments. On Windows x86-64 verify the gyan.dev essentials ZIP against the size and SHA-256 in `archive`, unzip it and put its `bin` first on `PATH`. The recipe passes `-cpuflags 0` for CPU-independent results there. The tool checks the converter version before downloading. The Vorbis and Opus decoders and resampler round floating point values differently across builds. The Mac hashes live on the items. The Windows map covers all 55 compressed Spanish and Russian excerpts. Both platforms use the same two raw English clips.

Run `bash tools/meetings-fetch.sh --check-decoder` to verify a new converter without writing a meeting set. It needs only the five compressed public sources. It prints the IDs and hashes of any changed WAVs and fails on a mismatch. On Windows the [manual CI check](../operations/ci.md#windows) can run this comparison. A full rebuild still checks all 57 WAVs and transcripts. `--verify-only` needs no FFmpeg and checks the existing set against the host platform. An unknown platform fails.

Licences were checked against [AMI](https://groups.inf.ed.ac.uk/ami/corpus/) (CC BY 4.0), [VoxPopuli Data](https://github.com/facebookresearch/voxpopuli#license) (CC0), [Kremlin.ru](https://kremlin.ru/about/copyrights) (CC BY 4.0) and the [Comai transcript database](https://zenodo.org/records/14012169) (ODC-By) on 2026-11-05; every item retains its attribution and transformations. Its `README.md`, `provenance.json`, `alignment.json`, `verification.json` and `SHA256SUMS` retain sources, licences, cut boundaries and hashes. It has 57 items, 80.34 minutes and 11,359 manifest words: two English AMI meetings (verbatim), two Russian Kremlin meetings (edited official transcripts), and 53 Spanish single-speaker excerpts from European Parliament debates (edited VoxPopuli text). Spanish includes training-split material; these comparisons cannot establish unseen-data accuracy. Edited references, numerical conventions and overlapping AMI speech also limit ordinary WER. The WAV is already the excerpt; the bench never trims it again.

Each manifest item has `id`, `language`, `title`, `sourceUrl`, `license`, `attribution`, `startSeconds`, `endSeconds`, `speakers`, `referenceKind`, `words` and `seconds`. The bench retains this metadata. Alongside the manifest, each id names a WAV and a UTF-8 text reference. It rejects an empty list, unsafe or duplicate ids (including case collisions), missing or empty metadata, unsupported language keys, missing files, noncanonical or truncated WAVs, an empty normalized reference and a duration mismatch beyond one sample. WAVs must be complete canonical 16 kHz mono PCM16. Known language keys are `en`, `es`, `ru`, `de`, `fr`.

```text
delia-speech-bench parakeet-coreml transcribe <models folder> <checkout> <output.json> --manifest <path> [--variant ultra]
delia-speech-bench gigaam-reference transcribe <models folder> <checkout> <output.json> --manifest <path> --export-chunks <jobs.json>
delia-speech-bench gigaam-reference transcribe <models folder> <checkout> <output.json> --manifest <path> --hypotheses <json>
```

Single-file transcription validates the complete canonical 16 kHz mono PCM16 WAV before the hour-duration check and before loading a model. Stereo, a different sample rate, or a truncated file fails without a measurement artifact.

All raw paths must be absolute before URLs are constructed. Meeting mode omits the positional WAV and rejects `--reference`, `--hour`, `--energy-ready`, `load` and `placement`. The two GigaAM switches are exclusive, require meeting mode, reject `--variant`, and load no engine. Unknown and repeated options fail. Existing output paths are refused. The final JSON is written atomically only after every item succeeds.

Parakeet loads and warms once. Every item runs in manifest order through the reader-based Delia transcriber with the engine's own chunk plan; each read checks utility QoS and Swift priority. JSON retains manifest, WAV and text SHA-256 values. Each item records normalized reference words, word distance and WER. Manifest `words` remains metadata: the denominator comes from DeliaCore's `normalizedWords`. Each language's WER is its sum of errors divided by its sum of normalized reference words. `threeLanguageMean` is the equal-weight arithmetic mean of English, Spanish and Russian WER; German and French are reported when present but never change that mean. `wordWeightedWER` pools all reference words. WERs in JSON are fractions; multiply by 100 for displayed percentages and percentage-point comparisons. Never average the 57 item percentages to select a variant.

The GigaAM export uses `config.chunkPlan(.gigaam)` and `planChunks(total:plan:read:)` on Russian items. It writes each non-silent chunk as unpadded PCM16 next to the jobs JSON in `<jobs stem>.chunks/`; jobs retain sequence, offset, real sample count, configured minimum decode samples, chunk hashes, source input hashes and speech-config hash. A silent item has an empty chunk list. `tools/gigaam-meetings.py` verifies those hashes and model pins before loading, pads only to the exported minimum, uses a fresh stream for every chunk, and joins the chunk texts in order. The worker count comes from shared speech config and is capped by logical processors. A failed validation or decode exits nonzero with no hypotheses artifact. The runner retains every chunk, including the last partial one, plus both wheel versions, the model set and the tested SHA; it never scores. Swift rejects missing, duplicate, extra or failed hypotheses and mismatched jobs/input/config/chunk hashes before scoring with DeliaCore.

The model `gigaam-v3-e2e-rnnt` uses the pin in `shared/config/gigaam-reference-models.json`, which no app downloads. The informational `gigaam-v3-rnnt` pin is separate in `_prive/gate/gigaam-rnnt-models.json`, created with the following recipe before its fetch. It never enters the app manifest or decides the Russian branch:

```sh
python3 -I - <<'PY'
import json, pathlib
revision = "0424d62637b37d8b7b1eb0f75a04d78dec55fdcc"
source = "https://huggingface.co/csukuangfj/sherpa-onnx-nemo-transducer-giga-am-v3-russian-2025-12-16"
files = [
    ("encoder.int8.onnx", 224570814, "0ec54e5f130a91c0f228d21795ede10b31c992a1f73e45dcd827e843a71a9b50"),
    ("decoder.onnx", 3331651, "5d1cfef155d8e07f213bd2f3229b5f6c5c29355c7fa5c1b9eb62cb1925725254"),
    ("joiner.onnx", 1440448, "fd1d02f45c2ad3d6b67cc149811ad794ab4b020ed49a0a9e2790a8619d1cddd8"),
    ("tokens.txt", 196, "17cc514451bcceac9c280068c71502f8448f99e9fb1456b8d0761651fd0392f2"),
]
rows = [{"name": "gigaam-v3-rnnt/" + name, "url": source + "/resolve/" + revision + "/" + name,
         "size": size, "sha256": digest, "license": "MIT",
         "origin": "GigaAM v3 rnnt by ai-sage; sherpa-onnx ONNX conversion by k2-fsa/csukuangfj, " + source,
         "allowedRedirectHosts": ["huggingface.co", "*.hf.co"]} for name, size, digest in files]
path = pathlib.Path("_prive/gate/gigaam-rnnt-models.json")
path.parent.mkdir(parents=True, exist_ok=True)
expected = json.dumps(rows, indent=2) + "\n"
if path.exists():
    assert path.read_text() == expected, "an existing reference pin differs"
else:
    path.write_text(expected)
PY
```

Use the committed lock `shared/config/gigaam-reference-requirements.txt` on CPython 3.14 / Apple Silicon. It pins the complete dependency set with SHA-256 hashes. Before decoding, the runner checks the installed versions of both sherpa-onnx and sherpa-onnx-core. The Swift scorer checks their recorded versions against the same lock. Regenerate hypotheses when that lock changes.

The following commands run from the repository root with a virtual environment under `_prive/`. They need no shell activation or product sherpa build.

```bash
set -euo pipefail
root="$PWD"
test -z "$(git status --porcelain)"
tested_sha="$(git rev-parse HEAD)"
gate="$root/_prive/gate/$tested_sha"
mkdir -p "$gate"
python3 -I -m json.tool _prive/gate/evidence.json > /dev/null
bash tools/meetings-fetch.sh
swift build --package-path apps/mac/Packages/DeliaKit -c release --product delia-speech-bench
bench="$(swift build --package-path apps/mac/Packages/DeliaKit -c release --show-bin-path)/delia-speech-bench"
models="${DELIA_MODELS_DIR:-$HOME/Library/Application Support/cloud.lazarev.delia/models}"
test -z "$(git status --porcelain)"
for variant in ultra; do
  "$bench" parakeet-coreml transcribe "$models" "$root" "$gate/meetings-$variant.json" --manifest "$root/_prive/meetings/manifest.json" --variant "$variant"
done
python3.14 -m venv _prive/gigaam-venv
# The committed lock pins every wheel and hash.
_prive/gigaam-venv/bin/python -m pip install --only-binary=:all: --require-hashes -r shared/config/gigaam-reference-requirements.txt
_prive/gigaam-venv/bin/python -m pip freeze > "$gate/gigaam-venv.txt"
python3 tools/delia.py models gigaam-v3-e2e-rnnt --manifest shared/config/gigaam-reference-models.json --dir "$models"
python3 tools/delia.py models gigaam-v3-rnnt --manifest _prive/gate/gigaam-rnnt-models.json --dir "$models"
"$bench" gigaam-reference transcribe "$models" "$root" "$gate/russian-chunks.json" --manifest "$root/_prive/meetings/manifest.json" --export-chunks "$gate/russian-jobs.json"
for set in gigaam-v3-e2e-rnnt gigaam-v3-rnnt; do
  _prive/gigaam-venv/bin/python tools/gigaam-meetings.py --jobs "$gate/russian-jobs.json" --models "$models" --set "$set" --output "$gate/$set-hypotheses.json"
  "$bench" gigaam-reference transcribe "$models" "$root" "$gate/meetings-$set.json" --manifest "$root/_prive/meetings/manifest.json" --hypotheses "$gate/$set-hypotheses.json"
done
```

Preserve the manifest, `tools/meetings-fetch.sh`, `shared/config/meetings.json` and input hashes with the artifacts. Index per-item and per-language WER, both means, Python and package versions, every artifact path, SHA-256 and actual tested SHA. Validate older entries before use and append new entries without relabelling earlier results.

Selection requires passing English R7, Spanish R10 and word-time R11. Among eligible variants, choose the lower three-language meeting mean; when the difference is within 0.5 percentage points, choose the lower median net energy on the hour of English. An exact energy tie retains v3. For the selected variant only, Russian remains on Parakeet when its Russian meeting WER is at most the e2e_rnnt reference WER plus 2 percentage points and its FLEURS Russian WER is at most 12 %. Record both operands and evidence entries. The selected variant needs three validated, indexed paired battery energy runs. Ultra wins by 0.7713 points and passes both Russian guards; its accepted energy baseline and the selection evidence are in [Mac](../platforms/mac.md). The informational unpunctuated rnnt result never participates in selection. Product GigaAM integration and its R9 test are not built.

For the bench's energy handshake, `--energy-ready <absolute path>` is available only in single-file mode. After flushing complete JSON to stdout the bench atomically writes `ready`, then stays alive reading stdin. Only `sampled` permits the final atomic JSON; EOF or any other line fails without that artifact. Swift tests exercise the order and a real blocked child process. The energy sampler must acknowledge only after its terminal sample is complete and must reject a failed child, dead sampler or truncated sample. The sampler is `apps/mac/scripts/speech-energy.sh`; `tools/tests/test_speech_energy_capture.py` runs its real FIFO and child-process handshake with a fake sudo supervisor and sampler on PATH, covering a failed child before and after ready, a dead sampler, a truncated terminal sample, discovery failure, shutdown escalation, including an undiscovered sampler behind a sudo that never relays SIGINT, rejected shutdown signals, acknowledgement only after a complete sample, and the minimum length of a bounded wait. The failure tests verify bounded exit and diagnostics, and check that successfully terminated sampler and sudo PIDs are gone. These tests need no root access or hardware and run in the ordinary checks. Real `powermetrics` measurements are owner-run.

The refusal checks, with no pre-existing `refused.json`, are:

```sh
"$bench" parakeet-coreml transcribe "$root/shared/fixtures/speech/fleurs-ru.wav" "$models" "$root" "$gate/refused.json" --hour; echo "exit $?"
"$bench" parakeet-coreml transcribe relative.wav "$models" "$root" "$gate/refused.json"; echo "exit $?"
ls "$gate/refused.json"
```

Run these expected failures without `set -e`; each bench command must exit 1 and no `refused.json` may exist.

The bench's stderr is developer diagnostics, not the app's unified log: it may name supplied paths, but external errors are domain/code only and never print audio, transcripts, references or secrets; measurement JSON stays on stdout and in the artifact. A failed CPU reading throws before any measurement JSON is written. In both single-file and meeting mode, `decodeSeconds` and `decodeCpuSeconds` cover only the reader-based transcription calls; text joining, normalization, scoring and JSON conversion are excluded.

## Windows speech bench

The counterpart of the Mac's `delia-speech-bench`: the opt-in test `speech_bench` in `apps/windows/crates/delia-speech/tests/speech_bench.rs`, run by `tools/speech-bench.py` ([The delia.py tool](tools.md)). Each `run` builds the test once in release (`cargo test --release -p delia-speech --locked --test speech_bench --no-run`, which needs `SHERPA_ONNX_ARCHIVE_DIR`), runs one measurement in its own process and writes its JSON. An existing output is refused and a failed run writes none. It plays and records nothing and opens no window.

It runs Delia's own engine path: `Recognizer::load` from the models folder (`DELIA_MODELS_DIR`, else `%LOCALAPPDATA%\cloud.lazarev.delia\models`) with the manifest check, the thread count of R1 and the settings of `shared/config/speech.json`. A WAV is read as the runner reads a recording: planned and read one chunk's worth at a time with `plan_chunks_from` and `read_wav_range`, and each non-silent chunk decoded by `Recognizer::decode` ([Speech to text](../specs/speech.md) R2 to R5). `--set-dir` instead loads the engine's four files from an explicit folder through `Recognizer::load_dir`, with the same settings and no manifest check. It is for measuring a set that `shared/config/models.json` does not pin, such as a candidate Parakeet export, and for measurement only; the app never loads from such a folder. Its JSON has `"set": null` and `"manifestChecked": false`. `--max-chunk-seconds <s>` plans the chunks with `plan_chunks_up_to` at that length instead of the engine's `maxChunkSeconds`, with the same cut (R2); it is for measuring another length, and only the bench passes it: the app plans with `shared/config/speech.json`.

The modes are the Mac's:

- `load`: two loads in one process, the first kept, each followed by the warm-up: `loadSeconds`, `readySeconds`, `secondLoadSeconds` and `secondReadySeconds`. The warm-up decodes `minDecodeSeconds` of near-silence at offset 0; `readySeconds` is the load plus the warm-up.
- `transcribe --wav <wav> [--reference <txt>]`: one complete canonical 16 kHz mono PCM16 WAV after the load and warm-up, with each decoded word and its times as `timedWords` (`[text, start, end]`, R5); with a reference, `referenceWords`, `wordErrors`, `insertions`, `deletions`, `substitutions` and `wer` on the normalized words (R7).
- `transcribe --manifest <manifest.json>`: a meeting set, checked as the Mac checks it before the model loads (see Meeting corpus above), every item. The scoring is the Mac's: per item `referenceWords`, `wordErrors`, `wer` and `decodedWords`; per language the errors over the normalized reference words, pooled; `threeLanguageMean`, the equal-weight mean of English, Spanish and Russian, present only with all three; and `wordWeightedWER` over every item. Rates are fractions. Each item and language also splits its errors into `insertions`, `deletions` and `substitutions`, from one minimum-edit alignment that prefers a match or substitution, then a deletion, then an insertion; they add up to `wordErrors`.

Every result also holds `set` or `setDir`, `manifestChecked`, `threads`, `logicalProcessors`, `maxChunkSeconds` (the length it planned with) and `configuredMaxChunkSeconds` (the engine's in `speech.json`), `minDecodeSeconds`, `wallSeconds`, `cpuSeconds` (the process's user and kernel time, every thread, from `GetProcessTimes`), `peakPrivateBytes` and `privateBytes` (the process's commit charge, `PeakPagefileUsage` and `PrivateUsage` from `GetProcessMemoryInfo`), `peakWorkingSetBytes`, and the tool's `context`: the tested commit, whether the tree was clean, the date and the SHA-256 of each input file, with the set's `SHA256SUMS`. `decodeSeconds` and `decodeCpuSeconds` cover only planning, reading and decoding; `realTimeFactor` is audio seconds over decode seconds, larger is faster, as on the Mac. The commit charge counts the private memory the process has committed, resident or not; the Mac's `phys_footprint` is another measure. The bench has no priority check, placement mode, hour mode, energy handshake or GigaAM reference export.

From the repository root in PowerShell, with the tree committed and the meeting set built and checked with `bash tools/meetings-fetch.sh --verify-only` from Git Bash:

```powershell
$out = "_prive\speech-bench\$(git rev-parse HEAD)"
New-Item -ItemType Directory -Force $out
python tools/speech-bench.py run --mode load --output "$out\load.json"
foreach ($name in "librispeech-6930-75918", "fleurs-es", "fleurs-ru") { python tools/speech-bench.py run --mode transcribe --wav "shared\fixtures\speech\$name.wav" --reference "shared\fixtures\speech\$name.txt" --output "$out\$name.json" }
python tools/speech-bench.py run --mode transcribe --manifest _prive\meetings\manifest.json --output "$out\meetings.json"
python tools/speech-bench.py report (Get-ChildItem "$out\*.json").FullName
```

A candidate is measured the same way with `--set-dir <folder>` added to each `run`, and another chunk length with `--max-chunk-seconds <s>`. `report` prints one row per result with its chunk length, then each meeting result's languages with their insertions, deletions and substitutions ("–" for a result written before they were counted), and its items.

## Windows microphone permission

The owner checks [Guided setup](../specs/setup.md) R20 by hand with a built `delia.exe`, changing the switches only in Settings > Privacy & security > Microphone and turning them back on afterwards. No agent changes these switches or writes the consent store; the automatic tests and run checks read a throwaway key instead. Every row is unverified until the owner records it.

Before and after each change, record what Windows wrote and what it tells a desktop process, from Windows PowerShell:

```powershell
$store = "Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone"
foreach ($key in "HKLM:\$store", "HKLM:\$store\NonPackaged", "HKCU:\$store", "HKCU:\$store\NonPackaged") {
    "$key = $((Get-ItemProperty -Path $key -Name Value -ErrorAction SilentlyContinue).Value)"
}
$null = [Windows.Security.Authorization.AppCapabilityAccess.AppCapability, Windows.Security.Authorization.AppCapabilityAccess, ContentType=WindowsRuntime]
[Windows.Security.Authorization.AppCapabilityAccess.AppCapability]::Create("microphone").CheckAccess()
```

`CheckAccess()` saying `DeniedByUser` or `DeniedBySystem` while no `Value` reads `Deny` means Delia reads the wrong values on that build.

| Switch | Required observation |
|---|---|
| "Let desktop apps access your microphone" off | Which `Value` changed. Coming back to Delia shows one card on Home and on Notes. Its button opens the Microphone page. Run again on `mic-test` fails with the card's text, with Open microphone settings and Skip. Record records the computer's sound alone: the microphone does not open (record the error, or silence if it opens), and its line says "Access is off in Windows Settings". |
| "Microphone access" off | The same observations, and which `Value` changed. |
| Turned back on | Coming back to Delia removes the card with no click; a failed `mic-test` runs again by itself and passes. |
| Turned off during a recording | What the open microphone does: a stream error (`disconnected`) or silence that keeps it connected. The computer's sound records on; after the next focus the microphone's line says "Access is off in Windows Settings"; the note's warnings after Stop. |

## Rebuild the hour inputs

These commands download only public corpus data into ignored folders. Verify the archive hashes against the values above before using their audio. Run the English recipe first, from the repository root:

```sh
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

Then build Russian, again from the repository root:

```sh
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

## Rebuild the Spanish reference

The pinned FLEURS es_419 test archive and its index are downloaded under `_prive/fleurs-es/`. From the repository root:

```sh
mkdir -p _prive/fleurs-es && cd _prive/fleurs-es
curl -fsSL "https://huggingface.co/datasets/google/fleurs/resolve/70bb2e84b976b7e960aa89f1c648e09c59f894dd/data/es_419/test.tsv" -o test.tsv
curl -fsSL "https://huggingface.co/datasets/google/fleurs/resolve/70bb2e84b976b7e960aa89f1c648e09c59f894dd/data/es_419/audio/test.tar.gz" -o test.tar.gz
shasum -a 256 test.tsv test.tar.gz
```

The expected SHA-256 hashes are `d107a93a4f54a18ac25cd470bb4cdadce14fb075b0c1d1542258e274d209ec09` for `test.tsv` and `981802f6c828fd214fcf8bfc1036d80c9184b6eeb5650b3f7882f8affec046c9` for `test.tar.gz` (582,112,372 bytes). After verifying them, continue in that folder:

```sh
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

The result is 615,360 samples, 38.46 s and 51 written words (52 normalized). The WAV hash is `6ae9fae7fa641abe8c7eab1e740c3dd66bd831917a870b304b1d62a3895f4e46`; the text hash is `cf39b6a6ad2e83cc9f805edba9d8b7e9090e884320e3cd34eb6f2cbdb1ecbb1f`.

## Rebuild the English word times

The pinned LibriSpeech Alignments archive is downloaded under `_prive/librispeech-alignments/`. From the repository root:

```sh
mkdir -p _prive/librispeech-alignments && cd _prive/librispeech-alignments
curl -fsSL -C - -o librispeech_alignments.zip "https://zenodo.org/api/records/2619474/files/librispeech_alignments.zip/content"
shasum -a 256 librispeech_alignments.zip
```

The expected hash is `6ac1d003cf54dbf7968adc8f3a0ce59e0345d8458847477bb70d57f49c577b16` (623,023,332 bytes). If Zenodo closes the transfer, repeat the `curl` command to resume, then verify the complete file before continuing in that folder:

```sh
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

The result has 126 words, exactly matching the lowercased English reference: first `concord` at 530–1190 ms, last `france` at 45985–46625 ms. Its SHA-256 is `e8e964708962eec0a078e74ccec1fe86fab51b2382336738177ce0721026acec`. The hardware test rejects unknown keys and an empty word list, checks the expected reference content and uses integer arithmetic for the 90 % matching threshold.

## Mac capture checks

A check launch of the app opens no real audio device unless it opts in with `DELIA_HW_TESTS=1` or `-DeliaHardware YES` ([Mac](../platforms/mac.md#the-run-check)), so the app's capture and transcription checks below are started with `DELIA_HW_TESTS=1`. Automated guards run with ordinary package tests; the four real capture checks require `DELIA_HW_TESTS=1`, and the scale measurement requires `DELIA_SCALE_TESTS=1`. Disabled tests are skipped, not accepted on hardware. [Mac capture acceptance](../platforms/mac.md#capture-acceptance) records actual outcomes. The app wires Record, Stop, Pause and Resume, source status and workspace notifications; the pause test here drives the capture module itself.

| Test | Opt-in and prerequisite | What it proves | Output |
|---|---|---|---|
| twoSourcesKeepSilenceBeforeTheExternalTone | DELIA_HW_TESTS=1; both source permissions; quiet playback | both sources, external tone, leading system silence and equal Stop length | `_prive/capture/tone-and-stop.txt`, dual run folder |
| stopAtPointTwoSecondsEndsAtTheClick | DELIA_HW_TESTS=1; permission decisions already resolved | Actual sources opened and supplied packets; exact Stop sample survives configured delayed teardown | stop run folder |
| realDevicesPauseAndResumeOnTheSameTimeline | DELIA_HW_TESTS=1; both permissions | successful closes/reopens, new generations with actual packets, zero samples throughout both live and finalized pause intervals, and exact Stop | pause run folder |
| loopbackWERIsWithinThreePointsOfTheSameEngineOnFile | DELIA_HW_TESTS=1; DELIA_MODELS_DIR; selected speech engine | system capture WER within 3 percentage points of file decode | loopback log and wer.json |
| tenThousandHeadersAndOneTwoHourNote | DELIA_SCALE_TESTS=1; local synthetic data | headers-only store list and one full note under their targets | scale log and result.json |
| App Record/Stop | Debug launch argument; isolated data; owner-resolved permissions | actual controller, note, WAVs, close/reopen | run-check/result.txt |
| App UI check | `apps/mac/scripts/ui-check.sh`, and `scale` for Release; isolated data; no other Delia; needs no permission and sends no input | real scrolling, close/reopen, the pages', Settings', island's and menu's texts and VoiceOver labels in plain words; in `scale`, 10,000 notes listed and a two-hour note open within 1 s ([Mac](../platforms/mac.md#the-ui-check)) | ui-check/run.*/reports: result.txt, tree.txt, window.png, settings-tree.txt, island-tree.txt, island.png, menu.txt, timings.json |
| Single instance | no running Delia; instance-check.py | actual second-process exit/focus/no data access | instance result.json |
| Permission matrix | owner only | fresh/deny/regrant/revoke and probe timing | permission Markdown artifacts |
| Unplug / AirPods / sleep | owner only | recovery and continuous timeline on actual devices | manual Markdown artifacts |
| Quiet power | three 10-minute runs on battery; sudo only by owner | CPU baseline and no self-driven idle wakeup | power captures and summary.md |
| Quiet with the window closed | owner; the [quiet capture baseline](#quiet-capture-baseline) three times with the window closed, no recording and the island hidden | the app at rest within 20 % of that baseline's CPU and wakeups; a regression names its timer | power captures and summary.md |

Run from the repository root. The owner resolves source permissions for the process under test before hardware acceptance, makes playback quiet and runs the playback commands; no agent answers a dialog or generates desktop input. Hardware assertions fail when a required source does not open/supply packets; precreated silent WAVs cannot satisfy the Stop proof. Failed checks attempt Stop and preserve the original failure. Every Stop reports cleanup failures, pending sources and incomplete finalization as separate test issues with safe codes; a thrown cleanup Stop reports `capture.cleanup.stop.failed`. HAL diagnostics contain only the source and operation enums, object id and numeric status, never raw errors or device names. No PASS artifact is written before every assertion succeeds.

```bash
mkdir -p _prive/capture
set -o pipefail
DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter 'twoSourcesKeepSilenceBeforeTheExternalTone|stopAtPointTwoSecondsEndsAtTheClick|realDevicesPauseAndResumeOnTheSameTimeline' 2>&1 | tee _prive/capture/tone-and-stop.txt
```

The tone is played by the separate `afplay` process because the tap excludes its own process. Do not change system volume or lower the leading-silence assertion to hide competing audio. Each dual, stop or pause run creates a UUID directory under `_prive/capture/` with its WAVs and, only on success, result.txt. Stop requires actual received packets from both sources, complete WAV finalization and hardware cleanup, and the exact click sample despite delayed teardown. Pause records the newly appended interval separately for each source, requires complete live coverage and all-zero samples, and checks the same absolute interval in both finalized WAVs after Stop. The deterministic tests reject nonzero or truncated pause data in live slices and synthetic WAVs, preserve the primary failure alongside cleanup diagnostics, reject incomplete Stop results and invalid WAV formats, and use shared normalization for scoring.

```bash
export DELIA_MODELS_DIR="$(python3 -c 'import json,pathlib; print(pathlib.Path.home()/"Library/Application Support"/json.load(open("shared/config/app.json"))["identifier"]/"models")')"
: "${DELIA_MODELS_DIR:?Set DELIA_MODELS_DIR to the verified models root}"
model_set=$(python3 -c 'import json; m=json.load(open("shared/config/speech.json"))["engines"]["mac"]; print(m["parakeetVariants"][m["parakeet"]["version"]]["set"])')
python3 tools/delia.py models "$model_set" --dir "$DELIA_MODELS_DIR" --manifest shared/config/models-mac.json
DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter loopbackWERIsWithinThreePointsOfTheSameEngineOnFile 2>&1 | tee _prive/capture/loopback.txt
DELIA_SCALE_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter tenThousandHeadersAndOneTwoHourNote 2>&1 | tee _prive/capture/scale.txt
```

The models path names the root containing the configured set. The hash-checking tool reuses matching local files. R27 uses one loaded/warmed configured Parakeet Ultra instance for both the original public reference and captured system.wav; its loopback UUID directory receives wer.json with variant, set, fileWER, systemWER and the 0.03 margin only on success. It does not build a transcript pipeline or prove live latency or Stop-to-ready. The scale UUID directory contains 10,000 synthetic notes, 14,400 half-second lines in the selected two-hour note and result.json. Fixture generation is excluded from timing; header listing and selected-note loading each must take at most one second. This does not measure notes-list rendering.

Owner recovery checks remain manual/required:

- Unplug/reconnect while recording both sources: the other WAV continues, the affected source warns disconnected and has a silent gap, and device history includes the replacement. Repeat Stop while recovery is pending. Record both WAV sample counts, warnings, devices/rates and whether Stop cancels recovery in `_prive/capture/manual-unplug.md`.
- AirPods: switch from output-only to microphone use; require replacement rate/channel mapping, aligned tracks and no stale-frame interpretation or crash. Record both WAV counts, old/new rates/channels and warnings in `_prive/capture/manual-airpods.md`.
- Sleep/wake: record across actual sleep, then Stop; require silence over the gap and the original origin. Repeat while paused with Delia's Pause; wake must not reopen until Resume. Record counts, warnings, sleep gap and Stop recovery behavior in `_prive/capture/manual-sleep.md`. The short automated pause test alone does not prove sleep behavior.

A blocked driver close is a hardware failure to report; it cannot move the saved Stop boundary.

### Quiet capture baseline

Use the final app on battery after setup/probes, capture and processing have finished, with no scheduled run check and no other Delia. These are explicitly started measurement intervals, not product timers. Preserve previous captures before rerunning.

```bash
mkdir -p _prive/capture/power
pid=$(pgrep -x Delia)
test "$(printf '%s\n' "$pid" | wc -l | tr -d ' ')" = 1
quiet_samples=$(python3 -c 'import json; print(json.load(open("shared/config/mac-capture-checks.json"))["quietSamples"])')
quiet_seconds=$(python3 -c 'import json; print(json.load(open("shared/config/mac-capture-checks.json"))["quietIntervalMs"] // 1000)')
for run in 1 2 3; do
  top -l "$quiet_samples" -s "$quiet_seconds" -pid "$pid" -stats pid,cpu,time,idlew > "_prive/capture/power/quiet-$run-top.txt"
done
```

Retain the same PID, CPU time before/after each interval, OS/build and power source. Top alone cannot attribute wakeups. Only the owner runs the following commands with their normal privilege flow:

```bash
quiet_interval_ms=$(python3 -c 'import json; print(json.load(open("shared/config/mac-capture-checks.json"))["quietIntervalMs"])')
for run in 1 2 3; do
  sudo powermetrics --samplers tasks --show-process-samp-norm -i "$quiet_interval_ms" -n "$quiet_samples" > "_prive/capture/power/quiet-$run-powermetrics.txt"
done
```

Inspect real Delia task samples and, if needed, an Instruments System Trace to attribute each wakeup. Any Delia timer/worker wakeup fails the quiet gate; system notifications are reported separately. Missing samples or unknown attribution mean incomplete evidence. `_prive/capture/power/summary.md` records three CPU deltas, three idle-wakeup observations, their medians, attribution, OS/build/configuration and whether each pass was quiet. No privileged helper is installed. One-hour engine/processing energy is covered by the speech recipes above.

### Mac permission matrix

The owner uses the installed/signed Debug Delia app, never a terminal probe's TCC identity, and changes permissions only in System Settings. Use a clean test account for fresh authorization if resetting the real account would disturb work. No agent changes TCC or generates desktop input. These rows are required and currently unverified.

| State | Required observation | Artifact |
|---|---|---|
| Both undecided | Microphone dialog first, system audio second. Hold each beyond probeSeconds/deviceAnswerMs. Microphone authorization has no driver deadline. A timed-out system open stays unresolved with one outstanding attempt and late cleanup; activation after the answer re-probes. It grants/denies nothing from timeout. Full sampling interval follows an authorized open; no Settings card precedes the OS dialog. Record answer/probe times and OSStatus. | `_prive/capture/permission-fresh.md` |
| Mic denied, system allowed | Exactly one mic card; its Settings link opens Microphone. System-only Record works, without a model gate or request loop. | `_prive/capture/permission-mic-denied.md` |
| Mic allowed, system denied | Exactly one system card; mic-only Record works. Record tap/create/start statuses and callbacks; silence is never proof of permission. | `_prive/capture/permission-system-denied.md` |
| Both denied | Two source cards, no extra modal. Record saves its provisional note, closes resources and removes only that unstarted note, with no orphan WAV folder. | `_prive/capture/permission-both-denied.md` |
| Regrant in Settings | Returning to Delia rechecks, removes the card on success and permits the source without Retry. Check both configured pane URLs and manual paths. | `_prive/capture/permission-regrant.md` |
| Revoke while recording/idle | The other source stays usable. Activation updates authorization and the next Record excludes the revoked source. | `_prive/capture/permission-revoke.md` |

A successful silent stream on system denial, or Start returning while authorization still waits, fails permission acceptance and blocks merge. Preserve the evidence for a supported public-API decision; private TCC APIs, screen-capture authorization and inferred grant from silence are not supported fallbacks.

After the owner grants both permissions and closes other Delia instances, from the repository root:

```bash
mkdir -p _prive/capture/run-check
capture_run=$(mktemp -d "$PWD/_prive/capture/run-check/run.XXXXXX")
app=apps/mac/DerivedData/Build/Products/Debug/Delia.app
DELIA_HW_TESTS=1 "$app/Contents/MacOS/Delia" -DeliaCheckData "$capture_run/data" -DeliaCaptureCheck "$capture_run/reports" -DeliaRunCheck "$capture_run/window.txt"
capture_status=$?
cat "$capture_run"/reports/*/result.txt
test "$capture_status" -eq 0
```

`-DeliaCaptureCheck` takes a report directory. Each invocation creates a fresh UUID subdirectory with `result.txt`, writes RUNNING before the check, then PASS or FAIL. The process exits 0 only after a passing check and a successful final report write; a failed check or either report write exits 1 with a code-only diagnostic. A missing or RUNNING result is never a pass. Use only the new `capture_run` directory and require both its PASS and exit 0; earlier runs remain separate.

Wait for the one bounded check. It must write `PASS Record Stop note WAV close reopen`, proving a persisted processing note, Stop within 500 ms of Record and every enrolled WAV at stopSamples, no longer than endMs. Any FAIL is a failure, not a hardware skip. The transcript remains absent. The check exits after verifying the reopened window; then `python3 apps/mac/scripts/instance-check.py` must pass. Both checks call app actions and use isolated data, with no generated mouse/keyboard input and no deletion of the owner's setup state.

## Code

- Windows crates: `apps/windows/crates/delia-audio/src/track.rs`, `apps/windows/crates/delia-speech/src/engine.rs`, `apps/windows/crates/delia-speech/src/diarize.rs`, `apps/windows/crates/delia-speech/tests/speech_bench.rs`, `apps/windows/crates/delia-notes/tests/hw_loopback.rs`, `apps/windows/crates/delia-notes/tests/scale.rs`, `apps/windows/crates/delia-net/src/download.rs`, `apps/windows/crates/delia-audio/src/watch.rs`, `apps/windows/crates/delia-audio/src/sessions.rs`.
- Windows shell: `apps/windows/shell/src/permissions.rs`, `apps/windows/shell/src/local_engine.rs`.
- Mac package tests: `apps/mac/Packages/DeliaKit/Tests/DeliaCaptureHardwareTests/CaptureHardwareTests.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaCaptureHardwareTests/MicrophoneWatchHardwareTests.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/NoteScaleTests.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaNotesTests/LiveReplayHardwareTests.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaTranscriptionBenchTests/SystemHardwareTests.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/HardwareTests.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SherpaAdapterTests.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SherpaGateTests.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaNetTests/LocalProgramHardwareTests.swift`.
- Mac package sources: `apps/mac/Packages/DeliaKit/Sources/DeliaTranscriptionBench`, `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/CaptureSession.swift`, `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/HALDevice.swift`, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeechBench/main.swift`, `apps/mac/Packages/DeliaKit/Sources/DeliaNet/LocalProgram.swift`.
- Mac app: `apps/mac/AppTests/ControllerHardwareTests.swift`, `apps/mac/App/StartupChecks.swift`.
- Mac scripts: `apps/mac/scripts/check-capture-controller.py`, `apps/mac/scripts/transcription-energy.sh`, `apps/mac/scripts/speech-energy.sh`, `apps/mac/scripts/ui-check.sh`.
- Tools and shared config: `tools/delialib/transcription_evidence.py`, `tools/gigaam-meetings.py`, `tools/speech-bench.py`, `tools/meetings-fetch.sh`, `shared/config/meetings.json`.

## Source reference

The opt-in hardware tests and measurement recipes of both apps, what each needs and how to run it. Code: `apps/windows/crates`, `apps/windows/shell`, `apps/mac/Packages/DeliaKit`, `apps/mac/App`, `apps/mac/AppTests`, `apps/mac/scripts`, `tools/`, `shared/config`.
