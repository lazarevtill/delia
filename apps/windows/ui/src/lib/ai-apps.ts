// Spec: docs/specs/mcp.md
// R1: Connect AI assistants: a row for each AI app, its name, and the line Connect or Copy leaves under it.

import { pillSwitch } from "./pill.ts";
import { S } from "./strings.ts";

export type AppKind = "command" | "link" | "prompt" | "copy" | "terminal";

export interface AppRow {
  id: string;
  kind: AppKind;
  found: boolean;
  /** What Copy gives, with the helper's path in it: a command, an entry, or a request to the app's assistant. */
  copy: string;
  /** The JSON alone, for manual setup without a command or assistant. */
  entry?: string | null;
}

export interface McpView {
  on: boolean | null;
  helperReady: boolean;
  restartRequired?: boolean;
  rows: AppRow[];
}

/** The answer of `mcp_connect`. */
export type Connected = "added" | "existing" | "failed" | "removed" | "slow" | "opened" | "notFound" | "cancelled";

/** An app's name; an id the window does not know is shown as it is. */
export function appName(id: string): string {
  const names: Record<string, () => string> = {
    "claude-code": S.mcpAppClaudeCode,
    codex: S.mcpAppCodex,
    copilot: S.mcpAppCopilot,
    antigravity: S.mcpAppAntigravity,
    "claude-desktop": S.mcpAppClaudeDesktop,
    "chatgpt-desktop": S.mcpAppChatgpt,
    cursor: S.mcpAppCursor,
    vscode: S.mcpAppVscode,
    "other-mcp": S.mcpAppOther,
  };
  return names[id]?.() ?? id;
}

/** Name the effect before a click enables access. Packaged Linux apps only offer a host command. */
export function setupButtons(row: AppRow) {
  const name = appName(row.id);
  const draft = row.kind === "prompt";
  const connect = row.kind === "copy" || row.kind === "terminal" ? undefined
    : draft ? { title: S.mcpOpenDraft(), label: S.mcpOpenDraftLabel(name) }
    : row.id === "vscode" ? { title: S.mcpEditorProfile(), label: S.mcpEditorProfileLabel(name) }
    : { title: S.mcpConnect(), label: S.mcpConnectLabel(name) };
  const copy = draft || row.id === "chatgpt-desktop"
    ? { title: S.mcpCopyRequest(), label: S.mcpCopyRequestLabel(name) }
    : row.kind === "command" || row.kind === "terminal"
      ? { title: S.mcpCopyCommand(), label: S.mcpCopyCommandLabel(name) }
      : { title: S.mcpCopyEntry(), label: S.mcpCopyEntryLabel(name) };
  const entry = (draft || row.kind === "terminal") && row.entry
    ? { title: S.mcpCopyEntry(), label: S.mcpCopyEntryLabel(name) } : undefined;
  return { connect, copy, entry };
}

/** Show where to check status without adding anything to the setup command on the clipboard. */
function withConnectionCheck(row: AppRow, text: string): string {
  if (row.kind !== "command" && row.kind !== "terminal") return text;
  if (row.id === "copilot") return text + " " + S.mcpCheckCopilot();
  if (row.id === "antigravity") return text + " " + S.mcpCheckAntigravity();
  if (row.id === "claude-code") return text + " " + S.mcpCheckClaude(appName(row.id));
  if (row.id === "codex") return text + " " + S.mcpCheckConnection(appName(row.id));
  return text;
}

/** The line a Connect leaves under its row; none for a cancelled Choose…. A command app's program not found offers
 * Choose…; a link has nothing to choose. */
export function connectedLine(row: AppRow, connected: Connected): { text: string; choose: boolean } | null {
  const name = appName(row.id);
  switch (connected) {
    case "added":
      return { text: withConnectionCheck(row, S.mcpAdded(name)), choose: false };
    case "existing":
      if (row.id === "copilot") return { text: S.mcpCopilotExisting() + " " + S.mcpCopilotMoved(), choose: false };
      return { text: S.mcpCodexExisting(), choose: false };
    case "failed":
      if (row.id === "copilot") return { text: withConnectionCheck(row, S.mcpFailed(name)), choose: false };
      return { text: S.mcpFailed(name), choose: false };
    case "removed":
      return { text: S.mcpRemoved(name), choose: false };
    case "slow":
      return { text: S.mcpSlow(name), choose: false };
    case "opened":
      return { text: row.kind === "prompt" ? S.mcpSendIn(name) : S.mcpFinishIn(name), choose: false };
    case "notFound":
      if (row.kind === "link" || row.kind === "prompt") {
        return { text: S.mcpLinkFailed(name, S.mcpCopyEntry()), choose: false };
      }
      return { text: S.mcpNotFoundPc(name), choose: row.kind === "command" };
    case "cancelled":
      return null;
  }
}

