// Settings › AI apps (docs/specs/mcp.md R1): each app's name, and the line Connect or Copy leaves under its row.
import { test } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { appName, assistantSetup, canReplace, connectedLine, manualSetup, pasteLine, setupButtons, setupHint, setupMessage, setupState, type AppRow, type Connected, type McpView } from "../src/lib/ai-apps.ts";
import { S, each } from "../src/lib/strings.ts";
import mcp from "../../../../shared/config/mcp.json" with { type: "json" };
import mac from "../../../../shared/config/mcp-mac.json" with { type: "json" };
import desktop from "../../../../shared/fixtures/mcp/windows-apps.json" with { type: "json" };

// spec: mcp R1. agy mcp add updates a namesake without asking and has no per-entry get.
test("Antigravity offers a command to review with a warning before copy and a separate check", async () => {
  for (const clients of [mac.clients, mcp.setup.clients]) {
    const client = clients.find((entry) => entry.id === "antigravity");
    assert.ok(client);
    assert.equal(client.kind, "terminal");
    assert.equal(client.program, "agy");
    assert.deepEqual(client.arguments, ["mcp", "add", "--type", "stdio", "delia", "--", "{0}"]);
    assert.equal(client.copy.replace('"{0}"', "{0}"), "agy mcp add --type stdio delia -- {0}");
    const manual = "manual" in client && client.manual;
    assert.ok(typeof manual === "string");
    const path = "Delia \"Делия\"/delia-mcp";
    assert.deepEqual(JSON.parse(manual.replace("{0}", () => JSON.stringify(path))), {
      mcpServers: { delia: { command: path, enabledTools: mcp.tools.map(t => t.name) } },
    });
  }
  const { row, actions, calls, state, io, saved } = assistants("antigravity");
  row.kind = "terminal";
  row.entry = "settings";
  row.found = true;
  await actions.refresh();
  assert.ok(state.known && state.helperReady);
  await actions.connect(row);
  await actions.connect(row, true, true);
  assert.equal(calls.length, 0);
  assert.equal(saved.length, 0);
  await actions.copy(row, true);
  await actions.copy(row);
  assert.deepEqual(calls, ["settings", "setup"]);
  io.write = async () => { throw new Error("clipboard unavailable"); };
  await actions.copy(row, true);
  assert.equal(state.outcomes[row.id], "entryFailed");
  await actions.copy(row);
  assert.equal(state.outcomes[row.id], "copyFailed");
  each(() => {
    assert.equal(appName(row.id), "Google Antigravity");
    assert.equal(setupButtons(row).connect, undefined);
    assert.equal(setupButtons(row).copy.title, S.mcpCopyCommand());
    assert.match(setupHint(row)!, /delia/);
    assert.match(setupHint(row)!, /Antigravity CLI.*agy mcp list/);
    assert.match(pasteLine(row), /agy mcp list/);
    assert.deepEqual(manualSetup(row, "copyFailed"), { text: "setup", hint: pasteLine(row) });
    const jsonHint = manualSetup(row, "entryFailed")!;
    assert.equal(jsonHint.text, row.entry);
    assert.match(jsonHint.hint, /mcp_config\.json/);
    assert.match(jsonHint.hint, /mcpServers/);
    assert.ok(setupMessage(row, undefined, "copiedEntry").includes(jsonHint.hint));
  });
  assert.match(setupHint(row)!, /replace/);
});

// spec: mcp R1
test("Copilot Global uses the CLI's three-tool filter and keeps an existing server", () => {
  for (const clients of [mcp.setup.clients, mac.clients]) {
    const config = clients.find((entry) => entry.id === "copilot");
    assert.ok(config);
    assert.equal(config.program, "copilot");
    assert.deepEqual(config.lookup, ["mcp", "get", "delia"]);
    assert.deepEqual(config.arguments, ["mcp", "add", "--tools", mcp.tools.map(t => t.name).join(","), "delia", "--", "{0}"]);
    assert.equal(config.before, undefined);
    assert.equal(config.copy.replaceAll('"', ""), [config.program, ...config.arguments].join(" "));
  }
  each(() => {
    const row: AppRow = { id: "copilot", kind: "command", found: true, copy: "" };
    assert.equal(appName(row.id), "GitHub Copilot");
    assert.match(setupHint(row)!, /VS Code/);
    assert.match(setupHint(row)!, /COPILOT_HOME/);
    const packaged = setupHint({ ...row, kind: "terminal" })!;
    assert.ok(packaged.includes(S.mcpCopyCommand()) && !packaged.includes(S.mcpConnect()));
    assert.match(connectedLine(row, "existing")!.text, /Copilot/);
    assert.match(connectedLine(row, "existing")!.text, /copilot mcp get delia.*copilot mcp remove delia/);
    assert.match(connectedLine(row, "failed")!.text, /copilot mcp get delia/);
    assert.doesNotMatch(connectedLine(row, "existing")!.text, /Codex/);
    assert.equal(canReplace(row, "failed"), false);
    assert.equal(canReplace(row, "existing"), false);
    assert.match(connectedLine(row, "added")!.text, /copilot mcp get delia/);
    assert.match(pasteLine({ ...row, kind: "terminal" }), /copilot mcp get delia/);
  });
});

