// Spec: docs/specs/ask.md R3, R5, R6
import { test } from "node:test";
import assert from "node:assert/strict";
import { questions, type QuestionTurn } from "../src/lib/questions.ts";

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason: unknown) => void;
  const promise = new Promise<T>((yes, no) => {
    resolve = yes;
    reject = no;
  });
  return { resolve, reject, promise };
}

// spec: ask R6
test("leaving a question waiting for edits sends nothing, even if the save later fails", async () => {
  const begin = questions(1, async () => assert.fail("not sent"));
  for (const fail of [false, true]) {
    const saved = deferred<void>();
    const run = begin(3);
    const got = run.send(saved.promise, async () => assert.fail("page left"));
    await run.cancel();
    if (fail) saved.reject(new Error("the call was moved"));
    else saved.resolve();
    assert.equal(await got, undefined);
  }
});

// spec: ask R3 R5
test("a closed brief drops its late answer and the next page sends once Cancel reaches the shell", async () => {
  const stopped: QuestionTurn[] = [];
  const cancel = deferred<void>();
  const begin = questions(8, async (turn) => {
    stopped.push(turn);
    await cancel.promise;
  });
  const sent = deferred<QuestionTurn>();
  const answer = deferred<string>();
  const first = begin(3);
  const old = first.send(null, (turn) => {
    sent.resolve(turn);
    return answer.promise;
  });
  const turn = await sent.promise;
  const stopping = first.cancel();
  const next = begin(3);
  let asked = false;
  const request = next.send(null, async (fresh) => {
    asked = true;
    assert.equal(fresh.window, 8);
    assert.ok(fresh.number > turn.number);
    return "new";
  });
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(asked, false);
  cancel.resolve();
  await stopping;
  assert.equal(await request, "new");
  await first.cancel();
  answer.resolve("previous");
  assert.equal(await old, undefined);
  await next.cancel();
  assert.deepEqual(stopped, [{ window: 8, pageLoad: 3, number: 1 }]);
});

// spec: ask R3 R6
test("a cancelled question drops its connection error, a current one reports a failed save or request", async () => {
  const begin = questions(2, async () => {});
  const sent = deferred<void>();
  const reply = deferred<string>();
  const run = begin(3);
  const pending = run.send(null, () => {
    sent.resolve();
    return reply.promise;
  });
  await sent.promise;
  await run.cancel();
  reply.reject(new Error("closed"));
  assert.equal(await pending, undefined);
  await assert.rejects(begin(3).send(Promise.reject(new Error("save")), async () => "no"), /save/);
  await assert.rejects(begin(3).send(null, async () => { throw new Error("offline"); }), /offline/);
});
