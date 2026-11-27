// spec: setup R8
import assert from "node:assert/strict";
import { test } from "node:test";
import { actions, failed, newest, progress, shownState, summary } from "../src/lib/setup.ts";
import type { StepState, StepView } from "../src/lib/setup.ts";

const ALL: StepState[] = ["pending", "running", "waitingForUser", "done", "failed", "skipped"];

function step(id: string, state: StepState): StepView {
  return { id, state, reason: null, needsUser: false, progress: null };
}

// spec: setup R13
test("the progress summary shows until setup is complete, then Ready until the next launch", () => {
  const running = [step("a", "done"), step("b", "running")];
  const finished = [step("a", "done"), step("b", "skipped")];
  // A launch before setup was complete: the summary, then Ready once it completes.
  assert.deepEqual(summary(running, false), { kind: "progress", done: 1, total: 2 });
  assert.deepEqual(summary(finished, false), { kind: "ready" });
  // The next launch, setup complete: nothing, ever again.
  assert.equal(summary(finished, true), null);
  // A step run again later shows its progress, and its end shows no Ready.
  assert.deepEqual(summary(running, true), { kind: "progress", done: 1, total: 2 });
  // Before the window has the steps, it shows nothing rather than a false Ready.
  assert.equal(summary([], false), null);
});

// spec: setup R14
test("Settings' Setup opens by itself only while a step has failed", () => {
  assert.equal(failed([step("a", "done"), step("b", "failed")]), true);
  for (const state of ["pending", "running", "waitingForUser", "done", "skipped"] as const) {
    assert.equal(failed([step("a", "done"), step("b", state)]), false, state);
  }
  assert.equal(failed([]), false);
});

test("progress counts done and skipped steps", () => {
  const steps = ALL.map((state, i) => step(`s${i}`, state));
  assert.deepEqual(progress(steps), { done: 2, total: 6, complete: false });
});

test("progress is complete only when every step is done or skipped", () => {
  assert.deepEqual(progress([step("a", "done"), step("b", "skipped")]), { done: 2, total: 2, complete: true });
  for (const state of ["pending", "running", "waitingForUser", "failed"] as const) {
    assert.equal(progress([step("a", "done"), step("b", state)]).complete, false, state);
  }
});

test("actions offer retry and skip on a failure, skip on a card and run again on a finished step", () => {
  const expected: Record<StepState, string[]> = {
    pending: [],
    running: [],
    waitingForUser: ["skip"],
    done: ["runAgain"],
    failed: ["retry", "skip"],
    skipped: ["runAgain"],
  };
  for (const state of ALL) {
    assert.deepEqual(actions(step("a", state)), expected[state], state);
  }
});

test("the step list with the higher number wins, and setup_view() only fills in before the first event", () => {
  const view = { seq: 0, steps: [step("a", "pending")] };
  const running = { seq: 1, steps: [step("a", "running")] };
  const done = { seq: 2, steps: [step("a", "done")] };
  assert.equal(newest(null, view), view);
  assert.equal(newest(view, running), running);
  assert.equal(newest(running, done), done);
  assert.equal(newest(done, running), done, "an older event that arrives late is ignored");
  assert.equal(newest(running, view), running, "setup_view() never replaces an event");
});

// spec: speech R12, setup R14
test("the engine's done step shows the download of the set that replaces its earlier one, and setup stays complete", () => {
  const updating = { ...step("model-parakeet", "done"), progress: 0.42 };
  assert.equal(shownState(updating), "running");
  assert.deepEqual(actions(updating), [], "no Run again while its set downloads");
  assert.deepEqual(progress([step("a", "done"), updating]), { done: 2, total: 2, complete: true });
  assert.equal(summary([step("a", "done"), updating], true), null, "Home says nothing of it");
  assert.equal(shownState(step("model-parakeet", "done")), "done");
  for (const state of ALL) {
    assert.equal(shownState(step("a", state)), state, state);
  }
});
