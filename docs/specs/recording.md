# Recording and transcription

Windows recording and transcription in `apps/windows/crates/delia-notes`, `apps/windows/crates/delia-audio` and `apps/windows/crates/delia-core`, Mac capture contracts and pure rules in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift`, the Mac pipeline stages and Auto's decision in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Pipeline.swift` and `apps/mac/Packages/DeliaCore/Sources/DeliaCore/AutoLanguage.swift`, the Mac transcript builder and live lines in `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Transcript.swift` with their fixture replay in `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/TranscriptionTests.swift`, Mac HAL devices, capture lifecycle and writer in `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/HALDevice.swift`, `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/CaptureSession.swift` and `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/CaptureWriter.swift`, bounded buffers, conversion and WAV reading/writing in `apps/mac/Packages/DeliaKit/Sources/DeliaAudio`, the C boundary in `apps/mac/Packages/DeliaKit/Sources/DeliaAudioRT` and `apps/mac/Packages/DeliaKit/Sources/DeliaAudioControl`, capture regressions in `apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/CaptureTests.swift` and hardware/scoring checks in `apps/mac/Packages/DeliaKit/Tests/DeliaCaptureHardwareTests/CaptureHardwareTests.swift`, note-store APIs in `apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteStore.swift`, and fixtures in `shared/fixtures/recording/`, `shared/fixtures/mac-capture/` and `shared/fixtures/mac-transcript/`.

The Mac app provides Record/Stop capture through its menu and existing pages, saves notes and per-source WAVs locally, and recovers interrupted notes at launch. It exposes processing ids without starting a decoder. Its capture module supports recovery and Pause/Resume, but the app has no Pause UI, note editor or transcript runner. DeliaCore holds the pipeline's stage machine, Auto's decision and the transcript builder as pure rules; nothing in the app carries out their effects or builds a transcript. The rules below describe Windows, with Mac additions stated separately.

## What the user sees

This section describes Windows, except for explicit Mac additions below.

- Record on Home and Notes.
- While recording: the elapsed time, both sources with their level, and any warning. The recording note, selected in Notes, shows a live transcript: the microphone as Me, the computer's sound as Others (R34).
- After Stop finishes closing devices and joining the recording threads, the list shows "Transcribing", including while the note waits behind another note. The detail shows progress once the runner reports it.
- A failed note shows why. Retry is shown when the note has an error other than `audio-missing`.
- The audio is kept on the computer for re-transcription, under the retention budget (R31), and never leaves it.

## Pipeline order

This section describes Windows, except for explicit Mac additions below.

1. The final transcript: the microphone, then the computer's sound.
2. Speakers and voice prints.
3. The note is saved.
4. The audio is kept or swept by the retention budget (R31).

The pipeline is a state machine: the stage and an event give the next stage and the effects. The Windows notes runner carries out the effects and reports the outcome as the next event. `deleteAudio` invokes the retention sweep; it does not unconditionally delete this note's audio.

Mac: `Pipeline` has the same stages, events and effects (R1 to R12), so its effects come in the same order: `markProcessing` and `prepareAudio`, one `decode` at a time, the microphone's chunks before the computer's sound's, then `diarize` or `saveReady`, and `deleteAudio` only after `saved`. A failure while preparing, transcribing, diarizing or saving emits only `markFailed`, and a failure while deleting audio leaves the note ready, reported only through `sweepFailure` (R8). No Mac runner carries out these effects.

## Rules

- **R1** `stop` on a recording note emits `markProcessing` then `prepareAudio`, and the stage becomes preparing.
- **R2** `audioPrepared` lists each recorded source, the microphone first, then the computer's sound, each as its chunks in time order. Chunks are decoded one at a time in that order. Each `chunkDone` for the chunk in progress emits the `decode` of the next chunk.
- **R3** A chunk of exact digital silence (every sample 0.0) is never decoded. A source whose chunks are all silent, or that has no chunk, emits no `decode`.
- **R4** After the last chunk, `diarize` is emitted when `audioPrepared` said `diarize: true`, otherwise `saveReady`. When no chunk is decoded (R3), `audioPrepared` itself emits that `diarize` or `saveReady`, so a silent recording is diarized too when `diarize` is true. `diarized` emits `saveReady`.
- **R5** Only `saved` emits `deleteAudio`, that is, once the ready note with its final transcript is on disk.
- **R6** `stepFailed` while preparing, transcribing, diarizing or saving emits `markFailed` with the event's code and detail, and the stage becomes failed. Nothing after it runs: no later `decode`, `diarize`, `saveReady` or `deleteAudio`. The audio stays on disk.
- **R7** A failed chunk fails the whole run (R6). A transcript is never saved as complete when one of its chunks failed.
- **R8** `stepFailed` while deleting audio leaves the note ready: the stage becomes done, with no effect.

  Mac: the failure is still reported, without failing the note: `Pipeline.sweepFailure` becomes `delete-failed`, whatever the event's code, so a caller can tell a failed sweep from a successful one, where it stays nil.

