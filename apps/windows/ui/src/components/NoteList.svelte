<script lang="ts">
  // The Notes list (recording R22, note R7, R21): the notes as the toolbar's search and filters leave them, in the
  // list's order under a header for each day, each row with its people and collection; a click picks one, and a
  // right-click, Shift+F10 or the menu key opens its menu, Move to collection and Delete. When the search and filters
  // leave none, it says so with Clear filters (search R3).
  import { invoke } from "@tauri-apps/api/core";
  import { TauriEvent, listen } from "@tauri-apps/api/event";
  import { getCurrentWindow } from "@tauri-apps/api/window";
  import { onMount, tick } from "svelte";
  import type { NoteListItem, ProgressView } from "../lib/note-file.ts";
  import {
    byDay,
    canTrash,
    emptyNotes,
    rowMeta,
    rowPeople,
    runningProgress,
    tabAfterKey,
    transcribeBar,
  } from "../lib/notes.ts";
  import { NO_COLLECTIONS, collectionOf, type CollectionsView } from "../lib/collections.ts";
  import { latestRead } from "../lib/summary.ts";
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
    ondelete,
    onclear,
    error = $bindable(),
  }: {
    list: { notes: NoteListItem[]; unreadable: number };
    listed: (NoteListItem & { snippet: string | null })[];
    searched: boolean;
    selected: string | undefined;
    steps: StepView[];
    progress: ProgressView | null;
    onpick: (id: string) => void;
    ondelete: (id: string) => void;
    /** Search R3: sets the search and every filter back. */
    onclear: () => void;
    error: string | null;
  } = $props();

  const uid = $props.id();
  // R21: the computer's clock, read again when the list changes and each time the window gets the focus, as Setup R20
  // checks the microphone: the page's focus and Windows' activation of the window. No timer.
  let focused = $state(0);
  const now = $derived.by(() => {
    void listed;
    void focused;
    return new Date();
  });
  const days = $derived(byDay(listed, now));

  // Each call's people and the collections, read again when a note comes or goes and when they change.
  let people = $state<Record<string, string[]>>({});
  let collections = $state<CollectionsView>(NO_COLLECTIONS);
  const readPeople = latestRead(() => invoke<Record<string, string[]>>("notes_attendees"));
  const readCollections = latestRead(() => invoke<CollectionsView>("collections_get"));
  // A row shows none of what cannot be read; the note's page says why.
  async function loadPeople() {
    people = (await readPeople().catch(() => null)) ?? people;
  }
  async function loadCollections() {
    collections = (await readCollections().catch(() => null)) ?? collections;
  }
  const ids = $derived(list.notes.map((n) => n.id).join(" "));
  $effect(() => {
    void ids;
    void loadPeople();
  });
  onMount(() => {
    const woke = () => focused++;
    window.addEventListener("focus", woke);
    const stops = [
      listen("meeting-changed", () => void loadPeople()),
      listen("collections-changed", () => void loadCollections()),
      getCurrentWindow().listen(TauriEvent.WINDOW_FOCUS, woke),
    ];
    void Promise.all(stops).then(() => {
      void loadPeople();
      void loadCollections();
    });
    return () => {
      window.removeEventListener("focus", woke);
      stops.forEach((stop) => void stop.then((unlisten) => unlisten()));
    };
  });

  // R7: a row's menu, where the pointer was or, from the keyboard, at the row's middle, as Chromium places it.
  let menu = $state<{ note: NoteListItem; x: number; y: number } | null>(null);
  let menuBox = $state<HTMLElement | null>(null);
  let opener: HTMLElement | null = null;
  const moves = $derived(collections.collections.length > 0 && !collections.newer);

  function openMenu(event: MouseEvent, note: NoteListItem) {
    event.preventDefault();
    if (!moves && !canTrash(note)) {
      return;
    }
    opener = event.currentTarget as HTMLElement;
    menu = { note, x: event.clientX, y: event.clientY };
    void tick().then(() => {
      if (menu === null || menuBox === null) {
        return;
      }
      // Kept inside the window, as Windows keeps a menu on the screen.
      const box = menuBox.getBoundingClientRect();
      menu.x = Math.max(0, Math.min(menu.x, innerWidth - box.width));
      menu.y = Math.max(0, Math.min(menu.y, innerHeight - box.height));
      menuBox.querySelector<HTMLElement>("[role^='menuitem']")?.focus();
    });
  }

  function closeMenu(back: boolean) {
    menu = null;
    if (back) {
      opener?.focus();
    }
  }

  function menuKey(event: KeyboardEvent) {
    const items = [...(menuBox?.querySelectorAll<HTMLElement>("[role^='menuitem']") ?? [])];
    const next = tabAfterKey(event.key, items, document.activeElement as HTMLElement, ["ArrowUp", "ArrowDown"]);
    if (next !== null) {
      event.preventDefault();
      next.focus();
    } else if (event.key === "Escape" || event.key === "Tab") {
      event.preventDefault();
      closeMenu(true);
    }
  }

  // Collections R5: the move is saved at once, the one checked too, as None for a note no collection holds yet keeps
  // the rules from sorting it after; the rows show it once `collections-changed` comes.
  async function move(note: string, collection: string | null) {
    closeMenu(true);
    error = null;
    try {
      await invoke("collections_change", { change: { kind: "move", note, collection } });
    } catch (e) {
      error = String(e);
    }
  }
