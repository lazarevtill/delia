<script lang="ts">
  // A note's title, edited in place (docs/specs/note.md R18): a click or Enter on it puts the cursor in it; Enter or a
  // click away saves it, Esc puts it back, a blank one goes back to the one before. The note page makes one per note,
  // so an edit still typed when another note opens is saved to its own note. A save that fails says why on the page,
  // and the field shows again what was typed.
  import { invoke } from "@tauri-apps/api/core";
  import { onDestroy, tick } from "svelte";
  import { openEdit, saveEdit, startsFrom, titleToSave } from "../lib/edits.ts";
  import { S } from "../lib/strings.ts";

  let { id, title }: { id: string; title: string } = $props();

  /** What the field holds while it is open, else null. */
  let typed = $state<string | null>(null);
  /** The newest title asked for, shown until the note as saved comes back with it. */
  let saving = $state<string | null>(null);
  /** How many titles were asked for: only the newest one's failure brings back what was typed. */
  let asked = 0;
  let field = $state<HTMLInputElement | null>(null);
  let shown = $state<HTMLButtonElement | null>(null);
  let heading = $state<HTMLHeadingElement | null>(null);
  let editing: { end: () => void; cancel: () => void } | null = null;
  let destroyed = false;

  $effect(() => {
    if (title === saving) {
      saving = null;
    }
  });

  /** Opens the field on `text`, else on the title a new change starts from: one still saving, else the saved one. */
  async function begin(text: string | null, focus: boolean) {
    const note = id;
    const key = `title/${note}`;
    const before = startsFrom(key, title);
    typed = text ?? before;
    editing = openEdit(key, () => typed ?? before, (last) => {
      editing = null;
      typed = null;
      // Read again at the end: a change it started from that failed meanwhile is no change of it.
      const next = titleToSave(last, startsFrom(key, title));
      if (next === null) {
        return;
      }
      const mine = ++asked;
      saving = next;
      void saveEdit(note, key, next, () => invoke("notes_rename", { id: note, title: next })).then((saved) => {
        if (!saved && mine === asked) {
          saving = null;
          // Gone with its note, it brings back nothing: the page has said why.
          if (editing === null && !destroyed) {
            void begin(last, false); // what was typed stays in the field, without taking the focus
          }
        }
      });
    });
    if (focus) {
      await tick();
      field?.focus();
      field?.select();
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
    shown?.focus();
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

  /** R18: Rename from a row's menu (R7): the field opens on the title with the cursor in it, as a click on it does. */
  export function rename() {
    if (editing === null) {
      void begin(null, true);
    } else {
      // A field already open, as one a failed save brought back, keeps what it holds and takes the cursor.
      field?.focus();
      field?.select();
    }
  }

  /** Search R3: the heading takes the focus, as a Settings group's does, with no Tab stop of its own; the page's own
   * scroll stays. */
  export function focus() {
    heading?.focus({ preventScroll: true });
  }

  onDestroy(() => {
    destroyed = true;
    editing?.end();
  });
</script>

{#if typed === null}
  <h2 bind:this={heading} tabindex="-1">
    <button
      bind:this={shown}
      type="button"
      class="title"
      title={S.noteRename()}
      onclick={() => begin(null, true)}>{saving ?? title}</button
    >
  </h2>
{:else}
  <input
    bind:this={field}
    class="title"
    aria-label={S.noteTitle()}
    bind:value={typed}
    onblur={() => editing?.end()}
    {onkeydown}
  />
{/if}

<style>
  h2 {
    margin: 0 0 4px;
  }
  /* The heading itself, its text where the page's text starts, with a subtle fill under the pointer; the field takes
     its place at the same size. */
  .title {
    box-sizing: border-box;
    display: block;
    width: calc(100% + 11px);
    margin: 0 0 4px -11px;
    padding: 4px 6px 4px 10px;
    font: 600 20px/28px var(--font-display);
    text-align: left;
    overflow-wrap: anywhere;
  }
  button.title {
    margin-bottom: 0;
    border-color: transparent;
    background: transparent;
  }
  button.title:hover {
    background: var(--fill-subtle-hover);
  }
  button.title:active {
    background: var(--fill-subtle-pressed);
    color: inherit;
  }
</style>
