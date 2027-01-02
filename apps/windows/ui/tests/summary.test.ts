// The summary pages' state (docs/specs/summary.md R16).
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  type EngineView,
  type EnginesView,
  autoDestination,
  autoChoice,
  applyAutoChoice,
  autoSwitchOn,
  displayedKey,
  readKeyStatus,
  offersKeyPage,
  engineName,
  modelPreview,
  saveEngineFields,
  keepsFields,
  latestRead,
  type LocalView,
  localLine,
  sendsLine,
  whereLine,
  pickTemplate,
  startTemplate,
  templateName,
} from "../src/lib/summary.ts";
import providers from "../../../../shared/fixtures/summary/model-choices.json" with { type: "json" };
import templates from "../../../../shared/fixtures/summary/templates.json" with { type: "json" };
import { each, S } from "../src/lib/strings.ts";

// spec: summary R5 R12. The two compatible server choices have distinct names in each language.
test("local gateways can choose Responses without changing Chat Completions", () => {
  each(() => {
    assert.ok(engineName("responses").includes("Responses"));
    assert.ok(engineName("custom").includes("Chat Completions"));
    assert.notEqual(engineName("responses"), engineName("custom"));
  });
});

// spec: summary R5 R12 R16. A draft changes the preview before Save, without changing the saved engine.
test("each provider offers its own choices and previews the protocol for listed and typed names", () => {
  assert.deepEqual(providers.rules, ["R5", "R12", "R16"]);
  assert.deepEqual(providers.cases.map((row) => row.id), ["anthropic", "openai"]);
  for (const { id, ...options } of providers.cases) {
    const { base, choices, endpoint, other } = options;
    const original = { ...engine(id, base, false), model: "old", endpoint: other, modelOptions: options };
    for (const choice of choices) {
      assert.deepEqual(modelPreview(original, " " + base + "/ ", " " + choice + " "), { choices, endpoint });
    }
    assert.deepEqual(modelPreview(original, base, "old"), { choices, endpoint: other });
    for (const address of [base + "/proxy", "https://gateway.example.com/v1", "", base.replace("https:", "http:")]) {
      assert.deepEqual(modelPreview(original, address, choices[0]), { choices: [], endpoint: null });
    }
    const gateway = { ...original, baseUrl: "https://gateway.example.com", endpoint: "https://gateway.example.com/custom" };
    assert.deepEqual(modelPreview(gateway, gateway.baseUrl, choices[0]), { choices: [], endpoint: gateway.endpoint });
    assert.deepEqual(modelPreview(gateway, base, choices[1]), { choices, endpoint });
    assert.equal(original.model, "old");
    assert.equal(original.endpoint, other);
  }
});

// spec: summary R5 R7 R12 R16. Scheme and host case and an explicit HTTPS default port keep the same provider.
test("the model menu recognises the original authority but preserves the exact path and shown address", () => {
  for (const { id, ...options } of providers.cases) {
    const provider = { ...engine(id, options.base, false), modelOptions: options };
    const { base, choices } = options;
    for (const alias of [base.replace("api.", "API."), base.replace(".com", ".com:443")]) {
      const address = alias.replace("https:", "HTTPS:") + "/";
      const endpoint = alias + options.endpoint.slice(base.length);
      assert.deepEqual(modelPreview(provider, address, choices[0]), { choices, endpoint });
    }
    for (const other of [base.replace(".com", ".com:8443"), base + "/../v1", base + "/alternate", base.replace("api.", "x@api.")]) {
      assert.deepEqual(modelPreview(provider, other, choices[0]), { choices: [], endpoint: null });
    }
  }
  const { id, ...options } = providers.cases[1];
  const openai = { ...engine(id, options.base, false), modelOptions: options };
  assert.deepEqual(modelPreview(openai, options.base.replace("/v1", "/V1"), options.choices[0]), { choices: [], endpoint: null });
});

