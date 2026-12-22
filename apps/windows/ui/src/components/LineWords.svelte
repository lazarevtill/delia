<script lang="ts">
  // A transcript line's words (docs/specs/note.md R20), as the transcript shows them. In a ready note, Edit text, a
  // pencil at the line's end, opens a field in their place on the words as saved, filler words and all: Enter or a click
  // away saves them, Esc puts them back, and blank words keep the old ones. Only the line's text changes. A save that
  // fails says why on the page. The find bar's matches in them are marked (R26).
  import { invoke } from "@tauri-apps/api/core";
  import { onDestroy, tick } from "svelte";
  import { lineTextToSave, openEdit, saveEdit, startsFrom } from "../lib/edits.ts";
  import { pieces, type Range } from "../lib/find.ts";
  import { S } from "../lib/strings.ts";

  let {
    note,
    line,
    shown,
    editable,
    found = [],
  }: {
    note: string;
    line: { id: string; startMs: number; text: string };
    /** The words as the transcript shows them, without filler words while that switch is on. */
    shown: string;
    editable: boolean;
    /** R26: the find bar's matches in `shown`. */
    found?: readonly Range[];
  } = $props();

  let typed = $state<string | null>(null);
  let field = $state<HTMLTextAreaElement | null>(null);
  let pencil = $state<HTMLButtonElement | null>(null);
  let editing: { end: () => void; cancel: () => void } | null = null;

  let destroyed = false;
  /** How many changes were asked for here: only the newest one's failure brings back what was typed. */
  let asked = 0;

  /** Opens the field on `text`, what a refused save brought back, else on the line's words. */
  async function begin(text: string | null = null) {
    // The note and line as they are now: a list kept across a switch of note may hand this field to another note.
    const id = note;
    const key = `line/${id}/${line.id}/${line.startMs}`;
    // Words still saving are the ones a new change starts from.
    const at = { ...line, text: startsFrom(key, line.text) };
    typed = text ?? at.text;
    editing = openEdit(key, () => typed ?? at.text, (last) => {
      editing = null;
      typed = null;
      // Read again at the end: a change it started from that failed meanwhile is no change of it.
      const text = lineTextToSave(last, startsFrom(key, line.text));
      if (text !== null) {
        const mine = ++asked;
        void saveEdit(id, key, text, () =>
          invoke("notes_edit_line", { id, line: at.id, startMs: at.startMs, text }),
        ).then((saved) => {
          // What was typed comes back to its line, without taking the focus, unless the page shows another by now.
          if (!saved && mine === asked && !destroyed && editable && editing === null && note === id && line.id === at.id) {
            void begin(last);
          }
        });
      }
    });
    if (text === null) {
      await tick();
      field?.focus();
    }
  }

  async function close(cancel: boolean) {
    if (cancel) {
      editing?.cancel();
      editing = null;
      typed = null;
    } else {
      editing?.end();
    }
    await tick();
    pencil?.focus();
  }

  function onkeydown(event: KeyboardEvent) {
    if (event.key === "Enter" && !event.isComposing) {
      event.preventDefault();
      void close(false);
    } else if (event.key === "Escape") {
      event.preventDefault();
      void close(true);
    }
  }

  // Transcribe again, or a run that took the transcript, closes the field unsaved: the shell would refuse it.
  $effect(() => {
    if (!editable) {
      editing?.cancel();
      editing = null;
      typed = null;
    }
  });

  onDestroy(() => {
    destroyed = true;
    editing?.end();
  });
</script>

{#if typed === null}
  <span class="words"
    >{#each pieces(shown, found) as piece}{#if piece.mark === null}{piece.text}{:else}<mark
          class:current={piece.mark === "current"}>{piece.text}</mark
        >{/if}{/each}</span
  >
  {#if editable}
    <button
      bind:this={pencil}
      type="button"
      class="edit"
      aria-label={S.noteLineEdit()}
      title={S.noteLineEdit()}
      onclick={() => begin()}><span aria-hidden="true">{""}</span></button
    >
  {/if}
{:else}
  <textarea
    bind:this={field}
    bind:value={typed}
    class="words"
    rows="2"
    aria-label={S.noteLineEdit()}
    onblur={() => editing?.end()}
    {onkeydown}
  ></textarea>
{/if}

<style>
  /* R26: a match is peach, the current one coral, both opaque under dark text, so they hold 4.5:1 in both themes and on
     a highlighted line. */
  mark {
    border-radius: 2px;
    background: var(--delia-peach);
    color: var(--text-on-accent);
  }
  mark.current {
    background: var(--delia-coral);
    color: var(--text-on-accent);
  }
  @media (forced-colors: active) {
    mark {
      background: Mark;
      color: MarkText;
    }
    mark.current {
      background: Highlight;
      color: HighlightText;
    }
  }
  textarea.words {
    flex: 1;
    min-height: 0;
    resize: vertical;
  }
  /* Windows' own Edit icon, shown at the line's end while the pointer is on it or it has the focus. */
  .edit {
    min-height: 0;
    padding: 0 4px;
    border: none;
    background: none;
    color: var(--delia-muted);
    font: 14px/20px "Segoe Fluent Icons", "Segoe MDL2 Assets", "Delia Fluent Icons";
    opacity: 0;
  }
  :global(li:hover) > .edit,
  .edit:focus-visible {
    opacity: 1;
  }
  .edit:hover {
    color: var(--delia-text);
  }
</style>