// spec: mcp R1. Check the command on every platform. On Windows, pass it to a local stand-in through both shells.
for (const [id, program] of [["copilot", "copilot"], ["antigravity", "agy"]]) {
  test(program + " preserves the flags, separator and quoted helper path for PowerShell and cmd", () => {
    const setup = desktop.texts.find((client) => client.id === id)!;
    const template = mcp.setup.clients.find((client) => client.id === id)!.copy;
    assert.equal(template.replace("{0}", desktop.helper), setup.copy);
    assert.match(setup.copy, /^(?:copilot mcp add --tools list_calls,search_calls,read_call|agy mcp add --type stdio) delia -- "[A-Za-z0-9:.\\ -]+"$/);
    if (process.platform !== "win32") return;
    const cwd = mkdtempSync(join(tmpdir(), "Delia command "));
    try {
      writeFileSync(join(cwd, "args.cjs"), "console.log(JSON.stringify(process.argv.slice(2)))");
      writeFileSync(join(cwd, "probe.cmd"), '@echo off\r\n@"%DELIA_TEST_NODE%" args.cjs %*\r\n');
      const env = { ...process.env, DELIA_TEST_NODE: process.execPath };
      for (const invocation of [".\\probe.cmd", "node args.cjs"]) {
        const command = setup.copy.replace(program, invocation);
        for (const [file, flags] of [
          ["cmd.exe", ["/d", "/c"]],
          ["powershell.exe", ["-NoProfile", "-NonInteractive", "-Command"]],
        ] as const) {
          const run = spawnSync(file, [...flags, command], { cwd, env, windowsVerbatimArguments: file === "cmd.exe", encoding: "utf8" });
          assert.equal(run.status, 0, file + " " + run.stderr);
          assert.deepEqual(JSON.parse(run.stdout), setup.arguments, file + " " + invocation);
        }
      }
    } finally {
      rmSync(cwd, { recursive: true, force: true });
    }
  });
}

// spec: mcp R1
test("the older editor profile action is distinct from portable Copilot setup", () => {
  each(() => {
    const row: AppRow = { id: "vscode", kind: "link", found: true, copy: "" };
    const link = setupButtons(row).connect!;
    assert.deepEqual(link, { title: S.mcpEditorProfile(), label: S.mcpEditorProfileLabel(appName(row.id)) });
    assert.ok(link.label.startsWith(link.title) && link.label.includes("VS Code"));
    assert.match(setupHint(row)!, /Copilot/);
  });
});

// spec: mcp R1. The portable Copilot files and the install link use different outer objects.
test("VS Code manual setup uses the portable Copilot format on every desktop", () => {
  const helper = "Delia's test/Demo Folder/delia-mcp";
  for (const clients of [mcp.setup.clients, mac.clients]) {
    const client = clients.find((entry) => entry.id === "vscode")!;
    const json = JSON.stringify(helper);
    assert.deepEqual(JSON.parse(client.payload!.replace("{0}", json)),
      { name: "delia", type: "stdio", command: helper });
    assert.deepEqual(JSON.parse(client.copy.replace("{0}", json)), {
      mcpServers: { delia: { type: "stdio", command: helper, tools: mcp.tools.map(({ name }) => name) } },
    });
  }
});