- **R9** `retry` on a failed note emits `markProcessing` and `prepareAudio`, and every chunk runs again from the start.
- **R10** `audioPrepared` with no source emits `markFailed` with `audio-missing`.
- **R11** A note's saved status sets the starting stage. Recording and processing start at recording, so `stop` resumes them; ready starts at done; failed starts at failed.
- **R12** An event that is not valid in the current stage changes nothing and emits nothing. This covers any event in done, `stop` outside recording, `retry` outside failed, `audioPrepared` outside preparing, `chunkDone` for a chunk other than the one in progress, and `diarized`, `saved` or `audioDeleted` in any other stage.
- **R13** Each source has its own 16 kHz mono PCM16 WAV (`mic.wav`, `system.wav`). The tracks share a monotonic origin taken after the note is first saved and before devices open. Packets fill gaps with silence and drop overlaps beyond `alignToleranceMs`. Stop first acquires the recorder lock, which device recovery can hold. It then reads the note's wall-clock end and the tracks' shared monotonic cutoff, before closing either device or joining the threads. WAVs are cut back to that cutoff; padding uses the alignment tolerance, so a shortfall of at most `alignToleranceMs` can remain. A failed final write becomes a warning (R17). The cutoff is not taken by the UI click itself.

  Mac: R13 uses mach_continuous_time, which includes sleep. Each packet maps its host time with its own callback-arrival absolute/continuous pair. Invalid, future or over-latency host times use arrival time. Stop reads its tick before asynchronous work and saves stopSamples before teardown; every expected WAV is reconciled to that exact sample in Stop and crash recovery. endMs rounds the duration upward to the next millisecond. Signed packet positions trim the pre-Record prefix, including a packet which straddles Record.

- **R14** A WAV cut short by a crash is read up to the end of its data. Creation flushes a 44-byte header from the writer buffer; `finish` syncs the file. Unsynced data can be lost on a power failure. The reader requires at least 44 bytes and `RIFF`, then interprets the remaining whole byte pairs as PCM16. It ignores the declared length and does not validate the other WAV format fields.
- **R15 (manual)** The microphone is Windows' default communications capture device, else the default capture device. The computer's sound is the loopback of the default communications playback device, else of the default playback device.

  Mac: R15 selects the default input device and default output device. System capture is a private, unmuted process tap bound to the output UID, excluding Delia. The output is the aggregate's main subdevice, tap drift compensation is on and tapautostart is off. A default-output change rebuilds the tap and aggregate.

- **R16** A source whose device failed, disappeared or changed is reopened on the current device, at most once per `reopenAfterMs`, while the other source keeps recording.

  Mac: R16 uses recording-scoped Core Audio property listeners instead of a device polling timer. Each source permits one open in flight and one cancellable retry, scheduled reopenAfterMs after the prior attempt completes. deviceAnswerMs bounds the caller's wait after permissions are resolved, including suspended source enrollment. Enrollment releases the transition gate, and completion revalidates its generation before attachment. A timed-out driver call or enrollment retains the source lease and prevents another open until it returns. Stop rejects late results. A format notification immediately retires the writer's converter generation; queued packets and tentative conversion output with ambiguous format are discarded before rebuilding. Stop, IOProc destruction, aggregate/tap destruction and listener removal are checked. Failed cleanup retains callback storage, registrations and the source lease until a successful retry; source snapshots report operation, object id and OSStatus codes in cleanupFailures.

- **R17** Capture problems become warnings on their source:
  - a WASAPI discontinuity is `interrupted`, unless no packet had come yet, or it is the computer's sound after `loopbackIdleMs` or more with no packet: a loopback delivers nothing while nothing plays, so the discontinuity lost no audio
  - a device error or change is `disconnected`
  - a full writer queue is `overrun`
  - a failed disk write is `write-failed`; the source keeps recording once the disk takes writes again, and the audio lost meanwhile reads as silence on the timeline (R13)

  Each warning is kept once, and at most `maxWarningsPerSource` per source.

  Mac: R17 maps processor overload or a timestamp jump to interrupted, device death/change/abnormal stop to disconnected, a full or oversized ring packet to overrun, and disk failure to write-failed. Unopenable sources are unavailable. Warning kinds are deduplicated and capped by maxWarningsPerSource. Failed partial writes retain a dirty boundary until rollback succeeds; no later append can pass that boundary unrepaired. Successful finalization truncates physical EOF to its exact sample length. CaptureResult.finalization is incomplete with the affected sources if any WAV cannot be padded, truncated or flushed, or its live tail rebuilt; samples remains the requested first-Stop target, not a claim about saved length. Stop releases the writer and activity even on failure, caches only a complete result and retries finalization at the retained target when called again. A failed or short live-tail read preserves the previous tail and keeps finalization incomplete until a full rebuild succeeds. Cleanup failures or outstanding late opens also keep isComplete false; cleanupPendingSources identifies retained source resources. Later timestamps restore the missing interval as silence.

- **R18** Consecutive words of one speaker join a line only when the next word starts less than `pauseSeconds` after the previous one ends and its end keeps the line strictly under `maxLineSeconds`. A word that cannot join starts its own line; a single long word is not split.
- **R19** Microphone words are the user's, Me. A word from the computer's sound goes to the voice whose turn contains its midpoint, else to the nearest turn strictly less than `assignWithinSeconds` away, else to one voice shared by the others.

  Mac: R19 keeps overlapping turns. When several turns hold a word's midpoint, or several are equally near, the word goes to the turn it overlaps longest, then to the one that starts first, then to the lexically first voice id, whatever the order of the turns. A room recording (R33) assigns each microphone word the same way, with no distance limit. A diarizer voice is a person whatever its label: one called `me` or `others` never joins Me, nor the computer's sound that no turn claims, and the computer's sound never gets a diarizer voice's print.

- **R20** A microphone line is echo, and is dropped, when the computer's sound has the same words at the same time:
  - For a line of two words or more: at least `echoShare` of its normalized words appear in system lines overlapping it within `echoMarginSeconds`.
  - For a single word: that normalized word appears in a system line overlapping it within `echoMarginOneWordSeconds`.

  Normalization is the speech test normalization ([Speech](speech.md)). Matching uses membership, not word order or occurrence counts; each repeated microphone word can match the same system word.

  Mac: R20 compares a microphone line with the individual system words near it, never with every word of a system line that overlaps it. A system word is near when it overlaps the line within the margin: `echoMarginOneWordSeconds` for a single word, `echoMarginSeconds` otherwise. A system word that starts exactly the margin after the line ends, or ends exactly the margin before it starts, is not near. So a word said far away in a long overlapping system line does not make a microphone line echo: a system "yes" at 0 s in a 30 s line leaves a microphone "yes" at 25 s.