// spec: summary R9 R12. An unavailable store must not suggest the user has no saved key.
test("the key status distinguishes a pending read, unavailable, saved for this host and missing", () => {
  const remote = engine("custom", "https://service.example/v1", false);
  assert.equal(displayedKey(remote, remote.baseUrl), "reading");
  assert.equal(displayedKey({ ...remote, keySaved: null }, remote.baseUrl), "unavailable");
  assert.equal(displayedKey({ ...remote, keySaved: false }, remote.baseUrl), "none");
  remote.keySaved = true;
  assert.equal(displayedKey(remote, "https://service.example/another"), "saved");
  assert.equal(displayedKey(remote, "https://elsewhere.example/v1"), "none");
  assert.equal(displayedKey(remote, ""), "none");
});

// spec: summary R9 R12. The picker and each new view have their own lifetime while the OS waits.
test("a pending key lookup never blocks the picker or replaces a newer status", async () => {
  const earlier = engine("openai", "https://service.example/v1", false);
  const newer = { ...earlier };
  let release!: (saved: boolean) => void;
  const pending = readKeyStatus(earlier, (preset, address) => {
    assert.deepEqual([preset, address], [earlier.id, earlier.baseUrl]);
    return new Promise<boolean>((resolve) => { release = resolve; });
  });
  assert.equal(displayedKey(earlier, earlier.baseUrl), "reading");
  await readKeyStatus(newer, async () => false);
  release(true);
  await pending;
  assert.equal(displayedKey(newer, newer.baseUrl), "none");
  assert.equal(displayedKey(earlier, earlier.baseUrl), "saved");
  await readKeyStatus(newer, async () => { throw new Error(); });
  assert.equal(displayedKey(newer, newer.baseUrl), "unavailable");
  await readKeyStatus(newer, async () => null);
  assert.equal(displayedKey(newer, newer.baseUrl), "unavailable");
  let reads = 0;
  await readKeyStatus({ ...newer, onThisPc: true }, async () => { reads++; return false; });
  assert.equal(reads, 0);
});

// spec: summary R12 R13
test("offer the provider's key page only at its own address", () => {
  const provider = { ...engine("openai", "https://api.example.com/v1", false), keyPageHost: "api.example.com" };
  assert.ok(offersKeyPage(provider, provider.baseUrl));
  for (const address of ["", "invalid", "https://other.example.com/v1", "http://api.example.com/v1"]) {
    assert.ok(!offersKeyPage(provider, address));
  }
  assert.ok(!offersKeyPage(engine("custom", provider.baseUrl, false), provider.baseUrl));
});

// spec: summary R12 R13
test("save the shown address and model before a typed key, stop on failure and never clear a saved key with blanks", async () => {
  const provider = engine("openai", "https://api.example.com/v1", false);
  const calls: string[] = [];
  const send = async (name: string, args: Record<string, string>) => {
    calls.push(name);
    if (name === "summary_key_set") {
      assert.equal(args.baseUrl, changed);
      assert.equal(args.model, "new");
    }
  };
  const typed = crypto.randomUUID();
  const changed = "https://another.example.com/v1";
  await assert.rejects(saveEngineFields(provider, "  ", "new", typed, send));
  assert.equal(calls.length, 0, "a key without a destination cannot erase the previous address or key");
  assert.equal(await saveEngineFields(provider, changed, "new", typed, send), true);
  assert.deepEqual(calls, ["summary_engine_edit", "summary_key_set"]);
  calls.length = 0;
  assert.equal(await saveEngineFields(provider, provider.baseUrl, provider.model, "   ", send), false);
  assert.equal(await saveEngineFields({ ...provider, onThisPc: true }, changed, "new", typed, send), false);
  assert.equal(calls.length, 0);
  await assert.rejects(
    saveEngineFields(provider, changed, "new", typed, async (name) => {
      calls.push(name);
      throw new Error("save failed");
    }),
  );
  assert.deepEqual(calls, ["summary_engine_edit"]);
});

