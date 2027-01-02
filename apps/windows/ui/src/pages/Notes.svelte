<script module lang="ts">
  // Note R14, shortcuts R7: Ctrl+N on any page asks Notes for a new note; it is made once the page shows.
  let newNoteAsked = false;
  let makeNewNote: (() => void) | null = null;
  export function askNewNote() {
    if (makeNewNote !== null) {
      makeNewNote();
    } else {
      newNoteAsked = true;
    }
  }

  // Note R7: the sidebar's Notes or a collection shows a narrow window's list, also when picked before Notes showed.
  let listAsked = false;
  let showList: (() => void) | null = null;
  export function showNotesList() {
    if (showList !== null) {
      showList();
    } else {
      listAsked = true;
    }
  }

  // Whether a narrow window's Notes shows its list alone, so no note is shown (recording R46's sidebar button).
  let listAlone = $state(false);
  export function notesListAlone(): boolean {
    return listAlone;
  }
</script>

<script lang="ts">
  // The Notes page (recording R22 to R25, R30, note R7, R9): a toolbar row at the top with Record, Import, the search
  // and Filters, the list newest first, and the detail of the selected note; with no note at all, the mascot, one line
  // and Record instead of the list and the note.
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { onMount, tick, untrack } from "svelte";
  import { MediaQuery } from "svelte/reactivity";
  import type { NoteFile, NoteListItem, ProgressView, StatusView } from "../lib/note-file.ts";
  import type { CollectionsView } from "../lib/collections.ts";
  import { afterTrash, canExport, emptyNotes, recordInto, waiting } from "../lib/notes.ts";
  import type { Loss } from "../lib/notes.ts";
  import type { Action, StepView } from "../lib/setup.ts";
  import { WINDOW, windowCommand } from "../lib/shortcuts.ts";
  import { noteOf, withList } from "../lib/view.ts";
  import { S } from "../lib/strings.ts";
  import RecordControl from "../components/RecordControl.svelte";
  import Import from "../components/Import.svelte";
  import { myNotes } from "../components/MyNotes.svelte";
  import SetupSummary from "../components/SetupSummary.svelte";
  import NoteList from "../components/NoteList.svelte";
  import NoteSearch from "../components/NoteSearch.svelte";
  import NoteDetail, { openCount, openingNote, showOnOpen } from "../components/NoteDetail.svelte";
  import { noteDeletes } from "../components/DeleteNotice.svelte";
  import { markQueue } from "../lib/marks.ts";
  import { editQueue, editsSaved } from "../lib/edits.ts";
  // A file of the build, never a data: URL, which the window's content security policy would refuse.
  import mascot from "../../../../../shared/brand/mascot/delia-base.svg?no-inline";

  let {
    status,
    list,
    listLoaded,
    detail,
    picked,
    audioKept,
    audioLeft,
    stopped,
    losses,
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
    listLoaded: boolean;
    detail: NoteFile | null;
    /** The note picked last, which `detail` becomes once it is read. */
    picked: string | null;
    audioKept: boolean;
    audioLeft: boolean;
    stopped: string | null;
    losses: Loss[] | null;
    progress: ProgressView | null;
    steps: StepView[];
    micDenied: boolean;
    collections: CollectionsView;
    collection: string;
    onAction: (action: Action, id: string) => void;
    onSelect: (id: string) => void;
  } = $props();

  // An action of the page, and one of the Record control: each holds the other's buttons, but never Stop and Pause.
  let acting = $state(false);
  let recordPending = $state(false);
  const pending = $derived(acting || recordPending);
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
    acting = true;
    error = null;
    try {
      await action();
    } catch (e) {
      error = String(e);
    } finally {
      acting = false;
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
  // Note R7, R18: a row's Rename shows its note, then opens its title for editing once the page shows that note.
  let noteDetail = $state<ReturnType<typeof NoteDetail>>();
  // The note to rename and the note shown when it was asked: another note shown before it gives the Rename up.
  let renaming = $state<{ id: string; from: string | undefined } | null>(null);
  function rename(id: string) {
    pick(id);
    renaming = { id, from: detail?.id };
  }
  $effect(() => {
    if (renaming === null) {
      return;
    }
    if (detail?.id === renaming.id) {
      renaming = null;
      void tick().then(() => noteDetail?.rename());
    } else if (detail?.id !== renaming.from) {
      renaming = null;
    }
  });

  // Note R14: New note: a new draft, saved at once, shown with the cursor in My notes.
  let making = false;
  async function newNote() {
    // A second click while the draft is made is the same click.
    if (making) {
      return;
    }
    making = true;
    error = null;
    try {
      // My notes take the focus in a new draft, not its title.
      pick(await invoke<string>("notes_new"), false);
    } catch (e) {
      error = String(e);
    } finally {
      making = false;
    }
  }
  onMount(() => {
    makeNewNote = () => void newNote();
    if (newNoteAsked) {
      newNoteAsked = false;
      void newNote();
    }
    return () => {
      makeNewNote = null;
    };
  });

  // Note R7: in a window 900 px wide or less, one pane at a time: the list, or the note with All notes above it. A
  // note picked, made or opened from elsewhere shows the note; All notes shows the list again, on that note's row.
  const narrow = new MediaQuery("max-width: 900px");
  // Notes comes back on the pane it was left on, which the URL keeps (`list`), and on the note for a note opened from
  // elsewhere before it showed, or a new note asked for; on the list with no note selected.
  const at = new URL(location.href);
  let pane = $state<"list" | "note">(
    !listAsked &&
      (newNoteAsked || openingNote() !== null || (noteOf(at) !== null && !at.searchParams.has("list")))
      ? "note"
      : "list",
  );
  listAsked = false;
  onMount(() => {
    showList = toList;
    return () => {
      showList = null;
      listAlone = false;
    };
  });
  let seenOpens = untrack(() => openCount());
  $effect(() => {
    if (openCount() !== seenOpens) {
      seenOpens = openCount();
      pane = "note";
    }
  });
  // While the list alone shows, no note is shown: Record and the global shortcut make a new note instead of recording
  // into a draft the list hides (R14, shortcuts R4), which the URL tells the shell.
  const listOnly = $derived(narrow.current && pane === "list");
  $effect(() => {
    history.replaceState(null, "", withList(new URL(location.href), listOnly));
    listAlone = listOnly;
  });
  function allNotes() {
    pane = "list";
    const id = detail?.id;
    void tick().then(() => {
      const row = id === undefined ? null : document.querySelector<HTMLElement>(`[data-note-id="${CSS.escape(id)}"]`);
      (row ?? document.querySelector<HTMLElement>("[data-note-id]"))?.focus();
    });
  }

  // A search or a filter typed or chosen, or a collection picked in the sidebar, shows the list, whose results changed.
  function toList() {
    pane = "list";
  }

  function pick(id: string, focusTitle = true) {
    renaming = null;
    const fromList = narrow.current && pane === "list" && focusTitle;
    pane = "note";
    onSelect(id);
    if (fromList) {
      // The row picked goes with the list: the note's title takes the focus, the page at its top. Asked after the
      // selection, which drops any open request before it.
      showOnOpen({ note: id, ms: null });
      void tick().then(() => detailSection?.closest("main")?.scrollTo({ top: 0 }));
    }
    const main = detailSection?.closest("main");
    if (detailSection && main && detailSection.getBoundingClientRect().top < main.getBoundingClientRect().top) {
      detailSection.scrollIntoView({ block: "start" });
    }
  }

  // Shortcuts R7: Ctrl+E is Export, for the ready note shown only.
  function onKey(event: KeyboardEvent) {
    if (windowCommand(event) === "export" && !listOnly && detail !== null && detail.id === picked && canExport(detail)) {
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
      if (fromPage || !narrow.current) {
        pick(next);
      } else {
        // A delete in the list of a narrow window keeps the list, the next row taking the focus there.
        onSelect(next);
      }
      if (fromPage) {
        showOnOpen({ note: next, ms: null });
      }
    } else {
      // The last note a search or filter matched: its row takes the focus with it, so Clear filters takes it, if shown;
      // a narrow window goes back to the list, which has it.
      toList();
      void tick().then(() => {
        if (document.activeElement === document.body) {
          document.querySelector<HTMLElement>("main button.clear")?.focus();
        }
      });
    }
  }

  // Note R7: no note at all shows the mascot, one line and Record, which is the toolbar's Record. Once it records, the
  // new note replaces it, and the focus goes to the toolbar's Record, now Stop.
  const empty = $derived(emptyNotes(list.notes.length, listed.length, searched, listLoaded));
  // A narrow window's note alone: the toolbar has All notes in place of what is for the list.
  const noteOnly = $derived(narrow.current && pane === "note" && empty !== "first");
  let toolbar = $state<HTMLElement>();
  let recordControl = $state<ReturnType<typeof RecordControl>>();
  async function recordFirst() {
    await recordControl?.start();
    if (error === null) {
      toolbar?.querySelector<HTMLElement>("button.record")?.focus();
    }
  }

  // The last note gone, as to the Recycle Bin, takes the focus with it: Record, in its place, takes it. Not when the
  // page opens with no note, where nothing had it.
  let firstRecord = $state<HTMLButtonElement | null>(null);
  const noteCount = $derived(list.notes.length);
  let hadNotes = false;
  $effect(() => {
    if (noteCount > 0) {
      hadNotes = true;
    } else if (hadNotes && firstRecord !== null && document.activeElement === document.body) {
      firstRecord.focus();
    }
  });

  // Search R3: the list's Clear filters is the panel's Clear.
  let noteSearch = $state<ReturnType<typeof NoteSearch>>();
</script>

<svelte:window onkeydown={onKey} />

<h1 class={{ unseen: noteOnly }}>{S.pageNotes()}</h1>
<SetupSummary {steps} />
<!-- One row: Record, which is the recording card while a call records, Import, and the search with Filters; it wraps in
     a narrow window. A narrow window's note has All notes there instead of what is for the list. -->
<div class={["toolbar", { note: noteOnly }]} bind:this={toolbar}>
  {#if noteOnly}
    <button type="button" class="back subtle" onclick={allNotes}>
      <span class="icon" aria-hidden="true">{"\uE72B"}</span>{S.notesAll()}
    </button>
  {/if}
  <RecordControl bind:this={recordControl} {status} {micDenied} into={recordInto(listOnly || detail?.id !== picked ? null : detail)} compact busy={acting} bind:pending={recordPending} bind:error />
  <!-- Import's own lines stay when its button goes, so an import still says how it ends. -->
  <div class="make">
    <button type="button" onclick={newNote} title={WINDOW.newNote.text} aria-keyshortcuts={WINDOW.newNote.aria}>
      {S.noteNew()}
    </button>
    <Import />
  </div>
  <div class="search" onfocusin={toList} oninput={toList}>
    <NoteSearch bind:this={noteSearch} {list} {saved} {collections} bind:collection bind:listed bind:searched bind:error />
  </div>
</div>
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}

{#if empty === "first"}
  <section class="first">
    <img src={mascot} alt="" width="96" height="96" />
    <p>{S.notesEmpty()}</p>
    <button
      type="button"
      class="primary"
      bind:this={firstRecord}
      onclick={recordFirst}
      aria-disabled={pending}
      title={WINDOW.record.text}
      aria-keyshortcuts={WINDOW.record.aria}>{S.recordStart()}</button
    >
    {#if list.unreadable > 0}
      <p class="unreadable">{S.notesUnreadable(String(list.unreadable))}</p>
    {/if}
  </section>
{:else}
  <div class="columns">
    <div class={["pane", { gone: narrow.current && pane === "note" }]}>
      <NoteList
        {list}
        {listed}
        unmatched={empty === "unmatched"}
        selected={detail?.id}
        {steps}
        {progress}
        onpick={pick}
        ondelete={remove}
        onrename={rename}
        onclear={() => noteSearch?.clear()}
        bind:error
      />
    </div>

    <section class={["detail", { gone: narrow.current && pane === "list" }]} bind:this={detailSection}>
      <NoteDetail
        bind:this={noteDetail}
        {detail}
        {progress}
        {audioKept}
        {audioLeft}
        {stopped}
        {losses}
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
        shown={!listOnly}
      />
    </section>
  </div>
{/if}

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
  /* A narrow window: one pane at a time, the page's width. */
  @media (max-width: 900px) {
    .columns {
      flex-direction: column;
      align-items: stretch;
    }
  }
  /* The list's place in the row, its own width kept, and the search's in the toolbar. */
  .pane,
  .make,
  .search {
    display: contents;
  }
  .toolbar.note .search,
  .toolbar.note .make > :global(button) {
    display: none;
  }
  /* The note takes what the list leaves. */
  .detail {
    flex: 1;
    min-width: 0;
  }
  /* Note R7: the pane a narrow window does not show. */
  .gone {
    display: none;
  }
  /* All notes, above the note in a narrow window, its icon where the note's text starts. */
  .back {
    display: inline-flex;
    align-items: center;
    gap: 8px;
    margin: 0 auto 0 -12px;
  }
  /* No note yet: the mascot, the line and Record, centred in the page under the toolbar. */
  .first {
    display: flex;
    flex-direction: column;
    align-items: center;
    gap: 16px;
    padding: 64px 16px;
    text-align: center;
  }
  .first p {
    margin: 0;
  }
  .unreadable {
    color: var(--delia-muted);
  }
</style>