- **R21** Lines are in time order, with ids `l1`, `l2`, …. Me comes first among the speakers, when Me has lines or there are no system words. The others follow as "Person 2", "Person 3", … in the order they first speak, with colours 0, 1, 2, … (as [the note file](note.md) fixes them: `me` 0, `p2` 1, `p3` 2).
- **R22** At launch, every note saved as recording or processing is run from `stop`, so a call cut short by a crash or a quit still gets its transcript; one saved as recording becomes processing in memory before it waits its turn, and a save is attempted. A failed save is logged; the next launch can still read recording from disk. A missing end time becomes the start plus its longest recording. Audio left in the folder of a ready note is swept by the retention budget (R31). A failed note keeps its audio and waits for Retry.

  Mac: R22 preserves the explicitly enrolled source set. Missing expected audio is audio-missing, never a smaller complete recording. Recovery persists an exact target (the saved stopSamples, or the longest participating physical WAV after a crash before Stop), reconciles every expected WAV to it, and only then persists processing and returns the note id/end in a resume queue. Only WAV length/reconciliation errors become audio-unreadable; save errors propagate unchanged. Checked sample-to-millisecond arithmetic throws EOVERFLOW before changing the boundary or audio if multiplication, rounding or end-time addition overflows. Finding that queue does not itself start a decoder. A processing or failed note's audio is never swept.

- **R23** The warnings recorded during the call stay in the note, after processing and after its audio is swept (R31).
- **R24** A recording in which no word was heard is saved ready, with Me as its only speaker and no lines.
- **R25** Recording starts only when the engine for the note's language is installed and at least one source opens. A source that can't be opened gets the warning `unavailable`, and the other one records alone. When neither opens, Record fails and the new note folder is removed on a best-effort basis. The note is saved as recording before its devices open, so a crash while they open leaves a note R22 resumes. A failed initial save also attempts to remove the folder.

  Mac: R25 depends only on storage and at least one audio source, never on model installation. The note is saved as recording before WAVs or devices open. One unavailable source produces a warning while the other records. If neither opens, close all resources and remove only the newly created, unstarted note. An existing editor note must be preserved when the note editor is introduced. Authorization is separate from health: mayRecord requires .authorized; unknown/not-determined never admits capture, and .unavailable preserves prior authorization. An outstanding probe holds the source lease through late cleanup, preventing all competing opens. Record defers new permission probes synchronously at its click, before retrying incomplete cleanup or evaluating eligibility. Rechecks resume after startup has claimed its sources or failed; a lease released by the cleanup retry cannot be taken by a new permission probe during that interval. Probes already holding a lease remain excluded from eligibility.

- **R26 (manual)** A recording starts only from the user's click on Record. No code path in the app starts one on its own.
- **R27** The English reference, played through the default playback device while Delia records, comes back through capture, the pipeline and the saved note. Its word error rate on the computer's-sound lines is at most 3 points above Parakeet's on the file itself, and the note keeps its audio afterwards (R31).

  Mac: `apps/mac/Packages/DeliaKit/Tests/DeliaCaptureHardwareTests/CaptureHardwareTests.swift` compares the captured `system.wav` with the original reference through one configured Parakeet Ultra instance, warmed once, using reader-based transcription and shared word normalization. The allowed extra WER is 0.03. This proof covers capture versus file decoding only; it does not prove the Windows rule's saved transcript, live lines, note-pipeline completion, diarization or Stop-to-ready latency.

- **R28** The meeting language is a setting, Auto by default, kept in `settings.json`. For an invalid settings file, Delia attempts to rename it to `settings.json.bad`, replacing an earlier one; a failed rename is ignored. A file that another program holds at launch is waited for (storage `heldAttempts`, `heldRetryMs`), and left where it is if it is still held. Either way the defaults apply. A change is saved before it is taken: one that can't be saved is refused with `settings.error.save`, and the setting stays as it was.
- **R29** Auto transcribes with Parakeet first; when at least `auto.cyrillicShare` of the letters of its first `auto.detectSeconds` of microphone speech, counted from the first word it hears, are Cyrillic and GigaAM is installed, the run starts over with GigaAM; when it stays on Parakeet, the chunks the detection read are not decoded again. A quiet start with no words does not count. Russian transcribes with GigaAM. Both sources use the same engine. A note takes the setting when it starts recording. Its language can be changed while it is recording or failed, to a language whose engine is installed (otherwise the change is refused with the words of R30), and the next run uses the new one. The detection span includes pauses after the first word; a shorter recording is judged from the words available. Words starting before the span ends contribute their alphabetic characters; only U+0400–U+04FF counts as Cyrillic. A read or decode failure in detection stops that pass and can still choose GigaAM from the words already collected. A per-note language change updates memory and attempts a save. A save failure is logged but does not reject the change. It does not switch the live decoder already running.

  Mac: Auto never switches engines; the selected Parakeet transcribes every language. `autoLabel` only labels the language: `ru` when `soundsRussian` holds for the chosen source's words, otherwise `und`, never English. The microphone is the chosen source when one of its words starts within the recording's first `auto.detectSeconds`, or when the computer's sound has no words; otherwise the computer's sound is. `heardEnough` and `soundsRussian` keep the rule above: the window starts at the chosen source's first word, so a quiet start never uses it up.
- **R30** Record is available only when the engine for the current meeting language is installed. Otherwise it shows why (`record.needs-model` or `record.needs-gigaam`).

  Mac: R30 depends only on storage and at least one authorized audio source, never on model installation. Denial alone shows a Settings card. The configured URLs are x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone and x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture. Manual paths are System Settings → Privacy & Security → Microphone and → Screen & System Audio Recording. Activation rechecks without a timer or Retry.