/** A load whose calls each answer, or fail, when the test says so. */
function loads() {
  const calls: { answer: (value: string) => void; fail: (error: string) => void }[] = [];
  const load = () =>
    new Promise<string>((resolve, reject) => {
      calls.push({ answer: resolve, fail: reject });
    });
  return { calls, load };
}

// spec: summary R16
test("an older read that answers after a newer one is dropped, so the page never goes back", async () => {
  const { calls, load } = loads();
  const read = latestRead(load);
  const first = read();
  const second = read();
  calls[1].answer("done");
  calls[0].answer("running");
  assert.equal(await second, "done");
  assert.equal(await first, null);
});

// spec: summary R16
test("an older read that fails after a newer one started is dropped too; the newest one's failure is kept", async () => {
  const { calls, load } = loads();
  const read = latestRead(load);
  const first = read();
  const second = read();
  calls[0].fail("old");
  calls[1].fail("new");
  assert.equal(await first, null);
  await assert.rejects(second, (e) => e === "new");
});

// spec: summary R16
test("a single read gives its answer", async () => {
  const { calls, load } = loads();
  const read = latestRead(load);
  const only = read();
  calls[0].answer("done");
  assert.equal(await only, "done");
});

// spec: summary R16 R20 collections R4
test("the template picker starts at the saved summary's template, else the collection's, else the default, else the first built-in", () => {
  for (const c of templates.starts) {
    const collection = "collection" in c ? (c.collection as string | null) : null;
    assert.equal(startTemplate(c.builtIn, c.custom, c.default, c.saved, collection), c.start, c.name);
  }
});

// spec: summary R19
test("the user's own templates go by the name they gave", () => {
  const own = [{ id: "custom-1", name: "Sales", instructions: "Notes" }];
  assert.equal(templateName("custom-1", own), "Sales");
  assert.equal(templateName("custom-2", own), "custom-2");
});

// spec: summary R16 R20
test("the picker follows the start until the user chooses, and keeps a choice until a newer summary or it is gone", () => {
  const fresh = { template: "general", chosen: false, pickedFrom: null };
  const saved = { template: "custom-1", createdMs: 5 };
  // The templates could not be read yet: a provisional start, made again once they are.
  const provisional = pickTemplate(fresh, saved, null, null);
  assert.deepEqual(provisional, { template: "general", chosen: false, pickedFrom: 5 });
  assert.equal(pickTemplate(provisional, saved, ["custom-1"], "general").template, "custom-1");
  // No summary yet: the default, once known.
  assert.equal(pickTemplate(fresh, null, ["custom-2"], "custom-2").template, "custom-2");
  // The user chooses Standup: a read of the same summary keeps it, templates read or not.
  const chosen = { template: "standup", chosen: true, pickedFrom: 5 };
  assert.equal(pickTemplate(chosen, saved, null, null).template, "standup");
  assert.equal(pickTemplate(chosen, saved, ["custom-1"], "custom-1").template, "standup");
  // A newer summary starts it again.
  const newer = pickTemplate(chosen, { template: "one-on-one", createdMs: 9 }, ["custom-1"], null);
  assert.deepEqual(newer, { template: "one-on-one", chosen: false, pickedFrom: 9 });
  // The user's template it names was deleted: back to the start.
  const mine = { template: "custom-1", chosen: true, pickedFrom: 5 };
  assert.equal(pickTemplate(mine, saved, ["custom-1"], null).template, "custom-1");
  assert.equal(pickTemplate(mine, { template: "standup", createdMs: 5 }, [], null).template, "standup");
});

/** An engine as `summary_engines` gives it, at `baseUrl`, writing by itself or not. */
function engine(id: string, baseUrl: string, auto: boolean): EngineView {
  return {
    id,
    protocol: "openai",
    baseUrl,
    model: "m",
    keyNeeded: false,
    endpoint: `${baseUrl}/chat/completions`,
    auto,
    autoWhenSaved: auto,
    onThisPc: false,
  };
}

