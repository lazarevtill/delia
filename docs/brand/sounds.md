# Sounds

Read the sound recipes and distinguish the design from shipped audio. Start in `shared/brand/tokens/delia-sounds.json`.

These are synthesis parameters for six events. There are no rendered audio files or playback integration in this scope. Do not infer that setting a tone here changes what the app plays.

Each cue is a few pure sine notes with soft edges and no added harmonics. Discovery is a small upward interval, stopping is a lower landing, and notes being ready is a three-note resolution.

All times are in milliseconds. Frequencies use equal temperament with A4 = 440 Hz. **dBFS is the peak of the complete rendered event,** measured after mixing and normalizing; it is not an LUFS target. Every declared event length, gaps and releases included, is shorter than 600 ms. These are recipe values, not measurements of rendered audio.

## Synthesis

- **Oscillator:** a pure sine, with no noise, distortion, chorus, reverb or delay.
- **Format:** 48,000 Hz, rendered internally as floating point, mono and centred.
- **Notes:** each starts at phase zero. A note lasts attack + decay + release, with no sustain or extra tail.
- **Envelope:** the attack goes from 0 to 1, the decay from 1 to 0.40 and the release from 0.40 to 0. Each segment uses half-cosine interpolation, `v = v0 + (v1 - v0) * (1 - cos(pi * u)) / 2`, where `u` runs from 0 to 1 over the segment.
- **Mixing:** multiply each note by its relative gain (in dB, before normalizing), sum the notes, then normalize the complete event to its peak dBFS.
- **End:** the last sample is zero, and the event length is the exact file length, with no silence or effects after it.

## Events

Each note is written as **onset: note / frequency · attack/decay/release · relative gain**.

| Event | Notes | Length | Peak |
|---|---|---:|---:|
| Meeting detected | `0: G4 / 392.00 Hz · 18/42/100 · -1 dB`; `175: C5 / 523.25 Hz · 18/50/112 · 0 dB` | 355 ms | -24 dBFS |
| Recording started | `0: E4 / 329.63 Hz · 12/38/130 · 0 dB` | 180 ms | -25 dBFS |
| Recording stopped | `0: C4 / 261.63 Hz · 16/44/150 · 0 dB` | 210 ms | -25 dBFS |
| Notes ready | `0: G4 / 392.00 Hz · 10/30/90 · -2 dB`; `140: B4 / 493.88 Hz · 12/38/90 · -3 dB`; `290: C5 / 523.25 Hz · 18/62/170 · 0 dB` | 540 ms | -23 dBFS |
| Error | `0: A2 / 110.00 Hz · 6/34/140 · 0 dB` | 180 ms | -23 dBFS |
| Heads-up before a meeting | `0: D4 / 293.66 Hz · 35/35/80 · -1 dB`; `230: D4 / 293.66 Hz · 35/45/90 · 0 dB` | 400 ms | -29 dBFS |

## Character

- **Meeting detected:** a gentle rise of a perfect fourth, with a 15 ms breath between the notes. Curious, never urgent.
- **Recording started:** one warm, short E4, an unmistakable acknowledgement.
- **Recording stopped:** one lower C4 with a slightly longer release. Start and stop are one family but land on different pitches.
- **Notes ready:** a soft G, B, C chime. The quieter B4 leads into the longer C5, a clear resolution with no bright bell overtone.
- **Error:** a low, rounded bump with a fast but smooth onset and a muted tail; no buzz or alarm pattern.
- **Heads-up:** two quiet D4 taps with an 80 ms gap. The lower level and slower attacks set it apart from meeting detection.

## Source reference

The six sound recipes stored as parameters in `shared/brand/tokens/delia-sounds.json`. There are no rendered sound files, synthesizer or app playback calls.
