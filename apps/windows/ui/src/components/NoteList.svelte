<script lang="ts">
  // The Notes list (recording R22, search R2, collections R5): the search box and the filters above the notes, newest
  // first, and a click that picks one.
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { onMount } from "svelte";
  import type { NoteListItem } from "../lib/note-file.ts";
  import { minutes, statusLabel } from "../lib/notes.ts";
  import {
    EMPTY,
    type Hit,
    SEARCH,
    type SearchFields,
    active,
    reconcilePerson,
    shown,
    tooLong,
  } from "../lib/search.ts";
  import { NO_COLLECTIONS, inCollection, keptFilter, type CollectionsView } from "../lib/collections.ts";
  import { latestRead } from "../lib/summary.ts";
  import { S } from "../lib/strings.ts";

  let {
    list,
    selected,
    waiting,
    saved,
    listed = $bindable(),
    error = $bindable(),
    onpick,
  }: {
    list: { notes: NoteListItem[]; unreadable: number };
    selected: string | undefined;
    waiting: (note: NoteListItem) => { label: string } | null;
    saved: number;
    listed: NoteListItem[];
    error: string | null;
    onpick: (id: string) => void;
  } = $props();

  // Search R2: the box and the filters, the people to pick from, and the newest search's hits (null: the whole list).
  let fields = $state<SearchFields>({ ...EMPTY });
  let people = $state<string[]>([]);
  let hits = $state<Hit[] | null>(null);
  let searches = 0;

  // Search R2: what makes a search run again: a note added or gone, renamed or changed in status. A live line or a
  // keystroke in My notes changes none of them, so a recording does not search every second.
  const listKey = $derived(JSON.stringify(list.notes.map((n) => [n.id, n.status, n.title])));

  // Search R2: runs `search.delayMs` after the last change of the box or a filter, and again when `listKey` or `saved`
  // changes; only the newest search's answer shows.
  $effect(() => {
    const now = { ...fields };
    void listKey;
    void saved;
    const mine = ++searches;
    if (!active(now) || tooLong(now.query)) {
      hits = null;
      return;
    }
    const timer = setTimeout(async () => {
      try {
        const answer = await invoke<Hit[]>("notes_search", {
          query: now.query,
          person: now.person === "" ? null : now.person,
          from: now.from === "" ? null : now.from,
          to: now.to === "" ? null : now.to,
        });
        if (mine === searches) {
          hits = answer;
        }
      } catch (e) {
        if (mine === searches) {
          error = String(e);
        }
      }
    }, SEARCH.delayMs);
    return () => clearTimeout(timer);
  });

  // Search R2: everyone in the calls' people, read when `listKey` changes and when the person list gets the focus.
  let peopleReads = 0;
  function readPeople() {
    const mine = ++peopleReads;
    invoke<string[]>("notes_people").then(
      (answer) => {
        // Only the newest read shows, so a slow earlier one never brings back a person since removed.
        if (mine === peopleReads) {
          people = answer;
          fields.person = reconcilePerson(fields.person, answer);
        }
      },
      () => {},
    );
  }
  $effect(() => {
    void listKey;
    readPeople();
  });

  // Collections R5: the list narrowed to one collection, with the search and the filters above.
  let collections = $state<CollectionsView>(NO_COLLECTIONS);
  let collectionFilter = $state("");
  const latestCollections = latestRead(() => invoke<CollectionsView>("collections_get"));
  async function readCollections() {
    try {
      const answer = await latestCollections();
      if (answer !== null) {
        collections = answer;
        collectionFilter = keptFilter(collections, collectionFilter);
      }
    } catch {
      // The list stays whole; Settings says why the collections cannot be read.
    }
  }
  onMount(() => {
    let gone = false;
    let stop: (() => void) | null = null;
    void listen("collections-changed", () => void readCollections()).then((unlisten) => {
      if (gone) {
        unlisten();
        return;
      }
      stop = unlisten;
      void readCollections();
    });
    return () => {
      gone = true;
      stop?.();
    };
  });

  const visible = $derived(
    inCollection(
      hits === null ? list.notes.map((n) => ({ ...n, snippet: null })) : shown(list.notes, hits),
      collections,
      collectionFilter,
    ),
  );
  // The list as the user sees it, for the page: the note shown after a Move to Recycle Bin is one the search shows.
  $effect(() => {
    listed = visible;
  });
</script>