// spec: mcp R1. Tell the user which personal file to merge into before a manual install.
test("manual install instructions distinguish the editor files and protect existing entries", () => {
  each(() => {
    for (const [id, file] of [["vscode", "mcp-config.json"], ["cursor", ".cursor/mcp.json"]]) {
      const row: AppRow = { id, kind: "link", found: false, copy: "{}" };
      const line = pasteLine(row);
      assert.ok(line.includes(file) && line.includes("mcpServers") && line.includes("delia"), line);
      assert.equal(manualSetup(row, "copyFailed")!.hint, line);
    }
  });
});

// spec: mcp R1. Someone using voice control can start with the text on the button.
test("every spoken setup action starts with its visible label and identifies its app in each language", () => {
  const app = S.mcpAppClaudeCode();
  for (const [visible, spoken] of each(() => [
    [S.mcpConnect(), S.mcpConnectLabel(app)],
    [S.mcpOpenDraft(), S.mcpOpenDraftLabel(app)],
    [S.mcpCopyCommand(), S.mcpCopyCommandLabel(app)],
    [S.mcpCopyEntry(), S.mcpCopyEntryLabel(app)],
    [S.mcpCopyRequest(), S.mcpCopyRequestLabel(app)],
    [S.mcpChoose(), S.mcpChooseLabel(app)],
    [S.mcpReplace(), S.mcpReplaceLabel(app)],
  ]).flat()) {
    assert.ok(spoken.startsWith(visible.replace(/…$/, "")), spoken);
    assert.ok(spoken.includes(app), spoken);
  }
});

// spec: mcp R1. A user can tell what opening a draft or copying a row will do before granting access.
test("setup names the clipboard contents and distinguishes a draft from an install link", () => {
  each(() => {
    const row = (id: string, kind: AppRow["kind"]) => setupButtons({ id, kind, found: false, copy: "" });
    for (const id of ["claude-code", "codex", "copilot"]) {
      const name = appName(id);
      assert.deepEqual(row(id, "command").connect, { title: S.mcpConnect(), label: S.mcpConnectLabel(name) });
      for (const kind of ["command", "terminal"] as const) {
        assert.deepEqual(row(id, kind).copy, { title: S.mcpCopyCommand(), label: S.mcpCopyCommandLabel(name) });
      }
      assert.equal(row(id, "terminal").connect, undefined);
    }
    for (const id of ["cursor", "vscode", "other-mcp"]) {
      const buttons = row(id, id === "other-mcp" ? "copy" : "link");
      assert.deepEqual(buttons.copy, { title: S.mcpCopyEntry(), label: S.mcpCopyEntryLabel(appName(id)) });
      if (id !== "vscode") assert.equal(buttons.connect?.title, id === "other-mcp" ? undefined : S.mcpConnect());
    }
    const draft = row("claude-desktop", "prompt");
    assert.deepEqual(draft.connect, { title: S.mcpOpenDraft(), label: S.mcpOpenDraftLabel(S.mcpAppClaudeDesktop()) });
    const client: AppRow = { id: "claude-desktop", kind: "prompt", found: true, copy: "" };
    assert.equal(setupMessage(client, "connect"), S.mcpOpeningDraft(S.mcpAppClaudeDesktop()));
    assert.equal(setupMessage(client, "copy"), S.mcpCopying(S.mcpAppClaudeDesktop()));
    const plugin = row("chatgpt-desktop", "copy");
    assert.equal(plugin.connect, undefined);
    for (const [buttons, name] of [[draft, S.mcpAppClaudeDesktop()], [plugin, S.mcpAppChatgpt()]] as const) {
      assert.deepEqual(buttons.copy, { title: S.mcpCopyRequest(), label: S.mcpCopyRequestLabel(name) });
    }
  });
});

// spec: mcp R1
test("each app is named by the catalog, and an unknown one as it is", () => {
  assert.equal(appName("claude-code"), S.mcpAppClaudeCode());
  assert.equal(appName("vscode"), S.mcpAppVscode());
  assert.equal(appName("other"), "other");
});

