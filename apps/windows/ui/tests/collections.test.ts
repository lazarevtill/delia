// The user's collections on the Notes page and in the summary picker (docs/specs/collections.md R4, R5).
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  collectionOf,
  collectionTemplate,
  counts,
  inCollection,
  keptDraft,
  keptFilter,
  type CollectionsView,
} from "../src/lib/collections.ts";

const view: CollectionsView = {
  collections: [
    { id: "collection-1", name: "Sales", template: "custom-2", rules: [] },
    { id: "collection-2", name: "Hiring", template: null, rules: [] },
  ],
  notes: { "1": "collection-1", "2": null, "3": "collection-9" },
  newer: false,
};
const notes = [{ id: "1" }, { id: "2" }, { id: "3" }, { id: "4" }];

// spec: collections R5
test("a note is in the collection the file names, while that collection is there", () => {
  assert.equal(collectionOf(view, "1")?.name, "Sales");
  assert.equal(collectionOf(view, "2"), null, "sorted into none");
  assert.equal(collectionOf(view, "3"), null, "a collection that is gone");
  assert.equal(collectionOf(view, "4"), null, "never sorted");
});

// spec: collections R5
test("the collection filter leaves that collection's notes, and a gone one shows all again", () => {
  assert.deepEqual(inCollection(notes, view, "collection-1"), [{ id: "1" }]);
  assert.deepEqual(inCollection(notes, view, ""), notes);
  assert.equal(keptFilter(view, "collection-2"), "collection-2");
  assert.equal(keptFilter(view, "collection-9"), "");
});

// spec: collections R5
test("the sidebar counts each collection's notes among the notes the window lists", () => {
  assert.deepEqual(counts(notes, view), { "collection-1": 1, "collection-2": 0 });
  assert.deepEqual(counts([], view), { "collection-1": 0, "collection-2": 0 });
});

// spec: collections R4
test("a note's collection gives its summary's template", () => {
  assert.equal(collectionTemplate(view, "1"), "custom-2");
  assert.equal(collectionTemplate(view, "2"), null);
  assert.equal(collectionTemplate(null, "1"), null);
});

// spec: collections R1
test("a read keeps what is typed and not saved, and takes what is saved for a field left alone", () => {
  // Typed and not saved: kept, whatever was saved meanwhile.
  assert.equal(keptDraft("Deals", "Sales", "Sales"), "Deals");
  // Left alone: what is saved now.
  assert.equal(keptDraft("Sales", "Sales", "Customers"), "Customers");
  assert.equal(keptDraft(undefined, undefined, "Sales"), "Sales");
  const rule = [{ kind: "title", text: "demo" }];
  assert.deepEqual(keptDraft([{ kind: "title", text: "demo" }], rule, []), []);
  assert.deepEqual(keptDraft([{ kind: "title", text: "deal" }], rule, rule), [{ kind: "title", text: "deal" }]);
});