// spec: summary R25
test("the automatic switch names and checks only the saved address and model, even while off", () => {
  const base = "https://llm.example.org/v1";
  const draft = "http://localhost:11434/v1";
  for (const on of [true, false]) {
    const cloud = engine("litellm", base, !on);
    // A changed path or an invalid draft never hides the saved destination.
    for (const shown of [base, " https://llm.example.org/v2 ", "not a url"]) {
      assert.deepEqual(autoDestination(cloud, shown), { saved: "llm.example.org", unsaved: null });
    }
    assert.deepEqual(autoDestination(cloud, draft), { saved: "llm.example.org", unsaved: "localhost:11434" });
    assert.deepEqual(autoChoice(cloud, on), { id: "litellm", on, expectedBaseUrl: base, expectedModel: "m" });
  }
  // With no saved address, there is no destination to enable yet.
  const blank = { ...engine("custom", "", false), endpoint: null };
  assert.deepEqual(autoDestination(blank, draft), { saved: null, unsaved: null });
});

// spec: summary R25
test("a saved switch stays visible through a failed refresh, and an empty server only has a preference", () => {
  const empty = { ...engine("custom", "", false), endpoint: null, autoWhenSaved: true };
  assert.ok(autoSwitchOn(empty) && !empty.auto);
  for (const on of [false, true]) {
    applyAutoChoice(empty, empty, on);
    assert.equal(autoSwitchOn(empty), on);
    assert.equal(empty.auto, false);
  }
  const saved = engine("custom", "https://old.example.org", true);
  const current = { ...saved };
  applyAutoChoice(current, saved, false);
  assert.equal(autoSwitchOn(current), false);
  for (const changed of [{ model: "other" }, { id: "ollama" }, { baseUrl: "https://new.example.org" }]) {
    applyAutoChoice(current, { ...saved, ...changed }, true);
    assert.equal(autoSwitchOn(current), false);
  }
});

// spec: summary R16 R26
test("a read keeps the fields typed only while it shows the engine they were typed for", () => {
  const view = (chosen: string | null): EnginesView => ({
    chosen,
    engines: [engine("ollama", "http://localhost:11434/v1", true), engine("litellm", "https://llm.example.org/v1", false)],
    autoPaused: null,
  });
  assert.equal(keepsFields(view("ollama"), view("ollama"), true), true, "a pause heard: the same engine");
  assert.equal(keepsFields(view("ollama"), view("ollama"), false), false, "an action's read fills them");
  // Another engine chosen meanwhile, its own read overtaken by the pause's: its fields are filled.
  assert.equal(keepsFields(view("ollama"), view("litellm"), true), false);
  assert.equal(keepsFields(null, view("ollama"), true), false, "the first read fills them");
});

// spec: summary R30
test("with no engine the note offers Use On this PC once its file is in place, its progress while it downloads, else why not", () => {
  const local = (over: Partial<LocalView>): LocalView => ({
    sentence: "s",
    percent: null,
    remove: false,
    download: false,
    anyway: null,
    offer: null,
    unfit: false,
    ready: false,
    ...over,
  });
  const here = { ...engine("delia", "http://127.0.0.1/v1", true), onThisPc: true };
  const other = engine("ollama", "http://localhost:11434/v1", true);
  assert.equal(localLine(local({ offer: "use" }), undefined), "use");
  assert.equal(localLine(local({ percent: 40, remove: true }), undefined), "progress");
  assert.equal(localLine(local({ unfit: true }), undefined), "unfit");
  assert.equal(localLine(local({ offer: "downloadAndUse", download: true }), undefined), null, "Settings says the rest");
  assert.equal(localLine(null, undefined), null);
  // On this PC chosen before its file is there: the note shows how far its download is, and nothing else.
  assert.equal(localLine(local({ percent: 40, remove: true }), here), "progress");
  assert.equal(localLine(local({ unfit: true }), here), null);
  // Another engine writes: the download is not the note's business.
  assert.equal(localLine(local({ percent: 40, remove: true, offer: "downloadAndUse" }), other), null);
  assert.equal(localLine(local({ offer: "use" }), other), null);
});