/** Shown before the user gives an app the setup text. */
export function setupHint(row: AppRow): string | undefined {
  if (row.id === "antigravity") return S.mcpAntigravityList() + " " + S.mcpAntigravityHint();
  if (row.id === "codex") return S.mcpCodexHint();
  if (row.id === "copilot") return row.kind === "terminal" ? S.mcpCopilotTerminal() : S.mcpCopilotHint() + " " + S.mcpCopilotShell();
  if (row.id === "vscode") return S.mcpVscodeHint();
  if (row.kind === "prompt") return S.mcpDraftHint();
  if (row.id === "chatgpt-desktop") return S.mcpPluginHint();
  if (row.id === "other-mcp") return S.mcpOtherHint();
  return undefined;
}

/** Where a copied text goes: a terminal for a command, a chat for a request, the app's own settings for an entry. */
export function pasteLine(row: AppRow): string {
  if (row.id === "vscode") return S.mcpPasteVscode();
  if (row.id === "cursor") return S.mcpPasteCursor();
  if (row.id === "chatgpt-desktop") return S.mcpPastePlugin();
  if (row.id === "other-mcp") return S.mcpPasteOther();
  if (row.kind === "prompt") {
    return S.mcpPasteChat(appName(row.id));
  }
  return row.kind === "command" || row.kind === "terminal"
    ? withConnectionCheck(row, S.mcpPasteConsole())
    : S.mcpPasteSettings(appName(row.id));
}

type Outcome = Connected | "copied" | "copiedEntry" | "copyFailed" | "entryFailed";

/** Codex can update an entry in place. Only Claude Code needs a removal after an unsuccessful add. */
export function canReplace(row: AppRow, outcome?: Outcome): boolean {
  return row.kind === "command" && ((row.id === "codex" && outcome === "existing") ||
    (row.id === "claude-code" && outcome === "failed"));
}

function entryHint(row: AppRow): string {
  return row.id === "antigravity" ? S.mcpPasteAntigravity()
    : [S.mcpManualOpen(), S.mcpManual(), S.mcpManualCheck()].join(" ");
}

/** A refused clipboard write leaves only what that button would have copied. */
export function manualSetup(row: AppRow, outcome?: Outcome) {
  if (outcome === "entryFailed" && row.entry) return { text: row.entry, hint: entryHint(row) };
  if (outcome === "copyFailed") return { text: row.copy, hint: pasteLine(row) };
  return undefined;
}
type Action = "connect" | "choose" | "copy" | "replace";

interface SetupState {
  on: boolean | null;
  known: boolean;
  helperReady: boolean;
  restartRequired: boolean;
  rows: AppRow[];
  saving: number;
  running: Record<string, Action | undefined>;
  outcomes: Record<string, Outcome | undefined>;
  // Copying a command or retrying an add does not confirm the old entry was replaced.
  removed: Record<string, boolean | undefined>;
  error: string | null;
}

interface SetupIO {
  read(): Promise<McpView>;
  save(on: boolean): Promise<void>;
  connect(id: string, choose: boolean, replace: boolean): Promise<Connected>;
  write(text: string): Promise<void>;
  clipboardTurn(): () => boolean;
}

export function setupState(): SetupState {
  return { on: null, known: false, helperReady: false, restartRequired: false, rows: [], saving: 0, running: {}, outcomes: {}, removed: {}, error: null };
}

/** Keep one queue per window across page and language changes. A new Off invalidates requests
 * already waiting on a save, a program picker or a client, even if access is enabled again. */
