<script lang="ts">
  // Home's meetings (docs/specs/calendar.md R11): the connected calendar's meetings of the local day that have not
  // ended, by start, each with Record, which records that meeting (R10), and a quiet line naming the meetings it
  // overlaps, so a double booking shows. With no calendar connected there is nothing
  // here at all. Record shares Home's pending action and error with the Record button above it. Brief opens the
  // meeting's brief under its row (docs/specs/ask.md R5, `MeetingBrief`).
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import calendarConfig from "../../../../../shared/config/calendar.json" with { type: "json" };
  import { type CalendarView, nextChange, nextMidnight, noMeetings, overlapsOf, todaysMeetings } from "../lib/calendar.ts";
  import type { StatusView } from "../lib/note-file.ts";
  import { S } from "../lib/strings.ts";
  import { windowDateLocale } from "../lib/notes.ts";
  import { latestRead } from "../lib/summary.ts";
  import { openSettingsAt } from "../pages/Settings.svelte";
  import MeetingBrief from "./MeetingBrief.svelte";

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
  // Note R21: in the locale of the window's other dates; made again with `now`, as a formatter keeps the time zone it was
  // made in when Windows changes it.
  const time = $derived.by(() => {
    void now;
    return new Intl.DateTimeFormat(windowDateLocale(), { hour: "numeric", minute: "2-digit" });
  });

  // A change's read and the first read can overlap; only the latest one is shown.
  const read = latestRead(() => invoke<CalendarView>("calendar_get"));

  // Settings › Calendar says why a read failed; Home lists what it has, and with nothing to list says so.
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

  // The one brief open, for the meeting `briefing` (MeetingBrief).
  let briefing = $state<string | null>(null);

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
    void listen("calendar-changed", () => void load()).then((unlisten) => {
      if (gone) {
        unlisten();
        return;
      }
      stop = unlisten;
      void load();
    });
    // Calendar R12: a heads-up's Open Delia lists its meetings as of now.
    const home = listen("open-home", () => (now = Date.now()));
    return () => {
      gone = true;
      stop?.();
      void home.then((unlisten) => unlisten());
    };
  });
</script>

{#if view?.connected}
  <section class="meetings" aria-labelledby="meetings-heading">
    <h2 id="meetings-heading">{S.calendarMeetings()}</h2>
    {#if meetings.length === 0}
      {@const why = noMeetings(view)}
      <p class="detail" role="status">
        {why === "failed" ? S.meetingsReadFailed() : why === "reading" ? S.calendarMeetingsReading() : S.calendarMeetingsNone()}
      </p>
      {#if why === "failed"}
        <button type="button" onclick={() => openSettingsAt("settings-calendar")}>{S.summaryOpenSettings()}</button>
      {/if}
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
              class="subtle"
              onclick={() => (briefing = briefing === meeting.id ? null : meeting.id)}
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
              <MeetingBrief {meeting} onclose={() => (briefing = null)} />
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
    flex-wrap: wrap;
    align-items: center;
    gap: 12px;
    padding: 8px 0;
    border-bottom: 1px solid var(--delia-surface);
  }
  .text {
    flex: 1 1 200px;
    min-width: 0;
  }
  .when {
    display: flex;
    flex-wrap: wrap;
    gap: 0 8px;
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
    overflow-wrap: anywhere;
  }
</style>
