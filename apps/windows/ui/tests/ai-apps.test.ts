// Settings › AI apps (docs/specs/mcp.md R1): each app's name, and the line Connect or Copy leaves under its row.
import { test } from "node:test";
import assert from "node:assert/strict";
import { appName, connectedLine, pasteLine, type AppRow } from "../src/lib/ai-apps.ts";
import { S } from "../src/lib/strings.ts";

// spec: mcp R1
test("each app is named by the catalog, and an unknown one as it is", () => {
  assert.equal(appName("claude-code"), S.mcpAppClaudeCode());
  assert.equal(appName("vscode"), S.mcpAppVscode());
  assert.equal(appName("other"), "other");
});

// spec: mcp R1
test("a Connect says what happened, and a program not found offers Choose…", () => {
  const codex: AppRow = { id: "codex", kind: "command", found: false, copy: "" };
  const cursor: AppRow = { id: "cursor", kind: "link", found: false, copy: "" };
  assert.deepEqual(connectedLine(codex, "added"), { text: S.mcpAdded(S.mcpAppCodex()), choose: false });
  assert.deepEqual(connectedLine(codex, "failed"), { text: S.mcpFailed(S.mcpAppCodex()), choose: false });
  assert.deepEqual(connectedLine(codex, "slow"), { text: S.mcpSlow(S.mcpAppCodex()), choose: false });
  assert.deepEqual(connectedLine(cursor, "opened"), { text: S.mcpFinishIn(S.mcpAppCursor()), choose: false });
  assert.deepEqual(connectedLine(codex, "notFound"), { text: S.mcpNotFoundPc(S.mcpAppCodex()), choose: true });
  assert.deepEqual(
    connectedLine(cursor, "notFound"),
    { text: S.mcpNotFoundPc(S.mcpAppCursor()), choose: false },
    "a link has nothing to choose",
  );
  assert.equal(connectedLine(codex, "cancelled"), null);
});

// spec: mcp R1
test("a command is pasted in a terminal and an entry in the app's settings", () => {
  const row = (id: string, kind: AppRow["kind"]): AppRow => ({ id, kind, found: true, copy: "" });
  assert.equal(pasteLine(row("claude-code", "command")), S.mcpPasteConsole());
  assert.equal(pasteLine(row("cursor", "link")), S.mcpPasteSettings(S.mcpAppCursor()));
  assert.equal(pasteLine(row("claude-desktop", "copy")), S.mcpPasteSettings(S.mcpAppClaudeDesktop()));
});
