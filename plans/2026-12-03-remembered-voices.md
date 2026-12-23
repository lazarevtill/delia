# Remembered voices: guess who spoke, and find everything one person said

The Mac's design for remembered voices, recognition as a guess and a person's words across calls, for both apps: `apps/mac/Packages/DeliaCore/Sources/DeliaCore/Voice.swift`, `shared/config/voices.json`, `shared/fixtures/voices/`; open.

Design, 2026-12-03. Mac first; Windows builds its half from the same shared rules (hand-off at the end).

The owner: "try to guess and when user confirm or choose who was who in meeting - remember and for future meeting
select right person who is talking, to add ability to search across whole history of words of one person."

## 0. Rulings in one place

1. **A guess is never a name.** It lives in the note as `speakers[].guess`, the id of a remembered voice. The speaker's
   `name` keeps the name Delia gave it ("Person 2") until the user says Yes. On screen a guess shows as "Anna Petrova?",
   in a lighter style, and VoiceOver says "Maybe Anna Petrova". Nothing Delia writes or sends (export, copy, summary,
   Ask, brief, webhook, MCP) ever carries a guess.
2. **Every name the user gives teaches the library, and nothing else does.** A rename, a suggestion clicked or a guess
   confirmed moves that call's voice print to the voice with that name. Saving the speaker under Delia's own name again
   takes the print back. Me, a speaker with no print and a speaker who talked too little are never stored. Speakers named
   before this version are not taken in, because those renames were made under note R19's promise that the name goes
   into no voice print.
3. **Matching is cheap and runs once per transcript, after the call.** It runs in the final run's save, beside the
   vocabulary step: never live, never on a timer, never when the library changes. Each speaker gets at most one voice
   and each voice at most one speaker. A guess needs a cosine of at least `similarity` and a lead of `margin` over every
   other voice. An invitee gets `inviteeBonus`. The values ship strict (0.70 / 0.10 / 0.10) until the bench sets them.
4. **A person's words need no new index.** Setting the person filter also matches calls where that person is a speaker,
   by a given name or a guess on screen. In those calls the words are looked for only in that person's lines, and the
   lines show under the call with their time. A click opens the Transcript at the line. It reuses search R2's scan and
   the text it already keeps.
5. **The user stays in control.** Settings has Voices: Remember voices (on), each voice with Forget, and Forget all.
   Forgetting a voice removes every guess of it at once, because guesses hold only the id. Voices never leave the
   computer. They are kept after the calls they came from are deleted, until the user forgets them.

## 1. Remembered voices (the library)

