<script lang="ts">
  // One meeting's brief, open under its row on Home and on the Meetings page (docs/specs/ask.md R5, calendar R11,
  // R16): it names the earlier calls with the meeting's people and the host they would go to, and sends them only on
  // Send, or for On this PC that it is written on this PC, and while that engine's file downloads how far it is
  // instead (summary R29, R30); its answer is not saved. It reads its plan as it opens.
  import { onMount, untrack } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import askConfig from "../../../../../shared/config/ask.json" with { type: "json" };
  import type { EventView } from "../lib/calendar.ts";
  import { clipboardTurn } from "../lib/copy.ts";
  import { S } from "../lib/strings.ts";
  import { startText } from "../lib/notes.ts";
  import {
    type EngineView,
    type EnginesView,
    type LocalView,
    hostOf,
    latestRead,
    sendsLine,
    whereLine,
  } from "../lib/summary.ts";
  import { newQuestion } from "./Ask.svelte";
  import Markdown from "./Markdown.svelte";
  import SummaryLocal from "./SummaryLocal.svelte";

  type AskPlan = { pageLoad: number; taken: number; left: number; calls: { id: string; title: string; start: string }[] };
  type AskAnswer = { text: string; calls: { id: string; title: string; start: string }[] };

  // `read`: briefed from the Meetings page, as the page's read of that number shows the meeting (calendar R16); none
  // on Home, which briefs it as Home does.
  let { meeting, read = null, onclose }: { meeting: EventView; read?: number | null; onclose: () => void } = $props();
  const page = untrack(() => read !== null);
  // The brief is for the meeting it opened on.
  const id = untrack(() => meeting.id);

  let open = true;
  let plan = $state<AskPlan | null>(null);
  let plannedRead = $state<number | null>(null);
  let planning = $state(false);
  let host = $state<string | null>(null);
  // Summary R29, R30: On this PC named as staying on this PC, its download's progress while it runs for it, and why its
  // file is not there while none runs.
  let engine = $state<EngineView | undefined>(undefined);
  let local = $state<LocalView | null>(null);
  const line = $derived(whereLine(engine, local));
  let answer = $state<AskAnswer | null>(null);
  let briefError = $state<string | null>(null);
  // Why the plan cannot be read, kept apart, so a plan read again never hides a refused Send.
  let planError = $state<string | null>(null);
  let pending = $state.raw<ReturnType<typeof newQuestion> | null>(null);
  let sendButton = $state<HTMLButtonElement>();
  const sending = $derived(pending !== null);
  let copied = $state(false);

  // Summary R29, R30: the engine and On this PC's download, read by `planBrief` and on each of the download's changes;
  // only the latest read is applied, so an older one that answers late never puts back a download that ended.
  const readEngine = latestRead(() =>
    Promise.all([invoke<EnginesView>("summary_engines"), invoke<LocalView>("summary_local").catch(() => null)]),
  );

  /** Applies the latest read of the engine and the download; false when a newer read overtook this one. */
  async function readEngineAndDownload(): Promise<boolean> {
    if (!open || sending || answer !== null) return false;
    const got = await readEngine();
    if (got === null || !open || sending || answer !== null) {
      return false;
    }
    const [engines, download] = got;
    engine = engines.engines.find((e) => e.id === engines.chosen);
    host = hostOf(engine?.endpoint ?? null);
    local = download;
    return true;
  }

  // Reads what Send would carry; a failure is said. Only the newest read shows: one for a brief closed meanwhile, or
  // overtaken by a later read, is dropped.
  let reads = 0;
  async function planBrief() {
    if (!open || sending || answer !== null) return;
    const turn = ++reads;
    const pageRead = read;
    planning = true;
    try {
      // The engine and On this PC's download first: while it downloads or its file is not there, that shows instead,
      // and the plan, which needs an engine, is not read.
      if (!(await readEngineAndDownload()) || !open || turn !== reads || pageRead !== read) {
        return;
      }
      const where = whereLine(engine, local);
      if (where === "progress" || where === "missing") {
        plan = null;
        planError = null;
        return;
      }
      const next = await invoke<AskPlan>("brief_plan", { event: id, page: pageRead });
      if (open && turn === reads && pageRead === read) {
        plan = next;
        plannedRead = pageRead;
        planError = null;
      }
    } catch (e) {
      if (open && turn === reads) {
        plan = null;
        planError = String(e);
      }
    } finally {
      if (turn === reads) planning = false;
    }
  }

  // A brief not sent yet reads its plan again `planDelayMs` after its calls may have changed: a read of the calendar,
  // a summary, or a call becoming ready or going; a live recording's changes leave the ready calls as they are, so
  // they read nothing again (ask R3, R5).
  let timer: ReturnType<typeof setTimeout> | undefined;
  function replan() {
    if (sending || answer !== null) {
      return;
    }
    clearTimeout(timer);
    timer = setTimeout(() => {
      if (open && answer === null) {
        void planBrief();
      }
    }, askConfig.planDelayMs);
  }

  // Calendar R16: a brief on the Meetings page briefs its meeting as the page's read shows it, so it reads its plan
  // again once the page shows another read, not at Home's read before it.
  let shown: number | null | undefined;
  $effect(() => {
    const now = read;
    if (page && shown !== undefined && now !== shown) {
      untrack(replan);
    }
    shown = now;
  });

  // Summary R29, R30: the engine and the download of On this PC, read at once on each of the download's changes, which
  // come faster than `planDelayMs`, so the progress and engine follow without reading the plan again.
  async function readWhere() {
    try {
      const before = engine?.endpoint;
      if (!(await readEngineAndDownload()) || !open) {
        return;
      }
      // The download ended or the file came: the plan, not read meanwhile, is read now.
      const where = whereLine(engine, local);
      if ((plan === null || engine?.endpoint !== before) && answer === null && where !== "progress" && where !== "missing") {
        void planBrief();
      }
    } catch {
      // The line stays as it was; Send still sends only the calls the plan named.
    }
  }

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
        replan();
      }
    } catch {
      // The plan stays; Send still sends only the calls it named.
    }
  }

  // Send carries only the calls the page named; when they changed meanwhile the shell sends nothing, and the page
  // names them again (ask R3).
  async function sendBrief() {
    if (sending || planning || plan === null || plan.taken === 0 || plannedRead !== read) {
      return;
    }
    const run = newQuestion(plan.pageLoad);
    // R5: keep the preview the click approved while asking, including during a calendar or engine refresh.
    clearTimeout(timer);
    pending = run;
    briefError = null;
    const asked = { event: id, page: plannedRead, calls: plan.calls.map((c) => c.id), endpoint: engine?.endpoint ?? null };
    try {
      const got = await run.send(null, (turn) => invoke<AskAnswer>("brief_send", { ...asked, turn }));
      if (got && pending === run) answer = got;
    } catch (e) {
      if (pending === run) {
        briefError = String(e);
        pending = null;
        void planBrief();
      }
    } finally {
      if (pending === run) pending = null;
    }
  }

  async function cancel() {
    const run = pending;
    pending = null;
    sendButton?.focus();
    void planBrief();
    try {
      await run?.cancel();
    } catch (e) {
      if (!pending) briefError = String(e);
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
      briefError = String(e);
    }
  }

  onMount(() => {
    void planBrief();
    const stops = [
      ...(page ? [] : [listen("calendar-changed", replan)]),
      listen("notes-changed", () => void noteChanged()),
      listen("summary-changed", replan),
      // Summary R30: an engine chosen by itself, or the file On this PC in place or removed, changes the brief's host.
      listen("summary-auto-changed", replan),
      listen("summary-local-changed", () => void readWhere()),
    ];
    return () => {
      open = false;
      void pending?.cancel().catch(() => {});
      pending = null;
      reads++;
      clearTimeout(timer);
      for (const stop of stops) {
        void stop.then((unlisten) => unlisten());
      }
    };
  });