- **R31** `audioRetentionBytes` is the target budget for the WAV bytes of ready notes. Recording, processing and failed notes do not count and are not swept. At launch and after each ready save, the oldest ready note with audio is selected while the total exceeds the budget; equal start times use lexicographic id order. Both WAV deletions are attempted independently. A failed deletion leaves that file, may still remove the other, and skips that note for the rest of the sweep. Undeletable files can leave the total above budget. After a save, `notes-changed` is sent for each fully successful deletion; a partial deletion sends no such event. The note stays ready (R8).

  Mac: R31 exposes audioKept only when every recorded source has its WAV, including a source that opened but remained silent. Partial ready-note leftovers still count toward the retention budget. Save the ready note before deleting any audio, and validate each selected note's complete body before deleting its WAVs. An invalid or unreadable note keeps its audio and is reported. RetentionResult.changed reports each id with audio removed, including partial deletion; failures reports every failed deletion with its note id, source and delete-failed code, and note validation/read failures with their ids and codes. The sweep continues through other notes after failures; protected leftovers can keep it above budget. The order is `retentionOrder` in DeliaCore: ready notes only, oldest first with ties by id, skipping a stuck note while later notes are still tried.

- **R32** A ready note can be queued for re-transcription when either WAV path exists. The selected language's model must be installed at the command check. At execution, a note that is no longer ready or has neither WAV stays unchanged. Otherwise the note takes the language and the runner processes the WAVs that remain, skipping a missing source. A successful save replaces lines and speakers and keeps warnings. One surviving WAV can therefore replace a transcript made from two sources. The check does not establish that all original audio is present. Auto follows R29.
- **R33** After the last chunk, speakers come from the computer's sound when it holds at least `callWords` words: its voices are told apart and merged ([Voice prints](voice-prints.md) R2), and the microphone stays Me. Otherwise, when the microphone holds at least `roomWords` words and more than one voice, everyone is on the microphone, as Person 1, Person 2, …: each microphone word goes to the voice whose turn contains its midpoint, else to the nearest turn however far, and the computer's words, if any, are one more person shared by the others, with microphone lines that echo them dropped (R20). Below both word thresholds the diarizer is not called. A microphone with enough words is diarized to count its voices; if only one is found, the transcript uses Me. Diarization runs only when the diarizer model is installed, so `audioPrepared` says `diarize: true` only then (R4); each person whose voice has a centroid keeps it as a voice print, in a room recording the user included ([Voice prints](voice-prints.md) R4). The runner releases its decoder reference before the diarizer loads; a concurrent live transcript can still hold the shared decoder. The diarizer reads that source one part of at most `diarizer.partSeconds` at a time, because its clustering compares every pair of the voice samples it takes from a part, so its memory grows with the square of the part's length: a source that fits one part is diarized whole; a longer one is cut where a chunk is cut ([Speech to text](speech.md) R2), in the middle of the quietest window of each part's last seconds, and its parts' voices are joined into persons by voice print ([Voice prints](voice-prints.md) R6). The note shows "Telling voices apart" (`notes.stage.speakers`) meanwhile. Progress events carry each part's start offset, but the page does not display numeric progress for this stage.
- **R34** While recording, each source's newest stretch is transcribed once it is at least `live.minSeconds` long and ends on a pause (its last `live.quietTailSeconds` stay under `live.quietPeak`) or reaches `live.maxSeconds`; a stretch at the limit is cut in the middle of its quietest `live.cutWindowSeconds` in its last `live.cutSearchSeconds`, as speech R2 cuts a chunk, because a stretch cut inside a word can decode to no words at all. Its lines appear at once, in the order of their start whichever source is decoded first: the microphone as Me, the computer's sound as Others (`notes.speaker.others`), with the ids `live-1`, `live-2`, …. A stretch that stays under `live.quietPeak` throughout is skipped. The live buffer holds at most `live.keepSeconds`, and the WAV keeps everything. The note's engine loads on a background thread after devices open, so Record does not wait for model loading; one decoder per engine serves both the live transcript and the runner. Auto uses Parakeet throughout the live transcript. Live load/decode failures leave capture running; old buffered audio can be dropped before decoding, and the final run reads the WAVs.

  Mac: R34's capture side exposes LiveSlice(start: samples:) on the WAV timeline, retaining no more than live.keepSeconds. It does not cut speech chunks or run a decoder. Confirmed disconnected/paused intervals advance the live tail on demand, without a pause timer. Finalization advances or trims it to Stop, preserving the absolute offset and capacity bound so a final utterance can observe trailing silence.

- **R35** The final transcript replaces the live lines when the note is saved ready. A failed run keeps them.

- **R36** On the Mac, Pause closes both devices completely, removes their property listeners, cancels retries and parks the writer. The same note and continuous-time origin survive. Resume installs listeners and reopens the current devices before clearing the explicit pause; it throws installation errors and returns false if no permitted source reopens, so a later Resume can retry. A partial listener installation is cleaned up on failure. Reopening is tracked separately from explicit pause: a later Pause invalidates the pending Resume, disables prepared producers and discards late opens without capturing audio. The pause is digital silence. Failed HAL cleanup remains owned and is reported rather than releasing callback storage. Stop during a pause ends at its own click. Wake never resumes an explicitly paused recording. The UI and detection integration are separate; Windows does not implement this rule yet.

## Settings and defaults

`shared/config/recording.json`:

