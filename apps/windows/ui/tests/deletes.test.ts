// Delete with an Undo notice (docs/specs/note.md R17): the pending deletes, with a fake timer.
import { test } from "node:test";
import assert from "node:assert/strict";
import { deletes, type DeletesView } from "../src/lib/deletes.ts";

/** The window's deletes with a timer the test fires, the moves asked for and the last view. */
function harness(failing: string[] = []) {
  const runs = new Set<() => void>();
  let started = 0;
  const trashed: string[] = [];
  let view: DeletesView | null = null;
  const window = deletes({
    ms: 6000,
    trash: async (id) => {
      if (failing.includes(id)) {
        throw `could not move ${id}`;
      }
      trashed.push(id);
    },
    start: (run, ms) => {
      assert.equal(ms, 6000);
      started++;
      runs.add(run);
      return () => runs.delete(run);
    },
    changed: (next) => (view = next),
  });
  return {
    window,
    trashed,
    view: () => view!,
    running: () => runs.size,
    started: () => started,
    fire: () => {
      const due = [...runs];
      runs.clear();
      due.forEach((run) => run());
    },
  };
}

const moved = () => new Promise((resolve) => setTimeout(resolve, 0));

// spec: note R17
test("a deleted note leaves the list at once and goes to the Recycle Bin only when its notice ends", async () => {
  const h = harness();
  assert.equal(h.running(), 0, "no timer while no notice shows");
  h.window.remove(["a", "b"]);
  assert.deepEqual([...h.view().hidden], ["a", "b"]);
  assert.deepEqual(h.view().notice, ["a", "b"], "one notice for all");
  await moved();
  assert.deepEqual(h.trashed, [], "nothing moves while the notice shows");
  h.fire();
  await moved();
  assert.deepEqual(h.trashed, ["a", "b"], "each in turn");
  assert.equal(h.view().notice, null);
  assert.deepEqual([...h.view().hidden], ["a", "b"], "moved notes stay out of the list");
  assert.equal(h.running(), 0, "no timer once the notice ended");
});

// spec: note R17
test("Undo puts the notes back, moves nothing and runs the delete's way back", async () => {
  const h = harness();
  let back = 0;
  h.window.remove(["a"], () => back++);
  assert.deepEqual(h.window.undo(), ["a"]);
  assert.deepEqual([...h.view().hidden], []);
  assert.equal(h.view().notice, null);
  assert.equal(back, 1);
  assert.equal(h.running(), 0);
  h.fire();
  await moved();
  assert.deepEqual(h.trashed, []);
  assert.deepEqual(h.window.undo(), [], "no notice, nothing to undo");
  assert.equal(back, 1);
});

// spec: note R17
test("a close of the window or a quit during the notice moves nothing, and no delete after it does", async () => {
  const h = harness();
  h.window.remove(["a"]);
  h.window.drop();
  assert.equal(h.running(), 0, "the timer is gone");
  assert.equal(h.view().notice, null);
  assert.deepEqual([...h.view().hidden], [], "the note stays");
  h.fire();
  await moved();
  h.window.remove(["b"]);
  assert.equal(h.running(), 0);
  await moved();
  assert.deepEqual(h.trashed, [], "nothing moved");
});

// spec: note R17
test("a delete while the notice shows joins it: its time starts again and one Undo puts them all back", async () => {
  const h = harness();
  const backs: string[] = [];
  h.window.remove(["a"], () => backs.push("a"));
  h.window.remove(["a"]);
  assert.equal(h.started(), 1, "the same note again changes nothing");
  h.window.remove(["b", "a"], () => backs.push("b"));
  assert.deepEqual(h.view().notice, ["a", "b"], "one notice for both");
  assert.equal(h.started(), 2, "the whole time again");
  assert.equal(h.running(), 1, "one timer");
  await moved();
  assert.deepEqual(h.trashed, [], "nothing moved");
  assert.deepEqual(h.window.undo(), ["a", "b"]);
  assert.deepEqual([...h.view().hidden], []);
  assert.deepEqual(backs, ["b", "a"], "each delete's way back, the last first");
  h.window.remove(["c"]);
  h.window.remove(["d"]);
  h.fire();
  await moved();
  assert.deepEqual(h.trashed, ["c", "d"], "all of the notice when it ends");
});

// spec: note R17
test("the notice stays while the pointer or the focus is on it, and its time starts again on release", () => {
  const h = harness();
  h.window.hold(true);
  assert.equal(h.running(), 0, "holding with no notice starts nothing");
  h.window.remove(["a"]);
  assert.equal(h.running(), 0, "held from the start");
  h.window.hold(false);
  assert.equal(h.running(), 1);
  h.window.hold(false);
  assert.equal(h.started(), 1, "a release that changes nothing restarts nothing");
  h.window.hold(true);
  assert.equal(h.running(), 0);
  h.window.hold(false);
  assert.equal(h.started(), 2, "the whole time again");
});

// spec: note R17
test("a move that fails puts its note and the ones after it back, and says why, until Close or the next delete", async () => {
  const h = harness(["b"]);
  h.window.remove(["a", "b", "e"]);
  h.fire();
  await moved();
  assert.deepEqual(h.trashed, ["a"], "none after the one that failed moves");
  assert.deepEqual([...h.view().hidden], ["a"], "b and e are back in the list");
  assert.deepEqual(h.view().failed, { id: "b", text: "could not move b" });
  h.window.dismiss();
  assert.equal(h.view().failed, null);
  h.fire();
  h.window.remove(["c"]);
  h.fire();
  await moved();
  h.window.remove(["b"]);
  h.fire();
  await moved();
  assert.deepEqual(h.view().failed, { id: "b", text: "could not move b" });
  h.window.remove(["d"]);
  assert.equal(h.view().failed, null, "the next delete clears it");
});
