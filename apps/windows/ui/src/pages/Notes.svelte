<script lang="ts">
  // The Notes page (recording R22 to R25, R30, note R9): Record pinned at the top, the list newest first, and the
  // detail of the selected note.
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { onMount, tick } from "svelte";
  import type { NoteFile, NoteListItem, ProgressView, StatusView } from "../lib/note-file.ts";
  import {
    afterTrash,
    atBottom,
    canExport,
    canTrash,
    clock,
    errorLabel,
    jumpToLive,
    liveLines,
    minutes,
    noteWarnings,
    pauseAction,
    progressLabel,
    progressbar,
    recordInto,
    speakerName,
    startsInMyNotes,
    statusLabel,
    waitingView,
    warningLabel,
  } from "../lib/notes.ts";
  import { withoutFillers } from "../lib/fillers.ts";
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
  import type { Action, StepView } from "../lib/setup.ts";
  import { WINDOW, windowCommand } from "../lib/shortcuts.ts";
  import { noteOf } from "../lib/view.ts";
  import { S } from "../lib/strings.ts";
  import RecordControl from "../components/RecordControl.svelte";
  import Import from "../components/Import.svelte";
  import MyNotes, { myNotes } from "../components/MyNotes.svelte";
  import People from "../components/People.svelte";
  import CollectionPick from "../components/CollectionPick.svelte";
  import { NO_COLLECTIONS, inCollection, keptFilter, type CollectionsView } from "../lib/collections.ts";
  import { latestRead } from "../lib/summary.ts";
  import SummaryPanel from "../components/SummaryPanel.svelte";
  import WebhookSend from "../components/WebhookSend.svelte";
  import SetupSummary from "../components/SetupSummary.svelte";
  import SpeakerInsights from "../components/SpeakerInsights.svelte";
  import Player from "../components/Player.svelte";
  import { clipRange, heardIn, lineAt, player } from "../lib/player.ts";
  import { NO_MARKS, markOf, markQueue, type MarksView } from "../lib/marks.ts";
  import Highlights from "../components/Highlights.svelte";
  import { lineForTime } from "../lib/times.ts";
  import Ask from "../components/Ask.svelte";
  import NoteTitle from "../components/NoteTitle.svelte";
  import SpeakerName from "../components/SpeakerName.svelte";
  import LineWords from "../components/LineWords.svelte";
  import { labels as speakerLabels } from "../lib/speakers.ts";
  import { askRetranscribe, editQueue, editsSaved, noteShown, saveEdit } from "../lib/edits.ts";

  let {
    status,
    list,
    detail = $bindable(),
    audioKept,
    progress,
    steps,
    micDenied,
    onAction,
    onSelect,
  }: {
    status: StatusView;
    list: { notes: NoteListItem[]; unreadable: number };
    detail: NoteFile | null;
    audioKept: boolean;
    progress: ProgressView | null;
    steps: StepView[];
    micDenied: boolean;
    onAction: (action: Action, id: string) => void;
    onSelect: (id: string) => void;
  } = $props();

  let pending = $state(false);
  let error = $state<string | null>(null);
  // Playback R2: the line being heard, marked in the transcript while the player plays.
  let heard = $state<{ note: string; line: string | null } | null>(null);

  // Marks R2: the highlights of the ready note shown, read again when they change; only the newest read shows.
  let marks = $state<{ note: string; view: MarksView }>({ note: "", view: NO_MARKS });
  let markError = $state<{ note: string; text: string } | null>(null);
  // Summary R23: the names the speakers answer of the note shown suggests, by speaker id.
  let suggestions = $state<{ note: string; names: Map<string, string> }>({ note: "", names: new Map() });

  /** R23: each speaker's first line the transcript shows, the one its suggestion shows on; worked out once a change. */
  const firstLines = $derived.by(() => {
    const first = new Map<string, string>();
    for (const line of detail?.lines ?? []) {
      if (!first.has(line.speaker) && (hideFillers ? withoutFillers(line.text) : line.text) !== "") {
        first.set(line.speaker, line.id);
      }
    }
    return first;
  });

  /** R23, note R19: a suggested name applied with one click, saved as a rename typed in the speaker's field is. */
  function nameSpeaker(id: string, speaker: string, name: string) {
    void saveEdit(id, `speaker/${id}/${speaker}`, name, () => invoke("notes_rename_speaker", { id, speaker, name }));
  }
  let marksRead = 0;
  async function loadMarks(id: string) {
    const mine = ++marksRead;
    try {
      const view = await invoke<MarksView>("notes_marks", { id });
      if (mine === marksRead) {
        marks = { note: id, view };
      }
    } catch (e) {
      if (mine === marksRead) {
        markError = { note: id, text: String(e) };
      }
    }
  }
  $effect(() => {
    if (detail !== null && detail.status === "ready") {
      void loadMarks(detail.id);
    }
  });
  onMount(() => {
    const stop = listen<{ id: string }>("marks-changed", (event) => {
      if (detail !== null && event.payload.id === detail.id) {
        void loadMarks(detail.id);
      }
    });
    // A save that fails says why, and one saved is read, also on a page opened while it ran, which may have missed its
    // `marks-changed` while it started listening.
    const unwatch = markQueue.watch((id, error) => {
      if (error !== null) {
        markError = { note: id, text: error };
      } else if (detail !== null && detail.id === id) {
        void loadMarks(id);
      }
    });
    return () => {
      unwatch();
      void stop.then((unlisten) => unlisten());
    };
  });
  const shownMarks = $derived(detail !== null && marks.note === detail.id ? marks.view.marks : []);
  /** R2: highlights the line, by its id and start, with its comment, or takes its highlight off; the note is the one
   * shown at the click. Whether it was saved comes back. */
  async function mark(
    line: { id: string; startMs: number },
    marked: boolean,
    comment: string | null,
  ): Promise<boolean> {
    if (detail === null) {
      return false;
    }
    const id = detail.id;
    markError = null;
    const saved = await markQueue.run(id, () =>
      invoke("notes_mark", { id, line: line.id, startMs: line.startMs, marked, comment }),
    );
    // A note opened meanwhile keeps its own read.
    if (detail?.id === id) {
      await loadMarks(id);
    }
    return saved;
  }
  /** R3: a highlight's time shows its line in the transcript and plays from it while the audio is kept. */
  function showLine(line: { id: string; startMs: number }) {
    document
      .querySelector(`ul.lines li[data-line-id="${CSS.escape(line.id)}"]`)
      ?.scrollIntoView({ block: "center", behavior: "smooth" });
    if (playable) {
      player.playFrom(line.startMs);
    }
  }

  // Summary R22: the line a time in the summary or an answer showed, marked in the transcript of its note.
  let marked = $state<{ note: string; line: string | null } | null>(null);
  function showTime(ms: number) {
    if (detail === null) {
      return;
    }
    // A line the transcript shows: one of only filler words is hidden while the switch is on (fillers R2).
    const shownLines = hideFillers ? detail.lines.filter((l) => withoutFillers(l.text) !== "") : detail.lines;
    const line = lineForTime(shownLines, ms);
    if (line === null) {
      return;
    }
    marked = { note: detail.id, line: line.id };
    void tick().then(() =>
      document
        .querySelector(`ul.lines li[data-line-id="${CSS.escape(line.id)}"]`)
        ?.scrollIntoView({ block: "center", behavior: "smooth" }),
    );
    if (playable) {
      player.playFrom(line.startMs);
    }
  }
  onMount(() =>
    player.listen((ms) => (heard = detail === null ? null : { note: detail.id, line: lineAt(detail.lines, ms) })),
  );
  const playable = $derived(detail !== null && detail.status === "ready" && audioKept);

  // Playback R4: the lines the user selected in the transcript, saved as a clip where the Save As dialog says.
  let clip = $state<{ id: string; text: string } | null>(null);
  function saveClip(id: string) {
    const selection = window.getSelection();
    const chosen = new Set<string>();
    document.querySelectorAll<HTMLElement>("ul.lines li[data-line-id]").forEach((li) => {
      // A click that selected nothing leaves a collapsed selection inside a line, which picks no line.
      if (selection !== null && !selection.isCollapsed && selection.containsNode(li, true)) {
        chosen.add(li.dataset.lineId ?? "");
      }
    });
    const range = detail === null ? null : clipRange(detail.lines, chosen);
    if (range === null) {
      clip = { id, text: S.playbackClipSelect() };
      return;
    }
    void act(async () => {
      const path = await invoke<string | null>("notes_save_clip", { id, ...range });
      clip = path === null ? null : { id, text: S.playbackClipSaved(path) };
    });
  }
  // Fillers R2: the transcript is shown without filler words while the switch is on; the saved lines keep them.
  let hideFillers = $state(true);
  onMount(() => {
    // The listener is up before the first read, and a change it hears wins over a read that answers later.
    let heard = false;
    const stop = listen<boolean>("fillers-changed", (event) => {
      heard = true;
      hideFillers = event.payload;
    });
    void stop
      .then(() => invoke<boolean>("fillers_get"))
      .then((on) => {
        if (!heard) {
          hideFillers = on;
        }
      });
    return () => void stop.then((unlisten) => unlisten());
  });

  // Search R2: the box and the filters, the people to pick from, and the newest search's hits (null: the whole list).
  let fields = $state<SearchFields>({ ...EMPTY });
  let people = $state<string[]>([]);
  let hits = $state<Hit[] | null>(null);
  let searches = 0;

  // Search R2: what makes a search run again: a note added or gone, renamed or changed in status. A live line or a
  // keystroke in My notes changes none of them, so a recording does not search every second.
  const listKey = $derived(JSON.stringify(list.notes.map((n) => [n.id, n.status, n.title])));

  // Search R2: a summary written or the people of a call saved change what a search finds, as `listKey` does not.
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

  /** Where the last export was saved, shown only with the note it was made from. */
  let exported = $state<{ id: string; text: string } | null>(null);
  /** Note R17: the note whose Move to Recycle Bin waits for its one question's answer. */
  let trashing = $state<string | null>(null);
  let trashButton = $state<HTMLButtonElement | null>(null);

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

  // Note R20: the note whose transcript Re-transcribe closed to changes while it decides, and the question it waits on,
  // which asks on the page with the focus on its answer; leaving the note is Cancel.
  let closed = $state<string | null>(null);
  let asking = $state<{ id: string; answer: (yes: boolean) => void } | null>(null);
  let againButton = $state<HTMLButtonElement | null>(null);
  // R18 to R20: each read of the note shown holds the changes saved before it, or a transcript made since.
  $effect(() => {
    if (detail !== null) {
      noteShown(detail.id);
    }
  });
  /** R19, R20: a ready note's speaker names and words take changes, except while Re-transcribe closed them. */
  const transcriptEditable = $derived(detail !== null && detail.status === "ready" && closed !== detail.id);
  $effect(() => {
    if (asking !== null && detail?.id !== asking.id) {
      asking.answer(false);
    }
  });

  function retranscribe(id: string) {
    if (pending) {
      return;
    }
    error = null;
    askRetranscribe(id, {
      close: () => {
        if (closed === id) {
          return false;
        }
        closed = id;
        return true;
      },
      reopen: () => {
        if (closed === id) {
          closed = null;
        }
      },
      read: () => invoke<NoteFile | null>("notes_get", { id }),
      ask: () =>
        new Promise<boolean>((resolve) => {
          // A request whose note is no longer shown asks nothing, and never takes the place of the question shown.
          if (detail?.id !== id) {
            resolve(false);
            return;
          }
          asking?.answer(false);
          asking = {
            id,
            answer: (yes) => {
              asking = null;
              resolve(yes);
            },
          };
          void tick().then(() => againButton?.focus());
        }),
      start: () => invoke("notes_retranscribe", { id }),
    }).catch((e: unknown) => (error = String(e)));
  }

  function retry(id: string) {
    void act(() => invoke("notes_retry", { id }));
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

  // Note R17: asks once on the page, with the focus on its answer.
  function askTrash(id: string) {
    trashing = id;
    error = null;
    void tick().then(() => trashButton?.focus());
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

  // Note R17: the note goes to the Recycle Bin; the page then shows the next note in the list, else the one before.
  function trash(id: string) {
    // The list as the user sees it, so the next note is one the search shows.
    const notes = visible;
    void act(async () => {
      await invoke("notes_trash", { id });
      trashing = null;
      const next = afterTrash(notes, id, noteOf(new URL(location.href)));
      if (next !== null) {
        onSelect(next);
      }
    });
  }

  // Shortcuts R7: Ctrl+E is Export, for the ready note shown only.
  function onKey(event: KeyboardEvent) {
    if (windowCommand(event) === "export" && detail !== null && canExport(detail)) {
      exportNote(detail.id);
    }
  }

  /** R30: what a note waiting for its engine shows, from that engine's setup step; null when it does not wait. */
  function waiting(note: NoteListItem | undefined): { step: string; label: string; action: Action | null } | null {
    if (note?.status !== "processing" || note.waitingFor === null) {
      return null;
    }
    const step = note.waitingFor;
    return { step, ...waitingView(steps.find((s) => s.id === step)) };
  }

  const detailWaiting = $derived(waiting(list.notes.find((n) => n.id === detail?.id)));

  /** R36: the note being recorded can be paused and resumed from its own detail too. */
  const detailPause = $derived(detail !== null && detail.id === status.recording ? pauseAction(status) : null);

  const detailProgress = $derived(
    detail !== null && progress !== null && progress.id === detail.id && detail.status === "processing"
      ? progress
      : null,
  );

  // R34: the page scrolls in the window's `main`. The live transcript follows its bottom only when it was there before
  // the update, so reading older lines keeps its place; Jump to live brings it back.
  let scroller: HTMLElement | null = null;
  let following = $state(true);
  const shownBottom = () =>
    scroller === null || atBottom(scroller.scrollTop, scroller.clientHeight, scroller.scrollHeight);

  function toLive() {
    scroller?.scrollTo({ top: scroller.scrollHeight });
  }

  onMount(() => {
    scroller = document.querySelector("main");
    const onScroll = () => (following = shownBottom());
    scroller?.addEventListener("scroll", onScroll);
    return () => scroller?.removeEventListener("scroll", onScroll);
  });

  $effect.pre(() => {
    // Read before the new lines reach the page.
    if (detail?.status === "recording" && detail.lines && shownBottom()) {
      void tick().then(toLive);
    }
  });
</script>

<svelte:window onkeydown={onKey} />

<h1>{S.pageNotes()}</h1>
<SetupSummary {steps} />
<RecordControl {status} {micDenied} into={recordInto(detail)} bind:pending bind:error />
<Import />

<div class="columns">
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
        aria-current={detail?.id === note.id ? "true" : undefined}
        onclick={() => pick(note.id)}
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

  <section class="detail" bind:this={detailSection}>
    {#if detail === null}
      <p class="empty">{S.notesSelect()}</p>
    {:else}
      {#key detail.id}
        <NoteTitle id={detail.id} title={detail.title} />
      {/key}
      <p class="meta">
        {detail.status === "draft"
          ? S.notesMetaDraft(detail.startLocal, statusLabel(detail.status))
          : S.notesMeta(detail.startLocal, String(minutes(detail.startMs, detail.endMs)))}
      </p>
      {#if editError !== null && editError.note === detail.id}
        <p class="error" role="alert">{editError.text}</p>
      {/if}
      {#if playable}
        {#key detail.id}
          <Player id={detail.id} />
        {/key}
      {/if}
      {#if detailPause !== null}
        {@const { command, label } = detailPause}
        <p class="pause-note">
          {#if status.paused}<span class="paused">{S.recordPaused()}</span>{/if}
          <button type="button" onclick={() => act(() => invoke(command))} aria-disabled={pending}>{label}</button>
        </p>
      {/if}
      {#each noteWarnings(detail) as warning (warning.kind + warning.code)}
        <p class="warning">{warningLabel(warning.kind, warning.code)}</p>
      {/each}
      {#if detail.error !== null}
        <p class="error" role="alert">
          {errorLabel(detail.error.code, detail.error.detail)}
        </p>
        {#if detail.status === "failed" && detail.error.code !== "audio-missing"}
          <button type="button" onclick={() => retry(detail.id)} aria-disabled={pending}>
            {S.notesActionRetry()}
          </button>
        {/if}
      {/if}
      {#if detailWaiting !== null}
        <p class="progress" role="status">{detailWaiting.label}</p>
        {#if detailWaiting.action !== null}
          {@const { action, step } = detailWaiting}
          <button type="button" onclick={() => onAction(action, step)}>
            {S.notesActionRetryDownload()}
          </button>
        {/if}
      {:else if detailProgress !== null}
        {@const { stage, doneMs, totalMs } = detailProgress}
        {@const label = progressLabel(stage, doneMs, totalMs)}
        <p class="progress" {...progressbar(S.notesStatusProcessing(), doneMs, totalMs, label)}>{label}</p>
      {/if}
      {#key detail.id}
        <People id={detail.id} />
        <CollectionPick id={detail.id} />
        <MyNotes id={detail.id} saved={detail.myNotes} focus={startsInMyNotes(detail)} />
        {#if detail.status === "ready"}
          <SummaryPanel
            id={detail.id}
            ontime={showTime}
            speakers={speakerLabels(detail.speakers)}
            onsuggest={(names) => (suggestions = { note: detail?.id ?? "", names })}
          />
          <Ask only={detail.id} ontime={showTime} />
          <WebhookSend id={detail.id} />
          <SpeakerInsights note={detail} {playable} />
        {/if}
      {/key}
      {#if detail.lines.length === 0 && detail.status === "ready"}
        <p class="empty">{S.notesNoSpeech()}</p>
      {:else}
        <!-- R34, R35: a new list when the note stops recording, so the final transcript is never announced; note R19,
             R20: and for each note, so a name or words still being typed end in the note they were typed in. -->
        {#key `${detail.id} ${liveLines(detail)}`}
          <ul
            class="lines"
            aria-live={liveLines(detail)}
            aria-relevant={liveLines(detail) === undefined ? undefined : "additions"}
          >
            {#each detail.lines as line (line.id)}
              {@const text = hideFillers ? withoutFillers(line.text) : line.text}
              {#if text !== ""}
                {@const starred = markOf(shownMarks, line) !== null}
                {@const who = detail.speakers.find((s) => s.id === line.speaker)}
                <li
                  data-line-id={line.id}
                  class:heard={playable && heardIn(heard, detail.id) === line.id}
                  class:marked={heardIn(marked, detail.id) === line.id}
                  class:highlighted={starred}
                >
                  {#if detail.status === "ready" && marks.note === detail.id && !marks.view.newer}
                    <button
                      type="button"
                      class="mark"
                      aria-pressed={starred}
                      aria-label={starred ? S.notesUnhighlight() : S.notesHighlight()}
                      onclick={() => mark(line, !starred, markOf(shownMarks, line)?.comment ?? null)}
                      ><span aria-hidden="true">{starred ? "" : ""}</span></button
                    >
                  {/if}
                  {#if who === undefined}
                    <span class="speaker">{speakerName(detail, line.speaker)}</span>
                  {:else}
                    <SpeakerName note={detail.id} line={line.id} speaker={who} editable={transcriptEditable} />
                    {@const suggestion = suggestions.note === detail.id ? suggestions.names.get(who.id) : undefined}
                    {#if suggestion !== undefined && transcriptEditable && firstLines.get(who.id) === line.id}
                      <button
                        type="button"
                        class="suggest link"
                        aria-label={S.noteSpeakerSuggest(suggestion, who.name)}
                        onclick={() => nameSpeaker(detail.id, who.id, suggestion)}>{S.noteSpeakerSuggestion(suggestion)}</button
                      >
                    {/if}
                  {/if}
                  {#if playable}
                    <button
                      type="button"
                      class="time link"
                      onclick={() => player.playFrom(line.startMs)}
                      aria-label={S.playbackSeek(clock(line.startMs))}>({clock(line.startMs)})</button
                    >
                  {:else}
                    <span class="time">({clock(line.startMs)})</span>
                  {/if}
                  <LineWords note={detail.id} {line} shown={text} editable={transcriptEditable} />
                </li>
              {/if}
            {/each}
          </ul>
        {/key}
        {#if detail.status === "ready"}
          {#key detail.id}
            <Highlights
              note={detail.id}
              lines={hideFillers
                ? detail.lines
                    .map((l) => ({ ...l, text: withoutFillers(l.text) }))
                    .filter((l) => l.text !== "")
                : detail.lines}
              marks={shownMarks}
              speakerName={(speaker) => (detail === null ? speaker : speakerName(detail, speaker))}
              onshow={showLine}
              onmark={mark}
            />
          {/key}
          {#if marks.view.newer && marks.note === detail.id}
            <p class="error" role="alert">{S.marksErrorNewer()}</p>
          {/if}
          {#if markError !== null && markError.note === detail.id}
            <p class="error" role="alert">{markError.text}</p>
          {/if}
        {/if}
        {#if jumpToLive(detail, following)}
          <button type="button" class="jump" onclick={toLive}>{S.notesJumpToLive()}</button>
        {/if}
      {/if}
      {#if playable}
        <div class="clip">
          <button type="button" onclick={() => saveClip(detail.id)} aria-disabled={pending}>{S.playbackClip()}</button>
          {#if clip !== null && clip.id === detail.id}
            <span class="exported" role="status">{clip.text}</span>
          {/if}
        </div>
      {/if}
      {#if canExport(detail)}
        <button
          type="button"
          class="export primary"
          onclick={() => exportNote(detail.id)}
          aria-disabled={pending}
          title={WINDOW.export.text}
          aria-keyshortcuts={WINDOW.export.aria}
        >
          {S.notesActionExport()}
        </button>
      {/if}
      {#if detail.status === "ready" && audioKept}
        {#if asking !== null && asking.id === detail.id}
          {@const { answer } = asking}
          <div class="retranscribe ask" role="group" aria-labelledby="retranscribe-ask">
            <p id="retranscribe-ask">{S.noteRetranscribeAsk()}</p>
            <button type="button" bind:this={againButton} onclick={() => answer(true)}>
              {S.notesActionRetranscribe()}
            </button>
            <button type="button" onclick={() => answer(false)}>{S.noteCancel()}</button>
          </div>
        {:else}
          <div class="retranscribe">
            <button
              type="button"
              onclick={() => retranscribe(detail.id)}
              aria-disabled={pending || closed === detail.id}
            >
              {S.notesActionRetranscribe()}
            </button>
          </div>
        {/if}
      {/if}
      {#if exported !== null && exported.id === detail.id}
        <p class="exported" role="status">{exported.text}</p>
      {/if}
      {#if canTrash(detail)}
        {#if trashing === detail.id}
          <div class="trash" role="group" aria-labelledby="trash-ask">
            <p id="trash-ask">{S.noteRecycleAsk(detail.title)}</p>
            <p class="meta">{S.noteRecycleDetail()}</p>
            <button type="button" bind:this={trashButton} onclick={() => trash(detail.id)} aria-disabled={pending}>
              {S.noteRecycle()}
            </button>
            <!-- Once the move is asked for it cannot be taken back, so Cancel waits with the rest. -->
            <button type="button" onclick={() => pending || (trashing = null)} aria-disabled={pending}>
              {S.noteCancel()}
            </button>
          </div>
        {:else}
          <div class="trash">
            <button type="button" onclick={() => askTrash(detail.id)} aria-disabled={pending}>{S.noteRecycle()}</button>
          </div>
        {/if}
      {/if}
    {/if}
  </section>
</div>

<style>
  .columns {
    display: flex;
    gap: 24px;
    align-items: flex-start;
  }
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
    .columns {
      flex-direction: column;
      align-items: stretch;
    }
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
  .detail {
    flex: 1;
    min-width: 0;
  }
  .warning,
  .paused {
    color: var(--delia-muted);
  }
  .pause-note {
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .progress {
    color: var(--delia-muted);
    font-variant-numeric: tabular-nums;
  }
  .empty {
    color: var(--delia-muted);
  }
  .lines {
    list-style: none;
    margin: 16px 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .lines li {
    display: flex;
    gap: 8px;
    align-items: baseline;
  }
  /* A name the summary engine suggests: muted until the pointer is on it, a question until a click gives it (summary
     R23). */
  .lines button.suggest {
    color: var(--delia-muted);
  }
  .lines button.suggest:hover {
    color: var(--delia-text);
  }
  .lines .speaker {
    font-weight: 600;
    white-space: nowrap;
  }
  .lines .time {
    color: var(--delia-muted);
    font-variant-numeric: tabular-nums;
  }
  /* A highlighted line is tinted, its star filled. */
  .lines li.highlighted {
    margin: 0 -6px;
    padding: 2px 6px;
    border-radius: var(--radius-control);
    background: color-mix(in srgb, var(--delia-peach) 16%, transparent);
  }
  /* The star: Windows' own icon font, FavoriteStar and FavoriteStarFill. */
  .lines .mark {
    min-height: 0;
    padding: 0 4px 0 0;
    border: none;
    background: none;
    color: var(--delia-accent);
    font: 14px/20px "Segoe Fluent Icons", "Segoe MDL2 Assets";
  }
  .lines li.heard {
    background: var(--delia-surface);
    border-radius: 4px;
  }
  .lines li.marked {
    outline: 2px solid var(--delia-accent);
    border-radius: 4px;
  }
  .clip {
    display: flex;
    align-items: center;
    gap: 8px;
    margin: 8px 0;
  }
  /* Floats over the transcript, with a flyout's shadow. */
  button.jump {
    position: sticky;
    bottom: 16px;
    background: var(--delia-surface);
    box-shadow: 0 8px 16px rgb(0 0 0 / 0.14);
  }
  button.export {
    align-self: flex-start;
  }
  .retranscribe {
    margin-top: 8px;
  }
  .retranscribe.ask {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
  }
  .retranscribe.ask p {
    flex-basis: 100%;
    margin: 0;
  }
  .exported {
    color: var(--delia-muted);
  }
  .trash {
    margin-top: 16px;
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
  }
  .trash p {
    flex-basis: 100%;
    margin: 0;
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
