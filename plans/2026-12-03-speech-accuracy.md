# Speech accuracy: pauses, lost speech and seams

Both apps' final transcript: `apps/windows/crates/delia-speech`, the Mac's transcription in `apps/mac/Packages/DeliaKit/Sources/DeliaSpeech`, `shared/config/speech.json`, `tools/speech-bench.py`; open.

## Why

The owner, 2026-12-03: make Delia's speech to text better. Three ways the final pass loses or invents words today:

- **Long pauses.** Chunks are cut at the quietest 0.1 s by level (speech R2), and only chunks of exact digital zero are skipped (R3). A quiet room on the microphone, a hold, or a long silent stretch of the computer's sound is decoded in full: words can be invented in it, and a chunk that starts deep in a pause can lose the phrase that ends it.
- **Speech that got no words.** A transducer model sometimes writes nothing for a short turn, a quiet "yes", or the first words after a pause, and nothing finds it again.
- **Seams.** Every chunk ends a decode, so a phrase cut by a seam can end with a period that is not there, or lose a word across it.

Each item below is measured on Delia's own bench before it ships, and ships only when it passes its gate on both apps' engines.

## Before anything: a pause set for the bench

- [ ] **The pause set.** Clips of phrase A, a gap and phrase B, built from the public speech the bench already uses (LibriSpeech, FLEURS) in English, Spanish and Russian: gaps of 0, 3, 10, 30, 60, 180 and 600 s, each of digital zero, room tone, a quiet background and a noisy one, and 30 clips with no gap as the control. Its licences checked and named in `docs/architecture/dependencies.md` before any clip is built.
- [ ] **What it scores,** per language and per gap: words of B lost, B lost whole, words written inside the gap, the WER of A and of B, and the decode time; fillers removed and accents folded, as the meeting sets are scored. `tools/speech-bench.py` gains it beside the meeting sets.

## Ideas, in order

1. [ ] **Cuts in pauses, and chunks with no speech skipped (speech R2, R3).** Silero VAD, which sherpa-onnx already ships, marks speech once per source. A cut goes into the pause nearest the limit within `searchSeconds`, instead of the quietest window by level, keeping `maxChunkSeconds`; a chunk with no speech in it is not decoded, and the digital-zero rule stays. Then measure whether shortening a pause longer than 10 s to 1 s on each side, with a map back to the timeline, adds anything with chunks this short. The VAD's thresholds go to `speech.json`. **Gate:** on the pause set, fewer words of B lost and none written inside a gap; on the no-gap control and the meeting sets, WER no worse than 0.5 point overall and 1.5 points in any slice, quiet speakers included. It fails open: a VAD that does not load leaves R2 and R3 as they are.
2. [ ] **A second pass over speech that got no words.** After the final pass, each VAD speech segment of 0.5 s or more holding no word, or fewer than 0.6 words a second, is decoded again on its own with 0.2 s on each side; its words go in unless most of them are already within a second of it, and only when one of them is not a filler ([Filler words](../docs/specs/fillers.md)). Two counts for the bench: the speech seconds no word covers, and recordings with speech and no word. **Gate:** words recovered on the meeting sets checked against their references; no new word inside a gap of the pause set. On the Mac it sits beside its blank-decode recovery, which aims at the same failure.
3. [ ] **A guard against a broken decode.** A chunk whose text has 8 words or more and under 30 % of them different, one word more than four times in a row, or fewer than 5 or more than 21 characters a second, is decoded once more, cut at its quietest point, and the text that passes is kept; else the repeated run is dropped. Count how often it happens on every bench set and a few long calls first; ship only if it happens.
4. [ ] **The period at a seam.** At a seam, a single "." is dropped when the next chunk's first word starts in lower case; "?", "!" and "…" stay. Count seams that end in "." followed by lower case, against the same pattern away from seams, on the bench's transcripts first; ship only if seams show it.
5. [ ] **The blank penalty.** sherpa-onnx's `blank_penalty` makes a transducer write a word where it would write nothing. Check that 0 and 1.0 decode differently with Parakeet at all, then sweep 0, 0.5, 1.0 and 2.0 on the meeting sets and the pause set, deletions and insertions counted apart. **Gate:** fewer deletions without more insertions in any slice.
6. [ ] **"mhm".** `fillers.json` has no "mhm"; check what Parakeet writes for a back-channel, and add it only if it writes it.

## Measured only, for later

- **Word confidence:** the lowest token probability of a word as a health count, and as a trigger for idea 2. The sherpa-onnx Rust result has no token probabilities; check its C API's JSON first.
- **The language from the whole call:** the language told from a few VAD-chosen snippets spread over the recording instead of its first `auto.detectSeconds`, measured on calls that open in another language.
- **Speaker names from the invitees:** with the calendar's invitees as the only candidates, a lower match threshold, a print from each person's longest turns, one name once per meeting, and the invitee count as a cap on speakers; measured on `DELIA_REAL_CALLS_DIR` truths, never shown as a verified identity.
- **Echo:** how many microphone words are the computer's sound played aloud, on speaker-played calls, before any echo cancelling is considered.
- **Cohere Transcribe 2 Nano** (450M parameters, Apache 2.0, released 2026-12-07, https://huggingface.co/CohereLabs/cohere-transcribe-2.0-nano): word timings, the spoken language told by itself, and verbatim or clean text, in 14 languages with Spanish and English but not Russian, so it can only ever be an engine for calls in its languages, beside Parakeet, never in its place. sherpa-onnx does not run it; its ONNX and GGUF conversions were a day old, each from one maintainer, on 2026-12-08. Bench it on the Spanish and English sets, WER and decode time on this PC's CPU, once a runtime Delia already ships runs it and it is 14 days old.