| Key | Default | Meaning |
|---|---|---|
| `monitorIntervalMs` | 1000 | Windows: how often a recording checks its sources' devices (R16) and reports their levels. Mac: status and levels only; Core Audio listeners signal device changes. A level with no audio for this long shows as 0. |
| `reopenAfterMs` | 2000 | Windows: the shortest time between two reopen attempts (R16). Mac: the retry delay begins when the prior attempt completes; a timed-out call keeps its open slot until cleanup finishes. |
| `deviceAnswerMs` | 5000 | How long opening a device may take before it counts as failed. On Mac it bounds the caller's wait after permission resolution, including device start; it cannot cancel a blocked OS call. |
| `writerQueue` | 256 | How many packets of audio wait for the WAV writer; one more is dropped as `overrun` (R17). |
| `alignToleranceMs` | 20 | How far a packet may land from the end of what is written before a gap is filled with silence or early audio is dropped (R13). |
| `maxCaptureLatencyMs` | 1000 | The longest a device may report between capturing a packet and handing it over; a longer one is a bad timestamp, and the packet lands when it arrives (R13). |
| `loopbackIdleMs` | 100 | Windows: how long the computer's sound may deliver no packet before a discontinuity counts as idle rather than `interrupted` (R17). The Mac capture module does not consume this key. |
| `maxWarningsPerSource` | 16 | The most warnings a source keeps (R17). |
| `probeSeconds` | 2 | How long setup's device tests listen ([Guided setup](setup.md) R16). |
| `audioRetentionBytes` | 2147483648 | Target WAV budget for ready notes (R31); above it the oldest deletable audio is swept. |
| `live.intervalMs` | 1000 | How often the live transcript takes each source's newest stretch (R34). |
| `live.minSeconds` | 1.5 | The shortest stretch the live transcript decodes (R34). |
| `live.quietTailSeconds`, `live.quietPeak` | 0.5, 0.01 | A stretch ends on a pause when its last 0.5 s stay under this peak; a stretch under it throughout is skipped (R34). |
| `live.maxSeconds` | 12 | The longest live stretch (R34). |
| `live.cutWindowSeconds`, `live.cutSearchSeconds` | 0.1, 8 | Where a stretch at the limit is cut: the middle of its quietest window this long, in its last 8 s (R34). |
| `live.keepSeconds` | 30 | The most audio of a source the live buffer holds (R34). |

**Mac configuration contracts**

These keys in `shared/config/recording.json` are decoded by `CaptureConfig` from supplied bytes and validated by `CaptureSession`. `HALDevice` consumes `writerQueue` (256), `mac.ringFrames` (4096) and `mac.ringChannels` (8) for each generation's ring. `CaptureWriter` uses `mac.writerPollMs` (10 ms), `maxCaptureLatencyMs`, `alignToleranceMs` (20 ms), `maxWarningsPerSource` and `live.keepSeconds` (30 s) for draining, alignment, warnings and bounded live audio. Each source drain handles at most its ring capacity before serving the other source and the control mailbox, so a continuously replenished source cannot starve status snapshots or Stop. `CaptureSession` uses `deviceAnswerMs`, `reopenAfterMs`, `monitorIntervalMs` and `mac.activityReason` for open waits, recovery, status and recording activity. Device changes are event-driven; `monitorIntervalMs` consumes listener flags and reports status only while recording, without querying devices. Pause parks the writer and cancels status/retry tasks. Mac capture does not consume `loopbackIdleMs` or the live decoding keys (`live.intervalMs`, `live.minSeconds`, `live.quietTailSeconds`, `live.quietPeak`, `live.maxSeconds`, `live.cutWindowSeconds`, `live.cutSearchSeconds`). The app passes the bundled configuration into PermissionController and CaptureSession. PermissionProbe uses probeSeconds, deviceAnswerMs and mac.writerPollMs; PermissionController opens the configured Settings URLs.

| Key | Default | Contract |
|---|---|---|
| `mac.ringFrames` | 4096 | Frame capacity of a capture packet. |
| `mac.ringChannels` | 8 | Channel capacity of a capture packet. |
| `mac.writerPollMs` | 10 | Writer polling interval in milliseconds. |
| `mac.headerLimitBytes` | 262144 | Note header size limit in bytes. |
| `mac.instanceWaitMs` | 10000 | Instance wait limit in milliseconds. |
| `mac.instanceRetryMs` | 100 | Instance retry interval in milliseconds. |
| `mac.microphoneSettings` | `x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone` | Microphone privacy Settings URL string. |
| `mac.systemAudioSettings` | `x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture` | System-audio privacy Settings URL string. |
| `mac.activityReason` | `recording` | Activity reason string. |

`CaptureConfig.validate()` requires `writerQueue > 1`; positive ring capacities, writer polling, header limit, instance wait/retry, reopen delay, device answer time, capture latency, warning limit, monitor interval, probe duration and `live.keepSeconds`; and nonnegative `alignToleranceMs` and `audioRetentionBytes`. The Settings URLs and activity reason are decoded strings, not URL-validated. Decoding alone does not call `validate()`.

The speech settings, from the chunk length to the threads and the transcript build, are in `shared/config/speech.json`: [Speech to text](speech.md).

## Failure and privacy

This section describes Windows, except for explicit Mac additions below.

- A failed step keeps the audio for Retry. Final ready saves commit to disk before updating memory. Other note updates, including Stop, warnings, live lines, language and failure status, keep their memory changes and emit `notes-changed` even if saving fails. Those changes can be lost at restart.
- Audio never leaves the computer.
- A source that loses its device keeps its place on the timeline: the gap until it is reopened is silence (R13, R16), and the other source records on.

## Fixtures

