<script lang="ts" module>
  // A note opened from elsewhere, as from the sidebar's search or a source of an answer on Home: once the page shows
  // it, its title takes the focus (search R3) and the moment it opens at, if any, shows (ask R8).
  let opening = $state<{ note: string; ms: number | null } | null>(null);

  /** Shows `opened` as a note opened from elsewhere; null for one picked in the list, which keeps the focus there. */
  export function showOnOpen(opened: { note: string; ms: number | null } | null) {
    opening = opened;
  }
</script>

<script lang="ts">
  // The note shown on the Notes page (recording R22 to R25, R30, note R9). Its whole markup is made again for each
  // note, so no part of one note (My notes, its people, its collection, its summary, Ask, the edits) ever outlives it;
  // this script lives as long as the page, so what it keeps per note (highlights, errors, questions, messages) is kept
  // with the note's id.
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { onMount, tick } from "svelte";
  import type { NoteFile, ProgressView, StatusView } from "../lib/note-file.ts";
  import {
    afterTrash,
    atBottom,
    canExport,
    canTrash,
    errorLabel,
    lengthText,
    minutes,
    noteWarnings,
    pauseAction,
    runningProgress,
    startText,
    startsInMyNotes,
    statusLabel,
    stoppedLine,
    transcribeBar,
    warningsLabel,
  } from "../lib/notes.ts";
  import type { NoteTab } from "../lib/notes.ts";
  import { withoutFillers } from "../lib/fillers.ts";
  import type { Action } from "../lib/setup.ts";
  import { ignoreHeld, WINDOW, windowCommand } from "../lib/shortcuts.ts";
  import { noteOf } from "../lib/view.ts";
  import { S } from "../lib/strings.ts";
  import MyNotes from "./MyNotes.svelte";
  import People from "./People.svelte";
  import CollectionPick from "./CollectionPick.svelte";
  import SummaryPanel from "./SummaryPanel.svelte";
  import WebhookSend from "./WebhookSend.svelte";
  import SpeakerInsights from "./SpeakerInsights.svelte";
  import Player from "./Player.svelte";
  import { lineAt, player } from "../lib/player.ts";
  import { NO_MARKS, markQueue, type MarksView } from "../lib/marks.ts";
  import { lineForTime } from "../lib/times.ts";
  import Ask from "./Ask.svelte";
  import NoteTitle from "./NoteTitle.svelte";
  import Transcript from "./Transcript.svelte";
  import NoteTabs from "./NoteTabs.svelte";
  import { labels as speakerLabels } from "../lib/speakers.ts";
  import { askRetranscribe, noteShown } from "../lib/edits.ts";

  let {
    detail,
    status,
    progress,
    audioKept,
    stopped,
    waiting,
    listed,
    editError,
    exported,
    pending,
    error = $bindable(),
    act,
    onexport,
    onAction,
    onSelect,
  }: {
    detail: NoteFile | null;
    status: StatusView;
    progress: ProgressView | null;
    audioKept: boolean;
    /** Note R25: why the note's recording stopped by itself, or null. */
    stopped: string | null;
    waiting: { step: string; label: string; action: Action | null } | null;
    listed: readonly { id: string }[];
    editError: { note: string; text: string } | null;
    exported: { id: string; text: string } | null;
    pending: boolean;
    error: string | null;
    act: (action: () => Promise<void>) => Promise<void>;
    onexport: (id: string) => void;
    onAction: (action: Action, id: string) => void;
    onSelect: (id: string) => void;
  } = $props();

  // Playback R2: the line being heard, marked in the transcript while the player plays.
  let heard = $state<{ note: string; line: string | null } | null>(null);

  // Marks R2: the highlights of the ready note shown, read again when they change; only the newest read shows.
  let marks = $state<{ note: string; view: MarksView }>({ note: "", view: NO_MARKS });
  let markError = $state<{ note: string; text: string } | null>(null);
  // Summary R23: the names the speakers answer of the note shown suggests, by speaker id.
  let suggestions = $state<{ note: string; names: Map<string, string> }>({ note: "", names: new Map() });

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

  // Note R23: the shown note's tabs, made again with the rest of the note.
  let tabs = $state<NoteTabs | null>(null);
  // Note R26: the shown note's transcript, which has the find bar.
  let finder = $state<Transcript | null>(null);

  /** Note R26, shortcuts R7: Ctrl+F finds in the transcript, selecting Transcript first; a draft has none. */
  function onKey(event: KeyboardEvent) {
    if (windowCommand(event) === "find" && detail !== null && detail.status !== "draft") {
      // The bar reads where the focus is before the tab's change can move it.
      void finder?.find();
      tabs?.select("transcript");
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
    // Note R23: the line is in the Transcript tab.
    tabs?.select("transcript");
    void tick().then(() =>
      document
        .querySelector(`ul.lines li[data-line-id="${CSS.escape(line.id)}"]`)
        ?.scrollIntoView({ block: "center" }),
    );
    if (playable) {
      player.playFrom(line.startMs);
    }
  }
  // A note opened from elsewhere, once it and its tabs show: its title, then its moment (ask R8).
  let title = $state<NoteTitle | null>(null);
  $effect(() => {
    if (opening !== null && detail?.id === opening.note && tabs !== null) {
      const { ms } = opening;
      opening = null;
      title?.focus();
      if (ms !== null) {
        showTime(ms);
      }
    }
  });
  onMount(() =>
    player.listen((ms) => (heard = detail === null ? null : { note: detail.id, line: lineAt(detail.lines, ms) })),
  );
  const playable = $derived(detail !== null && detail.status === "ready" && audioKept);
  /** Recording R32: Re-transcribe is offered for a ready note whose audio is kept. */
  const retranscribable = $derived(playable);

  // Playback R4: the message of the last clip saved, shown only with the note it was made from.
  let clip = $state<{ id: string; text: string } | null>(null);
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

  /** Note R17: the note whose Move to Recycle Bin waits for its one question's answer. */
  let trashing = $state<string | null>(null);
  let trashButton = $state<HTMLButtonElement | null>(null);
  // The command bar's buttons that ask, which take the focus back after Cancel.
  let trashAsker = $state<HTMLButtonElement | null>(null);
  let againAsker = $state<HTMLButtonElement | null>(null);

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

  // Note R17: asks once on the page, with the focus on its answer once it shows; from a row's menu (R7) that is when
  // the note it opens is read.
  let focusAsk = $state(false);
  export function askTrash(id: string) {
    trashing = id;
    error = null;
    focusAsk = true;
  }
  $effect(() => {
    if (focusAsk && trashButton !== null) {
      focusAsk = false;
      trashButton.focus();
    }
  });

  // Note R17: the note goes to the Recycle Bin; the page then shows the next note in the list, else the one before.
  function trash(id: string) {
    // The list as the user sees it, so the next note is one the search shows.
    const notes = listed;
    void act(async () => {
      await invoke("notes_trash", { id });
      trashing = null;
      const next = afterTrash(notes, id, noteOf(new URL(location.href)));
      if (next !== null) {
        onSelect(next);
      }
    });
  }

  /** R36: the note being recorded can be paused and resumed from its own detail too. */
  const detailPause = $derived(detail !== null && detail.id === status.recording ? pauseAction(status) : null);

  const detailProgress = $derived(runningProgress(detail, progress));

  // R34: the page scrolls in the window's `main`. The live transcript follows its bottom only when it was there before
  // the update, so reading older lines keeps its place; Jump to live brings it back.
  let scroller: HTMLElement | null = null;
  let following = $state(true);
  const shownBottom = () =>
    scroller === null || atBottom(scroller.scrollTop, scroller.clientHeight, scroller.scrollHeight);

  function toLive() {
    scroller?.scrollTo({ top: scroller.scrollHeight });
  }

  // R34, note R23: while the note records, Transcript keeps its own follow and place while Notes shows, whatever the
  // Notes panel scrolls: shown again, it follows the live lines if it did, else comes back where it was.
  let transcriptPlace: { note: string; follow: boolean; top: number } | null = null;
  function tabShown(tab: NoteTab) {
    if (detail?.status !== "recording") {
      transcriptPlace = null;
      return;
    }
    if (tab === "notes") {
      transcriptPlace = { note: detail.id, follow: following, top: scroller?.scrollTop ?? 0 };
      return;
    }
    // Kept for its own note only: this script outlives each note shown.
    const place = transcriptPlace?.note === detail.id ? transcriptPlace : null;
    void tick().then(() => {
      if (place === null || place.follow) {
        toLive();
        following = true;
      } else {
        scroller?.scrollTo({ top: place.top });
        following = shownBottom();
      }
    });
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

{#if detail === null}
  <p class="empty">{S.notesSelect()}</p>
{:else}
  <!-- Everything of one note, made again when another note is shown (note R12, R18 to R20, R23): its header, then the
       Notes and Transcript tabs. -->
  {#key detail.id}
    <NoteTitle bind:this={title} id={detail.id} title={detail.title} />
    <p class="meta">
      {detail.status === "draft"
        ? S.notesMetaDraft(startText(detail.startLocal, new Date()), statusLabel(detail.status))
        : S.notesMeta(startText(detail.startLocal, new Date()), lengthText(minutes(detail.startMs, detail.endMs)))}
    </p>
    <div class="about">
      <People id={detail.id} />
      <CollectionPick id={detail.id} />
    </div>
    {#if editError !== null && editError.note === detail.id}
      <p class="error" role="alert">{editError.text}</p>
    {/if}
    {#if detailPause !== null}
      {@const { command, label } = detailPause}
      <p class="pause-note">
        {#if status.paused}<span class="paused">{S.recordPaused()}</span>{/if}
        <button type="button" onclick={() => act(() => invoke(command))} aria-disabled={pending}>{label}</button>
      </p>
    {/if}
    <!-- One quiet line per warning, the same one of both sources as one sentence (R23). -->
    {#each noteWarnings(detail) as { code, kinds } (code)}
      <p class="warning">{warningsLabel(code, kinds)}</p>
    {/each}
    <!-- Note R25: one quiet line when the recording stopped by itself at its call's end. -->
    {@const stopLine = stoppedLine(stopped, detail.endMs)}
    {#if stopLine !== null}
      <p class="meta">{stopLine}</p>
    {/if}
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
    {#if waiting !== null}
      <p class="progress" role="status">{waiting.label}</p>
      {#if waiting.action !== null}
        {@const { action, step } = waiting}
        <button type="button" onclick={() => onAction(action, step)}>
          {S.notesActionRetryDownload()}
        </button>
      {/if}
    {:else if detailProgress !== null}
      {@const bar = transcribeBar(detailProgress)}
      <!-- R24: the stage's words name the bar, which is the transcribed time of the source's length; a stage with
           nothing to count has a still, full, muted bar, hidden from screen readers, as it says no amount. -->
      <div class="progress">
        <label for="note-progress">{bar.text}</label>
        <progress
          id="note-progress"
          class:still={bar.still}
          value={bar.value}
          max={bar.max}
          aria-hidden={bar.still ? "true" : undefined}
        ></progress>
      </div>
    {/if}
    <!-- The command bar, one row: Export, Re-transcribe, and Delete, which moves to the Recycle Bin, set apart at its
         end; short labels, each with its whole meaning as its name or tooltip. A question opens under it, and its
         Cancel gives the focus back to the button that asked. -->
    {#if canExport(detail) || retranscribable || canTrash(detail)}
      <div class="commands">
        {#if canExport(detail)}
          <button
            type="button"
            onclick={() => onexport(detail.id)}
            aria-disabled={pending}
            aria-label={S.notesActionExport()}
            title={WINDOW.export.text}
            aria-keyshortcuts={WINDOW.export.aria}
          >
            {S.notesActionExportShort()}
          </button>
        {/if}
        {#if retranscribable}
          <button
            type="button"
            bind:this={againAsker}
            onclick={() => retranscribe(detail.id)}
            aria-disabled={pending || closed === detail.id}
          >
            {S.notesActionRetranscribe()}
          </button>
        {/if}
        {#if canTrash(detail)}
          <button
            type="button"
            class="recycle"
            bind:this={trashAsker}
            title={S.noteRecycle()}
            onclick={() => askTrash(detail.id)}
            aria-disabled={pending}
          >
            {S.noteDelete()}
          </button>
        {/if}
      </div>
    {/if}
    {#if retranscribable && asking !== null && asking.id === detail.id}
      {@const { answer } = asking}
      <div class="ask" role="group" aria-labelledby="retranscribe-ask">
        <p id="retranscribe-ask">{S.noteRetranscribeAsk()}</p>
        <button type="button" bind:this={againButton} onkeydown={ignoreHeld} onclick={() => answer(true)}>
          {S.notesActionRetranscribe()}
        </button>
        <button
          type="button"
          onclick={() => {
            answer(false);
            againAsker?.focus();
          }}
        >
          {S.noteCancel()}
        </button>
      </div>
    {/if}
    {#if canTrash(detail) && trashing === detail.id}
      <div class="ask" role="group" aria-labelledby="trash-ask">
        <p id="trash-ask">{S.noteRecycleAsk(detail.title)}</p>
        <p class="meta">{S.noteRecycleDetail()}</p>
        <button type="button" bind:this={trashButton} onkeydown={ignoreHeld} onclick={() => trash(detail.id)} aria-disabled={pending}>
          {S.noteRecycle()}
        </button>
        <!-- Once the move is asked for it cannot be taken back, so Cancel waits with the rest. -->
        <button
          type="button"
          onclick={() => {
            if (!pending) {
              trashing = null;
              trashAsker?.focus();
            }
          }}
          aria-disabled={pending}
        >
          {S.noteCancel()}
        </button>
      </div>
    {/if}
    {#if exported !== null && exported.id === detail.id}
      <p class="exported" role="status">{exported.text}</p>
    {/if}
    <NoteTabs bind:this={tabs} id={detail.id} status={detail.status} transcriptControl={playable} onselect={tabShown}>
      {#snippet notes()}
        <!-- A ready note's summary first, what it is opened for, then My notes. -->
        {#if detail.status === "ready"}
          <SummaryPanel
            id={detail.id}
            ontime={showTime}
            speakers={speakerLabels(detail.speakers)}
            onsuggest={(names) => (suggestions = { note: detail?.id ?? "", names })}
          />
        {/if}
        <MyNotes id={detail.id} saved={detail.myNotes} focus={startsInMyNotes(detail)} />
        {#if detail.status === "ready"}
          <Ask only={detail.id} ontime={showTime} />
          <WebhookSend id={detail.id} />
        {/if}
      {/snippet}
      {#snippet transcript()}
        {#if playable}
          <Player id={detail.id} />
        {/if}
        {#if detail.status === "ready"}
          <SpeakerInsights note={detail} {playable} />
        {/if}
        <Transcript
          bind:this={finder}
          {detail}
          {playable}
          {hideFillers}
          editable={transcriptEditable}
          {heard}
          {marked}
          {marks}
          {markError}
          {suggestions}
          {following}
          {pending}
          {clip}
          {act}
          onmark={mark}
          onclip={(made) => (clip = made)}
          tolive={toLive}
        />
      {/snippet}
    </NoteTabs>
  {/key}
{/if}

<style>
  .meta {
    color: var(--delia-muted);
    font-size: 13px;
  }
  /* People and Collection on one row, wrapping in a narrow column. */
  .about {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 24px;
    margin: 0 0 4px;
  }
  .warning,
  .paused {
    color: var(--delia-muted);
  }
  /* Quiet, in the size of the line under the title; a wrap never leaves one word alone. */
  .warning {
    margin: 0 0 4px;
    font-size: 13px;
    text-wrap: pretty;
  }
  .pause-note {
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .progress {
    max-width: 360px;
    margin: 0 0 8px;
    color: var(--delia-muted);
    font-variant-numeric: tabular-nums;
  }
  .progress label {
    display: block;
    margin-bottom: 6px;
  }
  .empty {
    color: var(--delia-muted);
  }
  .commands {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    margin-top: 8px;
  }
  /* Set apart at the bar's end. */
  .commands .recycle {
    margin-left: auto;
  }
  .ask {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
    margin-top: 12px;
  }
  .ask p {
    flex-basis: 100%;
    margin: 0;
  }
  .exported {
    margin: 8px 0 0;
    color: var(--delia-muted);
  }
</style>
