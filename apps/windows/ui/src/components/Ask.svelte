<script lang="ts">
  // Ask anything (docs/specs/ask.md R3): a question across the saved calls, the calls it would send and the host named
  // before the click, and the engine's answer with the calls it used and Copy; nothing is saved.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { S } from "../lib/strings.ts";
  import { type EnginesView, hostOf, latestRead } from "../lib/summary.ts";
  import Markdown from "./Markdown.svelte";

  type AskPlan = { taken: number; left: number; calls: string[] };
  type AskAnswer = { text: string; calls: { id: string; title: string; start: string }[] };

  let question = $state("");
  let host = $state<string | null>(null);
  let plan = $state<AskPlan | null>(null);
  // The question the plan was read for: a click sends only a plan read for the question shown.
  let plannedFor = $state<string | null>(null);
  let asking = $state(false);
  let answer = $state<AskAnswer | null>(null);
  let error = $state<string | null>(null);
  let copied = $state(false);
  let timer: ReturnType<typeof setTimeout> | undefined;

  // The plan follows the question as typed; only the latest read shows.
  const readPlan = latestRead(() => invoke<AskPlan>("ask_plan", { question }));

  async function refresh() {
    try {
      const engines = await invoke<EnginesView>("summary_engines");
      host = hostOf(engines.engines.find((e) => e.id === engines.chosen)?.endpoint ?? null);
      if (host === null) {
        plan = null;
        return;
      }
      const asked = question;
      const next = await readPlan();
      if (next !== null) {
        plan = next;
        plannedFor = asked;
        error = null;
      }
    } catch (e) {
      plan = null;
      error = String(e);
    }
  }

  function typed() {
    clearTimeout(timer);
    timer = setTimeout(() => void refresh(), 300);
  }

  // R3: only the calls named for the question shown go; a plan not read for it yet is read first and nothing is sent.
  async function send() {
    if (asking || plan === null || plan.taken === 0) {
      return;
    }
    if (plannedFor !== question) {
      clearTimeout(timer);
      await refresh();
      return;
    }
    asking = true;
    error = null;
    answer = null;
    copied = false;
    try {
      answer = await invoke<AskAnswer>("ask_send", { question, calls: plan.calls });
    } catch (e) {
      error = String(e);
      void refresh();
    } finally {
      asking = false;
    }
  }

  async function copy() {
    if (answer === null) {
      return;
    }
    try {
      await navigator.clipboard.writeText(answer.text);
      copied = true;
    } catch (e) {
      error = String(e);
    }
  }

  onMount(() => {
    void refresh();
    // A call that finishes, or changes, while Home is open is named before it can go.
    const stop = listen("notes-changed", () => void refresh());
    return () => {
      clearTimeout(timer);
      void stop.then((unlisten) => unlisten());
    };
  });
</script>

<section class="ask" aria-label={S.askHeading()}>
  <h2>{S.askHeading()}</h2>
  {#if host === null}
    <p class="detail">{S.askChooseEngine()}</p>
  {:else}
    <textarea
      bind:value={question}
      oninput={typed}
      placeholder={S.askPlaceholder()}
      aria-label={S.askPlaceholder()}
      rows="2"
      readonly={asking}
    ></textarea>
    <div class="row">
      <button type="button" class="primary" onclick={send} aria-disabled={asking || plan === null || plan.taken === 0}>
        {S.askButton()}
      </button>
      {#if asking}
        <span class="detail" role="status">{S.askAsking()}</span>
      {/if}
    </div>
    {#if plan !== null}
      {#if plan.taken === 0}
        <p class="detail">{S.askNone()}</p>
      {:else}
        <p class="detail">{S.askSends(String(plan.taken), host)}</p>
        {#if plan.left > 0}
          <p class="detail">{S.askLeft(String(plan.left))}</p>
        {/if}
      {/if}
    {/if}
  {/if}
  {#if answer !== null}
    <div class="answer">
      <Markdown text={answer.text} />
      <p class="detail">{S.askFrom(answer.calls.map((c) => `${c.title} (${c.start})`).join(", "))}</p>
      <button type="button" onclick={copy}>{copied ? S.askCopied() : S.askCopy()}</button>
    </div>
  {/if}
  {#if error}
    <p class="error" role="alert">{error}</p>
  {/if}
</section>

<style>
  .ask {
    margin: 24px 0;
  }
  h2 {
    margin: 0 0 8px;
    font-size: 16px;
    font-weight: 600;
  }
  textarea {
    width: 100%;
    box-sizing: border-box;
    font: inherit;
  }
  .row {
    display: flex;
    align-items: center;
    gap: 8px;
    margin: 8px 0;
  }
  .answer {
    margin: 12px 0;
    padding: 12px 16px;
    border-radius: 8px;
    background: var(--delia-surface);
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
  button[aria-disabled="true"] {
    opacity: 0.5;
    cursor: default;
  }
</style>
