# Speech to text

Find the local speech engine, its inputs, timestamps, and known limits. Start in `shared/config/speech.json`.

Speech recognition, speaker grouping, and summary generation solve different problems. Use this page for the recognition engine and timing, [Recording](recording.md) for the queue, and [Voice prints](voice-prints.md) for speaker grouping.

Windows integrates speech into recording and notes. Mac implements Parakeet inference in a separate package used by opt-in hardware tests, the bench and the DeliaNotes runner and live worker, which the Mac app composes ([Recording and transcription](recording.md) R30).

## What the user sees

- Nothing to set up beyond guided setup, which downloads the models on both apps ([Model downloads](models.md); on the Mac, a set is ready once its first load succeeds, [Guided setup](setup.md) R21).
- After Stop, each source of the recording is transcribed on the computer, and the note shows its progress ([Recording and transcription](recording.md)).
- One engine transcribes every language, with no language to choose: Parakeet TDT 0.6B v3 through sherpa-onnx on Windows, Parakeet Ultra through Core ML on the Mac (R8).
- A note whose engine is not installed yet is not a failure: it waits, still processing and with its audio, and is transcribed by itself once setup installs the engine ([Recording and transcription](recording.md) R30).

## Rules

- **R1** On Windows, speech runs on the CPU through sherpa-onnx, with `threads` capped at the available logical processors and then raised to at least one. If the processor count cannot be read, the cap is one. On the Mac, Parakeet runs through FluidAudio's Core ML models, using the `ultra` variant and `parakeet-ultra-coreml` set selected by the config. Before the first model-loading call, a thread-safe, process-wide initializer sets FluidAudio's model hub offline and raises its logger to `.fault` with the console mirror off. These settings are written once, including when engines load concurrently. The Mac module has a thread-cap helper with the same cap and a minimum of one; no Mac engine consumes it yet. The Mac `DecoderPool` loads one engine per model set for every lease that holds it, the live transcript's and a final run's alike, runs its decodes one at a time in the order they were asked for, each at its caller's priority, and lets the engine go with the last lease, after the decodes queued before it; each lease holds that set's `ModelAdmission` permit.
- **R2** Audio longer than the engine's `maxChunkSeconds` is cut into chunks of at most that length. Each cut falls at the middle of the quietest `quietWindowSeconds` window in the last `searchSeconds` before the limit. Windows are tested half a window apart; the first tied minimum wins. If no window fits, the cut is at the limit. The chunks cover the audio exactly, with no gap and no overlap. Mac Parakeet calls FluidAudio once per chunk with a fresh decoder state, within its input window so its chunker and seam repair do not run; a chunk longer than its configured limit returns `nil` before decoding. The Mac transcription settings refuse a Parakeet `maxChunkSeconds` past FluidAudio's 15 s window, the Mac decoder pool holds each set's chunk plan before its engine loads and never loads an engine that cuts chunks otherwise (`LiveRuleError.config`), and a Mac run whose plan differs from it is refused before it is admitted. FluidAudio 0.18.2 can make up to five additional inference attempts after a qualifying blank decode (see Blank-decode recovery below).
- **R3** A chunk is silent when every sample is exactly 0.0, and a silent chunk is never decoded (recording R3). The Mac transcription helper reads one chunk's worth of audio at a time. A short read while planning throws `ShortReadError`; a short read when a chunk is read again for decoding, or a decode that gives no result, returns `nil` for the whole transcription. Right after an engine loads, both apps warm it up: one decode of the engine's configured `minDecodeSeconds` of near-silence (0.001) at offset 0, so its first real chunk finds it ready. A warm-up that gives no result is a load failure (`loadFailed` on the Mac). Windows warms each engine up as it loads it, for the live transcript and for the run after Stop alike (0.25 s); Mac Parakeet uses 0.3 s, from `engines.mac.parakeet.minDecodeSeconds`. On the Mac, `DecoderPool.warm` does the same on the pool's lane and gives the set's `ModelAvailabilityError.loadFailed`.
- **R4** A chunk shorter than `minDecodeSeconds` is padded with digital silence to that length before decoding; it is never dropped. Mac Parakeet uses its own configured floor of 0.3 s.
- **R5** Words carry times on the recording's timeline: the chunk's offset plus the token's time. The word helper first clamps the token's time to the chunk's real audio, before any padding (R4), so a word never starts or ends outside it. Mac Parakeet passes the token start times from the attempt FluidAudio returns to this helper with the chunk offset once and its real, unpadded length; tail trimming preserves the chunk origin and needs no time shift; it does not use FluidAudio's `buildWordTimings`.
  - A token that starts with a space or `▁` starts a word.
  - Missing token timestamps default to zero. A word ends at the next word's start, but not before its own start. These ends are computed after dropping empty words, so a dropped empty word never ends the word before it.
  - The last word ends at `max(word.start, min(lastToken + tail, chunkEnd))`, where `tail` is `lastWordSeconds`.
