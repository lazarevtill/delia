<script lang="ts" module>
  import { invoke } from "@tauri-apps/api/core";
  import { questions } from "../lib/questions.ts";

  // R3, R5: one sequence for every Ask and Brief in this window.
  const windowNumber = (globalThis as { deliaWindow?: number }).deliaWindow ?? 0;
  // Give a reloaded page a new starting value even if the window itself stayed open.
  export const newQuestion = questions(windowNumber, (turn) => invoke<void>("ask_cancel", { turn }), Math.trunc(performance.timeOrigin));
</script>

<script lang="ts">
  // Ask anything (docs/specs/ask.md R3): a question across the saved calls, the calls it would send, those the question
  // names first (R7), and the host named before the click, and the engine's answer, whose marks open their calls with
  // `onopen` (R8), with Copy; nothing is saved. With `only`, a question about that call alone (R6), whose answer's
  // transcript times show their moment with `ontime` (summary R22).
  import { onMount } from "svelte";
  import { listen } from "@tauri-apps/api/event";
  import config from "../../../../../shared/config/ask.json" with { type: "json" };
  import { clipboardTurn } from "../lib/copy.ts";
  import { S } from "../lib/strings.ts";
  import { startText } from "../lib/notes.ts";
  import { cites } from "../lib/sources.ts";
  import { type EnginesView, type LocalView, hostOf, latestRead, sendsLine, whereLine } from "../lib/summary.ts";
  import Markdown from "./Markdown.svelte";
  import SummaryLocal from "./SummaryLocal.svelte";
  import { myNotes } from "./MyNotes.svelte";
  import { peopleQueue } from "./People.svelte";
  import { editsSaved } from "../lib/edits.ts";
  import { openSettingsAt } from "../pages/Settings.svelte";

  let {
    only,
    ontime,
    onopen,
    fill,
  }: {
    only?: string;
    ontime?: (ms: number) => void;
    onopen?: (id: string, ms: number | null) => void;
    fill?: { text: string } | null;
  } = $props();

  type CallRef = { id: string; title: string; start: string };
  type AskPlan = { taken: number; left: number; calls: CallRef[]; withoutTranscript: boolean };
  type AskAnswer = { text: string; calls: CallRef[] };
  const named = (calls: CallRef[]) => calls.map((c) => `${c.title} (${startText(c.start, new Date())})`).join(", ");

  /** The calls by their titles and starts, as the page names them. */

  let question = $state("");
  let host = $state<string | null>(null);
  // Where the request goes, sent back with the click, so an engine chosen meanwhile gets nothing.
  let endpoint = $state<string | null>(null);
  // Summary R29, R30: On this PC named as staying on this PC, and its download's progress while it runs for it.
  let line = $state<ReturnType<typeof whereLine>>("choose");
  let local = $state<LocalView | null>(null);
  let plan = $state<AskPlan | null>(null);
  // The question the plan was read for: a click sends only a plan read for the question shown.
  let plannedFor = $state<string | null>(null);
  let pending = $state.raw<ReturnType<typeof newQuestion> | null>(null);
  const asking = $derived(pending !== null);
  let refreshAfter = false;
  // With the question it answers, as the box may hold another by now.
  let answer = $state<(AskAnswer & { question: string }) | null>(null);
  let justAnswered = $state(false);
  let answered = $state<HTMLElement>();

  // R3, R6: leaving the preview in place keeps the next send explicit. Move only on a navigation click.
  function jump(to: HTMLElement | undefined) {
    to?.focus({ preventScroll: true });
    to?.scrollIntoView({ block: "start", inline: "nearest" });
  }

  // Why the plan cannot be read, and why the last question failed: kept apart, so a plan read again never hides a
  // failed question.
  let planError = $state<string | null>(null);
  let sendError = $state<string | null>(null);
  let copied = $state(false);
  let timer: ReturnType<typeof setTimeout> | undefined;

  // The plan follows the question as typed; only the latest read shows.
  const readPlan = latestRead(() => invoke<AskPlan>("ask_plan", { question, only }));

  // The engine and On this PC's download: only the latest read is applied, so an older one that answers late never
  // puts back a download that ended.
  const readEngine = latestRead(() =>
    Promise.all([invoke<EnginesView>("summary_engines"), invoke<LocalView>("summary_local").catch(() => null)]),
  );

  // Keep the host and calls the user saw when asking until the request ends.
  function deferRefresh() {
    if (asking) refreshAfter = true;
    return asking;
  }

  async function refresh() {
    if (deferRefresh()) return;
    try {
      const got = await readEngine();
      if (got === null || deferRefresh()) {
        return;
      }
      const [engines, download] = got;
      engineRead = true;
      const engine = engines.engines.find((e) => e.id === engines.chosen);
      endpoint = engine?.endpoint ?? null;
      host = hostOf(endpoint);
      local = download;
      line = whereLine(engine, download);
      if (line === "progress" || line === "missing" || line === "choose") {
        plan = null;
        planError = null;
        return;
      }
      const asked = question;
      const next = await readPlan();
      if (next !== null && !deferRefresh()) {
        plan = next;
        plannedFor = asked;
        planError = null;
      }
    } catch (e) {
      if (deferRefresh()) return;
      plan = null;
      planError = String(e);
    }
  }

  function typed() {
    clearTimeout(timer);
    timer = setTimeout(() => void refresh(), config.planDelayMs);
  }

  // Search R3: the sidebar's Ask about this fills the question in and puts the focus on it once the box shows; nothing
  // is sent until Ask is clicked.
  // While the engine cannot answer, what it needs, or why it cannot be read, shows instead of the box and takes the
  // focus.
  let box = $state<HTMLTextAreaElement>();
  let needs = $state<HTMLElement>();
  let failed = $state<HTMLElement>();
  let engineRead = $state(false);
  let focusing = $state(false);
  $effect(() => {
    if (fill) {
      question = fill.text;
      typed();
      focusing = true;
    }
  });
  $effect(() => {
    const to = box ?? needs ?? failed;
    if (focusing && to) {
      to.focus();
      focusing = false;
    }
  });

  // The ready calls the plan was last read for: a live recording's changes leave them as they are, so they read
  // nothing again; a call that becomes ready, or goes, does.
  let ready = "";
  async function noteChanged() {
    try {
      const list = await invoke<{ notes: { id: string; status: string }[] }>("notes_list");
      const now = list.notes
        .filter((n) => n.status === "ready")
        .map((n) => n.id)
        .join(",");
      if (now !== ready) {
        ready = now;
        typed();
      }
    } catch {
      // The plan stays; a click still sends only the calls it named.
    }
  }

  const blank = $derived(question.trim() === "");
  // R3: the calls for the question just typed are still being read, so there is nothing to send yet.
  const planning = $derived(!blank && plan !== null && plannedFor !== question);

  // R6: the changes already being saved at the click have to succeed before the call can go.
  async function saved(id: string) {
    const edits = editsSaved(id);
    if (!(await myNotes.saved(id))) throw S.notesMyNotesUnsaved();
    if (!(await peopleQueue.saved(id))) throw S.peopleUnsaved();
    if (!(await edits)) throw S.noteChangeFailed();
  }

  async function cancel() {
    const run = pending;
    pending = null;
    box?.focus();
    void refresh();
    try {
      await run?.cancel();
    } catch (e) {
      if (!pending) sendError = String(e);
    }
  }

  // R3: only the calls named for the question shown go; a plan not read for it yet is read first and nothing is sent.
  async function send() {
    if (asking || blank || plan === null || plan.taken === 0) {
      return;
    }
    if (plannedFor !== question) {
      clearTimeout(timer);
      await refresh();
      return;
    }
    const run = newQuestion();
    pending = run;
    refreshAfter = false;
    justAnswered = false;
    sendError = null;
    // What the click names is what goes, and only there, whichever call, plan or engine there is once the saves end.
    const asked = { question, calls: plan.calls.map((c) => c.id), only, endpoint, withoutTranscript: plan.withoutTranscript };
    try {
      const got = await run.send(asked.only === undefined ? null : saved(asked.only), (turn) =>
        invoke<AskAnswer>("ask_send", { ...asked, turn }),
      );
      // The previous answer stays through a Cancel or a failure.
      if (got && pending === run) {
        answer = { ...got, question: asked.question.trim() };
        justAnswered = true;
        copied = false;
      }
    } catch (e) {
      if (pending === run) {
        sendError = String(e);
        refreshAfter = true;
      }
    } finally {
      if (pending === run) {
        pending = null;
        if (refreshAfter) void refresh();
      }
    }
  }

  async function copy() {
    if (answer === null) {
      return;
    }
    try {
      // A Copy of the note page still waiting for a save writes nothing after this one (note R27).
      clipboardTurn();
      await navigator.clipboard.writeText(answer.text);
      copied = true;
    } catch (e) {
      sendError = String(e);
    }
  }

  // R8: an answer across calls links each call it marks, by its number in the request, to that call.
  const sources = $derived.by(() => {
    if (only !== undefined || answer === null) {
      return undefined;
    }
    const calls = answer.calls;
    return {
      count: calls.length,
      name: (call: number, time: string | null) => {
        const { title, start } = calls[call - 1];
        const at = startText(start, new Date());
        // The name starts with the number the button shows, so it can be called by what it says.
        return time === null ? S.askSource(String(call), title, at) : S.askSourceTime(String(call), title, at, time);
      },
      open: (call: number, ms: number | null) => onopen?.(calls[call - 1].id, ms),
    };
  });
  const cited = $derived(answer !== null && sources !== undefined && cites(answer.text, sources.count));

  onMount(() => {
    void refresh();
    // A call that finishes, changes or gets its summary while Home is open is named before it can go.
    const stops = [
      // R6: a question about one call is planned again when that call's saved notes or people change.
      listen<{ id: string }>("notes-changed", (event) => (event.payload.id === only ? typed() : void noteChanged())),
      listen<{ id: string }>("meeting-changed", (event) => {
        if (event.payload.id === only) {
          typed();
        }
      }),
      listen("summary-changed", typed),
      // Summary R30: the engine On this PC chosen by itself, or its file in place or removed, changes what can answer.
      listen("summary-auto-changed", () => void refresh()),
      listen("summary-local-changed", () => void refresh()),
    ];
    return () => {
      void pending?.cancel().catch(() => {});
      pending = null;
      clearTimeout(timer);
      for (const stop of stops) {
        void stop.then((unlisten) => unlisten());
      }
    };
  });
