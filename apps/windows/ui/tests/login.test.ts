// The Settings switch's reads of launch at login (docs/specs/setup.md R19).
import { test } from "node:test";
import assert from "node:assert/strict";
import { followLogin } from "../src/lib/login.ts";

/** A read the test answers when it wants. */
function reads() {
  const calls: ((state: string) => void)[] = [];
  const read = () => new Promise<string>((resolve) => calls.push(resolve));
  return { calls, read };
}

const settle = () => new Promise((resolve) => setImmediate(resolve));

// spec: setup R19
test("the switch listens before it reads, so a registration while the page opens is not missed", async () => {
  const { calls, read } = reads();
  let heard: (() => void) | null = null;
  let subscribed: () => void = () => {};
  const subscribe = (handler: () => void) =>
    new Promise<() => void>((resolve) => {
      heard = handler;
      subscribed = () => resolve(() => (heard = null));
    });
  const shown: string[] = [];
  const following = followLogin(read, subscribe, (state) => shown.push(state), () => {});
  await settle();
  assert.equal(calls.length, 0, "no read before the listener is in place");
  subscribed();
  await following;
  assert.equal(calls.length, 1);
  // Setup registers Delia while the first read is on its way: the event asks again.
  heard!();
  calls[0]("off");
  calls[1]("on");
  await settle();
  assert.deepEqual(shown, ["on"], "the read the registration asked for wins");
});

// spec: setup R19
test("an older read that lands last never replaces a newer one, the switch's own answer included", async () => {
  const { calls, read } = reads();
  const shown: string[] = [];
  const login = await followLogin(read, async () => () => {}, (state) => shown.push(state), () => {});
  login.refresh(); // the window got the focus back
  let answer: (state: string) => void = () => {};
  const switched = login.run(() => new Promise((resolve) => (answer = resolve)));
  answer("on");
  await switched;
  calls[1]("off");
  calls[0]("off");
  await settle();
  assert.deepEqual(shown, ["on"]);
});

// spec: setup R19
test("a read that fails says why, and stopping removes the listener", async () => {
  let stopped = false;
  const errors: string[] = [];
  const login = await followLogin(
    async () => {
      throw "The registry could not be read.";
    },
    async () => () => (stopped = true),
    () => {},
    (error) => errors.push(error),
  );
  await settle();
  assert.deepEqual(errors, ["The registry could not be read."]);
  login.stop();
  assert.ok(stopped);
});
