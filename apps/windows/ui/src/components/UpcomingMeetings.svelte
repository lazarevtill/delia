<script lang="ts">
  // Home's meetings (docs/specs/calendar.md R11): the connected calendar's meetings of the local day that have not
  // ended, by start, each with Record, which records that meeting (R10), and a quiet line naming the meetings it
  // overlaps, so a double booking shows. With no calendar connected there is nothing
  // here at all. Record shares Home's pending action and error with the Record button above it. Brief names the
  // earlier calls with the meeting's people and the host they would go to, and sends them only on Send (docs/specs/
  // ask.md R5), or for On this PC that it is written on this PC, and while that engine's file downloads how far it is
  // instead (summary R29, R30); its answer is not saved.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import askConfig from "../../../../../shared/config/ask.json" with { type: "json" };
  import calendarConfig from "../../../../../shared/config/calendar.json" with { type: "json" };
  import { type CalendarView, nextChange, nextMidnight, overlapsOf, todaysMeetings } from "../lib/calendar.ts";
  import type { StatusView } from "../lib/note-file.ts";
  import { clipboardTurn } from "../lib/copy.ts";
  import { S } from "../lib/strings.ts";
  import { startText, windowDateLocale } from "../lib/notes.ts";
  import {
    type EngineView,
    type EnginesView,
    type LocalView,
    hostOf,
    latestRead,
    sendsLine,
    whereLine,
  } from "../lib/summary.ts";
  import Markdown from "./Markdown.svelte";
  import SummaryLocal from "./SummaryLocal.svelte";

  type AskPlan = { taken: number; left: number; calls: { id: string }[] };
  type AskAnswer = { text: string; calls: { id: string; title: string; start: string }[] };

  let {
    status,
    pending = $bindable(false),
    error = $bindable(null),
  }: { status: StatusView; pending?: boolean; error?: string | null } = $props();

  let view = $state<CalendarView | null>(null);
  let now = $state(Date.now());
  // A heads-up's meetings are listed also when they start after midnight, as its Open Delia comes here (R12).
  const ahead = calendarConfig.headsUpMinutes * 60_000;
  const meetings = $derived(view?.connected ? todaysMeetings(view.events, now, nextMidnight(now), ahead) : []);
  const recording = $derived(status.recording !== null);
  // Note R21: in the locale of the window's other dates.
  const time = new Intl.DateTimeFormat(windowDateLocale(), { hour: "2-digit", minute: "2-digit" });

  // A change's read and the first read can overlap; only the latest one is shown.
  const read = latestRead(() => invoke<CalendarView>("calendar_get"));

  // Settings › Calendar says why a read failed; Home only lists what it has.
  async function load() {
    try {
      const answer = await read();
      if (answer !== null) {
        view = answer;
        now = Date.now();
      }
    } catch {
      view = null;
    }
  }

  // The list changes by itself when a shown meeting starts or ends, and at midnight: one timer to that moment, and
  // none while no calendar is connected.
  $effect(() => {
    if (!view?.connected) {
      return;
    }
    // A timer that fires a little early finds the same moment next and waits the rest.
    const at = nextChange(meetings, now, nextMidnight(now));
    const timer = setTimeout(() => (now = Date.now()), Math.max(0, at - Date.now()));
    return () => clearTimeout(timer);
  });

  // The one brief open, for the meeting `briefing`: its plan and host before Send, then its answer.
  let briefing = $state<string | null>(null);
  let plan = $state<AskPlan | null>(null);
  let host = $state<string | null>(null);
  // Summary R29, R30: On this PC named as staying on this PC, its download's progress while it runs for it, and why its
  // file is not there while none runs.
  let engine = $state<EngineView | undefined>(undefined);
  let local = $state<LocalView | null>(null);
  const line = $derived(whereLine(engine, local));
  let answer = $state<AskAnswer | null>(null);
  let briefError = $state<string | null>(null);
  let sending = $state(false);
  let copied = $state(false);

  // Reads what Send would carry for the open brief; a failure is said. Only the newest read shows: one for a brief
  // closed or switched meanwhile, or overtaken by a later read, is dropped.
  // Summary R29, R30: the engine and On this PC's download, read by `planBrief` and on each of the download's changes;
  // only the latest read is applied, so an older one that answers late never puts back a download that ended.
  const readEngine = latestRead(() =>
    Promise.all([invoke<EnginesView>("summary_engines"), invoke<LocalView>("summary_local").catch(() => null)]),
  );

  /** Applies the latest read of the engine and the download; false when a newer read overtook this one. */
  async function readEngineAndDownload(): Promise<boolean> {
    const got = await readEngine();
    if (got === null) {
      return false;
    }
    const [engines, download] = got;
    engine = engines.engines.find((e) => e.id === engines.chosen);
    host = hostOf(engine?.endpoint ?? null);
    local = download;
    return true;
  }

  let reads = 0;
  async function planBrief(id: string) {
    const read = ++reads;
    try {
      // The engine and On this PC's download first: while it downloads or its file is not there, that shows instead,
      // and the plan, which needs an engine, is not read.
      await readEngineAndDownload();
      if (briefing !== id || read !== reads) {
        return;
      }
      const where = whereLine(engine, local);
      if (where === "progress" || where === "missing") {
        plan = null;
        briefError = null;
        return;
      }
      const next = await invoke<AskPlan>("brief_plan", { event: id });
      if (briefing === id && read === reads) {
        plan = next;
      }
    } catch (e) {
      if (briefing === id && read === reads) {
        briefError = String(e);
      }
    }
  }

  // An open brief not sent yet reads its plan again `planDelayMs` after its calls may have changed: a read of the
  // calendar, a summary, or a call becoming ready or going; a live recording's changes leave the ready calls as they
  // are, so they read nothing again (ask R3, R5).
  let timer: ReturnType<typeof setTimeout> | undefined;
  function replan() {
    const id = briefing;
    if (id === null || answer !== null) {
      return;
    }
    clearTimeout(timer);
    timer = setTimeout(() => {
      if (briefing === id && answer === null) {
        void planBrief(id);
      }
    }, askConfig.planDelayMs);
  }

  // Summary R29, R30: the engine and the download of On this PC, read at once on each of the download's changes, which
  // come faster than `planDelayMs`, so the open Brief's progress and engine follow without reading its plan again.
  async function readWhere() {
    if (briefing === null) {
      return;
    }
    const id = briefing;
    try {
      if (!(await readEngineAndDownload()) || briefing !== id) {
        return;
      }
      // The download ended or the file came: the plan, not read meanwhile, is read now.
      const where = whereLine(engine, local);
      if (plan === null && answer === null && where !== "progress" && where !== "missing") {
        void planBrief(id);
      }
    } catch {
      // The line stays as it was; Send still sends only the calls the plan named.
    }
  }

  let ready = "";
  async function noteChanged() {
    if (briefing === null) {
      return;
    }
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

  function openBrief(id: string) {
    briefing = id;
    plan = null;
    answer = null;
    briefError = null;
    copied = false;
    void planBrief(id);
  }

  function closeBrief() {
    reads++;
    briefing = null;
    plan = null;
    answer = null;
    briefError = null;
  }

  // Send carries only the calls the page named; when they changed meanwhile the shell sends nothing, and the page
  // names them again (ask R3).
  async function sendBrief(id: string) {
    if (sending || plan === null || plan.taken === 0) {
      return;
    }
    sending = true;
    briefError = null;
    try {
      const got = await invoke<AskAnswer>("brief_send", { event: id, calls: plan.calls.map((c) => c.id) });
      if (briefing === id) {
        answer = got;
      }
    } catch (e) {
      if (briefing === id) {
        briefError = String(e);
        void planBrief(id);
      }
    } finally {
      sending = false;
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

  async function record(id: string) {
    if (pending || recording) {
      return;
    }
    pending = true;
    error = null;
    try {
      await invoke("notes_start", { into: null, event: id });
    } catch (e) {
      error = String(e);
    } finally {
      pending = false;
    }
  }

  onMount(() => {
    let gone = false;
    let stop: (() => void) | null = null;
    // Listening before the first read, so a change between the two is not missed.
    void listen("calendar-changed", () => {
      void load();
      replan();
    }).then((unlisten) => {
      if (gone) {
        unlisten();
        return;
      }
      stop = unlisten;
      void load();
    });
    const others = [
      // Calendar R12: a heads-up's Open Delia lists its meetings as of now.
      listen("open-home", () => (now = Date.now())),
      listen("notes-changed", () => void noteChanged()),
      listen("summary-changed", replan),
      // Summary R30: an engine chosen by itself, or the file On this PC in place or removed, changes the brief's host.
      listen("summary-auto-changed", replan),
      listen("summary-local-changed", () => void readWhere()),
    ];
    return () => {
      gone = true;
      stop?.();
      clearTimeout(timer);
      for (const other of others) {
        void other.then((unlisten) => unlisten());
      }
    };
  });
</script>

{#if view?.connected}
  <section class="meetings" aria-labelledby="meetings-heading">
    <h2 id="meetings-heading">{S.calendarMeetings()}</h2>
    {#if meetings.length === 0}
      <p class="detail">{S.calendarMeetingsNone()}</p>
    {:else}
      <ul>
        {#each meetings as meeting (meeting.id)}
          {@const overlaps = overlapsOf(meeting, meetings).join(", ")}
          <li>
            <div class="text">
              <div class="when">
                {S.calendarMeetingTime(time.format(meeting.startMs), time.format(meeting.endMs))}
                {#if meeting.startMs <= now}
                  <span class="now">{S.calendarMeetingNow()}</span>
                {/if}
                {#if meeting.conference}
                  <span class="detail">{S.calendarMeetingCall()}</span>
                {/if}
              </div>
              <div class="title">{meeting.title}</div>
              {#if meeting.attendees.length > 0}
                <div class="detail people" title={meeting.attendees.join(", ")}>{meeting.attendees.join(", ")}</div>
              {/if}
              {#if overlaps !== ""}
                <div class="detail overlaps" title={S.calendarMeetingOverlaps(overlaps)}>
                  {S.calendarMeetingOverlaps(overlaps)}
                </div>
              {/if}
            </div>
            <button
              type="button"
              onclick={() => (briefing === meeting.id ? closeBrief() : openBrief(meeting.id))}
              aria-expanded={briefing === meeting.id}
              aria-label={S.briefLabel(meeting.title)}
            >
              {S.briefButton()}
            </button>
            <button
              type="button"
              onclick={() => record(meeting.id)}
              aria-disabled={pending || recording}
              aria-label={S.calendarMeetingRecord(meeting.title)}
            >
              {S.recordStart()}
            </button>
          </li>
          {#if briefing === meeting.id}
            <li class="brief" aria-label={S.briefLabel(meeting.title)}>
              {#if answer === null && line === "progress" && local !== null}
                <p class="detail" role="status">{S.summaryLocalPreparing(String(local.percent))}</p>
              {:else if answer === null && line === "missing"}
                <SummaryLocal compact />
              {:else if plan !== null && answer === null}
                {#if plan.taken === 0 && plan.left === 0}
                  <p class="detail">{S.briefNone()}</p>
                {:else if plan.taken > 0 && (line === "here" || line === "host") && host !== null}
                  <p class="detail">{sendsLine(line, host, { kind: "brief", calls: plan.taken })}</p>
                {/if}
                {#if plan.left > 0}
                  <p class="detail">{S.askLeft(String(plan.left))}</p>
                {/if}
                {#if plan.taken > 0 && (line === "here" || line === "host")}
                  <button type="button" onclick={() => sendBrief(meeting.id)} aria-disabled={sending}>
                    {S.briefSend()}
                  </button>
                {/if}
              {/if}
              {#if answer !== null}
                <div class="answer">
                  <Markdown text={answer.text} under={2} />
                  <p class="detail">{S.askFrom(answer.calls.map((c) => `${c.title} (${startText(c.start, new Date())})`).join(", "))}</p>
                  <button type="button" onclick={copy}>{copied ? S.askCopied() : S.askCopy()}</button>
                </div>
              {/if}
              {#if briefError}
                <p class="error" role="alert">{briefError}</p>
              {/if}
              <button type="button" onclick={closeBrief}>{S.briefClose()}</button>
            </li>
          {/if}
        {/each}
      </ul>
    {/if}
  </section>
{/if}

<style>
  .meetings {
    margin: 16px 0;
  }
  h2 {
    margin: 0 0 8px;
  }
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
  }
  li {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 8px 0;
    border-bottom: 1px solid var(--delia-surface);
  }
  .text {
    flex: 1;
    min-width: 0;
  }
  .when {
    display: flex;
    gap: 8px;
    font-variant-numeric: tabular-nums;
  }
  .now {
    color: var(--delia-recording);
    font-weight: 600;
  }
  .title {
    font-weight: 600;
    overflow-wrap: anywhere;
  }
  .people,
  .overlaps {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .detail {
    color: var(--delia-muted);
  }
  .brief {
    display: block;
    padding: 8px 0 12px 16px;
  }
</style>