</script>

{#if !only || (line !== "progress" && line !== "missing" && line !== "choose" && host !== null)}
<!-- In a note only once an engine can answer: the summary's area above says what it needs, or why it cannot be read
     (R6). -->
<section class="ask" aria-label={only ? S.askCallHeading() : S.askHeading()}>
  <svelte:element this={only ? "h3" : "h2"} class="heading">{only ? S.askCallHeading() : S.askHeading()}</svelte:element>
  {#if !engineRead}
    <!-- Nothing is known yet; a read that failed says why below. -->
  {:else if line === "progress" || line === "missing" || line === "choose" || host === null}
    <div class="needs" tabindex="-1" bind:this={needs}>
      {#if line === "progress" && local !== null}
        <p class="detail" role="status">{S.summaryLocalPreparing(String(local.percent))}</p>
      {:else if line === "missing"}
        <SummaryLocal compact />
      {:else}
        <span class="detail">{S.askChooseEngine()}</span>
        <button type="button" onclick={() => openSettingsAt("settings-summaries")}>{S.summaryOpenSettings()}</button>
      {/if}
    </div>
  {:else}
    <div class="row">
      <textarea
        bind:this={box}
        bind:value={question}
        oninput={typed}
        placeholder={only ? S.askCallPlaceholder() : S.askPlaceholder()}
        aria-label={only ? S.askCallPlaceholder() : S.askPlaceholder()}
        rows="1"
        readonly={asking}
      ></textarea>
      <button type="button" class="primary" onclick={send} aria-disabled={asking || blank || planning || plan === null || plan.taken === 0}>
        {S.askButton()}
      </button>
    </div>
    {#if asking}
      <div class="answer-actions">
        <p class="detail">{S.askAsking()}</p>
        <button class="cancel-ask" type="button" onclick={cancel}>{S.summaryCancel()}</button>
      </div>
    {:else if planning && !only}
      <p class="detail" role="status">{S.askPlanning()}</p>
    {/if}
    <!-- The start and the end are said, never the whole answer. -->
    <span class="unseen" role="status">{asking ? S.askAsking() : justAnswered && sendError === null ? S.askAnswered() : ""}</span>
    {#if answer !== null && !asking}
      <button type="button" class="link show-answer" onclick={() => jump(answered)}>{S.askShowAnswer()}</button>
    {/if}
    <!-- R3: once there is a question, as only then a click sends; with no call to ask about, at once. -->
    {#if plan !== null && (plan.taken === 0 || !blank)}
      <!-- The calls of the question before, muted until those of this one are found. -->
      <div class="plan" class:stale={planning} aria-busy={planning}>
        {#if plan.taken === 0}
          <!-- `left` counts a call that does not fit; with none left out, there is nothing to ask about. -->
          <p class="detail">
            {plan.left > 0 ? (only ? S.askCallTooLong() : S.askTooLongCall()) : only ? S.askCallNone() : S.askNone()}
          </p>
        {:else}
          <p class="detail">
            {only
              ? sendsLine(line === "here" ? "here" : "host", host, { kind: "askCall", withoutTranscript: plan.withoutTranscript })
              : sendsLine(line === "here" ? "here" : "host", host, { kind: "ask", calls: plan.taken })}
          </p>
          {#if !only}
            <!-- R3: the calls the click would carry, one to a line. -->
            <ul class="calls">
              {#each plan.calls as call, i (i)}
                <li><span class="call-title">{call.title}</span> · {startText(call.start, new Date())}</li>
              {/each}
            </ul>
          {/if}
          {#if plan.left > 0 && !only}
            <p class="detail">{S.askLeft(String(plan.left))}</p>
          {/if}
        {/if}
      </div>
    {/if}
  {/if}
  {#if planError}
    <p class="error" role="alert" tabindex="-1" bind:this={failed}>{planError}</p>
  {/if}
  {#if sendError}
    <p class="error" role="alert">{sendError}</p>
  {/if}
  {#if answer !== null}
    <div class="answer">
      <p class="asked" tabindex="-1" bind:this={answered}>{answer.question}</p>
      <Markdown text={answer.text} {ontime} {sources} under={only ? 3 : 2} />
      {#if !only && !cited}
        <p class="detail">{S.askFrom(named(answer.calls))}</p>
      {/if}
      <div class="answer-actions">
        <button type="button" class="copy-answer" onclick={copy}>{copied ? S.askCopied() : S.askCopy()}</button>
        {#if box}
          <button type="button" class="link return-question" onclick={() => jump(box)}>{S.askReturnQuestion()}</button>
        {/if}
      </div>
    </div>
  {/if}
</section>
{/if}

<style>
  .ask {
    margin: 24px 0;
    /* The plan and an uncited answer both name every call, including unbroken titles. */
    overflow-wrap: anywhere;
  }
  .heading {
    margin: 0 0 8px;
  }
  /* One line beside Ask, growing with what is typed. */
  .row {
    display: flex;
    align-items: flex-end;
    gap: 8px;
    margin: 0 0 8px;
  }
  textarea {
    flex: 1;
    min-width: 0;
    min-height: var(--control-height);
    max-height: 40vh;
    field-sizing: content;
    resize: none;
  }
  .answer {
    margin: 12px 0;
    padding: 12px 16px;
    border-radius: 8px;
    background: var(--delia-surface);
  }
  button.show-answer,
  button.return-question {
    min-height: var(--control-height);
  }
  textarea {
    /* Include the question heading on the way back. */
    scroll-margin-block-start: 48px;
  }
  .asked {
    scroll-margin-block-start: 20px;
    font-weight: 600;
    overflow-wrap: anywhere;
  }
  .answer-actions,
  .needs {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
  }
  .calls {
    margin: 4px 0 0;
    padding-left: 20px;
    color: var(--delia-muted);
    font-size: 13px;
  }
  .plan:not(.stale) .call-title {
    color: var(--delia-text);
  }
  .detail {
    color: var(--delia-muted);
  }
</style>