export function assistantSetup(state: SetupState, io: SetupIO) {
  let revocation = 0;
  let reading = 0;
  // The switch is optimistic while saving. An unconfirmed Off must never become a disabled Off
  // when the write and its follow-up read both fail.
  let confirmed = state.known ? state.on : null;
  const chosen = new Set<string>();
  const saved = pillSwitch(
    async () => {
      const mine = ++reading;
      const view = await io.read().catch((error) => {
        if (mine === reading) state.helperReady = false;
        throw error;
      });
      if (mine === reading) {
        state.rows = view.rows;
        state.restartRequired = view.restartRequired === true;
        state.helperReady = view.on !== null && view.helperReady && !state.restartRequired;
        if (view.on !== null) confirmed = view.on;
      }
      if (view.on === null) throw view.restartRequired ? S.mcpSettingsRestart() : S.mcpAccessUnverified();
      return view.on;
    },
    async (on) => {
      await io.save(on);
      reading++;
      confirmed = on;
      if (!on) {
        // Revocation stops access. It cannot undo a removal the client has already confirmed.
        state.outcomes = {};
        for (const id of Object.keys(state.removed)) state.outcomes[id] = "removed";
        chosen.clear();
      }
    },
    (on) => { state.on = on; state.known = true; },
    (error) => { state.error = error; state.on = confirmed; state.known = false; },
  );

  async function change(on: boolean) {
    if (state.restartRequired || (on && !state.helperReady)) return false;
    if (!on) revocation++;
    state.error = null;
    const changing = !state.known || state.on !== on || state.saving > 0;
    if (changing) state.saving++;
    try {
      return await saved.change(on);
    } finally {
      if (changing) state.saving--;
    }
  }

  async function connect(row: AppRow, choose = false, replace = false) {
    const id = row.id;
    if (state.running[id] || !state.helperReady || row.kind === "terminal" || row.kind === "copy") return;
    if (replace && (state.removed[id] || !canReplace(row, state.outcomes[id]))) return;
    const token = revocation;
    const previous = state.outcomes[id];
    const pick = choose || (replace && previous !== "existing" && chosen.has(id));
    const keep = previous === "notFound" || previous === "existing" || previous === "failed" || previous === "removed" || previous === "slow";
    if (!keep) delete state.outcomes[id];
    state.running[id] = replace ? "replace" : choose ? "choose" : "connect";
    try {
      if (!(await change(true)) || token !== revocation || !state.helperReady || !state.on) return;
      const result = await io.connect(id, pick, replace);
      if (result === "removed") {
        state.removed[id] = true;
        state.outcomes[id] = result;
        return;
      }
      if (result === "added") {
        delete state.removed[id];
        if (state.outcomes[id] === "removed") delete state.outcomes[id];
      }
      if (token !== revocation || result === "cancelled") return;
      if (pick) chosen.add(id);
      else chosen.delete(id);
      state.outcomes[id] = result;
    } catch (e) {
      if (token === revocation) state.error = String(e);
    } finally {
      state.running[id] = undefined;
    }
  }

  async function copy(row: AppRow, entry = false) {
    const text = entry ? row.entry : row.copy;
    if (!text || state.running[row.id] || !state.helperReady) return;
    const token = revocation;
    // The clipboard turn starts at the click, so a later copy anywhere wins (note R27).
    const current = io.clipboardTurn();
    state.running[row.id] = "copy";
    try {
      if (!(await change(true)) || token !== revocation || !current() || !state.helperReady || !state.on) {
        if (token === revocation && state.outcomes[row.id] !== "removed") delete state.outcomes[row.id];
        return;
      }
      await io.write(text);
      if (token === revocation && current()) state.outcomes[row.id] = entry ? "copiedEntry" : "copied";
    } catch {
      if (token === revocation && current()) state.outcomes[row.id] = entry ? "entryFailed" : "copyFailed";
    } finally {
      state.running[row.id] = undefined;
    }
  }
  async function refresh() {
    state.error = null;
    await saved.refresh();
  }
  return { refresh, change, connect, copy };
}

export function setupMessage(row: AppRow, action?: Action, outcome?: Outcome): string {
  const name = appName(row.id);
  if (action === "copy") return S.mcpCopying(name);
  if (action) return row.kind === "prompt" ? S.mcpOpeningDraft(name) : S.mcpConnecting(name);
  switch (outcome) {
    case "copied": return S.mcpCopied() + ". " + pasteLine(row);
    case "copiedEntry": return S.mcpCopied() + ". " + entryHint(row);
    case "entryFailed":
    case "copyFailed": return S.mcpCopyFailed(name);
    case undefined: return "";
    default: return connectedLine(row, outcome)?.text ?? "";
  }
}
