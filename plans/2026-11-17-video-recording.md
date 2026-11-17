# Video and screen recording on Windows

**Goal:** a call can keep what was on the screen as well as what was said, as Bluedot's Pro and Business plans do ("Unlimited meetings with video", screen recording with a camera bubble): the owner's ask of 2026-11-17, Task 16 of `plans/2026-11-17-bluedot-parity.md`. Local only: the video never leaves the computer, as the audio never does.

**Specs:** a new `docs/specs/video.md`, with the recording, the file, the player and the retention rules, landing with Task 1; fixtures in `shared/fixtures/video/`, pending for the Mac (ScreenCaptureKit and AVAssetWriter in a Mac session).

## Decisions

- **Off by default.** Video is a Settings switch, Record video of the screen, off; a recording without it is as today. When on, Record asks once which screen or window (the system picker of `Windows.Graphics.Capture`), and the pill shows that the screen is recorded.
- **Capture:** `Windows.Graphics.Capture` through the `windows` crate (`Win32_Graphics_Direct3D11`, `Graphics_Capture`), frames as Direct3D 11 textures, at most `video.fps` (config, 5 by default: a call's screen changes slowly) and scaled to at most `video.maxHeight` (720).
- **Encoding:** Media Foundation's H.264 encoder (`IMFSinkWriter`, hardware when the GPU offers it), video only, into `notes/<id>/screen.mp4`; the audio stays in `mic.wav` and `system.wav`, so the pipeline, retention and playback stay as they are, and the player plays the video muted beside the mixed audio, kept in step by the audio's time.
- **No camera bubble** in the first version: a call's own app already shows the faces; the bubble can follow once the screen works.
- **Retention:** `screen.mp4` counts in the audio budget of recording R31 and R43 under the same rules, and goes with the audio when it is swept, first.
- **Privacy:** the video holds whatever was on the screen, so the switch says so, the file is never sent anywhere (not to an engine, not to the webhook, not to MCP), and the export leaves it out.

## Tasks

1. **The spec and the file:** `docs/specs/video.md`: the switch, the picker, `screen.mp4`, retention, privacy; `video` in `shared/config/recording.json`.
2. **Capture and encode:** a `delia-video` crate: the capture session, the frame pacing, the sink writer; a hardware test (opt-in) that records two seconds of a test window on the hidden desktop and reads the file back with Media Foundation (duration, frame size).
3. **Recording:** Start opens the picker when the switch is on, Stop finishes the file before the note is saved; Pause stops frames as it stops audio; a capture that fails keeps the audio recording and says so in the note's warnings.
4. **The player:** the note page shows the video above the transcript when `screen.mp4` is kept, served by the playback protocol (`docs/specs/playback.md` R1) with ranges, muted, its time following the audio player.
5. **Retention:** the sweep takes `screen.mp4` with the audio.
6. **Owner checks:** a real call recorded with video, played back, swept.

## Review focus

- **A window closed during the recording:** the capture ends, the audio goes on, the note says the video stopped.
- **A GPU without a hardware encoder:** Media Foundation's software encoder at the same settings, or the switch says video is not available.
- **A very long call:** the file grows by the frame budget only; retention counts it.
- **Two monitors with different scaling:** the picked screen at its own size, scaled to `maxHeight`.