</script>

<!-- The rows scroll on their own beside the note; a turn of the wheel over them closes a row's menu, which would stay
     where it was. A scroll the focus makes, as a row focused at the list's edge, or the wheel over the menu, which
     scrolls a menu taller than the window, leaves it open. -->
<section class="list" onwheel={(event) => menu !== null && !menuBox?.contains(event.target as Node) && closeMenu(false)}>
  {#if emptyNotes(list.notes.length, listed.length, searched) === "unmatched"}
    <p class="empty" role="status">{S.notesSearchNone()}</p>
    <button type="button" class="clear" onclick={onclear}>{S.notesSearchClearFilters()}</button>
  {/if}
  <!-- R7: each day a group named by its header, which takes no focus. -->
  {#each days as day, i (day.key)}
    <div class="day" role="group" aria-labelledby="{uid}-day-{i}">
      <p class="header" id="{uid}-day-{i}">{day.label}</p>
      {#each day.notes as note (note.id)}
        {@const running = runningProgress(note, progress)}
        {@const names = rowPeople(people[note.id] ?? [])}
        {@const collection = collectionOf(collections, note.id)}
        <button
          type="button"
          class="note"
          data-note-id={note.id}
          aria-current={selected === note.id ? "true" : undefined}
          onclick={() => onpick(note.id)}
          oncontextmenu={(event) => openMenu(event, note)}
        >
          <span class="title">{note.title}</span>
          <span class="meta">{rowMeta(note, steps, now, progress)}</span>
          <!-- Note R24: the stage is in the line above, as a button's content is not read as parts; the bar only shows it. -->
          {#if running !== null}
            {@const bar = transcribeBar(running)}
            <progress class:still={bar.still} value={bar.value} max={bar.max} aria-hidden="true"></progress>
          {/if}
          {#if names !== "" || collection !== null}
            <span class="tags">
              {#if names !== ""}<span class="people">{names}</span>{/if}
              {#if collection !== null}<span class="collection">{collection.name}</span>{/if}
            </span>
          {/if}
          {#if note.snippet !== null}
            <span class="snippet">{note.snippet}</span>
          {/if}
        </button>
      {/each}
    </div>
  {/each}
  {#if list.unreadable > 0}
    <p class="unreadable">{S.notesUnreadable(String(list.unreadable))}</p>
  {/if}
  {#if menu !== null}
    {@const { note } = menu}
    {@const current = collectionOf(collections, note.id)?.id ?? null}
    <div
      class="menu"
      role="menu"
      tabindex="-1"
      aria-label={note.title}
      bind:this={menuBox}
      style:left="{menu.x}px"
      style:top="{menu.y}px"
      onkeydown={menuKey}
      onfocusout={(event) => {
        if (!menuBox?.contains(event.relatedTarget as Node | null)) {
          closeMenu(false);
        }
      }}
    >
      {#if moves}
        <div role="group" aria-labelledby="{uid}-move">
          <!-- A menu owns only items, groups and separators: the label names the group and is no item of its own. -->
          <p class="label" id="{uid}-move" aria-hidden="true">{S.notesMenuMove()}</p>
          <button type="button" role="menuitemradio" tabindex="-1" aria-checked={current === null} onclick={() => move(note.id, null)}>
            {S.notesCollectionNone()}
          </button>
          {#each collections.collections as c (c.id)}
            <button type="button" role="menuitemradio" tabindex="-1" aria-checked={current === c.id} onclick={() => move(note.id, c.id)}>
              {c.name}
            </button>
          {/each}
        </div>
      {/if}
      {#if canTrash(note)}
        {#if moves}<div class="separator" role="separator"></div>{/if}
        <button
          type="button"
          role="menuitem"
          tabindex="-1"
          title={S.noteRecycle()}
          onclick={() => {
            // Read before the menu, and the note it holds, goes.
            const id = note.id;
            closeMenu(false);
            ondelete(id);
          }}
        >
          {S.noteDelete()}
        </button>
      {/if}
    </div>
  {/if}
</section>

<style>
  /* A list beside the note, as Windows' list-and-detail pages have it: it stays at the top of the page while the note
     scrolls, and its rows scroll on their own. Its width follows the page's, so the note keeps most of it. It lies
     above the note, whose tabs and Jump to live are positioned, as a row's menu, drawn in the list, reaches over them. */
  .list {
    position: sticky;
    top: 0;
    z-index: 1;
    width: clamp(260px, 28%, 320px);
    max-height: calc(100vh - 56px);
    flex-shrink: 0;
    overflow-y: auto;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  .list > *,
  .day > * {
    flex-shrink: 0;
  }
  .day {
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  /* A day's header: Caption 12/16 in semibold, muted, where a row's text starts, with room above it but the first. */
  .header {
    margin: 12px 0 0;
    padding: 0 12px 0 16px;
    color: var(--delia-muted);
    font: 600 12px/16px var(--font-text);
  }
  .day:first-of-type .header {
    margin-top: 0;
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
  /* R7: the call's people, muted as the line above, and its collection as a token, as the note's people are. */
  .tags {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 4px 8px;
  }
  .people {
    min-width: 0;
    color: var(--delia-muted);
    font-size: 13px;
    overflow-wrap: anywhere;
  }
  .collection {
    max-width: 100%;
    box-sizing: border-box;
    padding: 0 6px;
    border: 1px solid var(--stroke-control);
    border-radius: var(--radius-control);
    background: var(--fill-control);
    font: 12px/18px var(--font-text);
    overflow-wrap: anywhere;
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
  .clear {
    align-self: flex-start;
  }
  /* R7: a row's menu, as Windows draws a menu: a raised surface with the overlay's corners and shadow, its items as
     tall as a control, the chosen collection checked in Windows' icon font; within the window's height, scrolling. */
  .menu {
    position: fixed;
    z-index: 10;
    min-width: 200px;
    max-width: 320px;
    max-height: 100vh;
    overflow-y: auto;
    overscroll-behavior: contain;
    box-sizing: border-box;
    padding: 4px 0;
    border: 1px solid var(--stroke-control);
    border-radius: var(--radius-overlay);
    background: var(--delia-surface);
    box-shadow: 0 8px 16px #00000042;
    /* A menu answers its click at once: the shortest fade. */
    animation: fade-in var(--motion-fast) var(--motion-ease);
  }
  .menu .label {
    margin: 0;
    padding: 6px 12px 2px;
    color: var(--delia-muted);
    font: 600 12px/16px var(--font-text);
  }
  .menu button {
    display: block;
    width: calc(100% - 8px);
    margin: 0 4px;
    padding: 5px 12px 6px 32px;
    border: none;
    background: transparent;
    text-align: left;
    overflow-wrap: anywhere;
  }
  .menu button:hover,
  .menu button:focus-visible {
    background: var(--fill-subtle-hover);
  }
  .menu button:focus-visible {
    outline-offset: -2px;
  }
  .menu button[aria-checked="true"] {
    position: relative;
  }
  .menu button[aria-checked="true"]::before {
    /* The check is no part of the item's name; aria-checked says it. */
    content: "\E73E" / "";
    position: absolute;
    left: 10px;
    font: 12px/20px "Segoe Fluent Icons", "Segoe MDL2 Assets";
  }
  .separator {
    height: 1px;
    margin: 4px 0;
    background: var(--stroke-divider);
  }
  /* In a Windows contrast theme the selected note takes its selection colours. Without forced-color-adjust, its text
     would sit on a backplate of the window colour, as dark as HighlightText. */
  @media (forced-colors: active) {
    .note[aria-current="true"] {
      forced-color-adjust: none;
      background: Highlight;
      color: HighlightText;
    }
    .note[aria-current="true"] .meta,
    .note[aria-current="true"] .people {
      color: inherit;
    }
    .note[aria-current="true"] .collection {
      border-color: currentColor;
      background: transparent;
    }
    .separator {
      background: CanvasText;
    }
  }
</style>