- **R6** A missing model file gives `model-missing`. A recognizer that can't be created gives `decode-failed`, with the reason. The Mac presence helper requires every row of the set to be a regular file of its manifest size; a set with no rows is missing too. The Mac decoder pool gives a missing set as `ModelAvailabilityError.unavailable` and an engine it cannot create as `loadFailed`, each naming the set, and keeps no lease for it.
- **R7** On the English reference (`shared/fixtures/speech/`), Parakeet's word error rate is at most 6 %, counted on `normalized_words`.
- **R8** On Windows one engine, Parakeet TDT 0.6B v3 through sherpa-onnx, transcribes every language, Russian included. On the Mac, the selected Russian engine is Parakeet Ultra through Core ML, with the same 14.96 s chunk limit as English and Spanish, and the app's runs use it for every language.
- **R9** On the Russian reference (`shared/fixtures/speech/fleurs-ru.wav`), Parakeet's word error rate on Windows is at most 12 %. On the Mac, the Parakeet hardware test measures the retained Ultra variant and enforces the same limit only with `DELIA_RUSSIAN_ENGINE=parakeet`; `pending` and `gigaam` report the rate without enforcing it. The Mac GigaAM engine is not built yet.
- **R10** On the Spanish reference (`shared/fixtures/speech/fleurs-es.wav`), Parakeet's word error rate is at most 10 %.
- **R11** On the English reference's word times (`shared/fixtures/speech/librispeech-6930-75918.words.json`), at least 90 % of the reference words are found in the decoded words in order, and every one of them starts within 0.5 s of its reference start. The tests match normalized words by Levenshtein alignment, so insertions and deletions do not prevent later matches. Among alignments with the same minimum edit count, they choose the smallest sum of absolute start-time differences for matched words. Every decoded word has finite times with `0 <= start <= end <= audio duration` (R5). Adjacency is checked separately: each word ends no later than the next starts.

## Known limits

Windows transcribes both recording sources with its one engine; a chunk that mixes languages is decoded as one. Its speech accuracy tests use the English, Spanish and Russian references, plus English word times. Mac accuracy tests cover English, Spanish and Russian, plus English word times, for the retained Ultra variant. These reference tests do not establish arbitrary meeting, punctuation or mixed-language accuracy. The separate meeting and energy measurements, with their tested revisions and validation limits, are in [Mac](../platforms/mac.md).

## Settings and defaults

`shared/config/speech.json`:

