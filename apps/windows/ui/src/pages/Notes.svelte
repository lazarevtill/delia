<script lang="ts">
  // The Notes page (recording R22 to R25, R30, note R9): a toolbar row at the top with Record, Import, the search and
  // Filters, the list newest first, and the detail of the selected note.
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { onMount } from "svelte";
  import type { NoteFile, NoteListItem, ProgressView, StatusView } from "../lib/note-file.ts";
  import type { CollectionsView } from "../lib/collections.ts";
  import { afterTrash, canExport, recordInto, waiting } from "../lib/notes.ts";
  import type { Action, StepView } from "../lib/setup.ts";
  import { windowCommand } from "../lib/shortcuts.ts";
  import { noteOf } from "../lib/view.ts";
  import { S } from "../lib/strings.ts";
  import RecordControl from "../components/RecordControl.svelte";
  import Import from "../components/Import.svelte";
  import { myNotes } from "../components/MyNotes.svelte";
  import SetupSummary from "../components/SetupSummary.svelte";
  import NoteList from "../components/NoteList.svelte";
  import NoteSearch from "../components/NoteSearch.svelte";
  import NoteDetail, { showOnOpen } from "../components/NoteDetail.svelte";
  import { noteDeletes } from "../components/DeleteNotice.svelte";
  import { markQueue } from "../lib/marks.ts";
  import { editQueue, editsSaved } from "../lib/edits.ts";

  let {
    status,
    list,
    detail,
    audioKept,
    stopped,
    progress,
    steps,
    micDenied,
    collections,
    collection = $bindable(),
    onAction,
    onSelect,
  }: {
    status: StatusView;
    list: { notes: NoteListItem[]; unreadable: number };
    detail: NoteFile | null;
    audioKept: boolean;
    stopped: string | null;
    progress: ProgressView | null;
    steps: StepView[];
    micDenied: boolean;
    collections: CollectionsView;
    collection: string;
    onAction: (action: Action, id: string) => void;
    onSelect: (id: string) => void;
  } = $props();

  let pending = $state(false);
  let error = $state<string | null>(null);

  // Search R2: a summary written or the people of a call saved change what a search finds, as NoteSearch's `listKey`
  // does not.
  let saved = $state(0);
  onMount(() => {
    const stops = [
      listen("summary-changed", () => saved++),
      listen("meeting-changed", () => saved++),
    ];
    return () => stops.forEach((stop) => void stop.then((unlisten) => unlisten()));
  });

  // Note R18 to R20: a change of the user's that could not be saved says why, also on a page opened while it ran; one
  // saved changes what a search finds (search R2).
  let editError = $state<{ note: string; text: string } | null>(null);
  onMount(() =>
    editQueue.watch((id, error) => {
      if (error !== null) {
        editError = { note: id, text: error };
        return;
      }
      saved++;
      if (editError?.note === id) {
        editError = null;
      }
    }),
  );

  // The list as the user sees it, searched and filtered: a note moved to the Recycle Bin is followed by one it shows.
  let listed = $state.raw<(NoteListItem & { snippet: string | null })[]>([]);
  let searched = $state(false);

  /** Where the last export was saved, shown only with the note it was made from. */
  let exported = $state<{ id: string; text: string } | null>(null);

  // One action at a time. Buttons are aria-disabled while one runs, not disabled, so keyboard focus stays on them.
  async function act(action: () => Promise<void>) {
    if (pending) {
      return;
    }
    pending = true;
    error = null;
    try {
      await action();
    } catch (e) {
      error = String(e);
    } finally {
      pending = false;
    }
  }

  function exportNote(id: string) {
    void act(async () => {
      // Note R18: the user's changes go first, also one still typed, as they are at the click.
      const edits = editsSaved(id);
      // The export reads the saved note, so My notes typed a moment ago are saved first (note R4, R12).
      if (!(await myNotes.saved(id))) {
        throw S.notesErrorExport(S.notesMyNotesUnsaved());
      }
      // Marks R3: the highlights saving go first.
      await markQueue.ended(id);
      if (!(await edits)) {
        throw S.notesErrorExport(S.noteChangeFailed());
      }
      const path = await invoke<string | null>("notes_export", { id });
      if (path !== null) {
        exported = { id, text: S.notesExported(path) };
      }
    });
  }

  // The note picked in the list, its top brought into view when the page was scrolled past it, so a note picked from
  // the list beside a long transcript opens at its title.
  let detailSection = $state<HTMLElement | null>(null);
  function pick(id: string) {
    onSelect(id);
    const main = detailSection?.closest("main");
    if (detailSection && main && detailSection.getBoundingClientRect().top < main.getBoundingClientRect().top) {
      detailSection.scrollIntoView({ block: "start" });
    }
  }

  // Shortcuts R7: Ctrl+E is Export, for the ready note shown only.
  function onKey(event: KeyboardEvent) {
    if (windowCommand(event) === "export" && detail !== null && canExport(detail)) {
      exportNote(detail.id);
    }
  }

  const detailWaiting = $derived(waiting(list.notes.find((n) => n.id === detail?.id), steps));

  // Note R7, R17: Delete, on the note's page, in a row's menu, by the Delete key or for the notes chosen, asks nothing:
  // the notes leave the list with an Undo notice, the page shows the next note in the list as the user sees it when the
  // shown one goes, and Undo shows that one again while the page still shows the next. The note page's Delete goes with
  // its note, so the next note's title takes the focus once it shows (`fromPage`); the list puts it on a row itself.
  function remove(ids: string[], fromPage = false) {
    const shown = noteOf(new URL(location.href));
    const next = afterTrash(listed, ids, shown);
    noteDeletes.remove(ids, () => {
      if (shown !== null && next !== null && noteOf(new URL(location.href)) === next) {
        onSelect(shown);
      }
    });
    if (next !== null) {
      pick(next);
      if (fromPage) {
        showOnOpen({ note: next, ms: null });
      }
    }
  }
</script>

<svelte:window onkeydown={onKey} />

<h1>{S.pageNotes()}</h1>
<SetupSummary {steps} />
<!-- One row: Record, which is the recording card while a call records, Import, and the search with Filters; it wraps in
     a narrow window. -->
<div class="toolbar">
  <RecordControl {status} {micDenied} into={recordInto(detail)} compact bind:pending bind:error />
  <Import />
  <NoteSearch {list} {saved} {collections} bind:collection bind:listed bind:searched bind:error />
</div>
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}

<div class="columns">
  <NoteList {list} {listed} {searched} selected={detail?.id} {steps} {progress} onpick={pick} ondelete={remove} bind:error />

  <section class="detail" bind:this={detailSection}>
    <NoteDetail
      {detail}
      {status}
      {progress}
      {audioKept}
      {stopped}
      waiting={detailWaiting}
      {editError}
      {exported}
      {pending}
      bind:error
      {act}
      onexport={exportNote}
      ondelete={(id) => remove([id], true)}
      {onAction}
      {onSelect}
    />
  </section>
</div>

<style>
  .toolbar {
    display: flex;
    flex-wrap: wrap;
    align-items: flex-start;
    gap: 8px;
    margin-bottom: 16px;
  }
  .columns {
    display: flex;
    gap: 24px;
    align-items: flex-start;
  }
  /* A narrow window: the list above the note, each the page's width. */
  @media (max-width: 900px) {
    .columns {
      flex-direction: column;
      align-items: stretch;
    }
  }
  .detail {
    flex: 1;
    min-width: 0;
  }
</style>