</script>

{#if answer === null && line === "progress" && local !== null}
  <p class="detail" role="status">{S.summaryLocalPreparing(String(local.percent))}</p>
{:else if answer === null && line === "missing"}
  <SummaryLocal compact />
{:else if plan !== null && answer === null}
  {#if plan.taken === 0 && plan.left === 0}
    <p class="detail">{S.briefNone()}</p>
  {:else if plan.taken > 0 && (line === "here" || line === "host") && host !== null}
    <p class="detail">{sendsLine(line, host, { kind: "brief", calls: plan.taken })}</p>
    <!-- R5: the calls Send would carry, one to a line. -->
    <ul class="calls">
      {#each plan.calls as call (call.id)}
        <li><span class="call-title">{call.title}</span> · {startText(call.start, new Date())}</li>
      {/each}
    </ul>
  {/if}
  {#if plan.left > 0}
    <p class="detail">{S.askLeft(String(plan.left))}</p>
  {/if}
  {#if plan.taken > 0 && (line === "here" || line === "host")}
    <button bind:this={sendButton} type="button" onclick={sendBrief} aria-disabled={sending || planning || plannedRead !== read}>
      {S.briefSend()}
    </button>
  {/if}
{/if}
{#if sending}
  <p class="detail" role="status">{S.askAsking()}</p>
  <button class="cancel-ask" type="button" onclick={cancel}>{S.summaryCancel()}</button>
{/if}
{#if answer !== null}
  <div class="answer">
    <Markdown text={answer.text} under={2} />
    <p class="detail">{S.askFrom(answer.calls.map((c) => `${c.title} (${startText(c.start, new Date())})`).join(", "))}</p>
    <button type="button" onclick={copy}>{copied ? S.askCopied() : S.askCopy()}</button>
  </div>
{/if}
{#if planError && answer === null}
  <p class="error" role="alert">{planError}</p>
{/if}
{#if briefError}
  <p class="error" role="alert">{briefError}</p>
{/if}
<button type="button" onclick={onclose}>{S.briefClose()}</button>

<style>
  .detail {
    color: var(--delia-muted);
  }
  .calls {
    margin: 4px 0 8px;
    padding-left: 20px;
    color: var(--delia-muted);
    font-size: 13px;
  }
  .call-title {
    color: var(--delia-text);
  }
</style>