The Windows and Mac tests replay every file in `shared/fixtures/recording/`. The Mac replay requires exactly the files listed below and rejects an unknown or missing key, an unknown event, effect, stage or status, a wrong type, an empty case list or trace and a rule outside R1 to R36. Inline Mac cases also pin the pipeline and Auto rules (R1 to R3, R5, R8, R12, R29), the word-local echo (R20) and the live line ids (R34). The separate `shared/fixtures/mac-capture/` family contains `timeline.json`, replayed by Mac for pure timeline alignment and pause gaps (R13, R36), and `shared/fixtures/mac-transcript/` pins the Mac transcript builder (below); both list Windows as pending, since their rules differ there. This does not claim a shared storage format. A pipeline fixture looks like this:

```json
{
  "rules": ["R1", "R2"],
  "status": "recording",
  "start": {"type": "recording"},
  "trace": [
    {"event": {"type": "stop"},
     "effects": [{"type": "markProcessing"}, {"type": "prepareAudio"}],
     "stage": {"type": "preparing"}}
  ]
}
```

- `rules` names the rules the fixture pins. `status` is the note's saved status, and `start` the stage the pipeline starts at (R11).
- Each trace entry is one event, the effects it emits, compared in order, and `stage`: the stage after the event. A trace has at least one entry.
- Events:
  - `{"type": "stop"}`, `{"type": "retry"}`
  - `{"type": "audioPrepared", "silent": [[false, true], [false]], "diarize": false}`: one list per source, one flag per chunk, true for exact digital silence
  - `{"type": "chunkDone", "source": 0, "chunk": 1}`
  - `{"type": "diarized"}`, `{"type": "saved"}`, `{"type": "audioDeleted"}`
  - `{"type": "stepFailed", "code": "decode-failed", "detail": "…"}`
- Effects:
  - `markProcessing`, `prepareAudio`, `diarize`, `saveReady`, `deleteAudio`
  - `{"type": "decode", "source": 0, "chunk": 0}`
  - `{"type": "markFailed", "code": "…", "detail": "…"}`
- Stages: `recording`, `preparing`, `{"type": "transcribing", "source": 0, "chunk": 0}`, `diarizing`, `saving`, `deletingAudio`, `done`, `failed`.
- Error codes: `audio-missing`, `audio-unreadable`, `model-missing`, `decode-failed`, `diarize-failed`, `save-failed`, `delete-failed`.

`start-stages.json` holds the starting stages of R11 instead: `{"rules": ["R11"], "cases": [{"status": "processing", "stage": {"type": "recording"}}]}`.

Two files pin pure rules outside the state machine. These two and `start-stages.json` must exist, each with at least one case; a replay that misses one fails:

- `retention.json` (R31): `{"rules": ["R31"], "cases": [{"name": "…", "budget": 50, "notes": [{"id": "a", "startMs": 1, "status": "ready", "bytes": 40, "stuck": false}], "swept": ["a"]}]}`. The sweep is replayed with every delete succeeding: while the ready notes' bytes are over `budget`, the oldest ready note that still has audio and is not `stuck` (its delete failed) goes, ties in id order; `swept` lists them in order.
- `auto-language.json` (R29): `{"rules": ["R29"], "detectSeconds": 20, "cyrillicShare": 0.6, "cases": [{"name": "…", "words": [{"text": "…", "start": 0, "end": 0.5}], "enough": false, "russian": true}]}`. `enough`: the words span `detectSeconds`, from the first word's start to the last word's end. `russian`: at least `cyrillicShare` of the letters of the words starting within `detectSeconds` of the first word are Cyrillic (U+0400 to U+04FF); no letters is not Russian.

`shared/fixtures/mac-transcript/build.json` (Mac R18 to R21, R24) is `{"rules", "params": {"pauseSeconds", "maxLineSeconds", "assignWithinSeconds", "echoMarginSeconds", "echoMarginOneWordSeconds", "echoShare"}, "fingerprint", "cases": [{"name", "room", "microphone": [words], "system": [words], "turns": [{"speaker", "start", "end", "print": [..] | null}], "speakers": [{"id", "name", "color", "isMe", "voicePrint": {"model", "q15"} | null}], "lines": [{"id", "speaker", "startMs", "endMs", "text"}]}]}`, words as in `auto-language.json`. Every key is required, the nullable ones too. The builder runs with the names "Me" and "Person <n>" and `fingerprint` as the embedding model's. Its cases:

- echo of one word and of a longer line, near the line, is dropped
- a matching system word 25 s away, in a 30 s system line that overlaps the microphone "yes", is not echo
- system words exactly at the margin, before and after a single word and after a repeated word ("no no"), are not near
- exactly `echoShare` of a line's words near drops it; fewer keeps it
- a word goes to a turn less than `assignWithinSeconds` away, and to the others at exactly that distance or farther
- overlapping turns: the longest overlap wins, then the earliest turn, then the voice id, whatever the turn order
- a person keeps their centroid as a voice print with the fingerprint
- a room recording: Person 1 and Person 2 from the microphone, the nearest turn however far, the computer's sound as one more person, and no Me
- a pause of exactly `pauseSeconds` and a line of exactly `maxLineSeconds` start a new line
- both sources in one time order, the microphone line first at an equal start
- no word heard, in a call and in a room recording: Me alone and no lines
- diarizer voices named `me` and `others`, with and without microphone speech and in a room recording, stay persons apart from Me and from the computer's sound

