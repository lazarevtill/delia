// The safe Markdown subset of summaries (docs/specs/summary.md R16).
import { test } from "node:test";
import assert from "node:assert/strict";
import { blocks, headingLevel, runs } from "../src/lib/markdown.ts";

const plain = (text: string) => ({ text, strong: false, em: false, code: false });

// spec: summary R16
test("headings, paragraphs, lists and task lists become blocks", () => {
  const text = [
    "## Summary",
    "Ship on **Friday**.",
    "Budget stays.",
    "",
    "### Action items",
    "- [ ] Me: send the build",
    "- [x] Anna: book the room",
    "- plain point",
    "1. first",
    "2) second",
  ].join("\r\n");
  assert.deepEqual(blocks(text), [
    { kind: "heading", level: 2, runs: [plain("Summary")] },
    {
      kind: "paragraph",
      runs: [plain("Ship on "), { text: "Friday", strong: true, em: false, code: false }, plain(". Budget stays.")],
    },
    { kind: "heading", level: 3, runs: [plain("Action items")] },
    {
      kind: "list",
      ordered: false,
      items: [
        { runs: [plain("Me: send the build")], task: false },
        { runs: [plain("Anna: book the room")], task: true },
        { runs: [plain("plain point")], task: null },
      ],
    },
    {
      kind: "list",
      ordered: true,
      items: [
        { runs: [plain("first")], task: null },
        { runs: [plain("second")], task: null },
      ],
    },
  ]);
});

// spec: summary R16
test("HTML, links and images stay text, and deep headings are the third level", () => {
  const evil = '<img src=x onerror="alert(1)"> [click](javascript:alert(1)) ![i](http://x/i.png)';
  assert.deepEqual(blocks(evil), [{
    kind: "paragraph",
    runs: [
      plain('<img src=x onerror="alert(1)"> '),
      { ...plain("[click](javascript:alert(1))"), literal: true },
      plain(" !"),
      { ...plain("[i](http://x/i.png)"), literal: true },
    ],
  }]);
  assert.deepEqual(blocks("###### Deep ##"), [{ kind: "heading", level: 3, runs: [plain("Deep")] }]);
  assert.deepEqual(blocks("#no space"), [{ kind: "paragraph", runs: [plain("#no space")] }]);
  assert.deepEqual(blocks(" \n\n "), []);
});

// spec: summary R16
test("inline marks: strong, emphasis and code; snake_case words stay whole", () => {
  assert.deepEqual(runs("a **b** *c* _d_ `e*f*` snake_case_name"), [
    plain("a "),
    { text: "b", strong: true, em: false, code: false },
    plain(" "),
    { text: "c", strong: false, em: true, code: false },
    plain(" "),
    { text: "d", strong: false, em: true, code: false },
    plain(" "),
    { text: "e*f*", strong: false, em: false, code: true },
    plain(" snake_case_name"),
  ]);
  assert.deepEqual(runs("2 * 3 * 4"), [plain("2 * 3 * 4")]);
});

// spec: summary R16
test("an answer's headings go one level under the page's heading, its highest first, none skipped, at most h6", () => {
  const shown = blocks(["## Summary", "text", "### Key points", "- a", "## Decisions"].join("\n"));
  const levels = (under: number) =>
    shown.flatMap((b) => (b.kind === "heading" ? [headingLevel(shown, b.level, under)] : []));
  assert.deepEqual(levels(3), [4, 5, 4]);
  assert.deepEqual(levels(2), [3, 4, 3]);
  // A level the answer skips is not skipped on the page.
  const gap = blocks("# Title\n### Deep");
  assert.deepEqual(
    gap.map((b) => (b.kind === "heading" ? headingLevel(gap, b.level, 4) : 0)),
    [5, 6],
  );
  // Never past h6.
  assert.equal(headingLevel(gap, 3, 5), 6);
});

// spec: summary R16 R22
test("links and images keep their text, without formatting, time buttons or call references", () => {
  const link = "[**plan** (0:44)](https://example.com/a(b(0:42, 1:24)))";
  const image = "[1](0:04)";
  assert.deepEqual(runs(`See ${link} !${image} (0:45)`), [
    plain("See "),
    { ...plain(link), literal: true },
    plain(" !"),
    { ...plain(image), literal: true },
    plain(" (0:45)"),
  ]);
  assert.deepEqual(runs("[`(0:12)`](incomplete"), [
    plain("["),
    { ...plain("(0:12)"), code: true },
    plain("](incomplete"),
  ]);
  assert.deepEqual(runs("`[1](0:04)`"), [{ ...plain("[1](0:04)"), code: true }]);
});
