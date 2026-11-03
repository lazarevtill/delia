// Drives Delia's own page through the WebView2 DevTools protocol for one launch (Task 9's run check): opens the
// Notes page, selects a note and waits for a line of its transcript, then takes a screenshot. No OS input is
// synthesized; the port answers only for the test launch, from its environment variable.
//
//   node scripts/ui-check.mjs --port 9333 --note 1762070400000 --line "Ставим релиз на пятницу." --shot _prive/phase1-notes.png
//
// `--line-file <path>` takes the line from a UTF-8 file instead of an argument, for shells that pass non-ASCII
// arguments in the system code page (Windows PowerShell 5.1).

import { mkdir, readFile, writeFile } from "node:fs/promises";
import { dirname } from "node:path";

function args() {
  const out = {};
  for (let i = 2; i < process.argv.length; i++) {
    const flag = process.argv[i].match(/^--([a-z][a-z-]*)$/);
    if (flag) {
      out[flag[1]] = process.argv[i + 1];
      i += 1;
    }
  }
  return out;
}

const { port, note, line, "line-file": lineFile, shot } = args();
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

async function click(selector) {
  const deadline = Date.now() + 10_000;
  while (Date.now() < deadline) {
    const found = await send("Runtime.evaluate", {
      expression: `(() => {
        const element = document.querySelector(${JSON.stringify(selector)});
        if (element === null) return false;
        element.click();
        return true;
      })()`,
      returnByValue: true,
    });
    if (found.result.result.value) {
      return;
    }
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
  console.error(`missing ${selector}`);
  process.exit(1);
}

await send("Runtime.enable");
await click('[data-page="notes"]');
await click(`[data-note-id="${note}"]`);

const deadline = Date.now() + 10_000;
let text = "";
while (Date.now() < deadline) {
  await new Promise((resolve) => setTimeout(resolve, 250));
  const body = await send("Runtime.evaluate", {
    expression: "document.body.innerText",
    returnByValue: true,
  });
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
