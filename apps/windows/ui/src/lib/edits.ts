// Spec: docs/specs/note.md
// The user's changes on the note page (R18 to R20): each note's changes saved in turn, and the edits still being typed,
// which a close, an export and Re-transcribe end first, as Enter would.
import { markSaves } from "./marks.ts";
import { S } from "./strings.ts";

/** Each note's changes, saved in turn as highlights are (marks R2): the export and the close wait for them, and `watch`
 * tells the page how each ended, also a page opened after the one that asked. */
export const editQueue = markSaves();

/** The edits still being typed, each with what ends it as Enter would. */
export const openEdits = new Map<string, () => void>();

/** The newest value asked for of each field, by `title/<note>`, `speaker/<note>/<id>` or `line/<note>/<id>/<start>`,
 * with its note and whether it was saved, until the note is shown again after it was saved, or its save fails. */
const asked = new Map<string, { note: string; value: string; saved: boolean }>();
/** Each note's newest change still saving. */
const newest = new Map<string, Promise<boolean>>();

/** Queues a change of note `id` that gives `field` the value `value`; resolves whether it was saved. */
export function saveEdit(id: string, field: string, value: string, save: () => Promise<unknown>): Promise<boolean> {
  const entry = { note: id, value, saved: false };
  asked.set(field, entry);
  const result = editQueue.run(id, save);
  newest.set(id, result);
  void result.then((saved) => {
    entry.saved = saved;
    if (!saved && asked.get(field) === entry) {
      asked.delete(field);
    }
    if (newest.get(id) === result) {
      newest.delete(id);
    }
  });
  return result;
}

/** What a field opened again starts from: the change of it still saving or saved and not shown yet, else `shown`, the
 * note as the page has it, so a second change made before the first came back never starts from the words before. */
export function startsFrom(field: string, shown: string): string {
  return asked.get(field)?.value ?? shown;
}

/** The page shows note `id` as read again: its changes saved before are in it, or a transcript made since replaced
 * them, so a field opens on what the page shows. */
export function noteShown(id: string): void {
  for (const [field, entry] of asked) {
    if (entry.note === id && entry.saved) {
      asked.delete(field);
    }
  }
}

/** Whether what reads or sends note `id` can go: its edits still being typed are ended as Enter would, and it waits for
 * the changes still saving; false when the newest of them failed, which the page has said. */
export async function editsSaved(id: string): Promise<boolean> {
  endOpenEdits();
  return (await newest.get(id)) ?? true;
}

/** Ends every edit still being typed, as Enter would, so its save is queued before anything waits for the queue. */
export function endOpenEdits(): void {
  for (const end of [...openEdits.values()]) {
    end();
  }
}

/** An edit being typed, open in `openEdits` under `key`: `end` saves what `typed` gives once, as Enter, a blur or a close
 * does; `cancel` drops it, as Esc does; after either, both do nothing. `save` names its own note, so an edit ended after
 * the page went on to another note saves to the note it was typed in. */
export function openEdit(
  key: string,
  typed: () => string,
  save: (text: string) => void,
): { end: () => void; cancel: () => void } {
  let open = true;
  const close = () => {
    open = false;
    if (openEdits.get(key) === end) {
      openEdits.delete(key);
    }
  };
  function end() {
    if (open) {
      close();
      save(typed());
    }
  }
  openEdits.set(key, end);
  return {
    end,
    cancel() {
      if (open) {
        close();
      }
    },
  };
}

/** R18: the title to save from what was typed, without its leading and trailing whitespace; null, keeping the title,
 * when that is blank or the title it had. */
export function titleToSave(typed: string, before: string): string | null {
  const title = typed.trim();
  return title === "" || title === before ? null : title;
}

/** R19: the name Delia gives a speaker by itself, as the shell does: Me, Others, or Person and the number of its id. */
export function automaticName(speaker: { id: string; isMe: boolean }): string {
  if (speaker.isMe) {
    return S.notesSpeakerMe();
  }
  if (speaker.id === "others") {
    return S.notesSpeakerOthers();
  }
  const number = /^p(\d+)$/.exec(speaker.id)?.[1];
  return number === undefined ? speaker.id : S.notesSpeakerPerson(String(Number(number)));
}

/** R19: the name to save from what was typed, without its leading and trailing whitespace, empty for the name Delia
 * gives by itself; null when the speaker would keep the name it has. */
export function nameToSave(typed: string, speaker: { id: string; name: string; isMe: boolean }): string | null {
  const name = typed.trim();
  return (name === "" ? automaticName(speaker) : name) === speaker.name ? null : name;
}

/** R20: the words to save from what was typed into a field opened on the line's words as saved, not as the transcript
 * shows them without filler words; null, keeping them, when they are blank or the same. */
export function lineTextToSave(typed: string, saved: string): string | null {
  const text = typed.trim();
  return text === "" || text === saved ? null : text;
}

/** R20: Re-transcribe of note `id`. One request of a note decides at a time: `close` closes its transcript to changes
 * until the run is asked for or not (`reopen`), false while a request of it still decides, which then adds nothing. A
 * correction still being typed is saved first, as Enter would, so Cancel or a refusal never loses it, and so are the
 * changes asked for before it, and nothing runs when the newest of them failed; then the note as saved, not the page's
 * copy, decides: while it holds edited, `ask` asks whether to replace the changes, and `start` asks for the run. While the run waits or runs, the shell refuses changes
 * of the transcript. A refusal is thrown, for the page to say why. */
export async function askRetranscribe(
  id: string,
  deps: {
    close: () => boolean;
    reopen: () => void;
    read: () => Promise<{ edited: boolean } | null>;
    ask: () => Promise<boolean>;
    start: () => Promise<unknown>;
  },
): Promise<void> {
  endOpenEdits();
  if (!deps.close()) {
    return;
  }
  try {
    if (!(await editsSaved(id))) {
      throw S.noteChangeFailed();
    }
    const note = await deps.read();
    if (note !== null && (!note.edited || (await deps.ask()))) {
      await deps.start();
    }
  } finally {
    deps.reopen();
  }
}
