# Hardware tests

Every opt-in test that needs real devices: what it plays and records, its variables and how to run it. Code: `apps/windows/crates/delia-audio/src/track.rs`.

These tests are marked `#[ignore = "hardware: …"]`, so `cargo test --workspace --locked` skips them. Each one fails with a message saying so unless `DELIA_HW_TESTS=1` is set. They run on a Windows PC with a microphone and a playback device, from `apps/windows/`.

| Test | What it plays and records | Variables | Command |
|---|---|---|---|
| `live_dual_capture` in `delia-audio` | Records the default microphone and the computer's sound for about 3 s into a temporary folder, which it deletes, and plays a 440 Hz tone at −54 dBFS for 2 s on the default playback device, without changing the volume. It passes when both sources open, the microphone sends more than 2 s of audio, the loopback hears the tone and the computer's sound is silent on the timeline until the tone starts. It prints each source's devices, peak, warnings and length. | `DELIA_HW_TESTS=1` | `$env:DELIA_HW_TESTS=1; cargo test -p delia-audio --locked -- --ignored --nocapture live_dual_capture` |
