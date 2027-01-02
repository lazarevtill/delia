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
// `--assistants` checks the AI assistants routes on the test launch instead of Notes (mcp R1). It only reads the
// access switch and navigates; it never clicks Connect, Copy or the switch itself.
//   node scripts/ui-check.mjs --port 9333 --assistants --shot _prive/assistants.png
// Add `--first-run` on a fresh disposable profile to check invitation visibility and sharing off without answering
// the invitation or touching any app configuration.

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

const { port, note, line, "line-file": lineFile, shot, selected, assistants, "first-run": firstRun } = args();
let waitedFor = line;
if (lineFile !== undefined) {
  const whole = await readFile(lineFile, { encoding: "utf-8" });
  const firstBreak = whole.indexOf("\n");
  waitedFor = (firstBreak === -1 ? whole : whole.substring(0, firstBreak)).trim();
}
const required = assistants ? { port, shot } : { port, note, line: waitedFor, shot };
for (const [name, value] of Object.entries(required)) {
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
// A live region at the end of a long note must scroll with main. Otherwise that
// region extends the window and bringing a reply into view scrolls navigation away.
const fixedPane = "window.scrollY === 0 && document.documentElement.scrollHeight <= innerHeight + 1";

// WCAG 1.4.11. Compare the current page's indicator against its pane in the active theme.
// Let WebView2 resolve colour mixes, transparency and system colours to sRGB.
function selectionIsVisible() {
  const pane = document.querySelector("nav .items");
  if (!pane?.querySelector('[aria-current="page"]')) return false;
  const canvas = document.createElement("canvas");
  canvas.width = 2;
  canvas.height = 1;
  const ctx = canvas.getContext("2d");
  const layers = [];
  for (let node = pane; node; node = node.parentElement) layers.push(getComputedStyle(node).backgroundColor);
  for (const colour of layers.reverse()) {
    ctx.fillStyle = colour;
    ctx.fillRect(0, 0, 2, 1);
  }
  ctx.fillStyle = getComputedStyle(pane, "::after").backgroundColor;
  ctx.fillRect(1, 0, 1, 1);
  const pixels = ctx.getImageData(0, 0, 2, 1).data;
  function luminance(start) {
    return [0.2126, 0.7152, 0.0722].reduce((sum, weight, index) => {
      const v = pixels[start + index] / 255;
      return sum + weight * (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
    }, 0.05);
  }
  const a = luminance(0);
  const b = luminance(4);
  return Math.max(a, b) >= 3 * Math.min(a, b);
}

if (assistants) {
  const nav = '[data-page="assistants"]';
  const settingsLink = 'main a[href="#assistants"]';
  const { setup } = JSON.parse(await readFile(new URL("../../../shared/config/mcp.json", import.meta.url), "utf8"));
  const ready = `location.hash === "#assistants"
    && document.querySelector('${nav}')?.getAttribute("aria-current") === "page"
    && document.querySelector("main h1") === document.activeElement
    && document.querySelector("main .access-status") !== null
    && document.querySelectorAll("main .apps > li").length === ${setup.clients.length}
    && document.querySelector("#mcp-copilot")?.closest("li")?.querySelectorAll("button[aria-describedby~='mcp-copilot']").length === 2
    && document.querySelector("#mcp-antigravity")?.closest("li")?.querySelectorAll("button").length === 2
    && document.querySelector("#mcp-antigravity")?.closest("li")?.querySelectorAll("button[aria-describedby~='mcp-antigravity']").length === 1
    && document.querySelector("#mcp-vscode")?.closest("li")?.querySelectorAll("button[aria-describedby~='mcp-vscode']").length === 2
    && document.querySelector("#mcp-draft")?.closest("li")?.querySelectorAll("button[aria-describedby~='mcp-draft']").length === 2
    && document.querySelector("#mcp-plugin")?.closest("li")?.querySelectorAll("button").length === 1
    && document.querySelector("#mcp-other")?.closest("li")?.querySelectorAll("button").length === 1
    && document.querySelector("main input[role=switch]")?.disabled === false`;
  if (firstRun) {
    await until(
      'location.hash === "#notes" && document.querySelectorAll("main .invitation .actions button").length === 2',
      "The first-run draft did not show the optional assistant invitation",
    );
  }
  await click('[data-page="home"]');
  if (firstRun) {
    await until('document.querySelectorAll("main .invitation .actions button").length === 2', "Home did not show the optional assistant invitation");
    await click('[data-page="setup"]');
    await until('location.hash === "#setup" && document.querySelectorAll("main .invitation .actions button").length === 2', "Setup did not show the optional assistant invitation");
  }
  await click(nav);
  await until(ready, "The AI assistants route did not open its setup page");
  await until(`(${selectionIsVisible})()`, "The selected page indicator has less than 3:1 contrast");
  const initial = await send("Runtime.evaluate", {
    expression: 'document.querySelector("main input[role=switch]").checked',
    returnByValue: true,
  });
  if (firstRun && initial.result.result.value !== false) {
    console.error("A fresh profile did not start with sharing off");
    process.exit(1);
  }
  const preserved = `(${ready}) && document.querySelector("main input[role=switch]").checked === ${initial.result.result.value}`;
  await click('[data-page="settings"]');
  await until('location.hash === "#settings" && !document.querySelector("main .apps")', "Settings still has a second AI apps setup");
  await click(settingsLink);
  await until(preserved, "Settings' link did not preserve saved call access");
  await click("#assistant-summary-settings");
  await until(
    'location.hash === "#settings" && document.activeElement?.id === "settings-summaries" && document.querySelector("#summary-engine") !== null',
    "Summary settings did not focus the Summaries section",
  );
  await click(nav);
  await until(preserved, "Viewing Summary settings changed call access");
  await click('[data-page="home"]');
  await click(nav);
  await until(preserved, "The sidebar route did not preserve saved call access");
  await until(fixedPane, "Assistant setup scrolled the navigation pane out of the window");
  const screenshot = await send("Page.captureScreenshot", { format: "png" });
  await mkdir(dirname(shot), { recursive: true });
  await writeFile(shot, Buffer.from(screenshot.result.data, "base64"));
  socket.close();
  const result = firstRun ? "initial draft, Home and Setup invitation shown; access off and unchanged" : "both AI assistants routes shown, access unchanged";
  console.log(`ui-check: ${result}, screenshot at ${shot}`);
  process.exit(0);
}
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

await until(fixedPane, "The note extended the page outside its scroll area");
const screenshot = await send("Page.captureScreenshot", { format: "png" });
await mkdir(dirname(shot), { recursive: true });
await writeFile(shot, Buffer.from(screenshot.result.data, "base64"));
socket.close();
console.log(`ui-check: ${waitedFor} shown, screenshot at ${shot}`);