**Where.** `voices.json` in the data folder: `~/Library/Application Support/cloud.lazarev.delia/` on the Mac and
`%LOCALAPPDATA%\cloud.lazarev.delia\` on Windows. Each app keeps its own, because prints are not comparable across
platforms (voice-prints R4).

```json
{
  "version": 1,
  "voices": [
    {
      "id": "6f1c…uuid",
      "name": "Anna Petrova",
      "prints": [
        { "note": "1764770400000", "speaker": "p2", "startMs": 1764770400000, "model": "<fingerprint>", "q15": [ … ] }
      ]
    }
  ]
}
```

- **One voice per name.** Names are compared the way people R1 compares them, after trimming and ignoring case. A name
  is at most `people.maxNameChars` long. The "calls" count shown is the number of prints, and "last heard" is the
  newest `startMs`. No other fields.
- **How prints add up.** A voice has at most one print per call, so a second print from the same note replaces the
  first. All prints count the same. Each one is already that call's centroid weighted by turn length (R3), so a
  two-hour call does not drown out short ones. The voice's centroid is the mean of its prints from the app's current
  model, read as `q15/32767` and scaled to unit length.
- **Cap and drift.** A voice keeps its newest `maxPrints` (8) prints by call start, so a new microphone or a cold fades
  out after a few calls. The library keeps at most `maxVoices` (300). Past that, the voice whose newest print is oldest
  is forgotten. Worst case is about 300 × 8 × 1.2 KB ≈ 3 MB.
- **Undo.** Naming the same speaker of the same note again first removes that (note, speaker) print from every voice,
  then stores it under the new name. A voice left with no print is forgotten. Saving the field empty gives the speaker
  Delia's own name back and removes the print. Settings' Forget and Forget all remove voices outright.
- **Model change.** Prints of another model are never compared. A voice drops them the next time it is written. See the
  risk in §6: a sherpa-onnx upgrade changes the Mac fingerprint.
- **Me is never stored.** Me has no print (R4). In a room recording the user is a Person and can be named. That is
  intended.
- **File handling.** It is written whole, through a temp file, as the meeting file is. An unreadable file is set aside
  as `voices.json.bad`. A file a newer version wrote is left alone and read as no voices.

## 2. Recognition

**When.** On the Mac this is in `NoteRunner.save()`, after `buildTranscript` and the vocabulary step and before
`store.finishRun`, so the guesses are saved with the transcript in one write. On Windows it is the matching place in
`delia-notes/src/runner.rs`. Transcribe Again and imported audio run the same step. It reads `voices.json` once, and
the call's people through `readMeeting`. The math is at most 300 voices × about 10 speakers cosines of 192 values,
under a millisecond. It runs only after the call: recording R33's final pass already starts after Stop.

**Who.** A speaker can get a guess when it is not Me, it has a stored print of the app's model, and its lines add up to
at least `minSpeechSeconds` (20 s). It can only get a voice that has a centroid for that model.

**Math (R9).**

1. `score(s,v) = cos(s, v) + (v's name is one of the call's people ? inviteeBonus : 0)`.
2. A pair (s, v) is a candidate when `score ≥ similarity` and `score ≥ score(s,w) + margin` for every other voice w.
3. Candidates are taken highest score first, ties by speaker id then voice id. Each speaker and each voice is taken
   once.

A bonus equal to the margin settles a close call between an invitee and someone else in the invitee's favour. It also
lowers the bar for invitees to `similarity − inviteeBonus`. It cannot tell two invitees apart, and it cannot beat an
outsider who is clearly closer, so both of those give no guess. That covers the speech-accuracy plan's "lower threshold
for invitees" with one parameter.

**Result.** The speaker's `guess` is set to the voice id. Its name stays "Person N".

**With Suggest speaker names (summary R23).** A speaker with a guess on screen counts as named. No suggestion shows for
it, and it does not by itself offer Suggest speaker names. A guess on screen also counts as a taken name, so R23 never
suggests the same name for another speaker. After No, R23 applies to that speaker again. Accepting an R23 suggestion is
a rename, so it teaches the library.

**What ships before measuring.** similarity 0.70, margin 0.10, inviteeBonus 0.10, minSpeechSeconds 20. Within a single
call R6 links parts at 0.5, so 0.70 across calls is strict: few wrong guesses, some missed ones.

**Measurement plan (sets the values; results only in local evidence).**

- *Tool:* `python3 tools/speech-bench.py voices --notes <notes folder> [--output local evidence.
  - It reads `note.json` (the Mac envelope or the Windows file) and `meeting.json` from each note folder.
  - A speaker whose name is not one Delia gives (`notes.speaker.*` in the three languages) and who has a print is the
    truth for that name.
  - It replays calls by start time. The library holds only earlier calls' named prints (R8). Each call's speakers are
    matched by R9, with its people and without them. Each speaker counts as right, wrong, missed (known but no guess)
    or new.
  - The grid: similarity 0.40–0.85 in steps of 0.05, margin 0–0.20 in steps of 0.025, inviteeBonus 0–0.15 in steps of
    0.05, minSpeechSeconds 10, 20 or 30.
  - It also reports same-name cosines across calls (p1, p5, p50) and the closest different-name cosine (p95, p99).
  - It prints counts only: no names, no prints. Its unit test replays `shared/fixtures/voices/recognise.json`, so the
    Python matches the apps.
- *Owner's calls:* the tool runs today on the owner's Mac and Windows data folders. Notes already store a print for
  each speaker (R4), and every speaker the owner renamed is truth. Room recordings and calls are reported apart.
- *Public multi-session set:* AMI scenario series, where the same four people meet four times (ES2004a–d, IS1009a–d,
  TS3003a–d; headset mix; CC BY 4.0; already named in hardware-tests.md).
  - An opt-in Mac hardware test, `voicesAcrossMeetings` in `DeliaSpeechTests`, diarizes each meeting as the app does.
    It maps persons to truth by best one-to-one overlap, as the gate does.
  - It writes each meeting as a note envelope, with each person named by their AMI speaker id and their stored print,
    to local evidence. The same tool scores it.
  - It is heavy on the CPU: the owner starts it, never an agent while others run.
- *Pick:* the lowest similarity, then the lowest margin, with wrong guesses ≤ 1 % of guesses on each set, with and
  without people. Then the largest inviteeBonus that keeps that, and the smallest minSpeechSeconds that keeps it. With
  fewer than about 30 named speaker-calls on the owner's side, keep the strict values and say so. The result changes
  only `shared/config/voices.json`, in its own commit, with the tool's table in the PR.

## 3. A person's words across all calls

- **Ways in.**
  - Notes' person filter: the picker today, and the people token once redesign PR 9 lands. Both set the same
    `person`.
  - A speaker's line menu and VoiceOver action, Everything Anna Petrova said (`note.speaker.words`), which opens Notes
    with that person set and no words. It is offered for a speaker with a name the user gave or a guess on screen.
- **Person list.** Everyone in the calls' people (R2) plus the name of every remembered voice. No note bodies are read
  to build it.
- **Matching (search R4).**
  - A call passes the person filter also when one of its speakers is the person: by name, or by a guess on screen.
  - In such a call, the words are looked for only in that speaker's lines, each read as its text alone. The call
    matches when every word is in them.
  - Its snippets are those lines with a word, up to `search.personLines` (3), cut as R1 cuts. With no words, its first
    3 lines.
  - Each snippet shows its time and the name, "Anna Petrova?" when it is a guess. A click opens the call with the
    Transcript at that line, the way Find shows a match (note R26).
  - A call where the person is only invited is searched as R1 says. That also turns up calls where they spoke but
    nobody named them.
  - Newest call first, as the list is now.
- **Guesses count.** Both given names and guesses on screen count. Guesses are marked, never mixed silently with given
  names.
- **Performance.**
  - Mac: R2's scan already reads each note's text once, off the main actor, keeps it within `search.cacheBytes`, runs
    `delayMs` after the last change, and lets the newest search cancel the one under way.
  - The kept entry adds the speakers (id, name, guess id) and each transcript line's speaker index. That is a few bytes
    per line, counted in the same budget.
  - A keystroke with a person set costs what a word search costs today: one pass over the kept text, after the delay,
    with the person's lines filtered first.
  - Picking a person with no words now reads note text through the same scan. Today it reads only meeting files. This
    is one scan per pick, not per keystroke.
  - The search runs again when a voice is forgotten or Remember voices changes (`Voices.changed`).
  - Windows already reads every note's files on each search. The same filter runs on what it reads.

## 4. Shared rules, ready to paste

### voice-prints.md

The intro and "What the user sees". Replace "No code matches it against later calls or names a person from it." with:

> - When the user names a speaker of a ready note, by a rename, a suggested name or a guess's Yes, Delia remembers that
>   voice on this computer under that name, unless Remember voices is off (R8).
> - When a later call's transcript is ready, a speaker whose voice is like a remembered one shows that name as a guess,
>   "Anna Petrova?", with Yes and No on its first line, and VoiceOver says "Maybe Anna Petrova". Only Yes names the
>   speaker (R9, R10).
> - Settings' Voices lists the voices Delia remembers, each with Forget, and has Forget all voices; turning Remember
>   voices off stops remembering and guessing (R11).

Rules:

> - **R7** The voices Delia remembers are one file in the data folder, `voices.json`: `{"version": 1, "voices": [{"id",
>   "name", "prints": [{"note", "speaker", "startMs", "model", "q15"}]}]}`. A voice's `id` is a UUID; its `name` is
>   trimmed, not blank, at most `people.maxNameChars` characters and unlike every other voice's name compared as
>   [People and the meeting](../docs/specs/people.md) R1 compares names; it has at least one print. A print is a speaker's stored print
>   (R4) with the note it came from, the speaker's id there and the call's start; a voice has at most one print from a
>   note. A voice's centroid for a model is the mean of its prints of that model, each read as `q15 / 32767`, with equal
>   weight, scaled to unit length; it has none with no print of that model or a zero mean. Prints of a model other than
>   the one the app makes prints with are never compared. The file is written whole, as indented JSON with a final
>   newline, through a temp file; one this version cannot read is set aside as `voices.json.bad`, replacing an earlier
>   one, and is no voices; one a newer version wrote is left as it is, read as no voices and never written over. Windows
>   and the Mac each keep their own and never read the other's.
> - **R8** When the user gives a speaker of a ready note a name ([Note file](../docs/specs/note.md) R19: a rename, a suggestion of
>   [Summary and follow-ups](../docs/specs/summary.md) R23 or a guess's Yes, R10), once the note is saved, the print that came from
>   that note and that speaker leaves its voice, and a voice left with no print is forgotten. Then, while Remember voices
>   is on, when the speaker is not Me, has a stored print of the app's model, its lines add up to at least
>   `minSpeechSeconds` and its new name is not one Delia gives it (summary R23 says which those are on each app), its
>   print joins the voice of that name, compared as R7 compares, or a new voice of that name: it replaces that voice's
>   print from the same note, the voice drops its prints of other models and keeps its newest `maxPrints` by `startMs`,
>   ties by note id. Past `maxVoices`, the voice whose newest print is oldest is forgotten. Nothing else stores a print:
>   no guess, follow-up or transcript does, and names given before this rule are not taken in.
> - **R9** When a call's transcript is built ([Recording and transcription](../docs/specs/recording.md) R32, R33), after its speakers
>   and before the note is saved ready, in the same save, while Remember voices is on and `voices.json` can be read,
>   each speaker that is not Me, has a stored print of the app's model and whose lines add up to at least
>   `minSpeechSeconds` is scored against every voice with a centroid of that model: their cosine, plus `inviteeBonus`
>   when the voice's name is one of the call's people (people R1), compared as R7 compares. A pair is a candidate when
>   its score is at least `similarity` and at least `margin` above that speaker's score for every other voice.
>   Candidates are taken highest first, ties by speaker id then voice id, each speaker and each voice at most once; a
>   speaker taken gets the voice's id as its `guess`, and its name stays the one Delia gave it. Nothing else matches
>   voices: not a live transcript, not a timer, not a change of the library, which leaves the guesses made as they are.
> - **R10** A speaker's guess is shown while its voice is in `voices.json`, Remember voices is on, the speaker still
>   has the name Delia gave it and no other speaker of the note has the voice's name. Wherever the app shows the
>   speaker's name (the transcript, Speaker insights and the Notes search, [Search](../docs/specs/search.md) R4) it shows `<name>?`
>   (`note.speaker.suggestion`), in the speaker's colour without the weight of a given name, and VoiceOver and screen
>   readers say `note.speaker.guess-spoken`, "Maybe <name>". On the speaker's first line the transcript shows, Yes
>   (`note.speaker.guess-yes`) gives the speaker the voice's name as a rename of note R19, which sets the note's edited
>   and stores the print (R8), and No (`note.speaker.guess-no`) clears the guess, saved in the note without setting
>   edited; both are in the line's menu and VoiceOver's actions too, named for the voice
>   (`note.speaker.guess-yes-help`, `note.speaker.guess-no-help`). Rename speaker on a guessed speaker opens with the
>   voice's name filled in. What Delia writes or sends from a note (the Markdown export, Copy transcript, a summary,
>   follow-up, question or brief request, a webhook and the local MCP server) carries the speaker's name, never a guess.
> - **R11** Settings has Voices (`settings.voices.heading`): Remember voices (`settings.voices.remember`), on by
>   default, with its line (`settings.voices.detail`, `settings.voices.detail-mac` on the Mac); the remembered voices
>   by name, each with its calls (`settings.voices.calls`) and Forget (`settings.voices.forget`, named by
>   `settings.voices.forget-help`), or `settings.voices.none`; and Forget all voices (`settings.voices.forget-all`),
>   which asks first (`settings.voices.forget-all-confirm`). Forget removes the voice from `voices.json`, so no guess of
>   it shows again; Forget all leaves no voice. With Remember voices off nothing is stored or matched and no guess shows
>   (R8 still takes a renamed speaker's print from its voice); the voices stay until forgotten. A voice is never sent
>   anywhere and is in no export and not in the local MCP server; it stays when the notes it came from go, until Forget
>   or Forget all.

The "No code matches it…" sentence in the intro paragraph goes; R5's "Matching is always against a centroid" holds for
R9. "Settings and defaults" gains a second table for `shared/config/voices.json` (below). "Failure and privacy" gains:
"`voices.json` holds voice-derived data about people other than the user, across calls; it stays on the computer, and
Forget all removes it. A voice that cannot be read guesses nothing; a library write that fails leaves the name saved in
the note and is logged as `voices-save-failed`."

### note.md

- **R19, Mac.** Replace "and goes into no other note and no voice print" with: "and goes into no other note; it moves the
  speaker's print between remembered voices ([Voice prints](../docs/specs/voice-prints.md) R8). While Remember voices is on and the
  speaker can be remembered (not Me, a print, enough speech), the field's line is `note.speaker.hint-voices`, else
  `note.speaker.hint`. A guessed speaker's field opens with the guess's name (voice-prints R10)."
- **Schema row.** `speakers` is `{"id", "name", "color", "isMe", "voicePrint", "guess"}`. `guess` is null or a
  remembered voice's id (voice-prints R9).
- **Mac envelope.** `NoteSpeaker.guess` is optional and written only when set. The note is version 5 while any speaker
  holds a guess, and otherwise as before. The reader takes versions 1 to 5 (`NoteCodec.newest` 5).
- **Windows.** `SCHEMA_VERSION` 5, with `guess` a required nullable key in each speaker. Versions 1 to 4 read with
  `guess` null. Fixtures go in `migrate/v4/`, as R10 does for earlier versions.

### summary.md R23

Add: "A speaker whose guess is shown ([Voice prints](../docs/specs/voice-prints.md) R10) counts as named: it gets no suggestion and
does not offer Suggest speaker names, and the guess's name is taken as a speaker's name is. After No, this rule applies
to it again."

### search.md

> - **R4** A person's words. The person list (R2) also holds the name of every remembered voice ([Voice
>   prints](../docs/specs/voice-prints.md) R7) while Remember voices is on. With a person set, a call passes also when one of its
>   speakers is the person, by its name or its shown guess (voice-prints R10), compared as R2 compares. In such a call
>   the words are looked for only in that speaker's transcript lines, each read as its text alone: the call matches
>   when every word is in them, and its snippets are the lines that hold a word, up to `search.personLines`, cut as R1
>   cuts; with no word, its first `search.personLines` lines. Each such snippet shows its time in the call and the name,
>   as a guess when it is one, and a click opens the call with its Transcript at that line. A call where the person is
>   only one of its people is searched as R1 says. A speaker's line menu offers Everything <name> said
>   (`note.speaker.words`) for a name the user gave or a shown guess: it opens Notes with that person set and no word.
>
>   Mac: a note's speakers and each line's speaker are kept with its text (R2) within `search.cacheBytes`; with a person
>   and no word the same scan reads note text, not only meeting files; the search runs again when a voice is forgotten
>   or Remember voices changes (`Voices.changed`). Windows: as R2 reads every note's files.

