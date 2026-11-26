// The Notes page's search and filters (docs/specs/search.md R2), and the sidebar's search (R3).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { EMPTY, SEARCH, active, filtersSet, ranked, readsAsQuestion, reconcilePerson, shown, tooLong } from "../src/lib/search.ts";

const sidebar = JSON.parse(
  readFileSync(new URL("../../../../shared/fixtures/search/sidebar.json", import.meta.url), { encoding: "utf-8" }),
) as { questions: { text: string; question: boolean }[] };

// spec: search R2
test("the list is narrowed while a word, a person or a day is set", () => {
  assert.equal(active(EMPTY), false);
  assert.equal(active({ ...EMPTY, query: "   " }), false, "white space is no word");
  assert.equal(active({ ...EMPTY, query: "ship" }), true);
  assert.equal(active({ ...EMPTY, person: "Ana Ruiz" }), true);
  assert.equal(active({ ...EMPTY, from: "2026-11-17" }), true);
  assert.equal(active({ ...EMPTY, to: "2026-11-17" }), true);
});

// spec: search R2
test("a query over the limit is not run, counted in characters", () => {
  assert.equal(tooLong("ё".repeat(SEARCH.queryMaxChars)), false);
  assert.equal(tooLong("ё".repeat(SEARCH.queryMaxChars + 1)), true);
});

// spec: search R2
test("the list shows the hits in their order, with their snippets, and drops a note it no longer has", () => {
  const notes = [
    { id: "3", title: "C" },
    { id: "2", title: "B" },
    { id: "1", title: "A" },
  ];
  const hits = [
    { id: "3", rank: 2, snippet: { in: "transcript", text: "Me: ship it" } },
    { id: "9", rank: 2, snippet: null },
    { id: "1", rank: 2, snippet: null },
  ];
  assert.deepEqual(shown(notes, hits), [
    { id: "3", title: "C", snippet: "Me: ship it" },
    { id: "1", title: "A", snippet: null },
  ]);
});

// spec: search R2
test("the person picked follows the list's spelling of them, and goes when they are in no call", () => {
  assert.equal(reconcilePerson("Ana", ["ANA", "Bob"]), "ANA");
  assert.equal(reconcilePerson("Пётр", ["Петр"]), "Петр");
  assert.equal(reconcilePerson("Ana", ["Bob"]), "");
  assert.equal(reconcilePerson("", ["Bob"]), "");
});

// spec: search R3
test("Filters counts the person, the collection and each day set, never the words in the box", () => {
  assert.equal(filtersSet(EMPTY, ""), 0);
  assert.equal(filtersSet({ ...EMPTY, query: "budget" }, ""), 0, "the search box is not a filter");
  assert.equal(filtersSet({ ...EMPTY, person: "Anna Petrova" }, ""), 1);
  assert.equal(filtersSet({ ...EMPTY, from: "2025-11-01" }, ""), 1);
  assert.equal(filtersSet({ ...EMPTY, from: "2025-11-01", to: "2025-11-30" }, ""), 2);
  assert.equal(filtersSet(EMPTY, "c1"), 1, "a collection is a filter");
  assert.equal(filtersSet({ query: "budget", person: "Anna Petrova", from: "2025-11-01", to: "2025-11-30" }, "c1"), 4);
});

// spec: search R3
test("the sidebar offers Ask first for a text that reads as a question", () => {
  assert.ok(sidebar.questions.length > 0);
  for (const { text, question } of sidebar.questions) {
    assert.equal(readsAsQuestion(text), question, JSON.stringify(text));
  }
});

// spec: search R3
test("the sidebar's results put title matches first, then people and the collection, then the rest, each newest first", () => {
  const notes = ["5", "4", "3", "2", "1"].map((id) => ({ id, title: `Call ${id}` }));
  const hits = [
    { id: "5", rank: 2, snippet: { in: "transcript", text: "Me: ship it" } },
    { id: "4", rank: 0, snippet: { in: "title", text: "Call 4" } },
    { id: "9", rank: 0, snippet: { in: "title", text: "Gone" } },
    { id: "3", rank: 1, snippet: { in: "summary", text: "- Ship" } },
    { id: "2", rank: 0, snippet: { in: "title", text: "Call 2" } },
    { id: "1", rank: 2, snippet: null },
  ];
  assert.deepEqual(
    ranked(notes, hits).map((n) => [n.id, n.snippet]),
    [
      ["4", null],
      ["2", null],
      ["3", "- Ship"],
      ["5", "Me: ship it"],
      ["1", null],
    ],
    "a title's snippet is not shown again under it, and a note the list no longer has is left out",
  );
  const many = Array.from({ length: SEARCH.flyoutResults + 3 }, (_, i) => ({ id: String(i), title: "x" }));
  assert.equal(ranked(many, many.map((n) => ({ id: n.id, rank: 2, snippet: null }))).length, SEARCH.flyoutResults);
});
