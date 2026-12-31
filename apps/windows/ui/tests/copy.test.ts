import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { clipboardTurn, copyNotes, copySummary, copyTranscript, shareMenu } from "../src/lib/copy.ts";
import type { NoteFile } from "../src/lib/note-file.ts";

const shared = (path: string) => readFileSync(new URL(`../../../../shared/fixtures/note/${path}`, import.meta.url), "utf-8");

// spec: note R27. The transcript is copied line by line as the Markdown export writes it (R4), without its emphasis as
// plain text and with the speaker in bold as formatted text.
test("the transcript copies its lines as the export writes them", () => {
  const note = JSON.parse(shared("valid/ready-call.json")) as NoteFile;
  const exported = shared("export/ready-call.md");
  const lines = exported
    .slice(exported.indexOf("## Transcript\n") + "## Transcript\n".length)
    .split("\n")
    .filter((line) => line !== "");
  const copied = copyTranscript(note, false);
  assert.deepEqual(copied.plain.split("\n"), lines.map((line) => line.replaceAll("**", "")));
  assert.equal(copied.plain, copyTranscript(note, true).plain, "no filler words to hide");
  assert.match(copied.html, /^<p><strong>Person 2<\/strong> \(1:15\): Ставим релиз на пятницу\.<\/p>/);
  assert.match(copied.html, /<strong>Me<\/strong> \(1:21\): The &quot;beta&quot; build is in C:\\delia now\.<\/p>/);
});

// spec: note R27, fillers R2. While filler words are hidden, the copy leaves them out as the transcript does, and a line
// of only filler words with them.
test("the transcript copy hides filler words while the switch is on", () => {
  const note = {
    speakers: [{ id: "s1", name: "Ana", isMe: false }],
    lines: [
      { id: "1", speaker: "s1", startMs: 5_000, endMs: 6_000, text: "Um, we ship <today>." },
      { id: "2", speaker: "s1", startMs: 7_000, endMs: 8_000, text: "Um." },
      { id: "3", speaker: "x", startMs: 3_725_000, endMs: 3_726_000, text: "Bye." },
    ],
  } as unknown as NoteFile;
  assert.equal(copyTranscript(note, true).plain, "Ana (0:05): We ship <today>.\nx (1:02:05): Bye.");
  assert.equal(copyTranscript(note, false).plain, "Ana (0:05): Um, we ship <today>.\nAna (0:07): Um.\nx (1:02:05): Bye.");
  assert.equal(
    copyTranscript(note, true).html,
    "<p><strong>Ana</strong> (0:05): We ship &lt;today&gt;.</p><p><strong>x</strong> (1:02:05): Bye.</p>",
  );
  assert.deepEqual(copyTranscript({ speakers: [], lines: [] } as unknown as NoteFile, true), { plain: "", html: "" });
});

// spec: note R27. My notes go as typed; formatted, each run of lines between blank lines is a paragraph.
test("My notes copy as typed and as paragraphs", () => {
  assert.deepEqual(copyNotes("Release on Friday\nAsk about <beta>\n\n\nSecond & last\n"), {
    plain: "Release on Friday\nAsk about <beta>\n\n\nSecond & last",
    html: "<p>Release on Friday<br>Ask about &lt;beta&gt;</p><p>Second &amp; last</p>",
  });
  assert.deepEqual(copyNotes("  \n"), { plain: "", html: "" });
});

// spec: note R27, summary R16. The summary goes as its Markdown text, and formatted from the subset the page shows.
test("the summary copies its Markdown and its formatted text", () => {
  const text = "## Decisions\n- **Ship** on *Friday*\n- [x] Book `room`\n- [ ] Tell <team>\n\n1. First\n\nThat's all.";
  assert.deepEqual(copySummary(text), {
    plain: text,
    html:
      "<h2>Decisions</h2><ul><li><strong>Ship</strong> on <em>Friday</em></li><li>☑ Book <code>room</code></li>" +
      "<li>☐ Tell &lt;team&gt;</li></ul><ol><li>First</li></ol><p>That's all.</p>",
  });
});

// spec: note R27, webhook R4. Share's menu: each part to copy while it has text, then Send to webhook, then the export,
// each group set apart from the one above it; nothing when none can run.
test("Share lists the copies, then Send to webhook, then the export", () => {
  const all = { summary: true, notes: true, transcript: true };
  assert.deepEqual(shareMenu(all, true, true), [
    { item: { kind: "copy", part: "summary" }, apart: false },
    { item: { kind: "copy", part: "notes" }, apart: false },
    { item: { kind: "copy", part: "transcript" }, apart: false },
    { item: { kind: "send" }, apart: true },
    { item: { kind: "export" }, apart: true },
  ]);
  const none = { summary: false, notes: false, transcript: false };
  assert.deepEqual(shareMenu({ ...none, transcript: true }, false, true), [
    { item: { kind: "copy", part: "transcript" }, apart: false },
    { item: { kind: "export" }, apart: true },
  ]);
  assert.deepEqual(shareMenu(none, true, false), [{ item: { kind: "send" }, apart: false }]);
  assert.deepEqual(shareMenu(none, false, true), [{ item: { kind: "export" }, apart: false }]);
  assert.deepEqual(shareMenu(none, false, false), []);
});

// spec: note R27. Only the newest copy writes the clipboard: one that waited for a save loses its turn to a later one.
test("a later copy takes the clipboard's turn", () => {
  const first = clipboardTurn();
  assert.equal(first(), true);
  const second = clipboardTurn();
  assert.equal(first(), false, "a copy started since");
  assert.equal(second(), true);
});

// spec: note R27, summary R16
test("copy preserves bold around code and keeps a Markdown address literal", () => {
  const plain = "**Open [file](0:32) with `<run>`**";
  assert.deepEqual(copySummary(plain), {
    plain,
    html: "<p><strong>Open </strong><strong>[file](0:32)</strong><strong> with </strong><strong><code>&lt;run&gt;</code></strong></p>",
  });
});
