// The microphone's card, its Record wording and its checks when Delia becomes active (docs/specs/setup.md R20).
import { test } from "node:test";
import assert from "node:assert/strict";
import { followPermissions, showsMicCard, sourceState } from "../src/lib/permissions.ts";
import { actions, type StepState, type StepView } from "../src/lib/setup.ts";
import type { SourceStatusView } from "../src/lib/note-file.ts";
import { S } from "../src/lib/strings.ts";

const settle = () => new Promise((resolve) => setImmediate(resolve));

/** A read the test answers when it wants. */
function reads() {
  const calls: ((denied: boolean) => void)[] = [];
  const read = () => new Promise<boolean>((resolve) => calls.push(resolve));
  return { calls, read };
}

/** A stand-in for the window's focus event. */
function focus() {
  const heard = new Set<() => void>();
  return {
    subscribe: (handler: () => void) => {
      heard.add(handler);
      return () => heard.delete(handler);
    },
    fire: () => heard.forEach((handler) => handler()),
    count: () => heard.size,
  };
}

// spec: setup R20
test("the card shows on Home and Notes only while access is off and no recording runs", () => {
  assert.equal(showsMicCard(true, null), true);
  assert.equal(showsMicCard(true, "1762070400000"), false, "while recording, the microphone's line says it instead");
  assert.equal(showsMicCard(false, null), false);
  assert.equal(showsMicCard(false, "1762070400000"), false);
});

// spec: setup R20
test("while recording, a microphone that is off by the user's choice is not called not connected", () => {
  const source = (kind: "microphone" | "system", connected: boolean): SourceStatusView => ({
    kind,
    connected,
    device: "Headset",
    level: 0,
    warnings: [],
  });
  assert.equal(sourceState(source("microphone", false), true), S.recordSourceDenied());
  assert.equal(sourceState(source("microphone", false), false), S.recordSourceOff());
  assert.equal(sourceState(source("microphone", true), true), "Headset", "a microphone that opens shows its device");
  assert.equal(sourceState(source("system", false), true), S.recordSourceOff(), "the computer's sound needs no permission");
  assert.equal(sourceState(source("system", true), true), "Headset");
});

// spec: setup R20
test("a microphone test failed while access is off offers the settings and Skip, never Retry", () => {
  const step = (id: string, state: StepState): StepView => ({
    id,
    state,
    reason: null,
    needsUser: false,
    progress: null,
  });
  assert.deepEqual(actions(step("mic-test", "failed"), true), ["openMicSettings", "skip"]);
  assert.deepEqual(actions(step("mic-test", "failed"), false), ["retry", "skip"], "a failure with access on retries");
  assert.deepEqual(actions(step("mic-test", "failed")), ["retry", "skip"]);
  assert.deepEqual(actions(step("system-audio-test", "failed"), true), ["retry", "skip"]);
  // A test done before access was turned off stays done (R20), with Run again as before.
  assert.deepEqual(actions(step("mic-test", "done"), true), ["runAgain"]);
  assert.deepEqual(actions(step("mic-test", "running"), true), []);
});

// spec: setup R20
test("access is read when the window starts and again each time it gets the focus, never by itself", async () => {
  const { calls, read } = reads();
  const window = focus();
  const shown: boolean[] = [];
  const stop = followPermissions(read, window.subscribe, (denied) => shown.push(denied));
  assert.equal(calls.length, 1, "one read at once");
  calls[0](true);
  await settle();
  assert.deepEqual(shown, [true]);
  // No timer: time passing reads nothing.
  await new Promise((resolve) => setTimeout(resolve, 50));
  assert.equal(calls.length, 1);
  // The user turns it on in Windows Settings and comes back.
  window.fire();
  assert.equal(calls.length, 2);
  calls[1](false);
  await settle();
  assert.deepEqual(shown, [true, false], "the card goes");
  stop();
  assert.equal(window.count(), 0, "stop no longer listens");
  window.fire();
  assert.equal(calls.length, 2);
});

// spec: setup R20
test("an older read that lands last never replaces a newer one, and a failed read keeps what is shown", async () => {
  const { calls, read } = reads();
  const window = focus();
  const shown: boolean[] = [];
  followPermissions(read, window.subscribe, (denied) => shown.push(denied));
  window.fire();
  calls[1](false);
  await settle();
  calls[0](true);
  await settle();
  assert.deepEqual(shown, [false]);
  const failing = followPermissions(
    () => Promise.reject(new Error("the shell went away")),
    window.subscribe,
    (denied) => shown.push(denied),
  );
  await settle();
  assert.deepEqual(shown, [false]);
  failing();
});
