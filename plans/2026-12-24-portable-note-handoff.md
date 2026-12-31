# Portable note handoff

Plan for a selected, local exchange of a Delia note. The current renderer is in
`apps/windows/crates/delia-core/src/markdown.rs` and
`apps/mac/Packages/DeliaCore/Sources/DeliaCore/Markdown.swift`. This is a proposal,
not a new import/export feature.

## What works now

Use Export as Markdown on a ready note. Save pending changes, wait for a summary
run or highlight edits to finish, turn Hide filler words off when a full
transcript is wanted, and review the resulting file before sharing a copy. The
export does not modify the note's saved transcript or transfer audio. A colleague
can edit the copy in any text editor, but Delia has no Markdown-note importer,
merge or fork operation. [Import audio or video](../docs/specs/import.md) creates
a new transcription, not a restoration of the original note.

| Field | Markdown export today | What the original holds |
|---|---|---|
| Title, date and duration | Title, local start text and rounded minutes | Local id, exact Unix start/end milliseconds, state, schema version |
| My notes | Text, with surrounding blank lines and trailing whitespace removed | The saved text, including whitespace |
| Summary | Saved text, headings nested and trailing whitespace removed; blank or newer-version summary omitted | Summary metadata (model, preset, template, creation time), latest follow-up answers in the versioned summary file |
| Transcript | In transcript order, displayed speaker name, start rounded down to seconds, text; filler-only lines omitted and other filler words removed if enabled | Stable-within-version line ids, speaker ids, exact start/end offsets, full text, edited state and source details |
| Highlights | Resolved lines in transcript order with comments, when the line id and start match; omitted stale marks and hidden filler-only lines | Mark ids, exact starts and separate comments in the marks file |
| People and meeting | Speaker display names, not the separate meeting record | People, agenda and calendar event in the meeting file; collection assignment stored separately |
| Audio and speaker provenance | No audio, voice print, capture-device data or source schema version | Optional retained WAVs, capture metadata and potentially sensitive speaker data |

See [Note file](../docs/specs/note.md) R4 and the Mac envelope,
[Summary](../docs/specs/summary.md) R10/R11/R17,
[Highlights](../docs/specs/marks.md) R1/R3, [Filler words](../docs/specs/fillers.md)
and [Storage](../docs/architecture/storage.md). Windows/Linux use the flat note
schema (currently 4); Mac uses its own header/body envelope (2 or 3 when writing
edited notes). The source formats are not interchangeable, and the app's
version and note schema version are separate. The local MCP read is a
paged Markdown view without highlights, not a backup
([MCP](../docs/specs/mcp.md) R10).

The existing [Webhook](../docs/specs/webhook.md) R2 JSON representation carries
title, local start and Unix start milliseconds, rounded duration, people and
agenda, My notes, summary text and transcript lines (speaker display name,
formatted start, relative start milliseconds, text). Both platform serializers
are already fixture-tested. Their field mapping could seed a **local JSON file
adapter**; do not send to a webhook, read its saved address or reuse its POST
path. That payload still lacks stable note, line and speaker ids, exact call and
line end milliseconds, source/schema/revision identity, edit and summary
provenance, follow-ups, highlights and their references, and an omissions
manifest. It is not the portable bundle or an existing local JSON export.

For a private backup, retain the quiescent original note folder and its
sidecars in a protected offline backup; note that collection membership is
outside that folder. Retained audio can be pruned by Delia's retention policy,
so do not assume it is available. Never copy a whole app data directory into a
shared handoff: raw note files can carry voice prints, device and calendar
details and other data the Markdown view deliberately omits. No automatic
cross-platform restoration is promised.

## Proposed interoperable handoff

The first deliverable would be a self-contained, explicitly selected local
bundle with an open, documented versioned JSON manifest, a readable Markdown
view, and an allowlisted semantic snapshot. No cloud dependency or automatic
send, upload, import, model call or audio inclusion. Show what is included,
excluded or unavailable before Save As; let the user cancel with no output.

- Give each handoff a new opaque artifact id, a manifest schema version, source
  platform and codec version, export time, and hashes of the exact exported files.
  Preserve a source identity separate from display title and path; keep any
  original local note id private unless the user explicitly includes it.
  Project or collection placement, if supported by the recipient, is a separate
  local choice; moving a copy must not change its source or parent identity.
  For cross-project adapters, an optional origin reference convention can carry
  opaque `instance`, `container`, `id`, `revision`, `digest` (algorithm and
  exact bytes covered), `media` (media type), and `observed_at` (UTC observation
  timestamp). Fields are optional when unavailable or withheld; unknowns are
  not invented. Use recipient-safe opaque identifiers, not paths, accounts or
  credentials. The observation time is not necessarily when the source
  content changed; the digest is not a signature. These are interchange
  metadata fields, not a resolver, cross-product service or access grant.
- Keep opaque line and speaker ids (not voice prints), exact relative start
  and end milliseconds, unfiltered transcript text, user notes, selected
  summary and follow-ups, selected highlights and their original line
  references. Preserve distinctions between user edits, observed/transcribed
  source text and model-generated summaries; never infer a speaker's identity
  or treat summary text as verified fact. Meeting metadata is separately
  selected; exclude calendar identifiers and device data by default.
- Let the exporter choose content and selected speaker lines, review the
  intended recipient/audience and any privacy or sharing constraints, and
  explicitly confirm the rendered local file. Speaker labels do not establish
  speaker identity, permission or consent. The selection must apply
  consistently to all derived fields: notes, summary, follow-ups, highlights
  and their comments, title, people, agenda, and manifest references may
  repeat or reveal withheld content. Redact or omit these fields when needed;
  if a derived item cannot be reviewed safely, omit it rather than silently
  transferring it or automatically regenerating it with a model. Render both
  JSON and Markdown from the same reviewed projection. Keep the unredacted
  original private and record omission categories without exposing omitted
  text or identities.