<section class="list">
  <div class="search" role="search">
    <input type="search" bind:value={fields.query} aria-label={S.notesSearch()} placeholder={S.notesSearch()} />
    <label>
      {S.notesSearchPerson()}
      <select bind:value={fields.person} onfocus={readPeople}>
        <option value="">{S.notesSearchAnyone()}</option>
        {#each people as person (person)}
          <option value={person}>{person}</option>
        {/each}
      </select>
    </label>
    {#if collections.collections.length > 0}
      <label>
        {S.notesCollection()}
        <select bind:value={collectionFilter}>
          <option value="">{S.notesSearchAnyCollection()}</option>
          {#each collections.collections as collection (collection.id)}
            <option value={collection.id}>{collection.name}</option>
          {/each}
        </select>
      </label>
    {/if}
    <div class="days">
      <label>{S.notesSearchFrom()} <input type="date" bind:value={fields.from} /></label>
      <label>{S.notesSearchTo()} <input type="date" bind:value={fields.to} /></label>
    </div>
    {#if active(fields) || collectionFilter !== ""}
      <button
        type="button"
        class="clear"
        onclick={() => {
          fields = { ...EMPTY };
          collectionFilter = "";
        }}>{S.notesSearchClear()}</button
      >
    {/if}
    {#if tooLong(fields.query)}
      <p class="unreadable" role="status">{S.notesSearchLong(String(SEARCH.queryMaxChars))}</p>
    {/if}
  </div>
  <!-- The rows scroll on their own beside the note, the search above them staying in view. -->
  <div class="rows">
  {#if list.notes.length === 0}
    <p class="empty">{S.notesEmpty()}</p>
  {:else if hits !== null && visible.length === 0}
    <p class="empty" role="status">{S.notesSearchNone()}</p>
  {/if}
  {#each visible as note (note.id)}
    <button
      type="button"
      class="note"
      data-note-id={note.id}
      aria-current={selected === note.id ? "true" : undefined}
      onclick={() => onpick(note.id)}
    >
      <span class="title">{note.title}</span>
      <span class="meta">
        {note.status === "draft"
          ? S.notesMetaDraft(note.startLocal, statusLabel(note.status))
          : S.notesMetaStatus(
              note.startLocal,
              String(minutes(note.startMs, note.endMs)),
              waiting(note)?.label ?? statusLabel(note.status),
            )}
      </span>
      {#if note.snippet !== null}
        <span class="snippet">{note.snippet}</span>
      {/if}
    </button>
  {/each}
  {#if list.unreadable > 0}
    <p class="unreadable">{S.notesUnreadable(String(list.unreadable))}</p>
  {/if}
  </div>
</section>

<style>
  /* A list beside the note, as Windows' list-and-detail pages have it: it stays at the top of the page while the note
     scrolls, and its rows scroll on their own under the search. */
  .list {
    position: sticky;
    top: 0;
    width: 300px;
    max-height: calc(100vh - 56px);
    flex-shrink: 0;
    display: flex;
    flex-direction: column;
  }
  .rows {
    min-height: 0;
    overflow-y: auto;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  .rows > * {
    flex-shrink: 0;
  }
  /* The rows' box clips what is drawn outside it: a row's focus ring goes inside its edge. */
  .note:focus-visible {
    outline-offset: -2px;
  }
  /* A narrow window: the list above the note, each the page's width. */
  @media (max-width: 900px) {
    /* The list stays in the page's flow, the search and its rows within 55 % of the window's height, the rows scrolling
       on their own, so the note it opens shows below it at once. */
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
  .meta {
    color: var(--delia-muted);
    font-size: 13px;
  }
  .unreadable {
    color: var(--delia-muted);
  }
  /* The search box on its own row, the filters two to a row, each named in Caption above it. */
  .search {
    flex-shrink: 0;
    display: grid;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    gap: 8px;
    margin-bottom: 12px;
  }
  .search > input,
  .search > .days,
  .search > button,
  .search > p {
    grid-column: 1 / -1;
  }
  .search label {
    display: flex;
    flex-direction: column;
    gap: 4px;
    color: var(--delia-muted);
    font: 12px/16px var(--font-text);
  }
  .search .days {
    display: flex;
    gap: 8px;
  }
  .search .days label {
    flex: 1;
    min-width: 0;
  }
  .search input,
  .search select {
    min-width: 0;
  }
  .search .clear {
    justify-self: start;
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
