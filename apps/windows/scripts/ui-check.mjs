// Drives Delia's own page through the WebView2 DevTools protocol for one launch (Task 9's run check): opens the
// Notes page, selects a note and waits for a line of its transcript, selecting the note's tab that holds it, then takes
// a screenshot. No OS input is synthesized; the port answers only for the test launch, from its environment variable.
//
//   node scripts/ui-check.mjs --port 9333 --note 1762070400000 --line "Ставим релиз на пятницу." --shot _prive/phase1-notes.png
//
// `--line-file <path>` takes the line from a UTF-8 file instead of an argument, for shells that pass non-ASCII
// arguments in the system code page (Windows PowerShell 5.1).
//
// `--selected` picks no page or note: for a window made again after a close, it waits for the Notes page with the note
// already selected, then for the line, selecting its tab as without the flag.

import { mkdir, readFile, writeFile } from "node:fs/promises";
import { dirname } from "node:path";

function args() {
  const out = {};
  for (let i = 2; i < process.argv.length; i++) {
    const flag = process.argv[i].match(/^--([a-z][a-z-]*)$/);
    if (flag) {
      const value = process.argv[i + 1];
      const bare = value === undefined || value.startsWith("--");
      out[flag[1]] = bare ? true : value;
      i += bare ? 0 : 1;
    }
  }
  return out;
}

const { port, note, line, "line-file": lineFile, shot, selected } = args();
let waitedFor = line;
if (lineFile !== undefined) {
  const whole = await readFile(lineFile, { encoding: "utf-8" });
  const firstBreak = whole.indexOf("\n");
  waitedFor = (firstBreak === -1 ? whole : whole.substring(0, firstBreak)).trim();
}
for (const [name, value] of Object.entries({ port, note, line: waitedFor, shot })) {
  if (!value) {
    console.error(`--${name} is required`);
    process.exit(1);
  }
}

const targets = await fetch(`http://127.0.0.1:${port}/json/list`).then((r) => r.json());
const page = targets.find((t) => t.type === "page" && t.webSocketDebuggerUrl);
if (!page) {
  console.error("no page target on the DevTools port");
  process.exit(1);
}

const socket = new WebSocket(page.webSocketDebuggerUrl);
await new Promise((resolve, reject) => {
  socket.addEventListener("open", resolve);
  socket.addEventListener("error", reject);
});

let nextId = 0;
const waiting = new Map();
socket.addEventListener("message", (event) => {
  const message = JSON.parse(event.data);
  if (message.id !== undefined && waiting.has(message.id)) {
    waiting.get(message.id)(message);
    waiting.delete(message.id);
  }
});

function send(method, params = {}) {
  const id = ++nextId;
  return new Promise((resolve) => {
    waiting.set(id, resolve);
    socket.send(JSON.stringify({ id, method, params }));
  });
}

/** Evaluates `expression` in the page until it is true, for up to 10 s; else prints `missing` and exits. */
async function until(expression, missing) {
  const deadline = Date.now() + 10_000;
  while (Date.now() < deadline) {
    const found = await send("Runtime.evaluate", { expression, returnByValue: true });
    if (found.result.result.value) {
      return;
    }
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
  console.error(missing);
  process.exit(1);
}

function click(selector) {
  return until(
    `(() => {
      const element = document.querySelector(${JSON.stringify(selector)});
      if (element === null) return false;
      element.click();
      return true;
    })()`,
    `missing ${selector}`,
  );
}

await send("Runtime.enable");
const noteButton = `[data-note-id="${note}"]`;
if (selected) {
  await until(
    `location.hash === "#notes" && document.querySelector(${JSON.stringify(noteButton)})?.getAttribute("aria-current") === "true"`,
    `the Notes page never showed note ${note} selected`,
  );
} else {
  await click('[data-page="notes"]');
  await click(noteButton);
}

// The note's page shows one tab at a time and innerText skips the hidden one: a tab whose panel holds the line is
// selected by a click, as the user would, so the line shows.
const shownText = `(() => {
  const line = ${JSON.stringify(waitedFor)};
  for (const tab of document.querySelectorAll('[role="tab"][aria-selected="false"]')) {
    if (document.getElementById(tab.getAttribute("aria-controls"))?.textContent.includes(line)) {
      tab.click();
    }
  }
  return document.body.innerText;
})()`;
const deadline = Date.now() + 10_000;
let text = "";
while (Date.now() < deadline) {
  await new Promise((resolve) => setTimeout(resolve, 250));
  const body = await send("Runtime.evaluate", { expression: shownText, returnByValue: true });
  text = body.result.result.value ?? "";
  if (text.includes(waitedFor)) {
    break;
  }
}
if (!text.includes(waitedFor)) {
  console.error(`the page never showed ${JSON.stringify(waitedFor)}`);
  process.exit(1);
}

const screenshot = await send("Page.captureScreenshot", { format: "png" });
await mkdir(dirname(shot), { recursive: true });
await writeFile(shot, Buffer.from(screenshot.result.data, "base64"));
socket.close();
console.log(`ui-check: ${waitedFor} shown, screenshot at ${shot}`);