- An optional audio attachment is a separate future action, never default.
  Distinguish not selected, retention removed, unavailable, and present, rather
  than fetching or reconstructing anything. Do not claim a filtered bundle is
  lossless: record the explicit omissions and preserve original data privately.
- A recipient can create an independent fork with its own artifact identity
  and an exact parent artifact id and digest, preserving the parent's origin,
  not rewriting it. Edits remain attributable and distinct from the meeting
  transcript, including corrections and new annotations; no automatic merge.
  Hashes check bytes, not authorship, authority or accuracy.

## Initial local development helper

`python tools/delia.py note-handoff` is a deliberately incomplete, standard-library
development helper for an explicitly selected saved `note.json`, not a new desktop
Share menu or native codec. It reads and parses the selected native JSON, so
embedded summary, follow-up and highlight fields are withheld from export, not
claimed unread. No directory is enumerated and no sidecar or audio file is opened.
It supports the ready Windows/Linux schema 4 and Mac
envelope schemas 2–4 projection only. Unknown/newer or unsuitable status, duplicate
keys/IDs, unknown speakers, invalid selected text/timing and unrecognized line shape
are refused. This is not full native note validation or reimport.

Use explicit `--line` IDs to opt in to those raw saved transcript lines; no transcript
is included otherwise. The alternative `--pick-lines` private terminal picker
presents paged escaped snippets without requiring the user to inspect raw note
JSON. It selects only explicit displayed transcript rows, independently rechecks
the observed source snapshot before final exact review, and emits the same v1
projection without any other opt-in fields. It is a local development workflow,
not a native UI, recipient decision or processor permission. Selected lines retain
their saved IDs, speaker IDs, exact
relative millisecond offsets, and unfiltered text, with the note-level edited flag
where present (not a claim of per-line provenance). Speaker display names, the title
and all My notes are independent opt-ins and are omitted unless individually selected
and reviewed. Omit whole lines or optional fields that contain information which
should not be included. The helper does not infer semantic redactions, legal consent
or whether separately selected notes duplicate withheld material.

By default the original native note ID and full source-byte digest remain private.
An explicit origin-identity selection includes the exact saved note ID and SHA-256
of the input JSON bytes as a snapshot identity, not an authenticated deployment
namespace or permission. The native source has no global scope namespace; do not
invent one. The separate generated artifact identity and selected payload digest
identify this representation, not the unsent source data. Absences are explicit,
and the unsent original remains untouched.

An interactive terminal displays the exact proposed JSON (with Unicode escaped
losslessly to avoid interpreting text in the terminal) and its file digest. The
user must review the precise content and selected local destination and enter the
exact review response before the helper writes. It rechecks the source bytes,
then publishes a complete new local JSON file without replacing an existing path.
Cancel, refusal, changed source or publishing failure do not modify the note or
an existing destination. Local filesystems without the required no-clobber hard-link
operation are refused; a complete output with staging cleanup failure is explicitly
reported rather than retried. No network or provider calls; choose an actual local,
non-synced destination. Both parent directories must be trusted and stable during
review and publication; this helper is not race-proof against adversarial filesystem
changes. See [development tools](../docs/development/tools.md) for
the command and precise limitations.

The helper has executable synthetic tests against both saved native-format fixture
families, including Unicode, selected relative timing, source identity opt-in,
omitted repeated sensitive fixture text, changed source, no-clobber and failure
semantics. Native desktop Save As/review integration, summary/highlight projections,
Markdown from the same projection, scoped origin issuance, receiving-app import
and actual fork UI remain future work. The bundle is JSON-only and partial, never a
lossless backup, automatic sharing or successful cross-platform reimport claim.

## Acceptance checks before implementation is called ready

1. A small shared synthetic fixture containing a nonzero millisecond end,
   duplicate display names, a correction, multiline notes, a summary, a
   follow-up, a mark and an orphaned mark retains all allowed fields exactly.
   Both platform renderers continue to pass present Markdown fixtures, and
   test the new manifest using the same input on both platforms.
2. The bundle's independently read payload matches the allowlisted
   snapshot byte-for-byte where promised; stable IDs and parent digests survive
   a fork without mutating its source. Unknown manifest versions are refused
   with a clear reason, not silently downgraded. Existing note envelopes are
   not modified.
3. No source path, credentials, voice prints, device identity, unrelated notes,
   audio or calendar detail appears by default. Verify local test fixtures
   without live meetings or personal data. Cancel and any partial write leave
   the original untouched; a save error does not overwrite an existing bundle.
   Add a synthetic selected-speaker case where withheld words appear verbatim
   in summary, notes, follow-up, highlight/comment and meeting metadata:
   neither JSON, Markdown nor manifest may retain those excluded words or
   identifying references; a reviewed, allowed line and its attribution remain.
   No automatic inference of consent or legal authorization is asserted.
4. If a receiving app is added later, preview before any write, validate
   schema, content sizes, file hashes and safe filenames, reject unknown
   required fields, and create a separate imported artifact instead of
   replacing an existing note. Round-trip tests must cover both native
   schemas, explicit exclusions and duplicated identities. Only then can
   Delia claim import support for that specific bundle version.
5. No network transfer occurs during export/fork. Tests before any subsequent
   review or sharing feature must show exactly which data leaves the device,
   on whose click and to which destination.

Existing synthetic evidence: `shared/fixtures/marks/marks.json` and
`export-marked.md` already exercise the summary, a marked Russian transcript
line, a highlight comment, a stale id and a changed start under the same id.
Both native fixture suites consume this case; they assert the expected
Markdown bytes. It demonstrates the useful human-readable projection, not
a complete file restoration.