// spec: mcp R1
test("command clients explain how to check Delia without sending any call to the assistant", () => {
  for (const id of ["claude-code", "codex"]) {
    const row: AppRow = { id, kind: "command", found: true, copy: "setup" };
    for (const result of each(() => ({
      added: connectedLine(row, "added")!.text,
      paste: pasteLine(row),
      portable: pasteLine({ ...row, kind: "terminal" }),
      refused: manualSetup(row, "copyFailed")!,
      failed: connectedLine(row, "failed")!.text,
    }))) {
      for (const line of [result.added, result.paste, result.portable, result.refused.hint]) {
        assert.match(line, /\/mcp\b/);
        assert.ok(line.includes(appName(id)), line);
      }
      assert.equal(result.refused.text, "setup");
      assert.doesNotMatch(result.failed, /\/mcp\b/);
    }
  }
  for (const id of ["cursor", "vscode", "claude-desktop", "other-mcp"]) {
    const row: AppRow = { id, kind: "link", found: true, copy: "" };
    // A filename can end in /mcp.json. Only a standalone /mcp is the chat command.
    assert.doesNotMatch(pasteLine(row), /(?:^|\s)\/mcp\b/);
    assert.doesNotMatch(connectedLine(row, "opened")!.text, /(?:^|\s)\/mcp\b/);
  }
});

// spec: mcp R1
test("a Connect says what happened, and a program not found offers Choose…", () => {
  const codex: AppRow = { id: "codex", kind: "command", found: false, copy: "" };
  const cursor: AppRow = { id: "cursor", kind: "link", found: false, copy: "" };
  assert.deepEqual(connectedLine(codex, "added"), {
    text: S.mcpAdded(S.mcpAppCodex()) + " " + S.mcpCheckConnection(S.mcpAppCodex()), choose: false,
  });
  assert.deepEqual(connectedLine(codex, "failed"), { text: S.mcpFailed(S.mcpAppCodex()), choose: false });
  assert.deepEqual(connectedLine(codex, "slow"), { text: S.mcpSlow(S.mcpAppCodex()), choose: false });
  assert.deepEqual(connectedLine(cursor, "opened"), { text: S.mcpFinishIn(S.mcpAppCursor()), choose: false });
  assert.deepEqual(connectedLine(codex, "notFound"), { text: S.mcpNotFoundPc(S.mcpAppCodex()), choose: true });
  for (const id of ["cursor", "vscode", "claude-desktop"]) {
    const row: AppRow = { ...cursor, id, found: true, kind: id === "claude-desktop" ? "prompt" : "link" };
    each(() => {
      const line = connectedLine(row, "notFound")!;
      assert.equal(line.choose, false);
      assert.ok(line.text.includes(S.mcpCopyEntry()));
      assert.ok(line.text.includes(appName(id)));
      assert.notEqual(line.text, S.mcpNotFoundPc(appName(id)));
    });
  }
  assert.equal(connectedLine(codex, "cancelled"), null);
});

// spec: mcp R1
test("a command is pasted in a terminal and an entry in the app's settings", () => {
  const row = (id: string, kind: AppRow["kind"]): AppRow => ({ id, kind, found: true, copy: "" });
  const claude = row("claude-code", "command");
  const check = S.mcpCheckClaude(S.mcpAppClaudeCode());
  assert.equal(pasteLine(claude), S.mcpPasteConsole() + " " + check);
  assert.equal(connectedLine(claude, "added")?.text, S.mcpAdded(S.mcpAppClaudeCode()) + " " + check);
  assert.equal(pasteLine(row("cursor", "link")), S.mcpPasteCursor());
  assert.equal(pasteLine(row("vscode", "link")), S.mcpPasteVscode());
  assert.equal(pasteLine(row("claude-desktop", "copy")), S.mcpPasteSettings(S.mcpAppClaudeDesktop()));
});

// spec: mcp R1
test("portable Linux commands are still pasted in a terminal", () => {
  for (const id of ["claude-code", "codex"]) {
    const row: AppRow = { id, kind: "terminal", found: false, copy: "" };
    const check = id === "claude-code" ? S.mcpCheckClaude(appName(id)) : S.mcpCheckConnection(appName(id));
    assert.equal(pasteLine(row), S.mcpPasteConsole() + " " + check);
    assert.doesNotMatch(pasteLine(row), /PowerShell|Command Prompt/);
  }
});

// spec: mcp R1
test("a request to an app's assistant is sent in its chat", () => {
  const claude: AppRow = { id: "claude-desktop", kind: "prompt", found: true, copy: "" };
  const name = S.mcpAppClaudeDesktop();
  assert.deepEqual(connectedLine(claude, "opened"), { text: S.mcpSendIn(name), choose: false });
  assert.match(connectedLine(claude, "notFound")!.text, /JSON/);
  assert.equal(pasteLine(claude), S.mcpPasteChat(name));
});

