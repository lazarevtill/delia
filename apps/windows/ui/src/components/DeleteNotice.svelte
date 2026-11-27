<script lang="ts" module>
  import { invoke } from "@tauri-apps/api/core";
  import { TauriEvent } from "@tauri-apps/api/event";
  import { getCurrentWindow } from "@tauri-apps/api/window";
  import { UNDO_MS, deletes, type DeletesView } from "../lib/deletes.ts";

  /** Note R17: what the window's deletes hide and show, for every page. */
  export const deleting = $state<DeletesView>({ hidden: new Set(), notice: null, failed: null });

  // The number the shell gave this window: a move asked for once its close began is refused there.
  const windowNumber = (globalThis as { deliaWindow?: number }).deliaWindow ?? 0;

  /** Note R17: the window's one set of deletes. */
  export const noteDeletes = deletes({
    ms: UNDO_MS,
    trash: (id) => invoke("notes_trash", { id, window: windowNumber }),
    start: (run, ms) => {
      const timer = setTimeout(run, ms);
      return () => clearTimeout(timer);
    },
    changed: (view) => Object.assign(deleting, view),
  });

  // A close, by the window's X or by Quit, moves nothing of the notice shown. A plain listener: MyNotes' close listener
  // holds the close and destroys the window.
  void getCurrentWindow().listen(TauriEvent.WINDOW_CLOSE_REQUESTED, () => noteDeletes.drop());
</script>

<script lang="ts">
  // Note R17: the notice of a delete at the window's foot, "Note deleted" with Undo, and a move that failed.
  import { tick } from "svelte";
  import { UNDO, undoKey } from "../lib/shortcuts.ts";
  import { S } from "../lib/strings.ts";

  let { titleOf }: { titleOf: (id: string) => string } = $props();

  const uid = $props.id();
  const words = $derived(
    deleting.notice === null
      ? ""
      : deleting.notice.length === 1
        ? S.notesNoticeDeleted()
        : S.notesNoticeDeletedMany(String(deleting.notice.length)),
  );
  // What the status region reads: the notice's words, a delete joining it changing them, then "Delete undone" after
  // Undo until the next notice.
  let restored = $state(false);
  const said = $derived(deleting.notice !== null ? words : restored ? S.notesNoticeRestored() : "");
  $effect(() => {
    if (deleting.notice !== null) {
      restored = false;
    }
  });

  /** Undo, its notes given back. */
  function undo(): string[] {
    const back = noteDeletes.undo();
    restored = back.length > 0;
    return back;
  }

  // The notice stays while the pointer is over it or the focus in it.
  let pointer = false;
  let focus = false;
  const hold = () => noteDeletes.hold(pointer || focus);
  $effect(() => {
    // Gone, it holds nothing: its elements leave with no pointerleave or focusout.
    if (deleting.notice === null && deleting.failed === null) {
      pointer = focus = false;
      hold();
    }
  });

  /** The focus, which was on the notice that goes, to the row of `id` when the list shows it. */
  function toRow(id: string | undefined) {
    if (id !== undefined) {
      void tick().then(() => document.querySelector<HTMLElement>(`[data-note-id="${CSS.escape(id)}"]`)?.focus());
    }
  }

  // Shortcuts R7: Ctrl+Z while the notice shows, except in a text field, where it undoes typing: editable text, not a
  // check box, a switch or a list, which have no undo of their own.
  function onKey(event: KeyboardEvent) {
    const typing = event.target instanceof HTMLElement && event.target.matches(":read-write");
    if (deleting.notice !== null && undoKey(event, typing)) {
      event.preventDefault();
      undo();
    }
  }
</script>

<svelte:window onkeydown={onKey} />

<!-- Read out politely, from a region in the page before the notice shows; the notice never takes the focus. -->
<span class="said" role="status">{said}</span>
{#if deleting.notice !== null || deleting.failed !== null}
  <div
    class="notice"
    role="group"
    aria-labelledby="{uid}-text"
    onpointerenter={() => ((pointer = true), hold())}
    onpointerleave={() => ((pointer = false), hold())}
    onfocusin={() => ((focus = true), hold())}
    onfocusout={(event) => {
      focus = event.currentTarget.contains(event.relatedTarget as Node | null);
      hold();
    }}
  >
    {#if deleting.notice !== null}
      <span id="{uid}-text" aria-hidden="true">{words}</span>
      <button
        type="button"
        title={UNDO.text}
        aria-keyshortcuts={UNDO.aria}
        aria-describedby="{uid}-text"
        onclick={() => toRow(undo()[0])}
      >
        {S.notesNoticeUndo()}
      </button>
    {:else if deleting.failed !== null}
      {@const { id, text } = deleting.failed}
      <p id="{uid}-text" role="alert"><strong>{titleOf(id)}</strong> <span class="error">{text}</span></p>
      <button
        type="button"
        onclick={() => {
          noteDeletes.dismiss();
          toRow(id);
        }}
      >
        {S.notesNoticeClose()}
      </button>
    {/if}
  </div>
{/if}

<style>
  .said {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
    white-space: nowrap;
  }
  /* A raised surface at the window's foot, as a flyout is drawn: a hairline edge, the overlay's corners and a shadow,
     its words in Body and its button the standard one. */
  .notice {
    position: fixed;
    z-index: 20;
    bottom: 16px;
    left: 50%;
    translate: -50% 0;
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 16px;
    box-sizing: border-box;
    width: max-content;
    max-width: calc(100vw - 32px);
    padding: 8px 8px 8px 16px;
    border: 1px solid var(--stroke-control);
    border-radius: var(--radius-overlay);
    background: var(--delia-surface);
    box-shadow: 0 8px 16px #00000042;
  }
  .notice p {
    flex: 1 1 240px;
    margin: 0;
    overflow-wrap: anywhere;
  }
  strong {
    font-weight: 600;
  }
</style>
