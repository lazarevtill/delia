// Spec: docs/specs/mcp.md
// R1: Settings › AI apps: a row for each AI app, its name, and the line Connect or Copy leaves under it.

import { S } from "./strings.ts";

export type AppKind = "command" | "link" | "copy";

export interface AppRow {
  id: string;
  kind: AppKind;
  found: boolean;
  /** What Copy gives, with the helper's path in it. */
  copy: string;
}

export interface McpView {
  on: boolean;
  rows: AppRow[];
}

/** The answer of `mcp_connect`. */
export type Connected = "added" | "failed" | "slow" | "opened" | "notFound" | "cancelled";

/** An app's name; an id the window does not know is shown as it is. */
export function appName(id: string): string {
  const names: Record<string, () => string> = {
    "claude-code": S.mcpAppClaudeCode,
    codex: S.mcpAppCodex,
    "claude-desktop": S.mcpAppClaudeDesktop,
    cursor: S.mcpAppCursor,
    vscode: S.mcpAppVscode,
  };
  return names[id]?.() ?? id;
}

/** The line a Connect leaves under its row; none for a cancelled Choose…. A command app's program not found offers
 * Choose…; a link has nothing to choose. */
export function connectedLine(row: AppRow, connected: Connected): { text: string; choose: boolean } | null {
  const name = appName(row.id);
  switch (connected) {
    case "added":
      return { text: S.mcpAdded(name), choose: false };
    case "failed":
      return { text: S.mcpFailed(name), choose: false };
    case "slow":
      return { text: S.mcpSlow(name), choose: false };
    case "opened":
      return { text: S.mcpFinishIn(name), choose: false };
    case "notFound":
      return { text: S.mcpNotFoundPc(name), choose: row.kind === "command" };
    case "cancelled":
      return null;
  }
}

/** Where a copied text goes: a terminal for a command, the app's own settings for an entry. */
export function pasteLine(row: AppRow): string {
  return row.kind === "command" ? S.mcpPasteConsole() : S.mcpPasteSettings(appName(row.id));
}