// spec: mcp R1
test("an unsuccessful replacement explains that the previous entry was removed", () => {
  const codex: AppRow = { id: "codex", kind: "command", found: true, copy: "" };
  assert.deepEqual(connectedLine(codex, "removed"), { text: S.mcpRemoved(S.mcpAppCodex()), choose: false });
});

// spec: mcp R1. Codex can replace a configured server just by adding it.
test("Codex warns before a command is copied and requires a separate click to update a detected entry", async () => {
  const { state, row, actions, calls, io } = assistants();
  for (const kind of ["terminal", "command"] as const) {
    for (const hint of each(() => setupHint({ ...row, kind }))) assert.match(hint!, /Codex.*delia|delia.*Codex/);
  }
  await actions.refresh();
  io.connect = async (_name, _choose, replace) => {
    calls.push(replace ? "replace" : "check");
    return replace ? "added" : "existing";
  };
  await actions.connect(row, false, true);
  await actions.connect(row);
  assert.equal(state.outcomes[row.id], "existing");
  assert.deepEqual(calls, ["check"]);
  await actions.connect(row, false, true);
  assert.equal(state.outcomes[row.id], "added");
  assert.deepEqual(calls, ["check", "replace"]);
});

// spec: mcp R1. Replace targets the program that found the existing entry. A failure cannot offer a removal.
test("a chosen Codex is updated without asking for another program or removing the entry", async () => {
  const { state, row, actions, io } = assistants();
  const steps: boolean[][] = [];
  io.connect = async (_, choose, replace) => {
    steps.push([choose, replace]);
    return replace ? "failed" : "existing";
  };
  await actions.refresh();
  await actions.connect(row, true);
  assert.equal(setupMessage(row, undefined, state.outcomes[row.id]), S.mcpCodexExisting());
  await actions.connect(row, false, true);
  await actions.connect(row, false, true);
  assert.equal(state.outcomes[row.id], "failed");
  assert.deepEqual(steps, [[true, false], [false, true]]);
});

function assistants(id = "codex") {
  const row: AppRow = { id, kind: "command", found: false, copy: "setup" };
  const state = setupState();
  let on = false;
  const saved: boolean[] = [];
  const calls: string[] = [];
  const io = {
    read: async (): Promise<McpView> => ({ on, rows: [row], helperReady: true }),
    save: async (enabled: boolean) => { saved.push(enabled); on = enabled; },
    connect: async (_id: string, choose: boolean, replace: boolean): Promise<Connected> => {
      calls.push(replace ? "replace" : choose ? "choose" : "connect");
      return choose ? "cancelled" : "notFound";
    },
    write: async (text: string) => { calls.push(text); },
    clipboardTurn: () => () => true,
  };
  const actions = assistantSetup(state, io);
  return { state, row, calls, saved, io, actions };
}

// spec: mcp R1. A launch with unreadable settings cannot save changes even if the file later becomes readable.
test("setup shows the saved On but cannot connect new clients until settings are writable again", async () => {
  const { io, row, actions, state, calls, saved } = assistants();
  io.read = async () => ({ on: true, helperReady: true, rows: [row], restartRequired: true });
  await actions.refresh();
  assert.equal(state.known, true);
  assert.equal(state.on, true);
  assert.equal(state.restartRequired, true);
  assert.equal(state.helperReady, false);
  await actions.connect(row);
  await actions.copy(row);
  assert.equal(await actions.change(false), false);
  assert.deepEqual(calls, []);
  assert.deepEqual(saved, []);
  assert.equal(state.on, true);
});

// spec: mcp R1. A first visit with no readable switch must offer revocation after a good launch.
test("unknown access allows only Off or Retry unless settings were already unreadable at launch", async () => {
  for (const restartRequired of [false, true]) {
    const { io, row, actions, state, calls, saved } = assistants();
    const normal = io.read;
    io.read = async () => ({ on: null, restartRequired, helperReady: false, rows: [] });
    await actions.refresh();
    assert.equal(state.known, false);
    assert.equal(state.on, null);
    assert.ok(state.error);
    assert.equal(state.restartRequired, restartRequired);
    await actions.connect(row);
    await actions.copy(row);
    assert.equal(await actions.change(true), false);
    assert.deepEqual(calls, []);
    assert.deepEqual(saved, []);
    io.read = normal;
    assert.equal(await actions.change(false), !restartRequired);
    assert.deepEqual(saved, restartRequired ? [] : [false]);
    if (!restartRequired) {
      assert.equal(state.known, true);
      assert.equal(state.on, false);
    }
  }
});

