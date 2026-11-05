# Speech to text

How a recording becomes words with their times on the computer: the engines, the chunks, the word times and the English and Russian references in `shared/fixtures/speech/`, with the settings in `shared/config/speech.json` and the code in `apps/windows/crates/delia-speech`.

Speech inference is implemented only on Windows. Mac has no speech target or fixture consumer.

## What the user sees

- Nothing to set up beyond guided setup, which downloads the models ([Model downloads](models.md)).
- After Stop, each source of the recording is transcribed on the computer, and the note shows its progress ([Recording and transcription](recording.md)).
- A recording is transcribed by Parakeet TDT 0.6B v3, or by GigaAM v3 e2e_rnnt when the meeting language is Russian, or when it is Auto, GigaAM is installed and Parakeet writes the first microphone speech mostly in Cyrillic ([Recording and transcription](recording.md) R29).
- A note whose model is missing fails with `model-missing`, and Retry works once setup has downloaded it.

## Rules

- **R1** Speech runs on the CPU through sherpa-onnx, with `threads` capped at the available logical processors and then raised to at least one. If the processor count cannot be read, the cap is one.
- **R2** Audio longer than the engine's `maxChunkSeconds` is cut into chunks of at most that length. Each cut falls at the middle of the quietest `quietWindowSeconds` window in the last `searchSeconds` before the limit. Windows are tested half a window apart; the first tied minimum wins. If no window fits, the cut is at the limit. The chunks cover the audio exactly, with no gap and no overlap.
- **R3** A chunk is silent when every sample is exactly 0.0, and a silent chunk is never decoded (recording R3).
- **R4** A chunk shorter than `minDecodeSeconds` is padded with digital silence to that length before decoding; it is never dropped.
- **R5** Words carry times on the recording's timeline: the chunk's offset plus the token's time.
  - A token that starts with a space or `▁` starts a word.
  - A word ends at the next word's start, but not before its own start. The last word ends at `max(word.start, min(lastToken + 0.25, chunkEnd))`. Missing token timestamps default to zero. Timestamps are not validated against the chunk, so an out-of-range start can also put its end outside it.
- **R6** A missing model file gives `model-missing`. A recognizer that can't be created gives `decode-failed`, with the reason.
- **R7** On the English reference (`shared/fixtures/speech/`), Parakeet's word error rate is at most 6 %, counted on `normalized_words`.
- **R8** Russian uses GigaAM v3 e2e_rnnt through sherpa-onnx, like Parakeet, in chunks of at most 20 s.
- **R9** On the Russian reference (`shared/fixtures/speech/fleurs-ru.wav`), GigaAM's word error rate is at most 12 %.

## Known limits

The code selects an engine for both sources; it does not switch languages within a chunk. The reference tests measure the two bundled clips, not arbitrary meetings, punctuation or mixed-language accuracy.

## Settings and defaults

`shared/config/speech.json`:

| Key | Default | Meaning |
|---|---|---|
| `threads` | 4 | The CPU threads sherpa-onnx uses, at most the logical processors (R1). |
| `minDecodeSeconds` | 0.25 | The shortest chunk the model is given; a shorter one is padded with silence (R4). |
| `cut.quietWindowSeconds` | 0.1 | The window whose energy decides where a long stretch is cut (R2). |
| `cut.searchSeconds` | 8 | How far before the chunk limit the cut is looked for (R2). |
| `engines.parakeet.set` | `parakeet-tdt-0.6b-v3-int8` | The model set in `shared/config/models.json`. |
| `engines.parakeet.maxChunkSeconds` | 28 | The longest chunk Parakeet takes at once (R2). |
| `engines.gigaam.set` | `gigaam-v3-e2e-rnnt` | The Russian model set in `shared/config/models.json` (R8). |
| `engines.gigaam.maxChunkSeconds` | 20 | The longest chunk GigaAM takes at once (R8). |
| `auto.detectSeconds` | 20 | How much microphone speech Auto reads before it decides the engine ([Recording and transcription](recording.md) R29). |
| `auto.cyrillicShare` | 0.6 | The share of Cyrillic letters that switches Auto to GigaAM ([Recording and transcription](recording.md) R29). |
| `transcript.pauseSeconds` | 1.4 | Words of one speaker this far apart or further start a new line ([Recording and transcription](recording.md) R18). |
| `transcript.maxLineSeconds` | 40 | Joining a word must leave the line strictly shorter than this; a single word is not split ([Recording and transcription](recording.md) R18). |
| `transcript.assignWithinSeconds` | 2.0 | A word outside every turn must be strictly nearer than this to join the nearest turn ([Recording and transcription](recording.md) R19). |
| `transcript.echoMarginSeconds` | 1.5 | How far a system line may sit from a microphone line of two words or more and still prove it echo ([Recording and transcription](recording.md) R20). |
| `transcript.echoMarginOneWordSeconds` | 0.8 | The same for a single-word microphone line ([Recording and transcription](recording.md) R20). |
| `transcript.echoShare` | 0.6 | The share of a line's words the computer's sound must repeat for it to be echo ([Recording and transcription](recording.md) R20). |
| `diarizer.set` | `diarizer-pyannote3-campplus` | The diarizer's model set in `shared/config/models.json`: pyannote's segmentation and the CAM++ speaker embedding. |
| `diarizer.clusterDistance` | 0.9 | How far apart two turns' embeddings may be and still be one voice, the diarizer's clustering threshold, with the number of voices left open. |
| `diarizer.minSeconds` | 2 | A recording shorter than this is not diarized. |
| `diarizer.callWords`, `diarizer.roomWords` | 5, 20 | When a call is diarized from the computer's sound or from the microphone ([Recording and transcription](recording.md)). |
| `diarizer.partSeconds` | 1800 | The most of a source the diarizer reads at once; a longer source is diarized in parts ([Recording and transcription](recording.md) R33). |
| `diarizer.linkSimilarity` | 0.5 | Minimum cosine for linking voices across parts ([Voice prints](voice-prints.md) R6). |
| `diarizer.minPrintSeconds`, `diarizer.printMaxSeconds`, `diarizer.fragmentLongestSeconds`, `diarizer.fragmentTotalSeconds`, `diarizer.fragmentShare` | 1.5, 10, 3, 20, 0.1 | The voice prints and the fragment merge ([Voice prints](voice-prints.md)). |