| File | Rules | What it pins |
|---|---|---|
| `happy-path.json` | R1 R2 R4 R5 | recording; `stop`; `audioPrepared` `[[false, false], [false]]`, no diarize; decodes 0/0, 0/1, 1/0; `saveReady`; `saved` → `deleteAudio`; `audioDeleted` → done |
| `silence.json` | R3 | `[[false, true, false], [true, true], []]`: decodes 0/0 then 0/2, then `saveReady` |
| `muted-start.json` | R2 R3 | `[[true, false], [false]]` (the microphone starts muted): `audioPrepared` emits decode 0/1, then decode 1/0, then `saveReady` |
| `all-silent.json` | R3 R4 | `[[true], [true]]`: `audioPrepared` emits `saveReady` at once |
| `all-silent-diarize.json` | R3 R4 | `[[true], [true]]` with `diarize: true`: `audioPrepared` emits `diarize` at once, `diarized` emits `saveReady` |
| `one-source.json` | R2 | `[[false]]` (one WAV missing): decode 0/0, then `saveReady` |
| `diarize.json` | R4 | `diarize: true`: the last `chunkDone` emits `diarize`, `diarized` emits `saveReady` |
| `failed-chunk.json` | R6 R7 | `stepFailed decode-failed` on 0/1 → `markFailed`; then `chunkDone 0/2`, `saved`, `audioDeleted` emit nothing |
| `failed-diarize.json` | R6 | `diarize-failed` while diarizing → `markFailed` |
| `failed-save.json` | R5 R6 | `save-failed` while saving → `markFailed`; a later `saved` emits nothing |
| `failed-prepare.json` | R6 | `model-missing` while preparing → `markFailed` |
| `delete-fails.json` | R8 | `stepFailed delete-failed` while deleting audio → done, no effect |
| `retry.json` | R9 R11 | status failed starts at failed; `retry` → `markProcessing`, `prepareAudio`; a full run to done |
| `no-audio.json` | R10 | `audioPrepared` `[]` → `markFailed audio-missing`, with an empty `detail` |
| `start-stages.json` | R11 | recording → recording, processing → recording, ready → done, failed → failed |
| `stray-events.json` | R12 | while transcribing 0/1: `stop`, `retry`, `audioPrepared`, `chunkDone 0/0`, `chunkDone 1/0`, `saved`, `diarized`, `audioDeleted`; then in done, `stop` and `retry`. Each emits nothing and leaves the stage as it was |

## Code

- Mac: `apps/mac/App/RecordingController.swift` saves a recording before opening devices, captures Stop synchronously, persists exact stopSamples and rounded endMs before teardown, and closes devices even if that save fails. It checks CaptureResult.isComplete as well as every enrolled WAV length before saving processing; incomplete finalization or cleanup saves failed. The controller retains incomplete sessions, retries their Stop off the main thread before opening the next recording, and releases that owner only after success. Retries preserve the original Stop sample boundary; failed notes remain failed until explicit recovery. `apps/mac/AppTests/RecordingControllerTests.swift` covers stale snapshots/store replies across recordings, a failed tap destruction followed by Record on the same source lease (including a failed cleanup retry), combined recording/permission controllers that defer a release recheck until the next Record opens its sole authorized source or fails, occupied permission sources rechecked after recording and after a late source-lease release, and retention failure codes with continued recovery. `apps/mac/scripts/check-capture-controller.py` compiles the actual controllers in an isolated test package.
- Mac: `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/PermissionProbe.swift` and `apps/mac/App/PermissionController.swift` separate authorization from health and retain timed-out source leases through cleanup. `apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/PermissionProbeTests.swift` tests unavailable, unknown and outstanding-probe policies. `apps/mac/App/CaptureControls.swift` shares the menu/page actions. `apps/mac/App/CaptureRunCheck.swift` checks actual saved note/WAV results and closes/reopens the app's window without desktop input. Each check writes its own UUID result directory, never reuses an earlier PASS, and exits 1 if checking or report writing fails; `apps/mac/AppTests/CaptureRunCheckTests.swift` verifies fresh results and write failures without launching AppKit.

- Mac: `apps/mac/Packages/DeliaKit/Sources/DeliaStore/NoteStore.swift` provides save-before-sweep (R5), explicit-participation recovery (R22), persisted recording creation and unstarted-note removal (R25), and complete-source audio availability plus ready-note retention (R31). `apps/mac/Packages/DeliaKit/Tests/DeliaStoreTests/NoteTests.swift` tests these storage boundaries; it does not exercise app capture or a decoder.

