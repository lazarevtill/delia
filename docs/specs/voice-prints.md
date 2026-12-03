# Voice prints

Understand speaker grouping, saved voice prints, and unverified identity suggestions. Start in `apps/windows/crates/delia-core/src/voice.rs`.

The system groups similar voices and can suggest names, but a group is not verified identity. Distinguish who was invited, who spoke, and which name a person confirmed. See [People](people.md) for the meeting roster.

On the Mac, `Voice.swift` holds the same pure math (R1 to R6), with the vectors and thresholds passed in. The shared fixtures pin only that math, with two-dimensional vectors; they say nothing about an embedding model. Prints of different sizes are never compared: they have no common centroid or cosine and never link two voices. The Mac app's runs diarize with these rules ([Recording and transcription](recording.md) R33). `DeliaSpeech` holds the accepted diarizer, `SherpaDiarizationEngine`, which the app's runs call unless speaker separation was skipped ([Mac](../platforms/mac.md#diarizer-qualification)): sherpa-onnx's pyannote segmentation with the CAM++ embedding, the Windows diarizer's two files, giving 192-dimensional prints. It takes the settings below from the `diarization` object of `shared/config/transcription-mac.json`, with the same values; the Mac reads none of `speech.json`'s. Each turn of at least `minPrintSeconds` gets the CAM++ embedding of its first `printMaxSeconds` from a second embedding extractor; a turn whose stream has too little audio for the model gets no print, as a short one; a nonfinite embedding gives no print and keeps its turn; any other failure of sherpa-onnx fails the run. Its stored prints carry the Mac's own fingerprint, `fingerprint` in that file, never the Windows one. `sherpaPrintFingerprint` derives it: the SHA-256 of a text whose first line is `delia-mac-prints 1; sherpa-onnx <version>; 16000 Hz mono; first <printMaxSeconds> s of a turn; CAM++ 192; unit length`, with the version the linked library reports, followed by one line `<set>/<file>:<sha256>` for each file of the set in `models-mac.json`, sorted by name, each line ending in a newline. A test derives it and compares it with the config, so a new model file, sherpa-onnx release or print window changes it. `DeliaFluidDiarizer`, a target the app never links, holds one diagnostic diarizer adapter, over FluidAudio's offline diarizer, that calls them with 256-dimensional WeSpeaker prints from `embedSpans`; it was measured and rejected ([Mac](../platforms/mac.md#diarizer-qualification)), no manifest row installs its models, and nothing in the app calls it. In it, a part with no speech gives no turns rather than a failure, a nonfinite embedding gives no print and keeps its turn for R2's merge by time, an embedding of another size fails with `diarize-failed`, and every other diarizer error fails the run. Its load runs one FBank and one embedding prediction of its own on a fixed tone and fails when either throws or gives an empty or nonfinite output, because FluidAudio's own warm-up ignores those failures. A stored print names the model that made it by fingerprint. Prints are not interchangeable between Windows and the Mac or between models, and no code compares them across either.

## What the user sees

- A transcript names each voice of the computer's sound as Person 2, Person 3, …, and the user's microphone as Me; a room recording, with everyone on the microphone, names them Person 1, Person 2, … ([Recording and transcription](recording.md) R33).
- A short voice fragment joins a solid voice by embedding similarity or time (R2). This is an automatic grouping, not a verified identity.
- In a long call told apart in parts, the same person keeps one name across the parts when their voice matches.
- A person of a ready note keeps a voice print when at least one of their turns was long enough to print (R1, R4), stored in the note file. No app matches it against later calls or names a person from it. Me never has one. Extraction can also return no print when the embedding stream is not ready.

## Rules

- **R1** A voice print is the speaker embedding of a turn's first `printMaxSeconds` at most, scaled to unit length unless its norm is zero. A zero or empty finite vector is accepted unchanged. A turn shorter than `minPrintSeconds` gets no print, nor does a turn whose embedding has a component that is not a finite number; such a turn's voice is never decided by print.
- **R2** A voice is solid when one of its turns lasts at least `fragmentLongestSeconds`, or when its turns add up to at least the larger of `fragmentTotalSeconds` and `fragmentShare` of all speech. When there are both solid voices and voices that are not, each turn of a non-solid voice moves to a solid voice:
  - by print, to the highest-cosine centroid, when the turn has a print and every solid voice has a centroid
  - otherwise, to the solid voice whose turn is nearest to the fragment's midpoint

  Turn times never change.
- **R3** A voice's centroid is the mean of its turns' prints, weighted by turn length and scaled to unit length unless the resulting vector is zero. A voice with no printed turn has no centroid.
- **R4** A speaker's stored print is its centroid in `q15`: each component × 32767, rounded half away from zero and clamped to −32767…32767, saved with the embedding model's sha256. Me never gets one; a room recording has no Me, so each of its persons can, the user included.
- **R5** Single turns are never compared with each other. Matching is always against a centroid.
- **R6** A source diarized in parts ([Recording and transcription](recording.md) R33) has its parts' voices, each part merged by R2 first, joined into persons. Part by part, each voice with a centroid joins the earlier voice whose centroid over all its turns so far is most alike, when their cosine is at least `linkSimilarity`. Pairs are taken most alike first, ties by name, and an earlier voice takes at most one voice of each part, since the diarizer already told that part's voices apart. Any other voice, including one with no centroid, is a person of its own. Turn times and prints never change.
- **R7** A remembered voice is `{"id", "name", "prints": [{"note", "speaker", "startMs", "model", "q15"}]}`. Its `id` is a UUID; its `name` is trimmed, not blank and unlike every other voice's name. Names compare as [People and the meeting](people.md) R1 compares them: each trimmed of Unicode `White_Space` at both ends and lowered by Unicode's default lowercase mapping (Rust's `to_lowercase`, Swift's `lowercased(with: nil)`), then scalar by scalar, so "Анна" and "АННА" are one name. A voice has at least one print. A print is a speaker's stored print (R4) with the note it came from, the speaker's id there and the call's start; a voice has at most one print from a note and keeps its prints oldest first by `startMs`, ties by note id. A voice's centroid for a model is the sum of its prints of that model, their `q15` values added as whole numbers, each print with equal weight, scaled to unit length; it has none with no print of that model, prints of different sizes or a sum that is all zeros, so prints that cancel give none whatever their order. Prints of a model other than the one the app makes prints with are never compared. Note, speaker and voice ids are compared as text, never as numbers, so `p10` comes before `p2`.
- **R8** Naming a speaker of a note changes the remembered voices so: the print that came from that note and that speaker leaves its voice. Then, when the name is not blank and not one Delia gives, and the speaker is not Me, has a stored print of the app's model and its lines add up to at least `minSpeechSeconds`, its print joins the voice of that name, compared as R7 compares, or else a new voice of that name, trimmed and added last. It replaces that voice's print from the same note, and that voice drops its prints of other models and keeps its newest `maxPrints` by `startMs`, ties by note id; a voice not written keeps its prints as they are. Only then is a voice left with no print forgotten, so a speaker named again under its voice's name keeps that voice. Past `maxVoices`, the voice whose newest print is oldest is forgotten: by `startMs`, then the lower note id, then the lower voice id.
- **R9** A call's speakers are matched with the remembered voices so: each speaker that is not Me, has a stored print of the app's model and whose lines add up to at least `minSpeechSeconds` is scored against every voice with a centroid of that model (R7): their cosine, plus `inviteeBonus` when the voice's name is one of the call's people, compared as R7 compares. A print and a centroid of different sizes are never compared, so that voice neither guesses nor blocks for that speaker. A pair is a candidate when its score is at least `similarity` and at least `margin` above that speaker's score, bonus included, for every other voice. Candidates are taken highest first, ties by speaker id then voice id, each speaker and each voice at most once; a speaker taken gets that voice's id as its guess.
  So far R7 to R9 are math alone. The Mac holds them in `Voice.swift`, which no app calls yet, so neither app remembers a voice or guesses a name. Windows has none of them yet, and `voices` is pending for it in `shared/fixtures/pending.json` until its tests replay `shared/fixtures/voices/`.

## Settings and defaults

`shared/config/speech.json`, under `diarizer`:

| Key | Value | Meaning |
|---|---|---|
| `minPrintSeconds` | 1.5 | The shortest turn that gets a print (R1). |
| `printMaxSeconds` | 10 | How much of a turn its print is taken from (R1). |
| `fragmentLongestSeconds` | 3 | A voice with a turn this long is solid (R2). |
| `fragmentTotalSeconds` | 20 | Minimum total duration for the total-duration branch of R2; the share threshold must also be met. |
| `fragmentShare` | 0.1 | Minimum share for the total-duration branch of R2; the duration threshold must also be met. |
| `linkSimilarity` | 0.5 | How alike, as a cosine, two voices of different parts must be to be one person (R6). |

The diarizer's own settings are in [Speech to text](speech.md); when a call is diarized is [Recording and transcription](recording.md) R33.

`shared/config/voices.json`, which no app reads yet, holds the values of remembered voices, strict until they are measured:

| Key | Value | Meaning |
|---|---|---|
| `similarity` | 0.7 | The lowest score a guess takes (R9). |
| `margin` | 0.1 | How far a guess's score must be above the speaker's score for every other voice (R9). |
| `inviteeBonus` | 0.1 | What a voice whose name is one of the call's people adds to its score (R9). |
| `minSpeechSeconds` | 20 | What a speaker's lines must add up to, in seconds, for it to be remembered or matched (R8, R9). |
| `maxPrints` | 8 | The most prints a voice keeps, its newest (R8). |
| `maxVoices` | 300 | The most voices kept; past it, the voice heard longest ago is forgotten (R8). |
| `sameVoiceSimilarity` | 0.85 | How alike, as a cosine, two remembered voices' centroids must be to count as alike. No code reads it yet; it is measured with the others. |

## Failure and privacy

- A print is a speaker embedding, not a WAV. It is voice-derived data, not an anonymity guarantee. It stays in the note file on the computer and is never sent anywhere.
- A turn too short for a print keeps its voice by time (R2); a voice with no print stores none (R4).

## Fixtures

`shared/fixtures/voice-prints/` pins the pure rules; the Windows and Mac tests replay every file. The Mac replay requires exactly the 13 files below and rejects an unknown or missing key, a wrong type, an omitted `null`, an empty case, span, embedding, turn or part list and a rule outside R1 to R6; floating vectors compare within 1e-6. The merge files are `{"rules", "params": {"longest_s", "total_s", "share"}, "turns": [{"speaker", "start", "end", "print": [..] | null}], "expected": [the speaker of each turn after merging]}`, in seconds:

| File | Rules | Case |
|---|---|---|
| `merge-by-print.json` | R2 R3 R5 | A 0–8 s `[1, 0]`; a fragment 19–20.6 s `[0.9, 0.1]`; B 20–28 s `[0, 1]`. The fragment goes to A by print, though B is nearer in time. |
| `merge-by-time.json` | R1 R2 | A 1.0 s fragment with no print, next to B, goes to B. |
| `merge-without-centroid.json` | R2 | A solid voice has no print, so a printed fragment goes by time, to it. |
| `no-solid-voice.json` | R2 | Every turn is short: nothing changes. |
| `merge-solid-by-total.json` | R2 | B has only 2.5 s turns, 20 s in all: solid by its total, so it keeps them, and a printed fragment near its print joins it. |
| `merge-by-centroid.json` | R2 R3 R5 | A 0–10 s `[1, 0]`; B 10–20 s `[0, 1]` and 20–21 s `[0.8, 0.6]`; a fragment 30–31.6 s `[0.9, 0.436]` goes to A: its centroid is nearer than B's, though B's single 1 s turn is nearer still. |

The link files (R6) are `{"rules", "min_similarity", "parts": [[turns of a part]], "expected": [the voice of each turn, part by part]}`; voices come out as `<part>:<voice>`. With 0.5:

| File | Rules | Case |
|---|---|---|
| `link-same-voices.json` | R6 | Part 0 has A `[1, 0]` and B `[0, 1]`; part 1's X `[0.9, 0.1]` and Y `[0.1, 0.9]` join A and B. |
| `link-new-voices.json` | R6 | Part 1's Z `[-1, 0]` is like no earlier voice, and W has no print: both are new persons. |
| `link-one-per-part.json` | R6 | Part 1's X `[0.95, 0.05]` and Y `[0.9, 0.3]` are both most like A: X, the more alike, joins it, and Y is a new person. |
| `link-centroid-so-far.json` | R3 R6 | X `[0.6, 0.8]` joins A `[1, 0]` in part 1; Z `[0.2, 0.98]` in part 2 joins A through the centroid of both, though it is unlike A's first turn. |

`prints.json` (R1) is `{"rules", "params": {"min_print_s", "print_max_s"}, "spans": [{"start", "end", "span": [start, end] | null}], "embeddings": [{"embedding", "print": [..] | null}]}`: with 1.5 and 10, a 1.4 s turn has no span, a 1.5 s or 5 s turn spans all of it and a 26 s turn its first 10 s; `[3, 4]` prints as `[0.6, 0.8]`, and an embedding with a `null` component, standing for a NaN, gives no print. `centroid.json` (R3) is `{"rules", "cases": [{"speaker", "turns", "expected": [..] | null}]}`: turns of 2 s `[1, 0]` and 6 s `[0, 1]` give `[0.316228, 0.948683]`, compared within 1e-6, and a voice with no printed turn has none. `q15.json` (R4) is `{"rules", "cases": [{"unit", "q15"}]}`: `[0.6, 0.8]` is `[19660, 26214]`, `[1, 0]` is `[32767, 0]` and `[-0.6, -0.8]` is `[-19660, -26214]`.

`shared/fixtures/voices/` pins R7 to R9, with two-dimensional q15 prints and values of its own, so a change to `shared/config/voices.json` breaks no case. The Mac replays it, requiring exactly the three files below and rejecting an unknown or missing key, a wrong type, an omitted `null`, a fraction where a whole number is read, an empty case, step or speaker list and rules other than the file's own, those in the table; Windows does not yet. The fixtures' ids are short text, not UUIDs. `remember.json` and `recognise.json` are `{"rules", "model", "params", "cases"}`, the app's model and the values with the keys of `voices.json`; a case's own `params` replaces them whole. A voice is R7's object and a print `{"model", "q15"}` or `null`. Prints are named by their angle: 0° `[32767, 0]`, 8° `[32448, 4560]`, 10° `[32269, 5690]`, 15° `[31650, 8481]`, 20° `[30791, 11207]`, 45° `[23170, 23170]`, 50° `[21062, 25101]`, 80° `[5690, 32269]`, 90° `[0, 32767]`, 180° `[-32767, 0]`.

| File | Rules | Cases |
|---|---|---|
| `centroid.json` | R7 | `{"rules", "cases": [{"name", "model", "prints", "expected": [..] \| null}]}`, compared within 1e-6: one print at 20° is its own centroid, `[0.939693, 0.34202]`; 0° and 90° give `[0.707107, 0.707107]`; a print of another model is left out; only another model's prints, 0° and 180°, 10°, 20° and their opposites `[-32269, -5690]` and `[-30791, -11207]`, which cancel as whole numbers, and prints of 2 and 3 values give none. |
| `remember.json` | R8 | `{"name", "voices", "steps": [{"note", "speaker", "startMs", "name": text, or null for a name Delia gives, "isMe", "speechS", "print", "voice": the id a new voice takes}], "expected": the voices after the steps}`: a name keeps the voice; a later call adds its print; past `maxPrints` 2 the oldest call goes, also when it is named last, and with `maxPrints` 1, of two calls that start together the one with the higher note id stays; a rename moves the print and the empty voice goes; the name Delia gives takes the print back; " Anna " then "anna" join one voice named "Anna", and "Анна" then "АННА" one named "Анна"; the same speaker named again as "ANNA" keeps its voice; another speaker of the same call replaces its print; Me, no print, 10 s of speech, another model and a blank name store nothing, and 20 s stores; past `maxVoices` 2 the voice heard longest ago goes, not the one made first, of two last heard in one call the one with the lower voice id, and of two last heard at one start the one with the lower note id; a voice written drops its prints of another model, and one not written keeps them. |
| `recognise.json` | R9 | `{"name", "voices", "people", "speakers": [{"id", "isMe", "speechS", "print"}], "expected": {speaker id: voice id}}`, with 0.7, 0.1, 0.1 and 20 s: Anna 0° and Boris 90° take p2 at 10° and p3 at 80°, and Me at 0° gets none; Anna alone and p2 at 50° (0.643) give none, and with Anna invited Anna (0.743); Anna 0° and Maria 20° with p2 at 10° give none (0.985 each); with Anna invited as " anna ", p2 at 8° is Anna (1.090 against 0.978), and uninvited none (0.990 against 0.978); with `margin` 0.2, Anna 0° and Boris 50° invited, p2 at 8° gives none, its lead being over Boris's score with his bonus (0.990 against 0.743 + 0.1); the voice "Анна" invited as "анна" takes p2 at 50° (0.743); Anna alone with p2 at 10° and p3 at 15° guesses p2 alone; equal scores go to the lower speaker id as text, p10 before p2, and with `margin` 0 to the lower voice id; too little speech, another model and no print give none; a voice with prints of another model only neither guesses nor blocks; a voice of 3-value prints neither guesses nor blocks for a 2-value print and takes a 3-value one; an empty library gives none. |

## Code

- Windows: `apps/windows/crates/delia-core`: the rules (R1 to R6) in `apps/windows/crates/delia-core/src/voice.rs`, the fixture test in `apps/windows/crates/delia-core/tests/voice_print_fixtures.rs`.
- Mac: `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Voice.swift`: the rules (R1 to R6) and `storedPrint`, which `buildTranscript` in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Transcript.swift` uses for each person (R4). `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/TranscriptionTests.swift` replays the fixtures and pins that prints of different sizes are never compared.
- Mac: `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Voice.swift` also holds remembered voices (R7 to R9), `voiceCentroid(prints:model:)`, `remembering` and `recognising`, with `StoredVoice` and `VoicesConfig`, which decodes `shared/config/voices.json`; `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/VoicesTests.swift` replays `shared/fixtures/voices/` and reads the shipped values. No app calls them yet.
- Mac: `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/SherpaDiarization.swift`: the selected sherpa-onnx diarizer and its CAM++ prints (R1), with each part's merge (R2) and the joining of parts (R6); `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/SherpaDiarizationTests.swift` pins the 192-value print, and the hardware tests in `SherpaAdapterTests.swift` and `SherpaGateTests.swift` measure it ([Hardware tests](../development/hardware-tests.md)).
- Mac: `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/Diarization.swift`: the diarizer interface, its parameters, the print fingerprint over model hashes and pipeline version and the print check; `apps/mac/Packages/DeliaKit/Sources/DeliaFluidDiarizer/FluidDiarization.swift`: the rejected diagnostic FluidAudio adapter, in its own target that the app never links; `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/AbsenceTests.swift` pins its no-speech, inference-failure, warm-up-failure and nonfinite-print handling.
- Windows: `apps/windows/crates/delia-speech`: the diarizer and the extractor that makes each turn's print (R1) in `apps/windows/crates/delia-speech/src/diarize.rs`, with the hardware test `diarizer_tells_two_voices_apart` on `shared/fixtures/speech/two-voices.wav` ([Hardware tests](../development/hardware-tests.md)).

## Source reference

How the voices of a call are told apart and merged, and the voice print each speaker keeps: the rules in `apps/windows/crates/delia-core/src/voice.rs` and, on the Mac, `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Voice.swift`, the diarizer and the prints in `apps/windows/crates/delia-speech/src/diarize.rs` and, on the Mac, `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/Diarization.swift` and `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech/SherpaDiarization.swift` and the rejected diagnostic adapter in `apps/mac/Packages/DeliaKit/Sources/DeliaFluidDiarizer/FluidDiarization.swift`, the settings in `shared/config/speech.json` and, on the Mac, `shared/config/transcription-mac.json`, and the fixtures in `shared/fixtures/voice-prints/`. The math of remembered voices is in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Voice.swift`, its values in `shared/config/voices.json` and its fixtures in `shared/fixtures/voices/`.