// spec: mcp R1. A generic entry needs no installed app, picker, terminal or deep link.
test("Other apps only copies JSON on a click and explains where it goes", async () => {
  const { state, calls, saved, actions } = assistants();
  const row: AppRow = { id: "other-mcp", kind: "copy", found: false, copy: "settings entry" };
  await actions.refresh();
  await actions.connect(row);
  assert.deepEqual(saved, []);
  assert.deepEqual(calls, []);
  await actions.copy(row);
  assert.deepEqual(saved, [true]);
  assert.deepEqual(calls, [row.copy]);
  assert.equal(state.outcomes[row.id], "copied");
  assert.equal(appName(row.id), S.mcpAppOther());
  assert.equal(pasteLine(row), S.mcpPasteOther());
  assert.equal(setupMessage(row, undefined, state.outcomes[row.id]), S.mcpCopied() + ". " + S.mcpPasteOther());
});

// spec: mcp R1. The request discloses a local path even if the user has never recorded a call.
test("both requests disclose the path before Connect or Copy and keep the other apps' instructions", () => {
  const prompt: AppRow = { id: "claude-desktop", kind: "prompt", found: false, copy: "setup" };
  assert.match(setupHint(prompt)!, /username/);
  for (const hint of each(() => setupHint(prompt))) {
    assert.match(hint!, /Claude/);
    assert.match(hint!, /Anthropic/);
  }
  assert.match(setupHint({ ...prompt, id: "chatgpt-desktop", kind: "copy" })!, /OpenAI/);
  assert.equal(setupHint({ ...prompt, id: "other-mcp", kind: "copy" }), S.mcpOtherHint());
  assert.equal(setupHint({ ...prompt, id: "claude-code", kind: "command" }), undefined);
});

// spec: mcp R1. Existing servers may have private settings. The draft must keep them out of the conversation.
test("Claude Desktop offers local JSON from the start and requests only a local merge", () => {
  const row: AppRow = { id: "claude-desktop", kind: "prompt", found: true, copy: "request", entry: "{}" };
  each(() => {
    assert.match(S.mcpManualOpen(), /claude_desktop_config\.json/);
    assert.match(S.mcpManual(), /mcpServers/);
    assert.deepEqual(setupButtons(row).entry, { title: S.mcpCopyEntry(), label: S.mcpCopyEntryLabel(appName(row.id)) });
    assert.equal(setupButtons({ ...row, entry: undefined }).entry, undefined);
  });
  assert.match(S.mcpManual(), /creat(e|ing).*if (missing|needed)/);
  const draft = desktop.texts.find(({ id }) => id === row.id)!.text!;
  assert.doesNotMatch(draft, /claude_desktop_config\.json/);
  assert.match(draft, /Ask me before/);
  assert.match(draft, /local JSON/);
  assert.match(draft, /only success or failure/);
  assert.match(draft, /never show/);
});

// spec: mcp R1. Let the user review the local plugin request before sharing the path with ChatGPT.
test("ChatGPT Desktop only copies a request for Plugin Creator and leaves sending it to the user", async () => {
  const { state, calls, saved, actions } = assistants();
  const row: AppRow = { id: "chatgpt-desktop", kind: "copy", found: false, copy: "local plugin request" };
  await actions.refresh();
  await actions.connect(row);
  assert.deepEqual([calls, saved], [[], []]);
  assert.equal(appName(row.id), "ChatGPT Desktop");
  for (const notice of each(S.mcpPluginHint)) assert.match(notice, /OpenAI/);
  assert.match(S.mcpPluginHint(), /username/);
  assert.match(S.mcpPluginCheck(), /install.*new chat/);
  await actions.copy(row);
  assert.deepEqual(saved, [true]);
  assert.deepEqual(calls, [row.copy]);
  assert.equal(state.outcomes[row.id], "copied");
  const steps = each(() => pasteLine(row));
  assert.match(steps[0], /Plugins → \+.*Plugin Creator/);
  assert.match(steps[1], /Плагины → \+.*Plugin Creator/);
  assert.match(steps[2], /Complementos → \+.*Creador de complementos/);
  for (const hint of steps) {
    assert.match(hint, /ChatGPT Desktop/);
  }
  assert.deepEqual(manualSetup(row, "copyFailed"), { text: row.copy, hint: pasteLine(row) });
  assert.equal(setupMessage(row, undefined, "copied"), S.mcpCopied() + ". " + pasteLine(row));
});