- Mac: `apps/mac/Packages/DeliaCore/Sources/DeliaCore/CaptureTypes.swift`: capture/source/warning and note data contracts, supplied-byte configuration with explicit validation, timeline alignment (R13) and retention ordering (R31). `StoredVoicePrint`, `NoteSpeaker` and `NoteLine` have public memberwise initializers; a speaker's voice print defaults to nil. `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/CaptureRuleTests.swift` replays the timeline family and the retention subset, and verifies note payload construction through plain `import DeliaCore`. These contracts do not implement runtime capture or note storage.
- Mac: `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Pipeline.swift`: the stage machine (R1 to R12), with the Windows stages, events and effects. `apps/mac/Packages/DeliaCore/Sources/DeliaCore/AutoLanguage.swift`: `heardEnough`, `soundsRussian` and the Mac `autoLabel` (R29). `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/PipelineInitialTests.swift` pins source order, silent-chunk skipping, save before delete, a delete failure leaving the note done with `sweepFailure` `delete-failed` while a successful sweep reports none, and stray events, plus Auto's first-word window and source choice, with inline cases.
- Mac: `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Transcript.swift`: `buildTranscript` (R18 to R21, R24, and R33's room recording when the caller asks for one), which takes the names and the embedding model's fingerprint as arguments, and `liveLines` and `liveSpeakers` (R34), whose ids continue from the caller's counter. `apps/mac/Packages/DeliaCore/Tests/DeliaCoreTests/TranscriptionTests.swift` replays the recording, voice-print and Mac transcript families, and replays altered copies of them to check that the reader rejects each malformed shape; a copy it cannot remove afterwards is a test issue.
- Mac: `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/Wav.swift` reads whole PCM16 samples to physical EOF (R14), regardless of header length, and rejects negative ranges before arithmetic. It checks the minimum 44-byte size and RIFF marker, not the full WAV format. `apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/WavTests.swift` retains the reader regressions.
- Mac: `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/CaptureBuffers.swift` wraps the fixed-capacity C ring with throwing initialization on C storage failure, validates source buffer mappings and maps each packet's host/continuous arrival pair onto the Record timeline; `LiveTail` retains only the newest configured samples (R13, R15, R17, R34). `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/SourceConverter.swift` averages channels before persistent per-generation conversion, anchors output to the first input and caps drain output to accepted duration (R13, R16).
- Mac: `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/WavWriter.swift` creates an exclusive, nonsymlink PCM16 file with a flushed header, rolls failed writes back to the previous whole-sample boundary and blocks appends until rollback succeeds (R14, R17). `TimelineFile.append`, `advanceSilence` and `end` fill gaps, drop overlap and, on successful finalization, produce the exact requested length while keeping a bounded live tail (R13, R34). `recordedSampleCount` validates the writer's exact mono 16 kHz PCM16 format and counts physical whole samples; `reconcileRecordedWav` trims or pads recovery audio and flushes its header (R22). Writing and recovery share the full-flush policy: plain fsync is used only for `ENOTSUP`, `EINVAL` or `ENOTTY` from `F_FULLFSYNC`; other full-flush errors and fallback failures propagate to callers. CaptureControls presents warnings and RecordingController persists source snapshots.
- Mac: `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/HALDevice.swift` selects the default input and output-bound private tap, registers C callbacks, revalidates bindings and closes resources (R15, R16, R17). `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/CaptureWriter.swift` owns conversion, aligned WAVs, Accelerate levels and live tails on one thread (R13, R14, R17, R34). `apps/mac/Packages/DeliaKit/Sources/DeliaAudio/CaptureSession.swift` serializes lifecycle transitions, bounds open waits, rejects late generations, independently recovers sources and exposes Pause/Resume, sleep/wake and click-boundary Stop (R16, R25, R36). Status envelopes carry recording id, recording generation, monotonic sequence and source generations. RecordingController connects these envelopes to note persistence, rejecting stale ids, generations and sequences before and after suspension.
- Mac: `apps/mac/Packages/DeliaKit/Sources/DeliaAudioRT` owns the plain C IOProc and atomic property callbacks, with allocation in the separate `apps/mac/Packages/DeliaKit/Sources/DeliaAudioControl` target. `apps/mac/scripts/check-audio-rt.py` checks every real-time object before linking in Debug and Release. `apps/mac/Packages/DeliaKit/Tests/DeliaAudioTests/CaptureTests.swift` covers timeline gaps/overlap, packet arrival mapping, bounded live tails, ring overflow and allocation failure during source recovery, conversion duration, partial writes, rollback failure, physical WAV recovery and selective flush fallback, blocked opens/closes, Pause/Resume/Stop interleavings, stale detach, default changes during opening unaffected-source continuity after a default-output change, sample-rate and same-width PCM invalidation, injected HAL cleanup failures and retained callback lifetimes, continuously refilled rings with bounded snapshot/Stop completion and other-source service, failed Resume installation/reopening followed by retry, suspended enrollment deadlines with bounded waits for completion events, Pause during blocked Resume opens, and incomplete finalization with failed or short tail reads and recovery at the original Stop target. Capture cases run serially to isolate file-flush contention from short deadline assertions; concurrency inside lifecycle regressions is preserved. Lifecycle tests use synthetic handles and do not open hardware or exercise app capture.
- Windows: `apps/windows/crates/delia-core`: the pipeline (R1 to R12) in `apps/windows/crates/delia-core/src/pipeline.rs`, the note statuses and error codes in their fixture spellings in `apps/windows/crates/delia-core/src/note.rs`, the transcript builder (R18 to R21) in `apps/windows/crates/delia-core/src/transcript.rs`, Auto's decision (R29) in `apps/windows/crates/delia-core/src/language.rs`, the retention sweep's order (R31) in `apps/windows/crates/delia-core/src/retention.rs`, the fixture test in `apps/windows/crates/delia-core/tests/pipeline_fixtures.rs`.
- Windows: `apps/windows/crates/delia-notes`: the recorder (R22, R25, R26) in `apps/windows/crates/delia-notes/src/recorder.rs` and `src/lib.rs`, the runner (R2 to R9, R22 to R24, R33, R35) in `src/runner.rs`, the engines behind a trait in `src/engines.rs`, and the runner tests in `apps/windows/crates/delia-notes/tests/runner.rs`.
- Windows: the commands and the events of `apps/windows/shell/src/notes.rs` (R22 to R25), and the Record control, the Notes list and detail of `apps/windows/ui/src/components/RecordControl.svelte` and `apps/windows/ui/src/pages/Notes.svelte` with their helpers in `apps/windows/ui/src/lib/notes.ts` (R26: the only start is the Record click), and the end-to-end loopback proof (R27) in `apps/windows/crates/delia-notes/tests/hw_loopback.rs`.
- Windows: the live buffer (R34) in `apps/windows/crates/delia-audio/src/live.rs`, the live transcript thread and the shared decoders in `apps/windows/crates/delia-notes/src/lib.rs`, the cut (R34, speech R2) in `apps/windows/crates/delia-core/src/cut.rs`.
- Windows: `apps/windows/crates/delia-audio`: the WAV timeline (R13), device recovery (R16) and the queue and write warnings (R17) in `apps/windows/crates/delia-audio/src/track.rs`, the WAV files (R14) in `apps/windows/crates/delia-audio/src/wav.rs`, the default devices (R15) in `apps/windows/crates/delia-audio/src/device.rs`, the stream and its warnings (R17) in `apps/windows/crates/delia-audio/src/capture.rs`, and the 16 kHz resampler in `apps/windows/crates/delia-audio/src/resample.rs`.
