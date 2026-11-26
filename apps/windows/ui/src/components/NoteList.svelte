<script lang="ts">
  // The Notes list (recording R22, note R21): the notes as the toolbar's search and filters leave them, newest first, and
  // a click that picks one.
  import type { NoteListItem, ProgressView } from "../lib/note-file.ts";
  import { rowMeta, runningProgress, transcribeBar } from "../lib/notes.ts";
  import type { StepView } from "../lib/setup.ts";
  import { S } from "../lib/strings.ts";

  let {
    list,
    listed,
    searched,
    selected,
    steps,
    progress,
    onpick,
  }: {
    list: { notes: NoteListItem[]; unreadable: number };
    listed: (NoteListItem & { snippet: string | null })[];
    searched: boolean;
    selected: string | undefined;
    steps: StepView[];
    progress: ProgressView | null;
    onpick: (id: string) => void;
  } = $props();
</script>

<!-- The rows scroll on their own beside the note. -->
<section class="list">
  {#if list.notes.length === 0}
    <p class="empty">{S.notesEmpty()}</p>
    <!-- Import R1: a file can be dropped on the window, said where there is nothing yet. -->
    <p class="empty">{S.notesEmptyDrop()}</p>
  {:else if searched && listed.length === 0}
    <p class="empty" role="status">{S.notesSearchNone()}</p>
  {/if}
  {#each listed as note (note.id)}
    {@const running = runningProgress(note, progress)}
    <button
      type="button"
      class="note"
      data-note-id={note.id}
      aria-current={selected === note.id ? "true" : undefined}
      onclick={() => onpick(note.id)}
    >
      <span class="title">{note.title}</span>
      <span class="meta">{rowMeta(note, steps, new Date(), progress)}</span>
      <!-- Note R24: the stage is in the line above, as a button's content is not read as parts; the bar only shows it. -->
      {#if running !== null}
        {@const bar = transcribeBar(running)}
        <progress class:still={bar.still} value={bar.value} max={bar.max} aria-hidden="true"></progress>
      {/if}
      {#if note.snippet !== null}
        <span class="snippet">{note.snippet}</span>
      {/if}
    </button>
  {/each}
  {#if list.unreadable > 0}
    <p class="unreadable">{S.notesUnreadable(String(list.unreadable))}</p>
  {/if}
</section>

<style>
  /* A list beside the note, as Windows' list-and-detail pages have it: it stays at the top of the page while the note
     scrolls, and its rows scroll on their own. Its width follows the page's, so the note keeps most of it. */
  .list {
    position: sticky;
    top: 0;
    width: clamp(260px, 28%, 320px);
    max-height: calc(100vh - 56px);
    flex-shrink: 0;
    overflow-y: auto;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  .list > * {
    flex-shrink: 0;
  }
  /* The list's box clips what is drawn outside it: a row's focus ring goes inside its edge. */
  .note:focus-visible {
    outline-offset: -2px;
  }
  /* A narrow window: the list above the note, each the page's width. */
  @media (max-width: 900px) {
    /* The list stays in the page's flow, its rows within 55 % of the window's height, scrolling on their own, so the
       note it opens shows below it at once. */
    .list {
      position: static;
      width: auto;
      max-height: 55vh;
    }
  }
  /* A list item: the subtle fill on hover and when selected, with the selection indicator at its start. */
  .note {
    position: relative;
    display: flex;
    flex-direction: column;
    gap: 2px;
    padding: 8px 12px 8px 16px;
    border: none;
    background: transparent;
    color: inherit;
    text-align: left;
  }
  .note:hover,
  .note[aria-current="true"] {
    background: var(--fill-subtle-hover);
  }
  .note:active {
    background: var(--fill-subtle-pressed);
    color: inherit;
  }
  .note[aria-current="true"]::before {
    content: "";
    position: absolute;
    left: 0;
    top: 50%;
    width: 3px;
    height: 16px;
    border-radius: 2px;
    background: var(--delia-coral);
    translate: 0 -50%;
  }
  .note .title {
    font-weight: 600;
  }
  .note progress {
    height: 2px;
    margin: 4px 0 2px;
  }
  /* A line that wraps never leaves one word alone on its last line. */
  .meta {
    color: var(--delia-muted);
    font-size: 13px;
    text-wrap: pretty;
  }
  .unreadable {
    color: var(--delia-muted);
  }
  .note .snippet {
    color: var(--delia-muted);
    font-size: 13px;
    overflow-wrap: anywhere;
  }
  .empty {
    color: var(--delia-muted);
  }
  /* In a Windows contrast theme the selected note takes its selection colours. Without forced-color-adjust, its text
     would sit on a backplate of the window colour, as dark as HighlightText. */
  @media (forced-colors: active) {
    .note[aria-current="true"] {
      forced-color-adjust: none;
      background: Highlight;
      color: HighlightText;
    }
    .note[aria-current="true"] .meta {
      color: inherit;
    }
  }
</style>
