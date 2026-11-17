<script lang="ts">
  // A ready note's summary and follow-ups (docs/specs/summary.md R14 to R16): written on a click by the engine chosen in
  // Settings, with the host they go to named under the button, shown from a safe Markdown subset, each with Copy.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { S } from "../lib/strings.ts";
  import {
    type EnginesView,
    type SummaryView,
    type TemplatesView,
    FOLLOW_UPS,
    TEMPLATES,
    followUpName,
    hostOf,
    latestRead,
    startTemplate,
    templateName,
  } from "../lib/summary.ts";
  import Markdown from "./Markdown.svelte";
  import { myNotes } from "./MyNotes.svelte";
  import { peopleQueue } from "./People.svelte";

  let { id }: { id: string } = $props();

  let view = $state<SummaryView | null>(null);
  let host = $state<string | null>(null);
  let template = $state<string>(TEMPLATES[0]);
  let own = $state<TemplatesView["templates"]>([]);
  let started = false;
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
    ]),
  );

  async function load() {
    try {
      const answer = await read();
      if (answer === null) {
        return;
      }
      const [summary, engines, templates] = answer;
      view = summary;
      host = hostOf(engines.engines.find((e) => e.id === engines.chosen)?.endpoint ?? null);
      if (templates !== null) {
        own = templates.templates;
      }
      // R16, R20: the picker starts at the saved summary's template or the default, again when a newer summary is
      // saved or the template it shows was deleted, and otherwise keeps the user's choice. Until the user's templates
      // are read it starts from what is known, and starts again once they are.
      const ids = own.map((t) => t.id);
      const newer = summary.summary !== null && summary.summary.createdMs !== pickedFrom;
      if (newer) {
        pickedFrom = summary.summary?.createdMs ?? null;
      }
      if (!started || newer || !([...TEMPLATES, ...ids] as string[]).includes(template)) {
        template = startTemplate(TEMPLATES, ids, templates?.default ?? null, summary.summary?.template ?? null);
      }
      started ||= templates !== null;
    } catch (e) {
      error = String(e);
    }
  }

  async function start(command: "notes_summarize" | "notes_follow_up", args: Record<string, string>) {
    error = null;
    try {
      // The run reads the saved note, so My notes typed a moment ago and the people changed are saved first (R14,
      // note R12, people R3).
      if (!(await myNotes.saved(id))) {
        throw S.notesMyNotesUnsaved();
      }
      if (!(await peopleQueue.saved(id))) {
        throw S.peopleUnsaved();
      }
      await invoke(command, { id, ...args });
    } catch (e) {
      error = String(e);
    }
    await load();
  }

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

  async function copy(key: string, text: string) {
    try {
      await navigator.clipboard.writeText(text);
      copied = key;
    } catch (e) {
      error = String(e);
    }
  }

  onMount(() => {
    // The listener is up before the first read, so a run that ends meanwhile is never missed (R14).
    const stop = listen<string>("summary-changed", (event) => {
      if (event.payload === id) {
        void load();
      }
    });
    const templatesChanged = listen("templates-changed", () => void load());
    void Promise.all([stop, templatesChanged]).then(() => load());
    return () => {
      void stop.then((unlisten) => unlisten());
      void templatesChanged.then((unlisten) => unlisten());
    };
  });
</script>

<section class="summary" aria-label={S.summaryHeading()}>
  <h3>{S.summaryHeading()}</h3>
  {#if view !== null}
    {@const sendable = host !== null && !view.newer}
    {#if view.newer}
      <p class="detail">{S.summaryErrorNewer()}</p>
    {:else}
      {#if host === null}
        <p class="detail">{S.summaryChooseEngine()}</p>
      {/if}
      <!-- A run keeps the engine it started with, so its Cancel stays when the engine is changed meanwhile (R14). -->
      {#if host !== null || view.running !== null}
        <div class="row">
          {#if host !== null}
            <label>
              {S.summaryTemplate()}
              <select bind:value={template} aria-disabled={view.running !== null}>
                {#each TEMPLATES as t (t)}
                  <option value={t}>{templateName(t)}</option>
                {/each}
                {#each own as t (t.id)}
                  <option value={t.id}>{t.name}</option>
                {/each}
              </select>
            </label>
          {/if}
          {#if view.running !== null}
            <span class="detail" role="status">{S.summaryWriting()}</span>
            <button type="button" onclick={() => invoke("notes_summary_cancel", { id })}>{S.summaryCancel()}</button>
          {:else}
            <button type="button" class="primary" onclick={() => start("notes_summarize", { template })}>
              {view.summary ? S.summaryRewrite() : S.summaryWrite()}
            </button>
          {/if}
        </div>
      {/if}
      {#if host !== null}
        <p class="detail">{S.summarySends(host)}</p>
      {/if}
    {/if}
    {#if view.failure}
      <p class="error" role="alert">{view.failure}</p>
    {/if}
    {#if view.summary}
      {@const { text, createdMs } = view.summary}
      <div class="answer">
        <Markdown {text} ontick={(index, checked) => tickTask("summary", createdMs, index, checked)} />
        <button type="button" onclick={() => copy("summary", text)}>
          {copied === "summary" ? S.summaryCopied() : S.summaryCopy()}
        </button>
      </div>
    {/if}
    {#if sendable}
      <div class="row">
        {#each FOLLOW_UPS as kind (kind)}
          <button
            type="button"
            onclick={() => start("notes_follow_up", { kind })}
            aria-disabled={view.running !== null}
            disabled={view.running !== null}
          >
            {followUpName(kind)}
          </button>
        {/each}
      </div>
    {/if}
    {#each FOLLOW_UPS as kind (kind)}
      {#if view.followUps[kind]}
        {@const { text, createdMs } = view.followUps[kind]}
        <div class="answer">
          <h4 class="title">{followUpName(kind)}</h4>
          <Markdown {text} ontick={(index, checked) => tickTask(kind, createdMs, index, checked)} />
          <button type="button" onclick={() => copy(kind, text)}>
            {copied === kind ? S.summaryCopied() : S.summaryCopy()}
          </button>
        </div>
      {/if}
    {/each}
  {/if}
  {#if error}
    <p class="error" role="alert">{error}</p>
  {/if}
</section>

<style>
  .summary {
    margin: 16px 0;
  }
  h3 {
    margin: 0 0 8px;
    font-size: 15px;
    font-weight: 600;
  }
  .row {
    display: flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
    margin: 8px 0;
  }
  .answer {
    margin: 12px 0;
    padding: 12px 16px;
    border-radius: 8px;
    background: var(--delia-surface);
  }
  .title {
    margin: 0 0 4px;
    font-size: 14px;
    font-weight: 600;
  }
  .detail {
    color: var(--delia-muted);
  }
  .error {
    color: var(--delia-coral);
  }
  button.primary {
    padding: 6px 14px;
    border: none;
    border-radius: 6px;
    background: var(--delia-text);
    color: var(--delia-bg);
    font: 600 13px/1 "Segoe UI Variable Text", "Segoe UI", system-ui, sans-serif;
    cursor: pointer;
  }
  select[aria-disabled="true"] {
    opacity: 0.5;
  }
</style>