// spec: mcp R1
test("Off wins over a pending Connect or Copy, even when a new page has refreshed", async () => {
  for (const copy of [false, true]) {
    const { state, row, calls, saved, actions } = assistants();
    await actions.refresh();
    const pending = copy ? actions.copy(row) : actions.connect(row);
    const off = actions.change(false);
    await Promise.all([pending, off, actions.refresh()]);
    assert.deepEqual(saved, [true, false]);
    assert.equal(calls.length, 0);
    assert.equal(state.on, false);
    assert.equal(state.outcomes[row.id], undefined);
  }
});

// spec: mcp R1
test("a cancelled picker keeps Choose available and duplicate row actions are ignored", async () => {
  const { state, row, calls, actions } = assistants();
  await actions.refresh();
  await actions.connect(row);
  assert.equal(state.outcomes[row.id], "notFound");
  const choosing = actions.connect(row, true);
  assert.equal(state.running[row.id], "choose");
  await actions.copy(row);
  await choosing;
  assert.deepEqual(calls, ["connect", "choose"]);
  assert.equal(state.outcomes[row.id], "notFound");
});

// spec: mcp R1
test("revoking access while choosing suppresses stale success after another enable", async () => {
  const { state, row, io, actions } = assistants();
  await actions.refresh();
  io.connect = async () => {
    await actions.change(false);
    await actions.change(true);
    return "added";
  };
  await actions.connect(row, true);
  assert.equal(state.on, true);
  assert.equal(state.outcomes[row.id], undefined);
});

// spec: mcp R1
test("replacement requires a failed command and reopens the picker for a chosen program", async () => {
  const { row, calls, io, actions } = assistants("claude-code");
  await actions.refresh();
  await actions.connect(row, false, true);
  assert.equal(calls.length, 0);
  io.connect = async (_id, choose, replace) => {
    assert.equal(choose, true);
    calls.push(replace ? "replace" : "choose");
    return replace ? "added" : "failed";
  };
  await actions.connect(row, true);
  await actions.connect(row, false, true);
  assert.deepEqual(calls, ["choose", "replace"]);
});

// spec: mcp R1
test("a missing helper or failed save never copies or launches a client", async () => {
  const { state, row, io, calls, saved, actions } = assistants();
  const read = io.read;
  io.read = async () => ({ ...(await read()), helperReady: false });
  await actions.refresh();
  await actions.connect(row);
  await actions.copy(row);
  assert.deepEqual(saved, []);
  io.read = read;
  await actions.refresh();
  io.save = async () => { throw new Error("unavailable"); };
  await actions.connect(row);
  await actions.copy(row);
  assert.equal(calls.length, 0);
  assert.equal(state.on, false);
  assert.match(state.error ?? "", /unavailable/);
});

// spec: mcp R1
test("Copy JSON gives just the manual entry and reports a clipboard failure in its own row", async () => {
  const { state, io, actions, calls } = assistants();
  const row: AppRow = { id: "claude-desktop", kind: "prompt", found: false, copy: "request", entry: "{}" };
  await actions.refresh();
  await actions.copy(row, true);
  assert.deepEqual(calls, ["{}"]);
  assert.equal(state.outcomes[row.id], "copiedEntry");
  const hint = [S.mcpManualOpen(), S.mcpManual(), S.mcpManualCheck()].join(" ");
  assert.equal(setupMessage(row, undefined, state.outcomes[row.id]), S.mcpCopied() + ". " + hint);
  assert.equal(manualSetup(row, state.outcomes[row.id]), undefined);
  io.write = async () => { throw new Error("clipboard denied"); };
  await actions.copy(row);
  assert.equal(state.outcomes[row.id], "copyFailed");
  assert.deepEqual(manualSetup(row, state.outcomes[row.id]), { text: "request", hint: pasteLine(row) });
  assert.equal(state.error, null);
  await actions.copy(row, true);
  assert.equal(state.outcomes[row.id], "entryFailed");
  assert.deepEqual(manualSetup(row, state.outcomes[row.id]), { text: "{}", hint });
  await actions.change(false);
  assert.equal(state.outcomes[row.id], undefined);
  assert.equal(manualSetup(row, state.outcomes[row.id]), undefined);
});

