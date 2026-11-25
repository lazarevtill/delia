// The Notes page's search and filters (docs/specs/search.md R2).
import { test } from "node:test";
import assert from "node:assert/strict";
import { EMPTY, SEARCH, active, filtersSet, reconcilePerson, shown, tooLong } from "../src/lib/search.ts";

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
    { id: "3", snippet: { in: "transcript", text: "Me: ship it" } },
    { id: "9", snippet: null },
    { id: "1", snippet: null },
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