// spec: summary R29 R30, ask R3 R6
test("a click's line names On this PC as staying on this PC, its download while it runs, else the host or a choice", () => {
  const local = (percent: number | null, ready = percent === null): LocalView => ({
    sentence: "s",
    percent,
    remove: percent !== null,
    download: false,
    anyway: null,
    offer: null,
    unfit: false,
    ready,
  });
  const here = { ...engine("delia", "http://127.0.0.1/v1", true), onThisPc: true };
  const other = engine("ollama", "http://localhost:11434/v1", true);
  const noAddress = { ...engine("custom", "", true), endpoint: null };
  assert.equal(whereLine(here, null), "here", "never the loopback address");
  assert.equal(whereLine(here, local(null)), "here");
  assert.equal(whereLine(here, local(40)), "progress", "chosen, while its file downloads");
  assert.equal(whereLine(undefined, local(40)), "progress", "no engine yet, while it downloads");
  assert.equal(whereLine(undefined, local(null)), "choose");
  assert.equal(whereLine(undefined, null), "choose");
  assert.equal(whereLine(other, local(40)), "host", "another engine writes meanwhile");
  assert.equal(whereLine(other, null), "host");
  assert.equal(whereLine(noAddress, null), "choose");
  // On this PC chosen while its file is not there and no download runs (it waits for the cost, failed, was removed or
  // cannot fit): the page says why, as Settings does, and sends nothing.
  assert.equal(whereLine(here, local(null, false)), "missing");
  assert.equal(whereLine(other, local(null, false)), "host", "another engine writes all the same");
  assert.equal(whereLine(undefined, local(null, false)), "choose");
});

// spec: summary R29, ask R3 R5 R6
test("the note, Ask and Brief name On this PC as staying on this PC, never its address, and another engine's host", () => {
  const kinds = [
    { kind: "summary" },
    { kind: "ask", calls: 3 },
    { kind: "askCall", withoutTranscript: false },
    { kind: "brief", calls: 3 },
  ] as const;
  const here = [S.summaryOnThisPc(), S.askOnThisPcChosen("3"), S.askCallOnThisPc(), S.briefOnThisPc("3")];
  const there = [
    S.summarySends("llm.example.org"),
    S.askSendsChosen("3", "llm.example.org"),
    S.askCallSends("llm.example.org"),
    S.briefSends("3", "llm.example.org"),
  ];
  kinds.forEach((destination, i) => {
    const words = sendsLine("here", "127.0.0.1", destination);
    assert.equal(words, here[i]);
    assert.ok(!words.includes("127.0.0.1"), words);
    assert.match(words, /nothing (about your calls )?is sent anywhere/);
    assert.equal(sendsLine("host", "llm.example.org", destination), there[i]);
  });
});

// spec: ask R6. The call id stays the same when only its summary fits.
test("the one-call preview says when the transcript is left out, on this PC and on the named host", () => {
  const preview = { kind: "askCall", withoutTranscript: true } as const;
  const here = each(() => sendsLine("here", "127.0.0.1", preview));
  const there = each(() => sendsLine("host", "llm.example.org", preview));
  [/without (?:its |the )?transcript/i, /без расшифровки/i, /sin la transcripción/i].forEach((expected, i) => {
    assert.match(there[i], expected);
    assert.match(there[i], /llm\.example\.org/);
    assert.match(here[i], expected);
    assert.doesNotMatch(here[i], /127\.0\.0\.1/);
  });
});