The R2 Mac line "with a person, the meeting files of the notes the days leave" gains "and, for R4, their text". The
settings table gains `search.personLines` 3.

### people.md

Intro, after "the voices detected in its recording are separate inputs": "A remembered voice's name joins the Notes
person list, and the call's people favour their own voices in a guess ([Voice prints](../docs/specs/voice-prints.md) R9); no voice or
guess adds anyone to the meeting file."

### insights.md

R1 gains: "A speaker with a shown guess is named as voice-prints R10 shows it."

### Config

`shared/config/voices.json`, new, read by both apps and bundled the way the other config files are:

```json
{ "similarity": 0.7, "margin": 0.1, "inviteeBonus": 0.1, "minSpeechSeconds": 20, "maxPrints": 8, "maxVoices": 300 }
```

`shared/config/notes.json`: `search.personLines: 3`. The settings flag `rememberVoices` (Mac `AppSettings`, Windows
`settings.rs` `remember_voices`) is on by default.

### Fixtures: `shared/fixtures/voices/` (new area; `pending.json`: `"voices": ["windows"]` until Windows reads it)

All use 2-D q15 prints and their own params, so a change to the shipped config breaks no case. Angles below give the
vectors: 0° `[32767,0]`, 8° `[32448,4560]`, 10° `[32269,5690]`, 15° `[31650,8481]`, 20° `[30791,11207]`, 50°
`[21062,25101]`, 80° `[5690,32269]`.

