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
test("an older read that lands last never replaces a newer one", async () => {
  const { calls, read } = reads();
  const shown: string[] = [];
  const login = await followLogin(read, async () => () => {}, (state) => shown.push(state), () => {});
  login.refresh(); // the window got the focus back
  calls[1]("on");
  await settle();
  calls[0]("off");
  await settle();
  assert.deepEqual(shown, ["on"]);
});

// spec: setup R19
test("the switch shows what Windows has after its change, whatever was read during it", async () => {
  const { calls, read } = reads();
  const shown: string[] = [];
  const errors: string[] = [];
  const login = await followLogin(read, async () => () => {}, (state) => shown.push(state), (e) => errors.push(e));
  calls[0]("on");
  await settle();
  // The user turns it off; the window gets the focus back while the change waits.
  let done: () => void = () => {};
  const changing = login.change(() => new Promise<void>((resolve) => (done = resolve)));
  login.refresh();
  calls[1]("on");
  done();
  await settle();
  assert.equal(calls.length, 3, "a read after the change");
  calls[2]("off");
  await changing;
  assert.deepEqual(shown, ["on", "on", "off"]);

  // A change that fails says why, and still reads what Windows has.
  const failing = login.change(async () => {
    throw "The setting could not be saved.";
  });
  await settle();
  calls[3]("off");
  await failing;
  assert.deepEqual(errors, ["The setting could not be saved."]);
  assert.equal(shown.at(-1), "off");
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