| Key | Default | Meaning |
|---|---|---|
| `threads` | 4 | The CPU threads sherpa-onnx uses, at most the logical processors (R1). |
| `minDecodeSeconds` | 0.25 | The shortest chunk the model is given; a shorter one is padded with silence (R4). |
| `lastWordSeconds` | 0.25 | How long the last word of a chunk lasts after its last token, at most (R5). |
| `cut.quietWindowSeconds` | 0.1 | The window whose energy decides where a long stretch is cut (R2). |
| `cut.searchSeconds` | 8 | How far before the chunk limit the cut is looked for (R2). |
| `engines.parakeet.set` | `parakeet-tdt-0.6b-v3-int8` | The Windows engine's model set in `shared/config/models.json` (R8). |
| `engines.parakeet.maxChunkSeconds` | 14.96 | The longest chunk Parakeet takes at once (R2): 239,360 samples at 16 kHz, the Mac's length, chosen on the Windows measurements in [Windows](../platforms/windows.md). |
| `engines.mac.parakeet.version` | `ultra` | Mac Parakeet variant passed to FluidAudio, a key of `engines.mac.parakeetVariants`. |
| `engines.mac.parakeet.maxChunkSeconds` | 14.96 | Mac Parakeet chunk limit (R2): 239,360 samples at 16 kHz, within FluidAudio's input window. |
| `engines.mac.parakeet.minDecodeSeconds` | 0.3 | Mac Parakeet padding floor (R4). The top-level `minDecodeSeconds` is the Windows engine's floor and the Mac config reader's fallback for GigaAM. |
| `engines.mac.parakeetVariants.<version>.set` | `ultra`: `parakeet-ultra-coreml` | The Core ML set pinned for each variant in `shared/config/models-mac.json`. |
| `engines.mac.gigaam.set`, `engines.mac.gigaam.maxChunkSeconds` | `gigaam-v3-e2e-rnnt`, 20 | Configured Mac GigaAM set and chunk limit, which the Mac's GigaAM meeting reference uses ([Hardware tests](../development/hardware-tests.md)). |
| `energy.runs` | 3 | Paired Mac energy bench and quiet-baseline captures per variant. |
| `energy.baselineSeconds` | 60 | Quiet baseline duration before each energy run. |
| `energy.sampleIntervalSeconds` | 1 | Delay between requests for complete powermetrics samples, whose actual printed elapsed times determine energy; on Windows, between process snapshots of `tools/windows-energy.py`. |
| `energy.pollIntervalSeconds` | 0.1 | Polling delay while discovering the sampler, awaiting a sample or stopping a child. |
| `energy.timeoutSeconds` | 10 | Bound for sampler discovery, sample completion, bench acknowledgement exit, and each graceful/forced shutdown wait. |
| `energy.quietSeconds` | 600 | The quiet interval Windows measures ([Windows](../platforms/windows.md#energy-and-idle)). |
| `energy.worseLimit` | 0.2 | How much worse than its baseline a measured median may be, 20 %, before the change needs a recorded reason (`tools/windows-energy.py compare`). |
| `auto.detectSeconds` | 20 | How much speech the Mac reads before it labels a note's language ([Recording and transcription](recording.md) R29). |
| `auto.cyrillicShare` | 0.6 | The share of Cyrillic letters at which the Mac labels a note `ru` ([Recording and transcription](recording.md) R29). |
| `transcript.pauseSeconds` | 1.4 | Words of one speaker this far apart or further start a new line ([Recording and transcription](recording.md) R18). |
| `transcript.maxLineSeconds` | 40 | Joining a word must leave the line strictly shorter than this; a single word is not split ([Recording and transcription](recording.md) R18). |
| `transcript.assignWithinSeconds` | 2.0 | A word outside every turn must be strictly nearer than this to join the nearest turn ([Recording and transcription](recording.md) R19). |
| `transcript.echoMarginSeconds` | 1.5 | How far a word of the computer's sound may sit from a microphone line of two words or more and still prove it echo ([Recording and transcription](recording.md) R20). |
| `transcript.echoMarginOneWordSeconds` | 0.8 | The same for a single-word microphone line ([Recording and transcription](recording.md) R20). |
| `transcript.echoShare` | 0.6 | The share of a line's words the computer's sound must repeat for it to be echo ([Recording and transcription](recording.md) R20). |
| `diarizer.set` | `diarizer-pyannote3-campplus` | The diarizer's model set in `shared/config/models.json`: pyannote's segmentation and the CAM++ speaker embedding. |
| `diarizer.clusterDistance` | 0.9 | How far apart two turns' embeddings may be and still be one voice, the diarizer's clustering threshold, with the number of voices left open. |
| `diarizer.minSeconds` | 2 | A recording shorter than this is not diarized. |
| `diarizer.callWords`, `diarizer.roomWords` | 5, 20 | When a call is diarized from the computer's sound or from the microphone ([Recording and transcription](recording.md)). |
| `diarizer.partSeconds` | 1800 | The most of a source the diarizer reads at once; a longer source is diarized in parts ([Recording and transcription](recording.md) R33). |
| `diarizer.linkSimilarity` | 0.5 | Minimum cosine for linking voices across parts ([Voice prints](voice-prints.md) R6). |
| `diarizer.minPrintSeconds`, `diarizer.printMaxSeconds`, `diarizer.fragmentLongestSeconds`, `diarizer.fragmentTotalSeconds`, `diarizer.fragmentShare` | 1.5, 10, 3, 20, 0.1 | The voice prints and the fragment merge ([Voice prints](voice-prints.md)). |

On Windows the recognizer is sherpa-onnx's `nemo_transducer` on the provider `cpu`, with the set's encoder, decoder, joiner and tokens: `encoder.int8.onnx`, `decoder.int8.onnx`, `joiner.int8.onnx` and `tokens.txt`.

The Mac manifest, `shared/config/models-mac.json`, pins the Core ML Parakeet Ultra set: it has `Preprocessor.mlmodelc`, `Encoder.mlmodelc`, `Decoder.mlmodelc`, `JointDecisionv3.mlmodelc` and `parakeet_vocab.json`, with each file pinned to a commit, size and SHA-256 ([Model downloads](models.md)). Mac Parakeet checks the selected set's presence and loads it with `AsrModels.loadLocal` and the `int8` encoder setting, with FluidAudio's hub offline and its logger silenced (R1). It never calls FluidAudio's download or model-loading automatic recovery methods.

## Blank-decode recovery

FluidAudio 0.18.2 exposes no public setting to disable its TDT blank-decode recovery. For both `v3` and `ultra`, a completely blank result (no emitted or suppressed tokens) on at least 2 s of audio with RMS at least 0.003 triggers up to five retries, six inference attempts total. Both duration and RMS gates use the input zero-padded to the next 80 ms encoder-frame boundary: a 1.96 s input becomes 2 s and can qualify if its padded RMS passes. Each retry starts from a copy of the decoder state at entry. It returns the first retry with at least two tokens and mean token confidence at least 0.7; if none qualifies, it returns the original blank result.

The retry order is `encoderFull` (declare the full padded mel length), `preprocessorFull` (declare the full padded audio length), `trimmedTail`, `trimmedTail + encoderFull`, then `trimmedTail + preprocessorFull`. Only the last three trim: the effective sample length is `floor(max(32000, fullLength - 3200) / 1280) * 1280`, at 16 kHz, where `fullLength` is FluidAudio's frame-aligned input length. This removes 0.2 s, rounds the remaining length down to an 80 ms encoder-frame boundary and applies a 2 s floor before rounding. The removed tail samples are zeroed. The main frame loop is bounded by the shortened length, followed by FluidAudio's normal last-chunk finalization, which can still emit tokens. The input head and time origin stay unchanged. Returned token times are those of the selected attempt, including FluidAudio's normal emission-delay correction; Delia adds no trim offset (R5).

Delia's chunks do not overlap. A successful tail-trimmed retry can therefore omit speech at that chunk's end; no adjacent chunk restores it. Accuracy tests cover the references, not every possible blank recovery.

## Failure and privacy

- A set counts as present when every file is there with its manifest size ([Model downloads](models.md) R6). Otherwise loading fails with `model-missing`, naming the set (R6).
- On Windows, sherpa-onnx gives no reason when it cannot create a recognizer, so the reason names the model folder (R6).
- A chunk that gives no result fails the whole transcription: nothing is returned. The Windows pipeline then fails without saving a partial transcript as complete ([Recording and transcription](recording.md) R7); the Mac bench rejects the run without a result artifact.
- Audio and text never leave the computer. sherpa-onnx runs inside Delia and opens no connection. Mac Parakeet uses local Core ML models with FluidAudio's model hub offline.

## Fixtures

`shared/fixtures/speech/` holds the English, Spanish and Russian references and the word-time fixture:

- `fleurs-ru.wav`: the FLEURS ru_ru test clips `1799`, `1697`, `1693` and `1694`, in that order, each followed by 0.3 s of digital silence. 16 kHz mono PCM16, 39.84 s, 60 words, CC-BY-4.0.
- `librispeech-6930-75918.wav`: the LibriSpeech test-clean utterances `6930-75918-0000` to `-0003`, in that order, each followed by 0.3 s of digital silence. 16 kHz mono PCM16, 47.27 s.
- `librispeech-6930-75918.txt`: their four reference transcripts joined by one space, as LibriSpeech writes them: 126 words.
- `fleurs-ru.txt`: the four Russian reference transcripts joined by one space, as FLEURS writes them.
- `fleurs-es.wav`: the FLEURS es_419 test clips of sentences `1770`, `1870`, `1941` and `1748`, one recording each, in that order, each followed by 0.3 s of digital silence, converted from FLEURS's float32 to PCM16. 16 kHz mono PCM16, 38.46 s, 51 words (52 normalized), CC-BY-4.0. `fleurs-es.txt` is the four raw transcriptions joined by one space, as FLEURS writes them.
- `librispeech-6930-75918.words.json`: the 126 words of the English reference with their times on its timeline, `{"source", "words": [{"text", "startMs", "endMs"}]}`, from the LibriSpeech Alignments (Montreal Forced Aligner TextGrids, CC-BY-4.0), each utterance moved by the ones before it and their 0.3 s of silence. The hardware tests `parakeet_times_the_words` (Windows) and `parakeetTimesTheWords` (Mac) read it (R11).
- `two-voices.wav`: two readers in turn, the LibriSpeech test-clean utterances `6930-75918-0004`, `1320-122617-0001`, `6930-75918-0005` and `1320-122617-0002`, in that order, each followed by 0.3 s of digital silence. 16 kHz mono PCM16, 53.07 s, CC-BY-4.0. `two-voices.json` holds the true turns: `{"turns": [{"speaker", "utterance", "startMs", "endMs"}]}`, the speaker being the LibriSpeech reader. The hardware tests `diarizer_tells_two_voices_apart` and `diarizer_joins_the_same_voice_across_parts` (Windows) and `sherpaAdapterReadsBothReferencesWithLocalWindowsModels`, `sherpaDiarizerKeepsThePeopleOfMeetingsApart`, `sherpaDiarizerJoinsTheSameVoiceAcrossParts` and `fluidDiagnosticDiarizerTellsTheShortReferencesApart` (Mac) read it ([Voice prints](voice-prints.md), [Hardware tests](../development/hardware-tests.md)). The Mac test `aGateTruthMustHaveOnlyItsKeysAndValidTurns` checks the shape of `two-voices.json` on every package test run.
- `ami-es2004a.wav`: 150 s of the AMI meeting ES2004a, headset mix, from 285 s to 435 s, four people. 16 kHz mono PCM16, CC-BY-4.0. `ami-es2004a.json` holds its true turns, `{"source", "turns": [{"speaker", "startMs", "endMs"}]}`, from the AMI annotations. The hardware tests `diarizer_keeps_the_people_of_a_meeting_apart` (Windows) and `sherpaAdapterReadsBothReferencesWithLocalWindowsModels`, `sherpaDiarizerKeepsThePeopleOfMeetingsApart` and `fluidDiagnosticDiarizerTellsTheShortReferencesApart` (Mac) read it ([Hardware tests](../development/hardware-tests.md)). The Mac test `aGateTruthMustHaveOnlyItsKeysAndValidTurns` checks the shape of `ami-es2004a.json` on every package test run.
- `source.json`: for each WAV, and for the word-time fixture, by file name, where it comes from: `{"dataset", "config", "split", "utterances", "license", "attribution"}`; for the AMI clip, `split` holds the part of the meeting it is cut from; for the Spanish FLEURS clip, each utterance names the sentence id and the recording. The LibriSpeech, FLEURS and AMI clips are CC-BY-4.0.
- `energy-run.txt`, `energy-baseline.txt`, `energy-terminal-unattributed.txt` and `energy-source.json`: the energy parser's samples, which `tools/tests/test_energy.py` reads, and their source record ([Hardware tests](../development/hardware-tests.md#mac-speech-bench)).

R7 allows at most 7 word errors in 126; R10 allows 5 in 52 normalized words; R9 allows 7 in 60. Normalization lowercases letters, maps `ё` to `е`, replaces non-alphanumeric characters with spaces and splits on whitespace. Word error count is Levenshtein distance. The hardware tests `parakeet_reads_the_reference`, `parakeet_reads_the_spanish_reference`, `parakeet_times_the_words` and `parakeet_reads_the_russian_reference` (Windows) and `parakeetReadsTheReference`, `parakeetReadsTheSpanishReference`, `parakeetReadsTheRussianReference` and `parakeetTimesTheWords` (Mac, once per Parakeet variant) read the references ([Hardware tests](../development/hardware-tests.md)).

## Code

- Mac: `apps/mac/Packages/DeliaCore`: the sample rate in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Rate.swift`, the cut (R2) in `Cut.swift`, the chunks (R2 to R4) in `Chunks.swift`, the timed word and the words (R5) in `Words.swift`, the normalized words and the word distance (R7) in `Text.swift`, their tests in `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/SpeechTests.swift`.
- Mac: `apps/mac/Packages/DeliaKit`: the config and the manifest rows in `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/SpeechConfig.swift`, the engine interface, the presence check (R6), the transcription of a recording (R3, R4) and the warm-up in `Engine.swift`, Parakeet's local model loading and chunk decoding through FluidAudio (R1, R5) in `ParakeetEngine.swift`, the admission shared by the engines and the diarizer in `ModelAdmission.swift`, the shared, serialized decoders (R1, R3, R6) in `DecoderPool.swift`; the tests, which load no model, in `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SpeechTests.swift`, `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/AdmissionTests.swift` and `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/DecoderPoolTests.swift`: the variant selection, the presence check, FluidAudio's setup for concurrent callers and its privacy settings at the loader boundary, the token times, and, with fake engines, the engine interface, chunked transcription through a reader, the warm-up and the decoder pool; the opt-in hardware tests of R7, R9, R10 and R11, once per Parakeet variant, in `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/HardwareTests.swift`, which enforce R9 only with `DELIA_RUSSIAN_ENGINE=parakeet` ([Hardware tests](../development/hardware-tests.md)). The Mac GigaAM engine is not built.
- Windows: `apps/windows/crates/delia-speech`: the engine, the recognizer, the warm-up and the transcription of a recording (R1, R3, R4, R6) in `apps/windows/crates/delia-speech/src/engine.rs`, which `SpeechEngines` in `apps/windows/crates/delia-notes/src/engines.rs` loads and warms up, with the hardware tests of R7, R9, R10 and R11, the chunks (R2 to R4) in `apps/windows/crates/delia-speech/src/chunks.rs`, with the cut itself in `apps/windows/crates/delia-core/src/cut.rs`, which the live transcript shares ([Recording and transcription](recording.md) R34), the words (R5) in `apps/windows/crates/delia-speech/src/words.rs`. The C runtime every binary links comes from `apps/windows/.cargo/config.toml` ([Build](../operations/build.md)).
- Windows: `apps/windows/crates/delia-core`: the timed word and the transcript builder ([Recording and transcription](recording.md) R18 to R21) in `apps/windows/crates/delia-core/src/transcript.rs`, and the normalized words and the word distance (R7) in `apps/windows/crates/delia-core/src/text.rs`.

## Source reference

How a recording becomes words with their times on the computer: the engines, the chunks, the word times and the English, Spanish and Russian references in `shared/fixtures/speech/`, with the settings in `shared/config/speech.json` and the code in `apps/windows/crates/delia-speech`, `apps/mac/Packages/DeliaCore` and `apps/mac/Packages/DeliaKit`.