| File | Rules | Cases |
|---|---|---|
| `centroid.json` | R7 | one print → itself; 0° and 90° → `[0.707107, 0.707107]`; another model's print ignored; only another model → `null`; 0° and 180° → `null`. Compared within 1e-6. |
| `remember.json` | R8 | Steps on an empty library, `{note, speaker, startMs, name \| null for Delia's own, isMe, speechS, print}`, giving `[{name, prints: [[note, speaker]]}]`: a name keeps the voice; a later call adds one; with `max_prints` 2 the third drops the oldest call; a rename moves the print and the empty voice goes; Delia's own name takes it back; "Anna" then "anna" join one voice, keeping the first spelling; the same note again replaces its print; Me, no print, 10 s of speech, another model: nothing; `max_voices` 2 with a third name forgets the oldest. |
| `recognise.json` | R9 | params 0.7 / 0.1 / 0.1 / 20 s. Anna 0°, Boris 90°: p2 at 10° → Anna, p3 at 80° → Boris, Me at 0° with a print → nothing. Anna alone, p2 at 50° → none (0.643). Anna 0°, Maria 20°, p2 at 10° → none (too alike). The same with Anna invited, as `" anna "`, p2 at 8° → Anna (1.090 vs 0.978); uninvited → none. Anna alone and invited, p2 at 50° → Anna (0.743). Anna alone, p2 at 10° and p3 at 15° → p2 only (one voice per call). p2 with 10 s, p3 with another model, p4 with no print → none. An empty library → none. |
| `person-search.json` | search R4 | `{speakers: [{id, name, guess \| null}], lines: [{speaker, startMs, text}], person, query, perCall, maxChars, expected: [[startMs, snippet]] \| null \| "not-speaker"}`: only the person's lines; a shown guess counts; a word said only by someone else → `null`; no words → their first lines; a person who is no speaker → `"not-speaker"` (R1 applies). |
| `file/` | R7 | `valid.json`, canonical, read and written back byte for byte; `newer.json`, version 2, left alone; `invalid/`: `same-name.json` ("Anna", "anna"), `q15-out-of-range.json` (32768), `no-prints.json`, `two-prints-one-note.json`, `missing-key.json`, each set aside. |

