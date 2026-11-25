<script lang="ts">
  // The Notes toolbar's search (search R2, R3, collections R5): the search box in the row, and Filters, which opens a
  // panel under it with the person, the collection, the first and last day and Clear. Gives the page the list as shown,
  // searched and filtered, newest first.
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { onMount } from "svelte";
  import type { NoteListItem } from "../lib/note-file.ts";
  import {
    EMPTY,
    type Hit,
    SEARCH,
    type SearchFields,
    active,
    filtersSet,
    reconcilePerson,
    shown,
    tooLong,
  } from "../lib/search.ts";
  import { NO_COLLECTIONS, inCollection, keptFilter, type CollectionsView } from "../lib/collections.ts";
  import { latestRead } from "../lib/summary.ts";
  import { S } from "../lib/strings.ts";

  let {
    list,
    saved,
    listed = $bindable(),
    searched = $bindable(),
    error = $bindable(),
  }: {
    list: { notes: NoteListItem[]; unreadable: number };
    saved: number;
    listed: (NoteListItem & { snippet: string | null })[];
    searched: boolean;
    error: string | null;
  } = $props();

  const panel = $props.id();
  let open = $state(false);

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

  // The list as the user sees it, for the page: the note shown after a Move to Recycle Bin is one the search shows.
  $effect(() => {
    listed = inCollection(
      hits === null ? list.notes.map((n) => ({ ...n, snippet: null })) : shown(list.notes, hits),
      collections,
      collectionFilter,
    );
    searched = hits !== null || collectionFilter !== "";
  });

  // Search R3: Filters says how many are set, folded or not, so a short list is never a mystery.
  const set = $derived(filtersSet(fields, collectionFilter));
  let toggle = $state<HTMLButtonElement>();
</script>

<!-- One item of the toolbar's row: the box and Filters, and the panel under them while open. -->
<div class="search" role="search">
  <div class="bar">
    <input type="search" bind:value={fields.query} aria-label={S.notesSearch()} placeholder={S.notesSearch()} />
    <button type="button" bind:this={toggle} aria-expanded={open} aria-controls={panel} onclick={() => (open = !open)}>
      {set === 0 ? S.notesFilters() : S.notesFiltersSet(String(set))}
    </button>
  </div>
  <div id={panel} class="filters" hidden={!open}>
    <label>
      <span class="caption">{S.notesSearchPerson()}</span>
      <select bind:value={fields.person} onfocus={readPeople}>
        <option value="">{S.notesSearchAnyone()}</option>
        {#each people as person (person)}
          <option value={person}>{person}</option>
        {/each}
      </select>
    </label>
    {#if collections.collections.length > 0}
      <label class="collection">
        <span class="caption">{S.notesCollection()}</span>
        <select bind:value={collectionFilter}>
          <option value="">{S.notesSearchAnyCollection()}</option>
          {#each collections.collections as collection (collection.id)}
            <option value={collection.id}>{collection.name}</option>
          {/each}
        </select>
      </label>
    {/if}
    <label><span class="caption">{S.notesSearchFrom()}</span><input type="date" bind:value={fields.from} /></label>
    <label><span class="caption">{S.notesSearchTo()}</span><input type="date" bind:value={fields.to} /></label>
    {#if active(fields) || collectionFilter !== ""}
      <button
        type="button"
        onclick={() => {
          fields = { ...EMPTY };
          collectionFilter = "";
          // Clear goes with what it cleared: the focus goes back to Filters, which now says none is set.
          toggle?.focus();
        }}>{S.notesSearchClear()}</button
      >
    {/if}
  </div>
  {#if tooLong(fields.query)}
    <p class="detail" role="status">{S.notesSearchLong(String(SEARCH.queryMaxChars))}</p>
  {/if}
</div>

<style>
  /* The rest of the row, at least wide enough for a few words; it goes under Record and Import when it is not. */
  .search {
    flex: 1 1 20rem;
    min-width: 0;
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .bar {
    display: flex;
    gap: 8px;
  }
  .bar input {
    flex: 1;
    min-width: 0;
  }
  /* Each filter named in Caption above it, as many to a row as fit; Clear on the fields' line. */
  .filters {
    display: flex;
    flex-wrap: wrap;
    align-items: flex-start;
    gap: 8px 12px;
  }
  .filters > button {
    align-self: flex-end;
  }
  .filters[hidden] {
    display: none;
  }
  .filters label {
    display: flex;
    flex-direction: column;
    gap: 4px;
    flex: 1 1 9rem;
    min-width: 0;
  }
  .caption {
    color: var(--delia-muted);
    font: 12px/16px var(--font-text);
  }
  .filters select,
  .filters input {
    min-width: 0;
  }
  .search p {
    margin: 0;
  }
</style>
