# Troubleshooting

Find the first failing stage in setup, recording, transcription, note storage, or integrations in `apps/windows/` and `apps/mac/`.

Start with the step where the behavior first differs from what you expected. Keep the exact app version, host OS, and error. Use a short synthetic note or recording when reproducing; do not attach personal calls, secrets or note files to a PR.

| Symptom | What to check first | Details |
| --- | --- | --- |
| Setup does not finish | Open the setup steps or Settings. Identify the specific OS, permission, download or readiness step that failed. Retry that step when available. | [Setup](../specs/setup.md), [Model downloads](../specs/models.md) |
| Delia misses a meeting | Check whether detection is on and whether the supported meeting app is using the microphone. Browser and native-app behavior can differ. Try manual Record to separate detection from capture. | [Meeting detection](../specs/detection.md) |
| It records, but audio is missing | Separate microphone audio from computer audio. Check the relevant OS permission and device path, then whether audio was retained. If transcription is present but playback is absent, retention may explain it. | [Windows audio devices](../platforms/windows.md#audio-devices), [Mac capture acceptance](../platforms/mac.md#capture-acceptance), [Playback](../specs/playback.md) |
| A note is waiting or fails after Stop | Read the note's status, then the speech model's setup state. Distinguish waiting for an engine from an actual decode or transcription failure. | [Recording](../specs/recording.md), [Speech](../specs/speech.md) |
| A note or edit appears lost | Clear search filters, reopen the expected note and check for unsaved errors. Distinguish the active app data folder from an exported copy. Use the storage guide before copying or moving data. | [Search](../specs/search.md), [Note file](../specs/note.md), [Storage](../architecture/storage.md) |
| Summary or Ask does not work | Check engine selection and use the engine check. Check which calls and host the feature names. A successful connectivity check does not verify a real answer or a saved summary. | [Summary](../specs/summary.md), [Ask](../specs/ask.md), [Privacy](../architecture/privacy.md) |
| Calendar is empty | Windows: check Google consent and the account, or for a private link the failure Settings › Calendar shows and that the link is still the current secret or published address. Mac: check macOS Calendar permission and whether the account's events appear there. Then check the event time and the view's inclusion rules. | [Google Calendar access](google-calendar-access.md), [Calendar](../specs/calendar.md) |
| A workflow fails with no visible steps | Check the exact PR head, the job annotation and whether a log exists. Report the workflow status without claiming a failed test or a cause if no steps are available. | [CI](ci.md#reading-a-run) |

When escalating, include the symptom, the smallest reproduction, the expected and actual result, and which source or input was affected. State whether it was observed in an installed build, an app run check, or a mock.
