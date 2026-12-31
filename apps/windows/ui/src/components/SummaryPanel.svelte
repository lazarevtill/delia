<script lang="ts">
  // A ready note's summary and follow-ups (docs/specs/summary.md R14 to R16): written on a click by the engine chosen in
  // Settings, with the host they go to named under the button, shown from a safe Markdown subset; each follow-up's
  // answer has Copy, and the note's Share copies the summary (note R27).
  import { onMount, tick } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { clipboardTurn } from "../lib/copy.ts";
  import { S } from "../lib/strings.ts";
  import {
    type EngineView,
    type EnginesView,
    type LocalView,
    type SummaryView,
    type TemplatesView,
    FOLLOW_UPS,
    TEMPLATES,
    followUpName,
    hostOf,
    latestRead,
    localLine,
    pickTemplate,
    sendsLine,
    templateName,
    whereLine,
  } from "../lib/summary.ts";
  import Markdown from "./Markdown.svelte";
  import SummaryLocal from "./SummaryLocal.svelte";
  import { mailDraft } from "../lib/mailto.ts";
  import { myNotes } from "./MyNotes.svelte";
  import { peopleQueue } from "./People.svelte";
  import { editsSaved } from "../lib/edits.ts";
  import { type CollectionsView, collectionTemplate } from "../lib/collections.ts";
  import { NAME_MAX_CHARS, SPEAKERS_FOLLOW_UP, type SpeakerLabel, suggestedNames } from "../lib/speakers.ts";
  import { openSettingsAt } from "../pages/Settings.svelte";

  let {
    id,
    ontime,
    speakers = [],
    onsuggest,
  }: {
    id: string;
    ontime?: (ms: number) => void;
    /** R23: the note's speakers, so the panel offers names only while one is left to name. */
    speakers?: SpeakerLabel[];
    /** R23: the names the saved speakers answer suggests, by speaker id, each time it is read. */
    onsuggest?: (names: Map<string, string>) => void;
  } = $props();

  let view = $state<SummaryView | null>(null);
  // R23: a speaker other than the user's own still has the name Delia gave it.
  const nameable = $derived(speakers.some((s) => !s.isMe && s.name === s.automatic));
  const suggested = $derived(suggestedNames(view?.followUps[SPEAKERS_FOLLOW_UP]?.text ?? "", speakers, NAME_MAX_CHARS));
  $effect(() => onsuggest?.(suggested));
  let host = $state<string | null>(null);
  // R30: the engine chosen, whose download the summary area may show.
  let engine = $state<EngineView | undefined>(undefined);
  let template = $state<string>(TEMPLATES[0]);
  // R2: the language the user chose to write in, by its code; "" is the call's own.
  let language = $state("");
  let own = $state<TemplatesView["templates"]>([]);
  /** The user's templates and default from the last read that succeeded; null until one did. */
  let known: { ids: string[]; chosenDefault: string } | null = null;
  let chosen = false;
  let error = $state<string | null>(null);
  let copied = $state<string | null>(null);
  // The saved summary whose template the picker took; a refresh that brings no newer summary leaves the picker alone.
  let pickedFrom: number | null = null;

  // A run's start and end each refresh the panel; only the latest read is shown.
  const read = latestRead(() =>
    Promise.all([
      invoke<SummaryView>("notes_summary", { id }),
      invoke<EnginesView>("summary_engines"),
      // The user's templates only add to the picker: a read that fails leaves the summary, its answers and its run
      // shown, with the picker as it was.
      invoke<TemplatesView>("summary_templates").catch(() => null),
      // Collections R4: the note's collection may name the template its summary starts at.
      invoke<CollectionsView>("collections_get").catch(() => null),
    ]),
  );

  async function load() {
    try {
      const answer = await read();
      if (answer === null) {
        return;
      }
      const [summary, engines, templates, collections] = answer;
      view = summary;
      engine = engines.engines.find((e) => e.id === engines.chosen);
      host = hostOf(engine?.endpoint ?? null);
      if (templates !== null) {
        own = templates.templates;
        known = { ids: own.map((t) => t.id), chosenDefault: templates.default };
      }
      // R16, R20: a read whose templates failed keeps the ones read before.
      ({ template, chosen, pickedFrom } = pickTemplate(
        { template, chosen, pickedFrom },
        summary.summary,
        known?.ids ?? null,
        known?.chosenDefault ?? null,
        collectionTemplate(collections, id),
      ));
    } catch (e) {
      error = String(e);
    }
  }

  // From the click until the run shows or was refused, so a second click asks for nothing.
  let starting = $state(false);
  let area = $state<HTMLElement | null>(null);
  const uid = $props.id();

  // From a long answer, return to the matching action without running it again.
  function returnToAction(kind: (typeof FOLLOW_UPS)[number]) {
    const action = area?.querySelector<HTMLButtonElement>(`button[data-follow-up="${kind}"]`);
    action?.scrollIntoView({ block: "center", inline: "nearest" });
    action?.focus({ preventScroll: true });
  }

  async function start(command: "notes_summarize" | "notes_follow_up", args: Record<string, string | null>) {
    if (starting || view === null || view.running !== null) {
      return;
    }
    // The note at the click: the page may show another before the saves end.
    const note = id;
    // Where the page says it goes: an engine chosen before the saves end gets nothing.
    const endpoint = engine?.endpoint ?? null;
    const from = document.activeElement;
    starting = true;
    error = null;
    let refused: string | null = null;
    try {
      // The run reads the saved note, so My notes typed a moment ago, the people changed and the note's own changes
      // are saved first (R14, note R12, R18 to R20, people R3), the note's as they are at the click.
      const edits = editsSaved(note);
      if (!(await myNotes.saved(note))) {
        throw S.notesMyNotesUnsaved();
      }
      if (!(await peopleQueue.saved(note))) {
        throw S.peopleUnsaved();
      }
      if (!(await edits)) {
        throw S.noteChangeFailed();
      }
      await invoke(command, { id: note, endpoint, ...args });
    } catch (e) {
      refused = String(e);
    }
    await load();
    starting = false;
    if (id === note) {
      error = refused ?? error;
      // Write gave its place to Cancel, which takes the focus it had.
      await tick();
      if (from instanceof HTMLElement && !from.isConnected && document.activeElement === document.body) {
        area?.querySelector<HTMLElement>("button.cancel")?.focus();
      }
    }
  }

  // The run ended and Cancel went with it: Write or Rewrite, in its place, takes the focus it had.
  let cancelFocused = false;
  $effect(() => {
    if (view !== null && view.running === null && cancelFocused) {
      cancelFocused = false;
      void tick().then(() => {
        if (document.activeElement === document.body) {
          area?.querySelector<HTMLElement>("button.write")?.focus();
        }
      });
    }
  });

  // R18: a task ticked or unticked in the summary or a follow-up's answer, as long as that answer is the one shown.
  async function tickTask(answer: string, createdMs: number, index: number, checked: boolean) {
    error = null;
    try {
      await invoke("notes_summary_tick", { id, answer, createdMs, index, checked });
    } catch (e) {
      error = String(e);
    }
    await load();
  }

  // R21: the follow-up email as a draft in the user's mail app, to the call's people that are addresses; a text too
  // long for a mail link goes on the clipboard instead, and the page says so.
  let mailNote = $state<string | null>(null);
  async function openMail(text: string) {
    // The note at the click, whose people the draft goes to.
    const note = id;
    error = null;
    mailNote = null;
    // Its turn at the clipboard starts at the click, so a later copy anywhere wins (note R27).
    const current = clipboardTurn();
    try {
      // The people as the page shows them: changes still saving go first.
      if (!(await peopleQueue.saved(note))) {
        throw S.peopleUnsaved();
      }
      const meeting = await invoke<{ attendees: string[] }>("notes_meeting", { id: note });
      const draft = mailDraft(text, meeting.attendees);
      if (draft.cut && current()) {
        await navigator.clipboard.writeText(text);
        mailNote = S.summaryOpenMailLong();
      }
      await invoke("summary_open_mail", { url: draft.url });
    } catch (e) {
      error = String(e);
    }
  }

  async function copy(key: string, text: string) {
    // A Copy of the command bar still waiting for a save writes nothing after this one (note R27).
    clipboardTurn();
    try {
      await navigator.clipboard.writeText(text);
      copied = key;
    } catch (e) {
      error = String(e);
    }
  }

  // R30: with no engine, or On this PC before its file is there, how far its download is; with no engine, Use On this
  // PC once the file is there, or why this PC cannot run it.
  let local = $state<LocalView | null>(null);
  const line = $derived(localLine(local, engine));
  // R30: On this PC chosen while its file is not there and no download runs: why, and nothing to send.
  const missing = $derived(whereLine(engine, local) === "missing");
  // Only the latest read is applied, so an older one that answers late never puts back a download that ended.
  const readLocal = latestRead(() => invoke<LocalView>("summary_local"));
  async function loadLocal() {
    try {
      const got = await readLocal();
      if (got !== null) {
        local = got;
      }
    } catch {
      local = null;
    }
  }

  // R30: Use On this PC, as Settings' card does; the engine changed is heard on `summary-local-changed`.
  async function useOnThisPc() {
    error = null;
    try {
      await invoke("summary_local_use");
    } catch (e) {
      error = String(e);
    }
  }

  onMount(() => {
    // R30: the download's end may also have made the engine on this PC the engine.
    const localChanged = listen("summary-local-changed", () => {
      void loadLocal();
      void load();
    });
    void loadLocal();
    // The listener is up before the first read, so a run that ends meanwhile is never missed (R14).
    const stop = listen<string>("summary-changed", (event) => {
      if (event.payload === id) {
        void load();
      }
    });
    const templatesChanged = listen("templates-changed", () => void load());
    // R24: what a waiting note says changes with the call.
    const waitChanged = listen("summary-wait-changed", () => void load());
    const collectionsChanged = listen("collections-changed", () => void load());
    void Promise.all([stop, templatesChanged, waitChanged, collectionsChanged]).then(() => load());
    return () => {
      void stop.then((unlisten) => unlisten());
      void templatesChanged.then((unlisten) => unlisten());
      void waitChanged.then((unlisten) => unlisten());
      void collectionsChanged.then((unlisten) => unlisten());
      void localChanged.then((unlisten) => unlisten());
    };
  });
