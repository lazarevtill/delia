# Hardware tests

Every opt-in test that needs real devices, the downloaded models or the network: what it plays, records or reads, its variables and how to run it. Code: `apps/windows/crates/delia-audio/src/track.rs`, `apps/windows/crates/delia-speech/src/engine.rs`, `apps/windows/crates/delia-speech/src/diarize.rs`, `apps/windows/crates/delia-notes/tests/hw_loopback.rs`, `apps/windows/crates/delia-net/src/download.rs`, `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/HardwareTests.swift`.

These tests are marked `#[ignore = "hardware: …"]`, so `cargo test --workspace --locked` skips them. Each one fails with a message saying so unless `DELIA_HW_TESTS=1` is set. They run on a Windows PC from `apps/windows/`. The audio tests need a microphone and a playback device; the loopback proof plays about 47 s of speech aloud. The speech tests need the models that guided setup downloads, in `DELIA_MODELS_DIR`, else in `%LOCALAPPDATA%\cloud.lazarev.delia\models`; without them they fail with "run Delia's setup first".

On the Mac the accuracy tests are Swift Testing tests enabled only with `DELIA_HW_TESTS=1`; `swift test` skips them otherwise, so the normal `apps/mac/scripts/check-all.sh` run skips them too. Use `DELIA_RUSSIAN_ENGINE=pending` to collect both FLEURS scores before the Russian engine is selected. With `parakeet`, the Russian test enforces R9; with `gigaam`, it only reports the rate, because the Mac GigaAM engine and its accuracy test are not built yet. The decision is recorded in `_prive/gate/evidence.json`. The tests run from the repository root with `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter <name>`, once per Parakeet variant of `engines.mac.parakeetVariants`, and need the models in `DELIA_MODELS_DIR`, else in `~/Library/Application Support/cloud.lazarev.delia/models`, which `python3 tools/delia.py models <set>` fills ([The delia.py tool](tools.md)); without them they fail with `modelMissing` naming the set. The sets are `parakeet-tdt-0.6b-v3-coreml` and `parakeet-ultra-coreml`. Each loads the local `Encoder.mlmodelc` with FluidAudio's default `.int8` precision, its model hub offline and its logger silenced: the v3 encoder is 6-bit palettized and Ultra's is int8-linear. The suite is serialized. Configuration errors fail the suite with their original error, and an empty variant list fails too. An independent configuration test and the pure accuracy-check regressions run without models even when hardware tests are disabled. These tests measure accuracy only; they do not measure timing, memory, placement or energy.