The recognizer is sherpa-onnx's `nemo_transducer` on the provider `cpu`, with the set's encoder, decoder, joiner and tokens: for Parakeet `encoder.int8.onnx`, `decoder.int8.onnx`, `joiner.int8.onnx` and `tokens.txt`; for GigaAM `encoder.int8.onnx`, `decoder.onnx`, `joiner.onnx` and `tokens.txt`.

## Failure and privacy

- A set counts as present when every file is there with its manifest size ([Model downloads](models.md) R6). Otherwise loading fails with `model-missing`, naming the set (R6).
- sherpa-onnx gives no reason when it cannot create a recognizer, so the reason names the model folder (R6).
- A chunk that gives no result fails the whole transcription: nothing is returned, so the run fails and never saves a partial transcript as complete ([Recording and transcription](recording.md) R7).
- Audio and text never leave the computer. sherpa-onnx runs inside Delia and opens no connection.

## Fixtures

`shared/fixtures/speech/` holds the English and the Russian reference:

- `fleurs-ru.wav`: the FLEURS ru_ru test clips `1799`, `1697`, `1693` and `1694`, in that order, each followed by 0.3 s of digital silence. 16 kHz mono PCM16, 39.84 s, 60 words, CC-BY-4.0.
- `librispeech-6930-75918.wav`: the LibriSpeech test-clean utterances `6930-75918-0000` to `-0003`, in that order, each followed by 0.3 s of digital silence. 16 kHz mono PCM16, 47.27 s.
- `librispeech-6930-75918.txt`: their four reference transcripts joined by one space, as LibriSpeech writes them: 126 words.
- `fleurs-ru.txt`: the four Russian reference transcripts joined by one space, as FLEURS writes them.
- `two-voices.wav`: two readers in turn, the LibriSpeech test-clean utterances `6930-75918-0004`, `1320-122617-0001`, `6930-75918-0005` and `1320-122617-0002`, in that order, each followed by 0.3 s of digital silence. 16 kHz mono PCM16, 53.07 s, CC-BY-4.0. `two-voices.json` holds the true turns: `{"turns": [{"speaker", "utterance", "startMs", "endMs"}]}`, the speaker being the LibriSpeech reader. The hardware test `diarizer_tells_two_voices_apart` reads it ([Voice prints](voice-prints.md)).
- `ami-es2004a.wav`: 150 s of the AMI meeting ES2004a, headset mix, from 285 s to 435 s, four people. 16 kHz mono PCM16, CC-BY-4.0. `ami-es2004a.json` holds its true turns, `{"source", "turns": [{"speaker", "startMs", "endMs"}]}`, from the AMI annotations. The hardware test `diarizer_keeps_the_people_of_a_meeting_apart` reads it.
- `source.json`: for each WAV, by file name, where it comes from: `{"dataset", "config", "split", "utterances", "license", "attribution"}`; for the AMI clip, `split` holds the part of the meeting it is cut from. The LibriSpeech and AMI clips are CC-BY-4.0.

R7 allows at most 7 word errors in 126. Normalization lowercases letters, maps `ё` to `е`, replaces non-alphanumeric characters with spaces and splits on whitespace. Word error count is Levenshtein distance. The hardware test `parakeet_reads_the_reference` reads the reference ([Hardware tests](../development/hardware-tests.md)).

## Code

- Windows: `apps/windows/crates/delia-speech`: the engines, the recognizer and the transcription of a recording (R1, R3, R4, R6) in `apps/windows/crates/delia-speech/src/engine.rs`, the chunks (R2 to R4) in `apps/windows/crates/delia-speech/src/chunks.rs`, with the cut itself in `apps/windows/crates/delia-core/src/cut.rs`, which the live transcript shares ([Recording and transcription](recording.md) R34), the words (R5) in `apps/windows/crates/delia-speech/src/words.rs`. The C runtime every binary links comes from `apps/windows/.cargo/config.toml` ([Build](../operations/build.md)).
- Windows: `apps/windows/crates/delia-core`: the timed word and the transcript builder ([Recording and transcription](recording.md) R18 to R21) in `apps/windows/crates/delia-core/src/transcript.rs`, and the normalized words and the word distance (R7) in `apps/windows/crates/delia-core/src/text.rs`.