</script>

<!-- Its tab, Summary, names it on screen (note R23); the region keeps the name for a screen reader's landmarks. -->
<section class="summary" bind:this={area} aria-label={S.summaryHeading()}>
  {#if view !== null}
    {@const sendable = host !== null && !view.newer && !missing}
    <!-- The summary first, what a ready note is opened for; writing it again, and where it goes, under it. -->
    {#if !view.summary && view.running === "summary"}
      <!-- R14: while the first summary is written, the shape of one in its place, hidden from screen readers, which hear
           the status under it. -->
      <div class="skeleton" aria-hidden="true">
        <span></span><span></span><span></span><span></span>
      </div>
    {:else if !view.summary && view.running === null && view.waiting !== null && !view.newer}
      <!-- R24: a ready note without a summary yet says when Delia writes it by itself. -->
      <p class="detail" role="status">{view.waiting === "call" ? S.summaryWaitingCall() : S.summaryWaitingQueue()}</p>
    {/if}
    {#if view.summary}
      {@const { text, createdMs } = view.summary}
      <div class="answer">
        <Markdown {text} {ontime} under={2} ontick={(index, checked) => tickTask("summary", createdMs, index, checked)} />
      </div>
    {/if}
    {#if view.newer}
      <p class="detail">{S.summaryErrorNewer()}</p>
    {:else}
      {#if line === "progress" && local !== null}
        <p class="detail" role="status">{S.summaryLocalPreparing(String(local.percent))}</p>
      {:else if missing}
        <SummaryLocal compact />
      {:else if host === null}
        <div class="row">
          <span class="detail">{line === "unfit" && local !== null ? local.sentence : S.summaryChooseEngine()}</span>
          {#if line === "use"}
            <button type="button" class="primary" onclick={useOnThisPc}>{S.summaryLocalUse()}</button>
          {/if}
          <button type="button" onclick={() => openSettingsAt("settings-summaries")}>{S.summaryOpenSettings()}</button>
        </div>
      {/if}
      <!-- A run keeps the engine it started with, so its Cancel stays when the engine is changed meanwhile (R14). -->
      {#if host !== null || view.running !== null}
        <div class="row">
          {#if host !== null}
            <label>
              {S.summaryTemplate()}
              <select bind:value={template} onchange={() => (chosen = true)} disabled={view.running !== null}>
                {#each TEMPLATES as t (t)}
                  <option value={t}>{templateName(t)}</option>
                {/each}
                {#each own as t (t.id)}
                  <option value={t.id}>{t.name}</option>
                {/each}
              </select>
            </label>
            <label>
              {S.summaryLanguage()}
              <select bind:value={language} disabled={view.running !== null}>
                <option value="">{S.summaryLanguageCall()}</option>
                <option value="en" lang="en">{S.settingsLanguageEnglish()}</option>
                <option value="ru" lang="ru">{S.settingsLanguageRussian()}</option>
                <option value="es" lang="es">{S.settingsLanguageSpanish()}</option>
              </select>
            </label>
          {/if}
          {#if view.running !== null}
            <span class="detail" role="status">{S.summaryWriting()}</span>
            <button
              type="button"
              class="cancel"
              onfocus={() => (cancelFocused = true)}
              onblur={(event) => (cancelFocused = !event.currentTarget.isConnected)}
              onclick={() => invoke("notes_summary_cancel", { id })}>{S.summaryCancel()}</button
            >
          {:else}
            <!-- Write is the panel's one accent; once a summary is there, Rewrite is as quiet as the follow-ups. -->
            <button
              type="button"
              class="write"
              class:primary={!view.summary}
              onclick={() => {
                if (!missing) {
                  void start("notes_summarize", { template, language: language || null });
                }
              }}
              aria-disabled={missing || starting}
            >
              {view.summary ? S.summaryRewrite() : S.summaryWrite()}
            </button>
          {/if}
        </div>
      {/if}
      <!-- The follow-ups and Suggest speaker names in a quieter row of their own. -->
      {#if sendable}
        <div class="row more">
          {#each FOLLOW_UPS as kind (kind)}
            <button
              type="button"
              class="subtle"
              data-follow-up={kind}
              onclick={() => start("notes_follow_up", { kind, language: language || null })}
              aria-disabled={view.running !== null || starting}
            >
              {followUpName(kind)}
            </button>
          {/each}
          {#if nameable}
            <button
              type="button"
              class="subtle"
              onclick={() => start("notes_follow_up", { kind: SPEAKERS_FOLLOW_UP, language: null })}
              aria-disabled={view.running !== null || starting}
            >
              {S.summarySpeakers()}
            </button>
          {/if}
        </div>
      {/if}
      {#if host !== null && !missing}
        <!-- R29: On this PC sends nothing anywhere, so its loopback address is never named as where the call goes. -->
        <p class="detail">{sendsLine(engine?.onThisPc ? "here" : "host", host, { kind: "summary" })}</p>
      {/if}
    {/if}
    {#if view.failure}
      <p class="error" role="alert">{view.failure}</p>
    {/if}
    {#if view.followUps[SPEAKERS_FOLLOW_UP] && nameable}
      <p class="detail" role="status">{suggested.size > 0 ? S.summarySpeakersShown() : S.summarySpeakersNone()}</p>
    {/if}
    {#each FOLLOW_UPS as kind (kind)}
      {#if view.followUps[kind]}
        {@const { text, createdMs } = view.followUps[kind]}
        {@const done = copied === `${kind}/${createdMs}`}
        {@const heading = `${uid}-${kind}`}
        <div class="answer">
          <div class="answer-title">
            <h3 class="title" id={heading}>{followUpName(kind)}</h3>
            {#if sendable}
              <button
                type="button"
                class="subtle return-controls"
                title={S.summaryReturnControls(followUpName(kind))}
                aria-label={S.summaryReturnControls(followUpName(kind))}
                onclick={() => returnToAction(kind)}><span aria-hidden="true">{"\uE70E"}</span></button
              >
            {/if}
          </div>
          <Markdown {text} {ontime} under={3} ontick={(index, checked) => tickTask(kind, createdMs, index, checked)} />
          <button
            type="button"
            aria-label={done ? S.summaryCopied() : kind === "actions" ? S.summaryCopyActions() : S.summaryCopyEmail()}
            aria-describedby={done ? heading : undefined}
            aria-live="polite"
            onclick={() => copy(`${kind}/${createdMs}`, text)}
          >
            {done ? S.summaryCopied() : S.summaryCopy()}
          </button>
          {#if kind === "email"}
            <button type="button" onclick={() => openMail(text)}>{S.summaryOpenMail()}</button>
            {#if mailNote !== null}
              <p class="detail" role="status">{mailNote}</p>
            {/if}
          {/if}
        </div>
      {/if}
    {/each}
  {/if}
  {#if error}
    <p class="error" role="alert">{error}</p>
  {/if}
</section>

<style>
  /* R14: a summary's shape while the first one is written: a heading's bar, then three lines, the last one short. */
  .skeleton {
    display: grid;
    gap: 10px;
    max-width: 560px;
    margin: 4px 0 16px;
  }
  .skeleton span {
    height: 12px;
    border-radius: var(--radius-control);
    background: var(--fill-subtle-hover);
  }
  .skeleton span:first-child {
    width: 40%;
    height: 16px;
  }
  .skeleton span:last-child {
    width: 70%;
  }
  .summary {
    margin: 12px 0 16px;
  }
  .row {
    display: flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
    margin: 8px 0;
  }
  /* A subtle button's text where the page's starts. */
  .more {
    gap: 4px;
    margin-left: -12px;
  }
  .answer {
    margin: 12px 0;
    padding: 12px 16px;
    border-radius: 8px;
    background: var(--delia-surface);
  }
  .answer-title {
    display: flex;
    justify-content: space-between;
    align-items: center;
    /* The reply can be several screens long. Keep its name and return action in reach through Copy. */
    position: sticky;
    top: 0;
    z-index: 1;
    background: var(--delia-surface);
    gap: 8px;
    margin: 0 0 4px;
  }
  .return-controls {
    min-width: 32px;
    padding: 0;
    font: 14px/20px "Segoe Fluent Icons", "Segoe MDL2 Assets", "Delia Fluent Icons";
  }
  .title {
    margin: 0;
    font-size: 14px;
    font-weight: 600;
  }
  .detail {
    color: var(--delia-muted);
  }
</style>
