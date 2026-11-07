<script lang="ts">
  // The Notes page (recording R22 to R25, R30, note R9): Record pinned at the top, the list newest first, and the
  // detail of the selected note.
  import { invoke } from "@tauri-apps/api/core";
  import { onMount, tick } from "svelte";
  import type { NoteFile, NoteListItem, ProgressView, StatusView } from "../lib/note-file.ts";
  import {
    atBottom,
    canExport,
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
  import type { Action, StepView } from "../lib/setup.ts";
  import { WINDOW, windowCommand } from "../lib/shortcuts.ts";
  import { S } from "../lib/strings.ts";
  import RecordControl from "../components/RecordControl.svelte";
  import MyNotes, { myNotes } from "../components/MyNotes.svelte";
  import SetupSummary from "../components/SetupSummary.svelte";

  let {
    status,
    list,
    detail = $bindable(),
    progress,
    steps,
    micDenied,
    onAction,
    onSelect,
  }: {
    status: StatusView;
    list: { notes: NoteListItem[]; unreadable: number };
    detail: NoteFile | null;
    progress: ProgressView | null;
    steps: StepView[];
    micDenied: boolean;
    onAction: (action: Action, id: string) => void;
    onSelect: (id: string) => void;
  } = $props();

  let pending = $state(false);
  let error = $state<string | null>(null);
  /** Where the last export was saved, shown only with the note it was made from. */
  let exported = $state<{ id: string; text: string } | null>(null);
  let retranscribeLanguage = $state("auto");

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

  function retranscribe(id: string, language: string) {
    void act(() => invoke("notes_retranscribe", { id, language }));
  }

  function retry(id: string) {
    void act(() => invoke("notes_retry", { id }));
  }

  // R29: a recording or failed note's language can change; the next run uses it. A change that is refused, or made
  // while another action runs, puts the select back on the note's language.
  function setLanguage(id: string, select: HTMLSelectElement, current: string) {
    if (pending) {
      select.value = current;
      return;
    }
    void act(async () => {
      try {
        await invoke("notes_set_language", { id, language: select.value });
      } catch (e) {
        select.value = current;
        throw e;
      }
    });
  }

  function exportNote(id: string) {
    void act(async () => {
      // The export reads the saved note, so My notes typed a moment ago are saved first (note R4, R12).
      if (!(await myNotes.saved(id))) {
        throw S.notesErrorExport(S.notesMyNotesUnsaved());
      }
      const path = await invoke<string | null>("notes_export", { id });
      if (path !== null) {
        exported = { id, text: S.notesExported(path) };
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

<div class="columns">
  <section class="list">
    {#if list.notes.length === 0}
      <p class="empty">{S.notesEmpty()}</p>
    {/if}
    {#each list.notes as note (note.id)}
      <button
        type="button"
        class="note"
        data-note-id={note.id}
        aria-current={detail?.id === note.id ? "true" : undefined}
        onclick={() => onSelect(note.id)}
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
      </button>
    {/each}
    {#if list.unreadable > 0}
      <p class="unreadable">{S.notesUnreadable(String(list.unreadable))}</p>
    {/if}
  </section>

  <section class="detail">
    {#if detail === null}
      <p class="empty">{S.notesSelect()}</p>
    {:else}
      <h2>{detail.title}</h2>
      <p class="meta">
        {detail.status === "draft"
          ? S.notesMetaDraft(detail.startLocal, statusLabel(detail.status))
          : S.notesMeta(detail.startLocal, String(minutes(detail.startMs, detail.endMs)))}
      </p>
      {#if detailPause !== null}
        {@const { command, label } = detailPause}
        <p class="pause-note">
          {#if status.paused}<span class="paused">{S.recordPaused()}</span>{/if}
          <button type="button" onclick={() => act(() => invoke(command))} aria-disabled={pending}>{label}</button>
        </p>
      {/if}
      {#if detail.status === "recording" || detail.status === "failed"}
        <label class="language">
          {S.notesLanguage()}
          <select
            value={detail.language}
            onchange={(event) => setLanguage(detail.id, event.currentTarget, detail.language)}
            aria-disabled={pending}
          >
            <option value="auto">{S.notesRetranscribeAuto()}</option>
            <option value="ru">{S.notesRetranscribeRu()}</option>
          </select>
        </label>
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
        <MyNotes id={detail.id} saved={detail.myNotes} focus={startsInMyNotes(detail)} />
      {/key}
      {#if detail.lines.length === 0 && detail.status === "ready"}
        <p class="empty">{S.notesNoSpeech()}</p>
      {:else}
        <!-- R34, R35: a new list when the note stops recording, so the final transcript is never announced. -->
        {#key liveLines(detail)}
          <ul
            class="lines"
            aria-live={liveLines(detail)}
            aria-relevant={liveLines(detail) === undefined ? undefined : "additions"}
          >
            {#each detail.lines as line (line.id)}
              <li>
                <span class="speaker">{speakerName(detail, line.speaker)}</span>
                <span class="time">({clock(line.startMs)})</span>
                <span>{line.text}</span>
              </li>
            {/each}
          </ul>
        {/key}
        {#if jumpToLive(detail, following)}
          <button type="button" class="jump" onclick={toLive}>{S.notesJumpToLive()}</button>
        {/if}
      {/if}
      {#if canExport(detail)}
        <button
          type="button"
          class="export"
          onclick={() => exportNote(detail.id)}
          aria-disabled={pending}
          title={WINDOW.export.text}
          aria-keyshortcuts={WINDOW.export.aria}
        >
          {S.notesActionExport()}
        </button>
      {/if}
      {#if detail.status === "ready" && list.notes.find((n) => n.id === detail.id)?.audioKept}
        <div class="retranscribe">
          <button type="button" onclick={() => retranscribe(detail.id, retranscribeLanguage)} aria-disabled={pending}>
            {S.notesActionRetranscribe()}
          </button>
          <select aria-label={S.notesLanguage()} bind:value={retranscribeLanguage}>
            <option value="auto">{S.notesRetranscribeAuto()}</option>
            <option value="ru">{S.notesRetranscribeRu()}</option>
          </select>
        </div>
      {/if}
      {#if exported !== null && exported.id === detail.id}
        <p class="exported" role="status">{exported.text}</p>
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
  .list {
    width: 300px;
    flex-shrink: 0;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  .note {
    display: flex;
    flex-direction: column;
    gap: 2px;
    padding: 8px 12px;
    border: none;
    border-radius: 6px;
    background: transparent;
    color: inherit;
    text-align: left;
    font: inherit;
    cursor: pointer;
  }
  .note:hover {
    background: var(--delia-surface);
  }
  .note[aria-current="true"] {
    background: var(--delia-surface);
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
  .detail {
    flex: 1;
    min-width: 0;
  }
  .detail h2 {
    margin: 0 0 4px;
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
  .error {
    color: var(--delia-coral);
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
  .lines .speaker {
    font-weight: 600;
    white-space: nowrap;
  }
  .lines .time {
    color: var(--delia-muted);
    font-variant-numeric: tabular-nums;
  }
  button.jump {
    position: sticky;
    bottom: 16px;
    padding: 6px 14px;
    border: 1px solid var(--delia-accent);
    border-radius: 999px;
    background: var(--delia-surface);
    color: var(--delia-text);
    font: inherit;
    cursor: pointer;
  }
  button.export {
    align-self: flex-start;
    padding: 6px 14px;
    border: none;
    border-radius: 6px;
    background: var(--delia-text);
    color: var(--delia-bg);
    font: 600 13px/1 "Segoe UI Variable Text", "Segoe UI", system-ui, sans-serif;
    cursor: pointer;
  }
  /* While an action runs (`pending`); after the buttons' own rules, which it overrides. */
  button[aria-disabled="true"],
  select[aria-disabled="true"] {
    opacity: 0.5;
    cursor: default;
  }
  .exported {
    color: var(--delia-muted);
  }
  /* In a Windows contrast theme the selected note takes its selection colours, Export its button edge, and a control
     while an action runs GrayText, as Windows draws a disabled control. Without forced-color-adjust, the selected
     note's text would sit on a backplate of the window colour, as dark as HighlightText. */
  @media (forced-colors: active) {
    .note[aria-current="true"] {
      forced-color-adjust: none;
      background: Highlight;
      color: HighlightText;
    }
    .note[aria-current="true"] .meta {
      color: inherit;
    }
    button.export {
      border: 1px solid ButtonText;
    }
    button[aria-disabled="true"],
    select[aria-disabled="true"] {
      opacity: 1;
      color: GrayText;
      border-color: GrayText;
    }
  }
</style>
