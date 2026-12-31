<script lang="ts">
  // The Notes list (recording R22, note R7, R21): the notes as the toolbar's search and filters leave them, in the
  // list's order under a header for each day, each row with its people and collection; a click picks one, Ctrl and
  // Shift choose several for the selection bar, the Delete key deletes (R17), and a right-click, Shift+F10 or the menu
  // key opens a row's menu, Move to collection and Delete. When the search and filters
  // leave none, it says so with Clear filters (search R3).
  import { invoke } from "@tauri-apps/api/core";
  import { TauriEvent, listen } from "@tauri-apps/api/event";
  import { getCurrentWindow } from "@tauri-apps/api/window";
  import { onMount, tick, untrack } from "svelte";
  import type { NoteListItem, ProgressView } from "../lib/note-file.ts";
  import {
    afterTrash,
    byDay,
    canTrash,
    deletesRow,
    rowMeta,
    rowPeople,
    rowsBetween,
    runningProgress,
    tabAfterKey,
    toggleRow,
    transcribeBar,
  } from "../lib/notes.ts";
  import { NO_COLLECTIONS, collectionOf, moveSelection, type CollectionsView } from "../lib/collections.ts";
  import { latestRead } from "../lib/summary.ts";
  import { chooseAllKey } from "../lib/shortcuts.ts";
  import type { StepView } from "../lib/setup.ts";
  import { S } from "../lib/strings.ts";

  let {
    list,
    listed,
    unmatched,
    selected,
    steps,
    progress,
    onpick,
    ondelete,
    onrename,
    onclear,
    error = $bindable(),
  }: {
    list: { notes: NoteListItem[]; unreadable: number };
    listed: (NoteListItem & { snippet: string | null })[];
    /** Search R3: the search and filters leave none of the notes. */
    unmatched: boolean;
    selected: string | undefined;
    steps: StepView[];
    progress: ProgressView | null;
    onpick: (id: string) => void;
    /** Note R17: the notes deleted, which leave the list with one Undo notice. */
    ondelete: (ids: string[]) => void;
    /** R7, R18: a row's Rename: the note shows with its title being edited. */
    onrename: (id: string) => void;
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

  // R7: the notes chosen with Ctrl or Shift, and the row a Shift range starts from: the one last clicked or chosen with
  // Ctrl, else the note shown, else the row itself, the first of them the list shows. Only the listed ones count, in
  // the list's order, and a note the list no longer shows, as a search or a filter hides it, leaves the choice.
  let chosen = $state<string[]>([]);
  let anchor: string | null = null;
  // Whether a choice is under way, so one emptied by Ctrl never takes the note shown back.
  let choosing = false;
  // The first of `from` the list shows: where a Shift range starts, kept as the anchor so it holds while it grows.
  const start = (from: (string | null | undefined)[]) =>
    from.find((id) => id != null && listed.some((n) => n.id === id)) ?? null;
  $effect(() => {
    const shown = new Set(listed.map((n) => n.id));
    chosen = untrack(() => chosen.filter((id) => shown.has(id)));
  });
  const pickedIds = $derived(new Set(chosen));
  const picked = $derived(pickedIds.size ? listed.filter((n) => pickedIds.has(n.id)) : []);
  const count = $derived(S.notesSelectionCount(String(picked.length)));
  // The list is one Tab stop, as a Windows list is: the row the focus was on last, else the note shown, else the first.
  let focusedRow = $state<string | null>(null);
  $effect(() => {
    void selected;
    // A row with the focus keeps the stop, as when the note picked shows once the focus has moved on.
    if (!untrack(() => listBox)?.contains(document.activeElement)) {
      focusedRow = null;
    }
  });
  const tabStop = $derived(
    [focusedRow, selected].find((id) => id != null && listed.some((n) => n.id === id)) ?? listed[0]?.id,
  );
  let listBox = $state<HTMLElement | null>(null);
  let selectionBar = $state<HTMLElement | null>(null);

  /** R7: what a row's menu and the Delete key act on: the chosen notes when the row is one of them, else its note. */
  const targets = (note: NoteListItem) => (pickedIds.has(note.id) ? picked : [note]);

  function focusRow(id: string) {
    void tick().then(() => listBox?.querySelector<HTMLElement>(`[data-note-id="${CSS.escape(id)}"]`)?.focus());
  }

  function toggle(id: string) {
    chosen = toggleRow(listed, chosen, id, selected ?? null, choosing);
    anchor = id;
    choosing = true;
  }

  function clicked(event: MouseEvent, id: string) {
    if (event.ctrlKey) {
      toggle(id);
    } else if (event.shiftKey) {
      anchor = start([anchor, selected]) ?? id;
      chosen = rowsBetween(listed, [anchor], id);
      choosing = true;
    } else {
      chosen = [];
      choosing = false;
      anchor = id;
      onpick(id);
    }
  }

  // R17: the notes go with one Undo notice, and the focus to the row now in the place of `from`'s.
  function remove(notes: readonly NoteListItem[], from: string) {
    const ids = notes.map((n) => n.id);
    const next = afterTrash(listed, ids, from);
    const removed = new Set(ids);
    chosen = chosen.filter((id) => !removed.has(id));
    choosing &&= chosen.length > 0;
    ondelete(ids);
    if (next !== null) {
      focusRow(next);
    }
  }

  // R7: Delete deletes, Ctrl+Space chooses the row or takes it out, Ctrl+A chooses every row; Up, Down, Home and End move
  // to a row, and with Shift choose up to it.
  function rowKey(event: KeyboardEvent, note: NoteListItem) {
    const { key, ctrlKey, shiftKey, altKey, metaKey } = event;
    if (altKey || metaKey) {
      return;
    }
    if (key === "Escape") {
      clearKey(event);
    } else if (deletesRow(event)) {
      const notes = targets(note);
      if (notes.every(canTrash)) {
        event.preventDefault();
        remove(notes, note.id);
      }
    } else if (key === " " && ctrlKey && !shiftKey) {
      // Before the button's own Space, which would open the note.
      event.preventDefault();
      toggle(note.id);
    } else if (chooseAllKey(event)) {
      // Before WebView2's own Ctrl+A, which would select the page's text.
      event.preventDefault();
      chosen = listed.map((n) => n.id);
      choosing = true;
    } else if (["ArrowUp", "ArrowDown", "Home", "End"].includes(key) && !ctrlKey) {
      event.preventDefault();
      const at = listed.findIndex((n) => n.id === note.id);
      const to = listed.at(key === "Home" ? 0 : key === "End" ? -1 : key === "ArrowUp" ? Math.max(at - 1, 0) : at + 1);
      if (to !== undefined) {
        if (shiftKey) {
          anchor = start([anchor, selected, note.id]);
          chosen = rowsBetween(listed, [anchor], to.id);
          choosing = true;
        }
        focusRow(to.id);
      }
    }
  }

  // R7: Esc on a row or in the selection bar clears the choice.
  function clearKey(event: KeyboardEvent) {
    if (event.key === "Escape" && picked.length > 0) {
      event.preventDefault();
      const back = selectionBar?.contains(document.activeElement) ? (anchor ?? picked[0].id) : null;
      chosen = [];
      choosing = false;
      if (back !== null) {
        focusRow(back);
      }
    }
  }

  // R7: a row's menu, where the pointer was or, from the keyboard, at the row's middle, as Chromium places it, for the
  // notes the row stands for (`from`); or the selection bar's Move to collection, under its button. A row's menu has
  // Rename for one note, and Delete while each of its notes can go.
  let menu = $state<{ notes: readonly NoteListItem[]; from: string | null; x: number; y: number } | null>(null);
  let menuBox = $state<HTMLElement | null>(null);
  let opener: HTMLElement | null = null;
  const moves = $derived(collections.collections.length > 0 && !collections.newer);

  function openMenu(event: MouseEvent, note: NoteListItem) {
    event.preventDefault();
    const notes = targets(note);
    if (!moves && notes.length > 1 && !notes.every(canTrash)) {
      return;
    }
    show(event.currentTarget as HTMLElement, { notes, from: note.id, x: event.clientX, y: event.clientY });
  }

  function openMoves(button: HTMLElement) {
    const box = button.getBoundingClientRect();
    show(button, { notes: picked, from: null, x: box.left, y: box.bottom + 4 });
  }

  function show(from: HTMLElement, opened: NonNullable<typeof menu>) {
    opener = from;
    menu = opened;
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

  // Collections R5: save the selection at once, the one checked too, as None for a note no collection holds yet keeps
  // the rules from sorting it after; the rows show it once `collections-changed` comes.
  async function move(notes: readonly NoteListItem[], collection: string | null) {
    closeMenu(true);
    error = null;
    try {
      if (notes.length) await invoke("collections_change", { change: moveSelection(notes, collection) });
    } catch (e) {
      error = String(e);
    }
  }
</script>

<!-- The rows scroll on their own beside the note; a turn of the wheel over them closes a row's menu, which would stay
     where it was. A scroll the focus makes, as a row focused at the list's edge, or the wheel over the menu, which
     scrolls a menu taller than the window, leaves it open. -->
<section
  class="list"
  bind:this={listBox}
  onwheel={(event) => menu !== null && !menuBox?.contains(event.target as Node) && closeMenu(false)}
>
  <!-- R7: how many are chosen, read out politely from a region in the page before the bar shows. -->
  <span class="said" role="status">{picked.length > 0 ? count : ""}</span>
  {#if unmatched}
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
        {@const isChosen = pickedIds.has(note.id)}
        <button
          type="button"
          class="note"
          class:chosen={isChosen}
          data-note-id={note.id}
          tabindex={note.id === tabStop ? 0 : -1}
          onfocus={() => (focusedRow = note.id)}
          aria-current={selected === note.id ? "true" : undefined}
          onclick={(event) => clicked(event, note.id)}
          onkeydown={(event) => rowKey(event, note)}
          oncontextmenu={(event) => openMenu(event, note)}
        >
          <span class="title">
            {#if isChosen}<span class="check" aria-hidden="true">&#xE73E;</span>{/if}{note.title}
          </span>
          {#if isChosen}<span class="said">{S.notesRowSelected()}</span>{/if}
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
  <!-- R7: the selection bar, after the rows, so its coming and going moves none of them. -->
  {#if picked.length > 0}
    <div class="selection" role="group" aria-label={count} bind:this={selectionBar}>
      <span class="count" aria-hidden="true">{count}</span>
      {#if moves}
        <button
          type="button"
          aria-haspopup="menu"
          aria-expanded={menu !== null && menu.from === null}
          onclick={(event) => openMoves(event.currentTarget)}
          onkeydown={clearKey}
        >
          {S.notesMenuMove()}
        </button>
      {/if}
      {#if picked.every(canTrash)}
        <button type="button" title={S.noteRecycle()} onclick={() => remove(picked, picked[0].id)} onkeydown={clearKey}>
          {S.noteDelete()}
        </button>
      {/if}
    </div>
  {/if}
  {#if menu !== null}
    {@const { notes, from } = menu}
    {@const held = notes.map((n) => collectionOf(collections, n.id)?.id ?? null)}
    <!-- The collection all of them are in is checked; none when they differ. -->
    {@const current = held.every((c) => c === held[0]) ? held[0] : undefined}
    <div
      class="menu"
      role="menu"
      tabindex="-1"
      aria-label={notes.length === 1 ? notes[0].title : S.notesSelectionCount(String(notes.length))}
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
      {#if from !== null && notes.length === 1}
        <button
          type="button"
          role="menuitem"
          tabindex="-1"
          onclick={() => {
            // Read before the menu closes, which ends what `notes` reads.
            const id = notes[0].id;
            closeMenu(false);
            onrename(id);
          }}
        >
          {S.noteRename()}
        </button>
        {#if moves}<div class="separator" role="separator"></div>{/if}
      {/if}
      {#if moves}
        <div role="group" aria-labelledby="{uid}-move">
          <!-- A menu owns only items, groups and separators: the label names the group and is no item of its own. -->
          <p class="label" id="{uid}-move" aria-hidden="true">{S.notesMenuMove()}</p>
          <button type="button" role="menuitemradio" tabindex="-1" aria-checked={current === null} onclick={() => move(notes, null)}>
            {S.notesCollectionNone()}
          </button>
          {#each collections.collections as c (c.id)}
            <button type="button" role="menuitemradio" tabindex="-1" aria-checked={current === c.id} onclick={() => move(notes, c.id)}>
              {c.name}
            </button>
          {/each}
        </div>
      {/if}
      {#if from !== null && notes.every(canTrash)}
        {#if moves}<div class="separator" role="separator"></div>{/if}
        <button
          type="button"
          role="menuitem"
          tabindex="-1"
          title={S.noteRecycle()}
          onclick={() => {
            // Read before the menu closes, as Rename's note is.
            const [chosen, row] = [notes, from];
            closeMenu(false);
            remove(chosen, row);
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
    width: clamp(260px, 28%, 420px);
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
  /* A narrow window: the list is the page's one pane, in its flow and as wide as it, scrolling with it. */
  @media (max-width: 900px) {
    .list {
      position: static;
      width: auto;
      max-height: none;
      overflow: visible;
    }
  }
  /* A list item: the subtle fill on hover, when shown and when chosen, with the selection indicator at the start of
     the note shown and a check before a chosen one's title. Ctrl and Shift on a row choose, never select its text. */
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
    user-select: none;
  }
  .note:hover,
  .note[aria-current="true"],
  .note.chosen {
    background: var(--fill-subtle-hover);
  }
  .check {
    margin-right: 6px;
    font: 12px/20px "Segoe Fluent Icons", "Segoe MDL2 Assets", "Delia Fluent Icons";
    vertical-align: top;
  }
  /* R7: the selection bar, held at the list's foot while its rows scroll, after the last row when they all show: how
     many in Body Strong on a line of its own, where a row's text starts, then its buttons, on the page's own colour,
     its layer over the window's base, so the rows pass under it. */
  .selection {
    position: sticky;
    bottom: 0;
    z-index: 1;
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
    padding: 8px 0 4px;
    background: linear-gradient(var(--fill-layer) 0 0), var(--delia-bg);
  }
  .selection .count {
    flex-basis: 100%;
    padding-left: 16px;
    font-weight: 600;
  }
  .said {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
    white-space: nowrap;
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
    background: var(--accent-strong);
    translate: 0 -50%;
  }
  .note .title {
    font-weight: 600;
    /* An imported file's name can be one long word. */
    overflow-wrap: anywhere;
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
    font: 12px/20px "Segoe Fluent Icons", "Segoe MDL2 Assets", "Delia Fluent Icons";
  }
  .separator {
    height: 1px;
    margin: 4px 0;
    background: var(--stroke-divider);
  }
  /* In a Windows contrast theme the selected note takes its selection colours. Without forced-color-adjust, its text
     would sit on a backplate of the window colour, as dark as HighlightText. */
  @media (forced-colors: active) {
    .note[aria-current="true"],
    .note.chosen {
      forced-color-adjust: none;
      background: Highlight;
      color: HighlightText;
    }
    .note[aria-current="true"]::before {
      background: currentColor;
    }
    .note[aria-current="true"] .meta,
    .note[aria-current="true"] .people,
    .note[aria-current="true"] .snippet,
    .note.chosen .meta,
    .note.chosen .people,
    .note.chosen .snippet {
      color: inherit;
    }
    .note[aria-current="true"] .collection,
    .note.chosen .collection {
      border-color: currentColor;
      background: transparent;
    }
    .separator {
      background: CanvasText;
    }
  }
</style>
