<script lang="ts">
  // A transcript line's words (docs/specs/note.md R20), as the transcript shows them. In a ready note, Edit text, a
  // pencil among the line's tools (R28), opens a field in their place on the words as saved, filler words and all: Enter or a click
  // away saves them, Esc puts them back, and blank words keep the old ones. Only the line's text changes. A save that
  // fails says why on the page. The find bar's matches in them are marked (R26).
  import { invoke } from "@tauri-apps/api/core";
  import { onDestroy, tick, type Snippet } from "svelte";
  import { lineTextToSave, openEdit, saveEdit, startsFrom } from "../lib/edits.ts";
  import { pieces, type Range } from "../lib/find.ts";
  import { clock } from "../lib/notes.ts";
  import { S } from "../lib/strings.ts";

  let {
    note,
    line,
    shown,
    editable,
    found = [],
    tools,
  }: {
    note: string;
    line: { id: string; startMs: number; text: string };
    /** The words as the transcript shows them, without filler words while that switch is on. */
    shown: string;
    editable: boolean;
    /** R26: the find bar's matches in `shown`. */
    found?: readonly Range[];
    /** R28: the line's other tools, before Edit text. */
    tools: Snippet;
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
  <span class="tools"
    >{@render tools()}{#if editable}<button
        bind:this={pencil}
        type="button"
        class="edit"
        aria-label={`${S.noteLineEdit()}, ${clock(line.startMs)}`}
        title={S.noteLineEdit()}
        onclick={() => begin()}><span aria-hidden="true">{"\uE70F"}</span></button
      >{/if}</span
  ><span class="words"
    >{#each pieces(shown, found) as piece}{#if piece.mark === null}{piece.text}{:else}<mark
          class={{ current: piece.mark === "current" }}>{piece.text}</mark
        >{/if}{/each}</span
  >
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
    text-decoration: underline;
    text-underline-offset: 2px;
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
    display: block;
    width: 100%;
    field-sizing: content;
    min-height: 0;
    resize: vertical;
  }
  /* A line's tools: over its start while the pointer is on the line or the keyboard is on them, so the words read on
     without them. Placed where the line starts, as they have no place of their own. */
  .tools {
    position: absolute;
    z-index: 1;
    display: inline-flex;
    align-items: center;
    gap: 4px;
    padding: 3px;
    border: 1px solid var(--stroke-card);
    border-radius: var(--radius-control);
    background: var(--delia-surface);
    box-shadow: 0 4px 8px rgb(0 0 0 / 0.14);
    line-height: 20px;
    white-space: nowrap;
    user-select: none;
    translate: 0 calc(2px - 100%);
    opacity: 0;
    pointer-events: none;
    /* They stay a moment after the pointer leaves the line, so it can cross another one on its way to them. */
    transition:
      opacity var(--motion-fast) var(--motion-ease) 300ms,
      pointer-events 0s 300ms allow-discrete;
  }
  :global(.line:hover) > .tools,
  .tools:has(:focus-visible) {
    opacity: 1;
    pointer-events: auto;
    transition-delay: 0s;
  }
  /* Nothing to offer: no box. */
  .tools:not(:has(*)) {
    display: none;
  }
  /* Windows' own Edit icon. */
  .edit {
    min-height: 0;
    padding: 0 4px;
    border: none;
    background: none;
    color: var(--delia-muted);
    font: 14px/20px "Segoe Fluent Icons", "Segoe MDL2 Assets", "Delia Fluent Icons";
  }
  .edit:hover {
    color: var(--delia-text);
  }
</style>