// spec: mcp R1
test("a fresh visit clears an old save error after settings can be read again", async () => {
  const { state, io, actions } = assistants();
  await actions.refresh();
  io.save = async () => { throw new Error("refused"); };
  await actions.change(true);
  assert.ok(state.error);
  await actions.refresh();
  assert.equal(state.error, null);
  assert.equal(state.on, false);
});

// spec: mcp R1
test("a refused revocation followed by a failed read keeps Off available", async () => {
  const { state, io, actions } = assistants();
  await actions.refresh();
  await actions.change(true);
  const save = io.save, read = io.read;
  io.save = async () => { throw new Error("refused"); };
  io.read = async () => { throw new Error("unavailable"); };
  assert.equal(await actions.change(false), false);
  assert.ok(state.error);
  assert.equal(state.known, false);
  assert.equal(state.helperReady, false);
  assert.equal(state.on, true);
  io.save = save;
  io.read = read;
  assert.equal(await actions.change(false), true);
  assert.equal(state.on, false);
  assert.equal(state.error, null);
});

// spec: mcp R1
test("a failed read after a save prevents setup with stale helper and access information", async () => {
  for (const copy of [false, true]) {
    const { state, row, io, actions, calls } = assistants();
    await actions.refresh();
    const read = io.read;
    io.read = async () => { throw new Error("unavailable"); };
    if (copy) await actions.copy(row);
    else await actions.connect(row);
    assert.deepEqual(calls, []);
    assert.equal(state.helperReady, false);
    assert.equal(state.known, false);
    assert.equal(state.error, "Error: unavailable");
    io.read = read;
    await actions.refresh();
    assert.ok(state.helperReady && state.known && state.on);
  }
});

// spec: mcp R1
test("a failed retry clears the previous success in that row", async () => {
  for (const copy of [false, true]) {
    const { state, row, io, actions } = assistants();
    await actions.refresh();
    await actions.copy(row);
    assert.equal(state.outcomes[row.id], "copied");
    io.save = async () => { throw new Error("unavailable"); };
    if (copy) await actions.copy(row);
    else await actions.connect(row);
    assert.equal(state.outcomes[row.id], undefined);
    assert.match(state.error ?? "", /unavailable/);
  }
});

// spec: mcp R1
test("turning access off never hides a removal the client already made", async () => {
  for (const afterOff of [false, true]) {
    const { state, row, io, actions } = assistants("claude-code");
    await actions.refresh();
    io.connect = async () => "failed";
    await actions.connect(row);
    let confirm!: (result: Connected) => void;
    const removal = new Promise<Connected>((resolve) => { confirm = resolve; });
    const started = new Promise<void>((resolve) => {
      io.connect = async () => { resolve(); return removal; };
    });
    const pending = actions.connect(row, false, true);
    await started;
    if (afterOff) await actions.change(false);
    confirm("removed");
    await pending;
    if (!afterOff) await actions.change(false);
    assert.equal(state.on, false);
    assert.equal(state.outcomes[row.id], "removed");
  }
});

// spec: mcp R1
test("a repeat action leaves the confirmed access status in place", async () => {
  const { state, row, actions } = assistants();
  await actions.refresh();
  await actions.change(true);
  const pending = actions.copy(row);
  assert.equal(state.saving, 0);
  await pending;
  assert.equal(state.on, true);
});

// spec: mcp R1. A failed retry and a copied command do not confirm a new entry.
test("remember a removed entry until the client confirms a successful add", async () => {
  const { row, actions, state, io, calls } = assistants("claude-code");
  let result: Connected = "failed";
  io.connect = async (_id, _pick, replace) => {
    calls.push(replace ? "replace" : "add");
    return replace ? "removed" : result;
  };
  await actions.refresh();
  await actions.connect(row);
  await actions.connect(row, false, true);
  await actions.connect(row);
  await actions.connect(row, false, true);
  assert.deepEqual(calls, ["add", "replace", "add"]);
  await actions.copy(row);
  assert.equal(state.outcomes[row.id], "copied");
  await actions.change(false);
  assert.equal(state.outcomes[row.id], "removed");
  result = "added";
  await actions.connect(row);
  assert.equal(state.outcomes[row.id], "added");
  await actions.change(false);
  assert.equal(state.outcomes[row.id], undefined);
});
