// spec: setup R8
import assert from "node:assert/strict";
import { test } from "node:test";
import { actions, newest, progress } from "../src/lib/setup.ts";
import type { StepState, StepView } from "../src/lib/setup.ts";

const ALL: StepState[] = ["pending", "running", "waitingForUser", "done", "failed", "skipped"];

function step(id: string, state: StepState): StepView {
  return { id, state, reason: null, needsUser: false, progress: null };
}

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