| Test | What it plays and records | Variables | Command |
|---|---|---|---|
| `live_dual_capture` in `delia-audio` | Records the default microphone and the computer's sound for about 3 s into a temporary folder, which it deletes, and plays a 440 Hz tone at −54 dBFS for 2 s on the default playback device, without changing the volume. It passes when both sources open, the microphone sends more than 2 s of audio, the loopback hears the tone and the computer's sound is silent on the timeline until the tone starts. It prints each source's devices, peak, warnings and length. | `DELIA_HW_TESTS=1` | `$env:DELIA_HW_TESTS=1; cargo test -p delia-audio --locked -- --ignored --nocapture live_dual_capture` |
| `parakeet_reads_the_reference` in `delia-speech` | Loads Parakeet from the models folder and transcribes the English reference `shared/fixtures/speech/librispeech-6930-75918.wav` (47 s) on the CPU; it plays and records nothing. It passes when every chunk decodes and the word error rate on the normalized words is at most 6 % ([Speech to text](../specs/speech.md) R7). It prints the text, the word errors and the WER, the load time and the transcription time. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture parakeet_reads_the_reference` |
| `a_played_recording_comes_back_as_a_transcript` in `delia-notes` | The end-to-end proof ([Recording and transcription](../specs/recording.md) R27): plays the English reference (47 s of speech) aloud through the default playback device while Delia records the microphone and the computer's sound, then waits for the pipeline and checks the saved note. It passes when the note is ready with its audio kept (`mic.wav` and `system.wav` still in its folder, [Recording and transcription](../specs/recording.md) R31), the computer's sound came back at 1 % peak or more, and the word error rate on the computer's-sound lines is at most 3 points above Parakeet on the file itself. Before Stop, the computer's sound must already show in the live transcript (R34). With the diarizer installed it also passes only when a person of the note keeps a voice print and every print is of the embedding model ([Recording and transcription](../specs/recording.md) R33, [Voice prints](../specs/voice-prints.md) R4). It prints the live lines, both transcripts, both rates, the run time and each speaker with its print. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-notes --locked --test hw_loopback -- --ignored --nocapture --test-threads=1 a_played_recording` |
| `stop_while_the_live_engine_loads_ends_the_recording_at_the_click` in `delia-notes` | Starts a recording of the microphone and the computer's sound, plays nothing, and clicks Stop 0.2 s in, while the live transcript is still loading Parakeet. It passes when the note's end is within 0.5 s of the click, neither WAV is longer than the note ([Recording and transcription](../specs/recording.md) R13), and the short note then finishes. It prints how long Stop took to return, where the recording ends and each WAV's length. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-notes --locked --test hw_loopback -- --ignored --nocapture --test-threads=1 stop_while` |
| `gigaam_reads_the_russian_reference` in `delia-speech` | Loads GigaAM from the models folder and transcribes the Russian reference `shared/fixtures/speech/fleurs-ru.wav` (40 s) on the CPU; it plays and records nothing. It passes when every chunk decodes and the word error rate on the normalized words is at most 12 % ([Speech to text](../specs/speech.md) R9): at most 7 errors on 60 words. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture gigaam_reads_the_russian_reference` |
| `diarizer_tells_two_voices_apart` in `delia-speech` | Loads the diarizer from the models folder and tells apart the two readers of `shared/fixtures/speech/two-voices.wav` (53 s) on the CPU, with voice prints and the fragment merge; it plays and records nothing. It passes when it finds exactly two voices and, with each found voice standing for the reader it overlaps most, at least 90 % of the speech time is given to the right reader. It prints each turn with its similarity to each voice's centroid. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture diarizer_tells_two_voices_apart` |
| `diarizer_joins_the_same_voice_across_parts` in `delia-speech` | Loads the diarizer from the models folder and diarizes about 3 minutes of the speech fixtures in a row, in 60 s parts: `two-voices.wav` (readers 6930 and 1320), `fleurs-ru.wav` (FLEURS readers, not named), `librispeech-6930-75918.wav` and `two-voices.wav` again; it plays and records nothing. It passes when readers 6930 and 1320 are each one person over the whole recording and at least 85 % of the English speech is attributed right ([Voice prints](../specs/voice-prints.md) R6). It prints how alike the voices of different parts are, each person and the rate. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture diarizer_joins_the_same_voice_across_parts` |
| `diarizer_keeps_the_people_of_a_meeting_apart` in `delia-speech` | Loads the diarizer and diarizes `ami-es2004a.wav`, 150 s of a real four-person meeting, as the runner does; it plays and records nothing. It passes with four or five persons and at least 80 % of the single-speaker speech on the right person under the best one-to-one mapping of people to persons ([Recording and transcription](../specs/recording.md) R33). It prints each person's time per person of the meeting, and how many persons hold two people or more: the diarizer itself puts the two quietest speakers' short turns into one voice. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; cargo test -p delia-speech --locked -- --ignored --nocapture diarizer_keeps_the_people_of_a_meeting_apart` |
| `diarizer_names_the_people_of_real_recordings` in `delia-speech` | Diarizes every `<name>.wav` in `DELIA_REAL_CALLS_DIR` as the runner does, with its `<name>.json` truth (`{"turns": [{"speaker", "startMs", "endMs"}]}`); it plays and records nothing. The recordings stay outside the repo: for example the AMI meetings ES2004a, IS1009a and TS3003b (headset mix, groups.inf.ed.ac.uk/ami, CC BY 4.0, turns from pyannote/AMI-diarization-setup) and PriMock57 consultations (CC BY 4.0), as 16 kHz mono WAVs. It passes when, taken together, at least 75 % of their single-speaker speech is on the right person: a guard against going back, as 7 English recordings measured 79.7 % at `clusterDistance` 0.9 and 64.5 % at 0.6. It prints each recording's persons, people and rate. | `DELIA_HW_TESTS=1`; `DELIA_REAL_CALLS_DIR`; `DELIA_MODELS_DIR` to use another models folder | `$env:DELIA_HW_TESTS=1; $env:DELIA_REAL_CALLS_DIR="<folder>"; cargo test -p delia-speech --locked -- --ignored --nocapture diarizer_names_the_people_of_real_recordings` |
| `the_model_host_answers_over_https` in `delia-net` | Asks the model host for the first Parakeet file of `shared/config/models.json` through the product's client: https, the Windows certificate store and proxy, the redirect rules of [Model downloads](../specs/models.md). It passes on a `200` answer and reads none of the body. It plays and records nothing. | `DELIA_HW_TESTS=1` | `$env:DELIA_HW_TESTS=1; cargo test -p delia-net --locked -- --ignored --nocapture the_model_host_answers_over_https` |
| `parakeetReadsTheReference` in `DeliaSpeechTests` | For each Parakeet variant, loads it from the models folder and transcribes the English reference `shared/fixtures/speech/librispeech-6930-75918.wav` (47 s) through Delia's own 14.96 s chunks; it plays and records nothing. It passes when every chunk decodes and the word error rate on the normalized words is at most 6 % ([Speech to text](../specs/speech.md) R7). It prints the variant, the text, the word errors and the WER. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` to use another models folder | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter parakeetReadsTheReference` |
| `parakeetReadsTheSpanishReference` in `DeliaSpeechTests` | The same on the Spanish reference `shared/fixtures/speech/fleurs-es.wav` (38 s); at most 10 % ([Speech to text](../specs/speech.md) R10): at most 5 errors on 52 normalized words. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter parakeetReadsTheSpanishReference` |
| `parakeetReadsTheRussianReference` in `DeliaSpeechTests` | The same on the Russian reference `shared/fixtures/speech/fleurs-ru.wav` (40 s); at most 12 % ([Speech to text](../specs/speech.md) R9): at most 7 errors on 60 words. It reports the FLEURS guard before selection. It enforces R9 only with `DELIA_RUSSIAN_ENGINE=parakeet`; with `DELIA_RUSSIAN_ENGINE=gigaam`, it reports the rate without enforcing it. The Mac GigaAM engine and its accuracy test are not built yet. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter parakeetReadsTheRussianReference` |
| `parakeetTimesTheWords` in `DeliaSpeechTests` | For each Parakeet variant, transcribes the English reference and aligns normalized decoded words to `shared/fixtures/speech/librispeech-6930-75918.words.json` with a Levenshtein backtrace, recovering across insertions and deletions. Ties in minimum edit count are broken by the smallest sum of absolute start-time differences for matched words. It passes when at least 90 % of the reference words match in order and every match starts within 0.5 s of the reference. Every decoded word, including the last, must have finite times with `0 <= start <= end <= audio duration`; adjacency is checked separately ([Speech to text](../specs/speech.md) R11). It prints how many matched, how many were within 0.5 s and the worst offset. | `DELIA_HW_TESTS=1`; `DELIA_MODELS_DIR` | `DELIA_HW_TESTS=1 swift test --package-path apps/mac/Packages/DeliaKit --filter parakeetTimesTheWords` |

