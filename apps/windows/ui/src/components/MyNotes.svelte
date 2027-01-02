<script lang="ts" module>
  import { invoke } from "@tauri-apps/api/core";
  import { getCurrentWindow } from "@tauri-apps/api/window";
  import { SAVE_AFTER_MS, drafts } from "../lib/my-notes.ts";
  import { peopleQueue } from "./People.svelte";
  import { markQueue } from "../lib/marks.ts";
  import { editQueue, endOpenEdits } from "../lib/edits.ts";

  // One set of drafts for the page, so text whose save failed comes back when its note is opened again.
  export const myNotes = drafts((id, text) => invoke("notes_set_my_notes", { id, text }), SAVE_AFTER_MS);

  // A close (the window's X, or Quit) waits for this listener: every text not saved yet is saved, and every change of
  // a call's people (people R3), highlights (marks R2) and the note itself (note R18 to R20) queued, a title, a name
  // or a line's words still typed first ended as Enter would, then Tauri destroys the window. The shell destroys it
  // anyway after `closeSaveWaitMs` (note R12).
  void getCurrentWindow().onCloseRequested(async () => {
    endOpenEdits();
    await Promise.all([myNotes.flushAll(), peopleQueue.flushAll(), markQueue.flushAll(), editQueue.flushAll()]);
  });
</script>

<script lang="ts">
  // My notes (docs/specs/note.md R12): a plain text editor for one note, saved a while after a change, when it loses
  // focus and when it closes. The note page makes one per note, so switching notes closes it.
  import { onMount, untrack } from "svelte";
  import { S } from "../lib/strings.ts";

  // `named`: with no tab above to name it, as in a draft, its name shows.
  let { id, saved, focus = false, named = false }: { id: string; saved: string; focus?: boolean; named?: boolean } =
    $props();

  // Taken once: the note's later changes come from the recorder and the runner, which never change My notes (R11).
  const initial = untrack(() => myNotes.text(id, saved));
  let error = $state<string | null>(null);
  let editor: HTMLTextAreaElement;

  onMount(() => {
    if (untrack(() => focus)) {
      editor.focus(); // setup R13: a draft opens with the cursor in it
    }
    const unwatch = myNotes.watch(id, (e) => (error = e));
    void myNotes.flush(id); // a text whose save failed in an earlier editor is tried again
    return () => {
      unwatch();
      void myNotes.flush(id);
    };
  });
</script>

<label class="my-notes">
  <span class={["label", { unseen: !named }]}>{S.notesMyNotes()}</span>
  <textarea
    bind:this={editor}
    value={initial}
    oninput={(event) => myNotes.edit(id, event.currentTarget.value)}
    onblur={() => void myNotes.flush(id)}
  ></textarea>
</label>
{#if error !== null}
  <p class="error" role="alert">{error} {S.notesMyNotesKept()}</p>
{/if}

<style>
  .my-notes {
    display: flex;
    flex-direction: column;
    gap: 4px;
    margin: 16px 0;
  }
  .label {
    font-weight: 600;
  }
  textarea {
    /* The page's one thing to do here: room to write, growing with the text. */
    min-height: max(8em, 40vh);
    field-sizing: content;
  }
</style>
