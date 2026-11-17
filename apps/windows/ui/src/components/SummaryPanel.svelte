<script lang="ts">
  // A ready note's summary and follow-ups (docs/specs/summary.md R14 to R16): written on a click by the engine chosen in
  // Settings, with the host they go to named under the button, shown from a safe Markdown subset, each with Copy.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { S } from "../lib/strings.ts";
  import { blocks } from "../lib/markdown.ts";
  import {
    type EnginesView,
    type SummaryView,
    FOLLOW_UPS,
    TEMPLATES,
    followUpName,
    hostOf,
    templateName,
  } from "../lib/summary.ts";

  let { id }: { id: string } = $props();

  let view = $state<SummaryView | null>(null);
  let host = $state<string | null>(null);
  let template = $state<string>("general");
  let error = $state<string | null>(null);
  let copied = $state<string | null>(null);

  async function load() {
    try {
      const [summary, engines] = await Promise.all([
        invoke<SummaryView>("notes_summary", { id }),
        invoke<EnginesView>("summary_engines"),
      ]);
      view = summary;
      host = hostOf(engines.engines.find((e) => e.id === engines.chosen)?.endpoint ?? null);
      if (summary.summary?.template) {
        template = summary.summary.template;
      }
    } catch (e) {
      error = String(e);
    }
  }

  async function start(command: "notes_summarize" | "notes_follow_up", args: Record<string, string>) {
    error = null;
    try {
      await invoke(command, { id, ...args });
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
    void load();
    const stop = listen<string>("summary-changed", (event) => {
      if (event.payload === id) {
        void load();
      }
    });
    return () => {
      void stop.then((unlisten) => unlisten());
    };
  });
</script>

<section class="summary" aria-label={S.summaryHeading()}>
  <h3>{S.summaryHeading()}</h3>
  {#if view !== null}
    {#if view.newer}
      <p class="detail">{S.summaryErrorNewer()}</p>
    {:else if host === null}
      <p class="detail">{S.summaryChooseEngine()}</p>
    {:else}
      <div class="row">
        <label>
          {S.summaryTemplate()}
          <select bind:value={template} aria-disabled={view.running !== null}>
            {#each TEMPLATES as t (t)}
              <option value={t}>{templateName(t)}</option>
            {/each}
          </select>
        </label>
        {#if view.running === null}
          <button type="button" class="primary" onclick={() => start("notes_summarize", { template })}>
            {view.summary ? S.summaryRewrite() : S.summaryWrite()}
          </button>
        {:else}
          <span class="detail" role="status">{S.summaryWriting()}</span>
          <button type="button" onclick={() => invoke("notes_summary_cancel", { id })}>{S.summaryCancel()}</button>
        {/if}
      </div>
      <p class="detail">{S.summarySends(host)}</p>
    {/if}
    {#if view.failure}
      <p class="error" role="alert">{view.failure}</p>
    {/if}
    {#if view.summary}
      {@const text = view.summary.text}
      <div class="answer">
        {#each blocks(text) as block, i (i)}
          {#if block.kind === "heading"}
            <svelte:element this={`h${block.level + 3}`} class="heading">
              {#each block.runs as run, j (j)}{#if run.code}<code>{run.text}</code>{:else if run.strong}<strong>{run.text}</strong>{:else if run.em}<em>{run.text}</em>{:else}{run.text}{/if}{/each}
            </svelte:element>
          {:else if block.kind === "paragraph"}
            <p>
              {#each block.runs as run, j (j)}{#if run.code}<code>{run.text}</code>{:else if run.strong}<strong>{run.text}</strong>{:else if run.em}<em>{run.text}</em>{:else}{run.text}{/if}{/each}
            </p>
          {:else}
            <svelte:element this={block.ordered ? "ol" : "ul"} class:tasks={block.items.some((item) => item.task !== null)}>
              {#each block.items as item, j (j)}
                <li>
                  {#if item.task !== null}<input type="checkbox" checked={item.task} disabled />{/if}
                  {#each item.runs as run, k (k)}{#if run.code}<code>{run.text}</code>{:else if run.strong}<strong>{run.text}</strong>{:else if run.em}<em>{run.text}</em>{:else}{run.text}{/if}{/each}
                </li>
              {/each}
            </svelte:element>
          {/if}
        {/each}
        <button type="button" onclick={() => copy("summary", text)}>
          {copied === "summary" ? S.summaryCopied() : S.summaryCopy()}
        </button>
      </div>
    {/if}
    {#if host !== null && !view.newer}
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
      {#each FOLLOW_UPS as kind (kind)}
        {#if view.followUps[kind]}
          {@const text = view.followUps[kind].text}
          <div class="answer">
            <h4 class="heading">{followUpName(kind)}</h4>
            {#each blocks(text) as block, i (i)}
              {#if block.kind === "list"}
                <svelte:element this={block.ordered ? "ol" : "ul"} class:tasks={block.items.some((item) => item.task !== null)}>
                  {#each block.items as item, j (j)}
                    <li>
                      {#if item.task !== null}<input type="checkbox" checked={item.task} disabled />{/if}
                      {#each item.runs as run, k (k)}{run.text}{/each}
                    </li>
                  {/each}
                </svelte:element>
              {:else}
                <p>{#each block.runs as run, j (j)}{run.text}{/each}</p>
              {/if}
            {/each}
            <button type="button" onclick={() => copy(kind, text)}>
              {copied === kind ? S.summaryCopied() : S.summaryCopy()}
            </button>
          </div>
        {/if}
      {/each}
    {/if}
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
  .heading {
    margin: 8px 0 4px;
    font-size: 14px;
    font-weight: 600;
  }
  .tasks {
    list-style: none;
    padding-left: 4px;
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
