<script lang="ts" module>
  import { invoke } from "@tauri-apps/api/core";
  import { getCurrentWindow } from "@tauri-apps/api/window";
  import { SAVE_AFTER_MS, drafts } from "../lib/my-notes.ts";
  import { peopleQueue } from "./People.svelte";
  import { markQueue } from "../lib/marks.ts";

  // One set of drafts for the page, so text whose save failed comes back when its note is opened again.
  export const myNotes = drafts((id, text) => invoke("notes_set_my_notes", { id, text }), SAVE_AFTER_MS);

  // A close (the window's X, or Quit) waits for this listener: every text not saved yet is saved, and every change of
  // a call's people (people R3) and highlights (marks R2) queued, then Tauri destroys the window. The shell destroys
  // it anyway after `closeSaveWaitMs` (note R12).
  void getCurrentWindow().onCloseRequested(async () => {
    await Promise.all([myNotes.flushAll(), peopleQueue.flushAll(), markQueue.flushAll()]);
  });
</script>

<script lang="ts">
  // My notes (docs/specs/note.md R12): a plain text editor for one note, saved a while after a change, when it loses
  // focus and when it closes. The note page makes one per note, so switching notes closes it.
  import { onMount, untrack } from "svelte";
  import { S } from "../lib/strings.ts";

  let { id, saved, focus = false }: { id: string; saved: string; focus?: boolean } = $props();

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
  <span class="label">{S.notesMyNotes()}</span>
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
    min-height: 8em;
    padding: 8px 10px;
    border: 1px solid var(--delia-muted);
    border-radius: 6px;
    background: var(--delia-bg);
    color: var(--delia-text);
    font: inherit;
    resize: vertical;
  }
  .error {
    color: var(--delia-coral);
  }
</style>