### Strings (`shared/strings/catalog.json`, platforms mac and windows unless marked)

| Key | en | ru | es |
|---|---|---|---|
| `note.speaker.guess-spoken` | Maybe {0} | Возможно, {0} | Quizá {0} |
| `note.speaker.guess-yes` | Yes | Да | Sí |
| `note.speaker.guess-yes-help` | Yes, this is {0} | Да, это {0} | Sí, es {0} |
| `note.speaker.guess-no` | No | Нет | No |
| `note.speaker.guess-no-help` | No, this isn't {0} | Нет, это не {0} | No, no es {0} |
| `note.speaker.hint-voices` | Delia will remember this voice for later calls. Leave it empty to go back to “{0}”. | Delia запомнит этот голос для следующих звонков. Оставьте пустым, чтобы вернуть «{0}». | Delia recordará esta voz para próximas llamadas. Déjalo vacío para volver a “{0}”. |
| `note.speaker.words` | Everything {0} said | Все реплики: {0} | Todo lo que dijo {0} |
| `settings.voices.heading` | Voices | Голоса | Voces |
| `settings.voices.remember` | Remember voices | Запоминать голоса | Recordar voces |
| `settings.voices.detail` (windows) | When you name a speaker, Delia remembers their voice on this PC and suggests the name in later calls. Voices never leave this PC. | Когда вы называете спикера, Delia запоминает голос на этом компьютере и предлагает имя в следующих звонках. Голоса не покидают компьютер. | Cuando nombras a un hablante, Delia recuerda su voz en este PC y sugiere el nombre en próximas llamadas. Las voces nunca salen de este PC. |
| `settings.voices.detail-mac` (mac) | When you name a speaker, Delia remembers their voice on this Mac and suggests the name in later calls. Voices never leave this Mac. | Когда вы называете спикера, Delia запоминает голос на этом Mac и предлагает имя в следующих звонках. Голоса не покидают этот Mac. | Cuando nombras a un hablante, Delia recuerda su voz en este Mac y sugiere el nombre en próximas llamadas. Las voces nunca salen de este Mac. |
| `settings.voices.none` | No voices yet. Name a speaker in a call's transcript, and Delia will remember them. | Пока нет голосов. Назовите спикера в расшифровке звонка, и Delia его запомнит. | Aún no hay voces. Nombra a un hablante en la transcripción de una llamada y Delia lo recordará. |
| `settings.voices.calls` | {0}, calls: {1} | {0}, звонков: {1} | {0}, llamadas: {1} |
| `settings.voices.forget` | Forget | Забыть | Olvidar |
| `settings.voices.forget-help` | Forget the voice of {0} | Забыть голос: {0} | Olvidar la voz de {0} |
| `settings.voices.forget-all` | Forget all voices | Забыть все голоса | Olvidar todas las voces |
| `settings.voices.forget-all-confirm` | Forget every voice Delia remembers? The names in your calls stay. | Забыть все голоса, которые помнит Delia? Имена в ваших звонках останутся. | ¿Olvidar todas las voces que recuerda Delia? Los nombres en tus llamadas se mantienen. |

