<script lang="ts">
  // Home's meetings (docs/specs/calendar.md R11): the connected calendar's meetings of the local day that have not
  // ended, by start, each with Record, which records that meeting (R10). With no calendar connected there is nothing
  // here at all. Record shares Home's pending action and error with the Record button above it.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { type CalendarView, nextChange, nextMidnight, todaysMeetings } from "../lib/calendar.ts";
  import type { StatusView } from "../lib/note-file.ts";
  import { S } from "../lib/strings.ts";
  import { latestRead } from "../lib/summary.ts";

  let {
    status,
    pending = $bindable(false),
    error = $bindable(null),
  }: { status: StatusView; pending?: boolean; error?: string | null } = $props();

  let view = $state<CalendarView | null>(null);
  let now = $state(Date.now());
  const meetings = $derived(view?.connected ? todaysMeetings(view.events, now, nextMidnight(now)) : []);
  const recording = $derived(status.recording !== null);
  const time = new Intl.DateTimeFormat(undefined, { hour: "2-digit", minute: "2-digit" });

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
    return () => {
      gone = true;
      stop?.();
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
            </div>
            <button
              type="button"
              onclick={() => record(meeting.id)}
              aria-disabled={pending || recording}
              aria-label={S.calendarMeetingRecord(meeting.title)}
            >
              {S.recordStart()}
            </button>
          </li>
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
    font-size: 16px;
    font-weight: 600;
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
    color: var(--delia-coral);
    font-weight: 600;
  }
  .title {
    font-weight: 600;
    overflow-wrap: anywhere;
  }
  .people {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .detail {
    color: var(--delia-muted);
  }
  button[aria-disabled="true"] {
    opacity: 0.5;
    cursor: default;
  }
</style>