## Mac accuracy evidence

Commit and push the implementation, tests and command docs before a measured run. Require `git status --porcelain` to be empty, build from that commit, and check the tree again. Keep the measured output under the full tested SHA, separate from later documentation commits. With both model sets in place, run from the repository root:

```sh
tested_sha="$(git rev-parse HEAD)"
gate="$PWD/_prive/gate/$tested_sha"
mkdir -p "$gate"
set -o pipefail
DELIA_HW_TESTS=1 DELIA_RUSSIAN_ENGINE=pending swift test --package-path apps/mac/Packages/DeliaKit --filter HardwareTests 2>&1 | tee "$gate/accuracy.txt"
```

Preserve the pipeline's exit status. Never overwrite an indexed artifact: give a rerun a new name. `_prive/gate/evidence.json` has `schema: 1`, a `measurements` list and a `decision` object. Each entry records the engine, variant, actual `testedSHA`, relative `artifact` path, `artifactSha256`, input and model-manifest hashes, and `russianDecision` at capture time. Validate the hashes before using an entry. R7, R10 or R11 failure makes that variant ineligible. A Russian rate above 12 % is recorded separately; it does not reject a possible GigaAM branch. The variant and Russian engine decision remain pending. Record the measured results and evidence map in [Mac](../platforms/mac.md), with the tested SHA separate from the documentation commit.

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
