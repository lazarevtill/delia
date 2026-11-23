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

/** R20: Re-transcribe of note `id`. One request of a note decides at a time: `close` closes its transcript to changes,
 * false while a request of it still decides, which then adds nothing. A correction still being typed is saved first, as
 * Enter would, so Cancel or a refusal never loses it, and so are the changes asked for before it; then the note as
 * saved, not the page's copy, decides: while it holds edited, `ask` asks whether to replace the changes. `start` asks
 * for the run; the transcript stays closed once it is asked for (`stillClosed`), and otherwise opens again (`reopen`).
 * A refusal is thrown, for the page to say why. */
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
    await editQueue.ended(id);
    const note = await deps.read();
    if (note === null || (note.edited && !(await deps.ask()))) {
      deps.reopen();
      return;
    }
    await deps.start();
  } catch (e) {
    deps.reopen();
    throw e;
  }
}

/** R20: the note whose transcript Re-transcribe keeps closed after the run was asked for, while it waits: only while it
 * is the note shown and still ready, so it takes changes again once the run made it ready, or another note showed. */
export function stillClosed(closed: string | null, shown: { id: string; status: string } | null): string | null {
  return closed !== null && shown !== null && shown.id === closed && shown.status === "ready" ? closed : null;
}