The guess label reuses `note.speaker.suggestion` ("{0}?" / "¿{0}?").

## 5. Pull requests (Mac first; each one tested on its own)

Every PR runs `apps/mac/scripts/check-all.sh` and `python3 tools/delia.py check`. An App or AppTests file added means
updating `apps/mac/scripts/check-capture-controller.py`. A new string means `python3 tools/delia.py strings`.

**PR 1: The math (DeliaCore), shared fixtures, config.** Done (#270).

- Files: `shared/config/voices.json`; `shared/fixtures/voices/{centroid,remember,recognise}.json`; `pending.json`
  (`voices: [windows]`); `Voice.swift` gains
  - `voiceCentroid(prints:model:)` (R7),
  - `remembering(_ voices:, naming:, parameters:) -> [StoredVoice]` (R8, pure),
  - `recognising(speakers:voices:people:parameters:) -> [String: String]` (R9, pure).

  `StoredVoice` and `VoicesConfig` go in DeliaCore.
- Tests: `VoicesTests.swift` replays the three files, with a strict reader as the voice-prints replay has
  (`spec: voice-prints R7`, `R8`, `R9`). The existing replay's "exactly 13 files" stays, since this is a new area.
- Docs: voice-prints.md R7 to R9 as the pure math, "On the Mac, `Voice.swift` holds …", fixtures and config tables;
  `docs/README.md` if a scope line changes.
- No UI.

**PR 2: Measure (tools; can go alongside PR 1).**

- Files: `tools/speech-bench.py voices`; `tools/tests/test_speech_bench_voices.py`, which replays
  `voices/recognise.json` and a synthetic notes folder holding both formats; the hardware test `voicesAcrossMeetings`
  in `apps/mac/Packages/DeliaKit/Tests/DeliaSpeechTests/`.
- Docs: tools.md (the subcommand), hardware-tests.md (the AMI series test, its env vars and licence).
- Then the owner runs it on their notes and the AMI series. A follow-up commit sets `voices.json` with the table in its
  PR, or the PR says the strict values stay.

**PR 3: Remember on naming, and Settings' Voices.**

- Files:
  - DeliaStore `VoiceStore.swift`: an actor that reads and writes `voices.json`, sets aside, handles a newer file,
    applies `remembering`, forgets one or all.
  - App `Voices.swift`: an `@Observable` list of id, name and calls, read on first need and published through
    `Voices.changed`.
  - `TranscriptView.renameSpeaker` calls the store after the note save, also for the R23 suggestion click.
  - The R19 field's line is `hint-voices` when it applies.
  - `AppSettings.rememberVoices`.
  - Settings' Voices section, in the Transcripts tab once the redesign makes one, else beside Hide filler words.
  - `UIRunCheck.swift`, with a synthetic `voices.json`.
- Fixtures: `voices/file/`.
- Tests:
  - `VoiceStoreTests.swift`, the file fixtures (`spec: voice-prints R7`).
  - AppTests: a rename stores, a second rename moves, an empty name takes back, a Me or short or printless speaker is
    never stored, switch off stores nothing but still takes back (`spec: voice-prints R8`). Forget and Forget all
    (`spec: voice-prints R11`).
- Docs: voice-prints R7, R8, R11 and their "What the user sees"; note.md R19; mac.md Settings.
- UI check: `settings-voices.png` (two voices and the switch) and `note-rename-voices.png` (the field with its new
  line).

**PR 4: Recognise, and show the guess.**

- Files:
  - `CaptureTypes.swift`: `NoteSpeaker.guess`.
  - `NoteCodec`: version 5 while a guess is held.
  - `NoteStore.dismissGuess`.
  - `NoteRunner.save()`: `io.voices()` (library and people), then `recognising` on `built.speakers` before
    `finishRun`.
  - `TranscriptView`: the guess label, Yes and No on the first line, the line menu, VoiceOver actions and label, and
    no R23 suggestion for a guessed speaker.
  - The Speaker insights view.
  - `suggestedNames` input: a shown guess's name is taken.
  - `UIRunCheck.swift`.
- Fixtures: `shared/fixtures/mac-note/guess.json` (v5) and `v4-guess.json` (rejected).
- Tests:
  - A run with a matching library saves the guess in the same write, and one with the switch off saves none
    (`spec: voice-prints R9`).
  - Yes renames and stores, No clears without edited, a forgotten voice hides the guess (`spec: voice-prints R10`).
  - Export, Copy transcript, the summary request and MCP's transcript carry "Person 2", not the guess
    (`spec: voice-prints R10`).
  - R23 gives no suggestion for a guessed speaker (`spec: summary R23`).
- Docs: voice-prints R9, R10; note.md schema and Mac envelope; summary.md R23; insights.md; recording.md R33 (one
  clause: "then its speakers are matched with remembered voices, voice-prints R9").
- UI check: `note-guess.png` ("Anna Petrova?" with Yes and No). The check also reads the label's accessibility value
  "Maybe Anna Petrova".

**PR 5: A person's words.**

- Files: `NoteSearch.swift` (the person list adds voices, kept speakers, R4 matching, runs again on `Voices.changed`);
  `NotesPage.swift` (a row's person lines with time, a click opening the call at the line); `TranscriptView` (Everything
  <name> said); `Search.swift` (`personFound`, pure).
- Fixtures: `voices/person-search.json`.
- Tests:
  - `SearchTests` replays it (`spec: search R4`).
  - `NoteSearchTests`: a guessed speaker found with its mark; a person with no word reads text through the scan within
    `cacheBytes`; a forgotten voice leaves the list and its guesses no longer match; a click opens the Transcript at
    the line (`spec: search R4`).
- Docs: search.md R2 Mac line and R4, settings table; people.md intro.
- UI check: `notes-person.png` (Anna Petrova set, two calls, her lines with times, one a guess).

### Hand-off note for the Windows session

> Build Windows' half of remembered voices from voice-prints R7 to R11, note R19 and its schema, summary R23 and search
> R4, as written in the Mac PRs.
>
> 1. **`delia-core/src/voice.rs`.** Add `voice_centroid`, `remembering` and `recognising`, replaying
>    `shared/fixtures/voices/{centroid,remember,recognise}.json`. Remove `voices` from `pending.json` once a Windows
>    test reads the area.
> 2. **`delia-store`.** Add `voices.json` in `%LOCALAPPDATA%\cloud.lazarev.delia\`, with the `voices/file/` fixtures.
>    Hook `delia-notes` `rename_speaker` after the save. Settings gets Voices and `remember_voices`, strings with
>    `settings.voices.detail`.
> 3. **Note schema version 5**, with `speakers[].guess` and `migrate/v4/`.
>    - Recognition goes in the runner's save, where `speaker.voice_print` is set (`runner.rs`, around the
>      `VoicePrint` assignment).
>    - Show the guess, with Yes and No, in NoteDetail's transcript, with `aria-label` "Maybe <name>".
>    - Delia's own names count in every catalog language, as R23 counts them on Windows.
> 4. **`search.rs` `person_found`** and the `notes_search` command. NoteSearch.svelte shows the person's lines. Windows
>    reads every note per search already, so nothing is cached.
>
> Your fingerprint is the Windows embedding model's sha256, and your `voices.json` is never comparable with the Mac's.
> Run `tools/speech-bench.py voices` on your data folder and report the table. If it differs clearly from the Mac's, the
> config splits per platform, as `diarizer` and `diarization` do.

## 6. Risks

- **Wrong guesses** come from siblings, a parent and child, or two colleagues with similar voices. They are limited by
  the margin, one voice per call, the strict threshold, and a guess that needs Yes.
  - A careless Yes pollutes a voice. Renaming moves the print back out, the 8-print window ages it out, and Forget
    clears it.
  - The bench reports the closest different-name cosines, so a risky pair shows up before the values change.
- **A sherpa-onnx upgrade orphans every Mac voice.** The fingerprint includes the library version, so after a bump no
  voice has a print of the app's model until the user names speakers again. This is the most likely real-world failure.
  Remedy, not built now: the bump PR's hardware test checks that prints are unchanged (cosine ≥ 0.999 on
  `two-voices.wav`). Only then does it add the old fingerprint to a `voices.sameModels` list in config, whose prints
  count as the app's own.
- **Privacy.**
  - This is voice-derived data about other people, kept across calls. It is local only, never in a request, export,
    webhook or MCP, and has a switch, a per-voice Forget and Forget all.
  - Voices stay after their calls are trashed. Settings says where to forget them.
  - The library holds note ids. A forgotten voice's id left in a note's `guess` shows and finds nothing, because a
    guess is only shown through the library.
- **A room on the other end.** Several people on one remote microphone may be split into persons, or merged into one
  voice. A merged centroid matches nobody (no guess) or matches its main speaker. Room recordings (a laptop
  microphone) against call audio score lower, which loses guesses rather than making wrong ones. The bench reports
  rooms apart.
- **The Me channel** is never stored or matched. The user's own voice is remembered only when they name themselves in a
  room recording or on the computer's sound, and then it is guessed only there.
- **Calls in parts.** A person R6 did not join across parts is two speakers. One voice per call means only one of them
  gets the guess, and the user can name the other. Both names give the same voice one print per note.
- **Transcribe Again** rebuilds speakers and guesses together in one save. Names the user gave are lost as today (R32
  asks first). Its own earlier print makes the guess very likely to come back.
- **Library read on every run.** At most about 3 MB, parsed once per final run: within the run's budget, and not while
  recording.
- **Downgrade.** An older Mac Delia reads a note holding a guess as newer and leaves it alone. This is the usual cost of
  a version bump.

Not done, on purpose: looking back through earlier calls when a voice is first named; learning from No; renaming a
voice in Settings; a "Confirm all" button; the call app's speaker names (refresh plan §6), which can join later as one
more source of renames.

## Controller rulings, 2026-12-03 (binding, override section 0 where they differ)

1. **Names the user gave before this version are taken in**, once: the first launch of the version that ships PR 3 reads each ready note's speakers that the user named (not automatic, not Me, with a print of the current model's sha256 and enough speech) and adds them to the library, off the main actor, never while a call is on, and never again. Why: the owner has already named people in earlier calls; asking them to name everyone again is a decision we should not ask for. Cost if wrong: a loosely typed old name ("Anna" beside "Anna Petrova") makes a second voice; Forget fixes it.
2. **Looking back is in scope**, as PR 6 after PR 5: when a voice is first remembered (a naming, or the one-time import), Delia matches it once against earlier calls' unnamed speakers with prints of the same model and stores guesses there by the same rules (threshold, lead, one per call), off the main actor, never while a call is on. Why: the owner wants everything one person said across the whole history, and most of that history has them as "Person 2". Guesses there show as guesses, exactly as in new calls.
3. Everything else in section 0 stands, including: a guess is never a name until Yes; exports, summaries, Ask, webhooks and MCP never carry a guess; Remember voices on by default; Forget and Forget all.
4. **Two voices of one person (review P2-5).** R9's lead over every other voice stays strict (siblings and alike voices must not be guessed wrong). PR 3's Settings › Voices shows a pair of remembered voices whose centroids are within `sameVoiceSimilarity` (shared config, start 0.85, measured in PR 2) as "These sound alike: Anna, Anna Petrova" with Merge (the user's explicit choice; merging keeps the name the user picks and joins the prints, newest `maxPrints`). The one-time import joins names only when equal ignoring case and white space (R8's rule). Cost if wrong: until merged, neither name is guessed for that person.
