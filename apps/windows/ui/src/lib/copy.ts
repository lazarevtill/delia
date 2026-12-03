// Spec: docs/specs/note.md R27
// Copy on a note's page: the summary, My notes or the transcript, each put on the clipboard at once as plain text and
// as formatted text, so a paste into a mail or a document keeps headings, lists and the speakers in bold, and one into
// a plain field gets the words alone.
import { blocks, type Run } from "./markdown.ts";
import { clock, NOTE_TABS, speakerName, type NoteTab } from "./notes.ts";
import { withoutFillers } from "./fillers.ts";
import type { NoteFile } from "./note-file.ts";

/** What one copy puts on the clipboard: the same text plain and as HTML. */
export type Copied = { plain: string; html: string };

const escape = (text: string) =>
  text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;").replaceAll('"', "&quot;");

/** My notes as typed, without trailing blank space; formatted, each run of lines between blank lines a paragraph. */
export function copyNotes(text: string): Copied {
  const plain = text.trimEnd();
  const html = plain
    .split(/\n\s*\n/)
    .filter((part) => part.trim() !== "")
    .map((part) => `<p>${part.split("\n").map(escape).join("<br>")}</p>`)
    .join("");
  return { plain: plain.trim() === "" ? "" : plain, html };
}

function runsHtml(runs: readonly Run[]): string {
  return runs
    .map(({ text, strong, em, code }) => {
      let html = escape(text);
      html = code ? `<code>${html}</code>` : html;
      html = em ? `<em>${html}</em>` : html;
      return strong ? `<strong>${html}</strong>` : html;
    })
    .join("");
}

/** The summary as its Markdown text; formatted, from the subset the page shows (summary R16), a task's box as ☐ or ☑. */
export function copySummary(text: string): Copied {
  const html = blocks(text)
    .map((block) => {
      if (block.kind === "heading") {
        return `<h${block.level}>${runsHtml(block.runs)}</h${block.level}>`;
      }
      if (block.kind === "paragraph") {
        return `<p>${runsHtml(block.runs)}</p>`;
      }
      const tag = block.ordered ? "ol" : "ul";
      const items = block.items.map(
        (item) => `<li>${item.task === null ? "" : item.task ? "☑ " : "☐ "}${runsHtml(item.runs)}</li>`,
      );
      return `<${tag}>${items.join("")}</${tag}>`;
    })
    .join("");
  return { plain: text, html };
}

/** The transcript, a line each as the Markdown export writes it (R4), "Speaker (1:15): words", the speaker in bold when
 * formatted; while filler words are hidden, without them and without a line of nothing else (fillers R2). */
export function copyTranscript(note: Pick<NoteFile, "speakers" | "lines">, hideFillers: boolean): Copied {
  const shown = note.lines.flatMap((line) => {
    const text = (hideFillers ? withoutFillers(line.text) : line.text).trim();
    return text === "" ? [] : [{ who: speakerName(note as NoteFile, line.speaker), at: clock(line.startMs), text }];
  });
  return {
    plain: shown.map(({ who, at, text }) => `${who} (${at}): ${text}`).join("\n"),
    html: shown.map(({ who, at, text }) => `<p><strong>${escape(who)}</strong> (${at}): ${escape(text)}</p>`).join(""),
  };
}

/** One item of Share's menu: a part to copy, Send to webhook, or the export. */
export type ShareItem = { kind: "copy"; part: NoteTab } | { kind: "send" } | { kind: "export" };

/** Share's menu (R27, webhook R4): Copy summary, Copy My notes and Copy transcript, each while its part has text; then
 * Send to webhook while it can send; then Export as Markdown while the note can be exported; each group set apart from
 * the one above it. */
export function shareMenu(
  has: Record<NoteTab, boolean>,
  send: boolean,
  exportable: boolean,
): { item: ShareItem; apart: boolean }[] {
  const items: ShareItem[] = NOTE_TABS.filter((part) => has[part]).map((part) => ({ kind: "copy", part }));
  if (send) {
    items.push({ kind: "send" });
  }
  if (exportable) {
    items.push({ kind: "export" });
  }
  // The copies come first, so each item after them starts a group.
  return items.map((item, i) => ({ item, apart: i > 0 && item.kind !== "copy" }));
}

let turns = 0;

/** A copy's turn at the clipboard, taken as it starts: whether no copy started since, so one that waited for a save never
 * replaces a later one, from any Copy of the page. */
export function clipboardTurn(): () => boolean {
  const mine = ++turns;
  return () => mine === turns;
}

/** Puts `copied` on the clipboard as plain and formatted text, or plain alone where the WebView takes no HTML, while
 * its copy still has the turn (`current`). */
export async function toClipboard(copied: Copied, current: () => boolean): Promise<void> {
  try {
    await navigator.clipboard.write([
      new ClipboardItem({
        "text/plain": new Blob([copied.plain], { type: "text/plain" }),
        "text/html": new Blob([copied.html], { type: "text/html" }),
      }),
    ]);
  } catch {
    if (current()) {
      await navigator.clipboard.writeText(copied.plain);
    }
  }
}
