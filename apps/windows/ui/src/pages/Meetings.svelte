<script lang="ts">
  // The Meetings page (docs/specs/calendar.md R16): the calls that took place, with or without a calendar, each with
  // its note and its people to edit, further back at Show earlier calls; and the connected calendar's meetings that start from `pastDays` before
  // today to `aheadDays` after it, under the Notes list's day headers, the latest day first, opening at today. A
  // recorded meeting has Open note for each listed note that recorded it; one under way or coming has Brief, and
  // Record while Home lists it; a past one with no note has no button. The page reads its days when it shows, at each
  // read of Home's (`calendar-changed`), when the window comes back on screen and when the day changes; never on a
  // timer. Its meetings stay in the shell only while it shows.
  import { onMount, tick } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import calendarConfig from "../../../../../shared/config/calendar.json" with { type: "json" };
  import {
    type CalendarView,
    type NoteEvent,
    type EventView,
    type PageView,
    type Row,
    earlierCalls,
    homeLists,
    keptRead,
    meetingDays,
    nextChange,
    nextMidnight,
    openDay,
    ownCalls,
    pageRange,
    recordedNotes,
    startLocalOf,
    todaysMeetings,
  } from "../lib/calendar.ts";
  import type { NoteListItem, StatusView } from "../lib/note-file.ts";
  import { S } from "../lib/strings.ts";
  import { lengthText, minutes, startText, windowDateLocale } from "../lib/notes.ts";
  import { latestRead } from "../lib/summary.ts";
  import { openSettingsAt } from "./Settings.svelte";
  import MeetingBrief from "../components/MeetingBrief.svelte";
  import People from "../components/People.svelte";

  let {
    status,
    list,
    onopen,
  }: {
    status: StatusView;
    list: { notes: NoteListItem[] };
    onopen: (id: string) => void;
  } = $props();

  const { pastDays, aheadDays } = calendarConfig;
  // Home's own read: whether a calendar is connected, and the meetings Home lists, which alone offer Record (R11). A
  // failed read keeps the last one's connection, with no Record until a read lands.
  let home = $state<CalendarView | null>(null);
  let homeFailed = $state(false);
  let page = $state<PageView | null>(null);
  let failed = $state(false);
  let events = $state<Record<string, NoteEvent>>({});
  // Whether the notes' events were read, or could not be: before that, a call of a listed meeting could show twice.
  let eventsRead = $state(false);
  // Each call's people (people R1), as the Notes list reads them, and the row whose people are being edited.
  let people = $state<Record<string, string[]>>({});
  let editing = $state<string | null>(null);
  // Where the calls shown start, once Show earlier calls went past the calendar's first day.
  let earlier = $state<number | null>(null);
  let now = $state(Date.now());
  let pending = $state(false);
  let error = $state<string | null>(null);
  let briefing = $state<string | null>(null);

  const connected = $derived(home?.connected === true);
  // A heads-up's meetings are listed on Home also when they start after midnight (R12).
  const ahead = calendarConfig.headsUpMinutes * 60_000;
  const homeListed = $derived(
    connected && home !== null && !homeFailed ? todaysMeetings(home.events, now, nextMidnight(now), ahead) : [],
  );
  const meetings = $derived(connected ? (page?.events ?? []) : []);
  const callsFrom = $derived(earlier ?? pageRange(now, pastDays, aheadDays).fromMs);
  const calls = $derived(eventsRead ? ownCalls(list.notes, events, meetings, people, callsFrom) : []);
  const days = $derived(meetingDays<Row<NoteListItem>>([...meetings, ...calls], new Date(now)));
  const older = $derived(earlierCalls(list.notes, callsFrom, pastDays));
  // Whether every row there will be is there: with a calendar, once its days were read or could not be.
  const settled = $derived(eventsRead && (connected ? page !== null || failed : home !== null || homeFailed));
  const today = $derived(startLocalOf(now).slice(0, 10));
  const recording = $derived(status.recording !== null);
  // Note R21: in the locale of the window's other dates; made again with `now`, as a formatter keeps the time zone it was
  // made in when Windows changes it.
  const time = $derived.by(() => {
    void now;
    return new Intl.DateTimeFormat(windowDateLocale(), { hour: "2-digit", minute: "2-digit" });
  });

  // The page's lease on its meetings in the shell while it shows: a read made under one that was closed keeps none.
  let lease: Promise<number> | null = null;
  let mounted = true;
  function leased(): Promise<number> {
    lease ??= invoke<number>("calendar_page_open");
    return lease;
  }
  function release() {
    const held = lease;
    lease = null;
    void held?.then((id) => invoke("calendar_page_closed", { lease: id })).catch(() => {});
  }

  const readHome = latestRead(() => invoke<CalendarView>("calendar_get"));
  const readPage = keptRead(async () =>
    invoke<PageView>("calendar_page", { lease: await leased(), ...pageRange(Date.now(), pastDays, aheadDays) }),
  );
  const readEvents = latestRead(() => invoke<Record<string, NoteEvent>>("notes_events"));
  const readPeople = latestRead(() => invoke<Record<string, string[]>>("notes_attendees"));

  function onScreen(): boolean {
    return document.visibilityState === "visible";
  }

  // Home's read first, then the page's days, as R16 has it; a failed read of the page says so until one lands.
  async function load() {
    if (!onScreen()) {
      return;
    }
    try {
      const answer = await readHome();
      if (answer !== null) {
        home = answer;
        homeFailed = false;
        now = Date.now();
      }
    } catch {
      homeFailed = true;
    }
    // Hidden or left while Home's read was under way, the page reads nothing.
    if (!connected || !mounted || !onScreen()) {
      return;
    }
    try {
      const answer = await readPage();
      if (answer !== null) {
        page = answer;
        failed = answer.connected && answer.events === null;
        now = Date.now();
      }
    } catch {
      failed = true;
    }
  }

  async function loadEvents() {
    people = (await readPeople().catch(() => null)) ?? people;
    try {
      const answer = await readEvents();
      if (answer !== null) {
        events = answer;
        eventsRead = true;
      }
    } catch {
      // Open note stays as it was until the next read.
      eventsRead = true;
    }
  }

  // The notes' events are read again when the listed notes that are no drafts change, and at a saved meeting file.
  const noted = $derived(
    list.notes
      .filter((note) => note.status !== "draft")
      .map((note) => note.id)
      .join(" "),
  );
  $effect(() => {
    void noted;
    void loadEvents();
  });

  // The page's days move with the day: a new day reads them again.
  $effect(() => {
    void today;
    void load();
  });

  // The rows change by themselves when a meeting starts or ends, and at midnight: one timer to the nearest such moment.
  $effect(() => {
    const at = nextChange([...meetings, ...homeListed], now, nextMidnight(now));
    const timer = setTimeout(() => (now = Date.now()), Math.max(0, at - Date.now()));
    return () => clearTimeout(timer);
  });

  // A brief closes once its meeting has ended or left the page.
  $effect(() => {
    if (briefing !== null && !meetings.some((meeting) => meeting.id === briefing && meeting.endMs > now)) {
      briefing = null;
    }
  });

  // The page opens at the first day not after today, and again whenever its list emptied and came back.
  let opened = false;
  $effect(() => {
    if (days.length === 0) {
      opened = false;
      return;
    }
    if (opened || !settled) {
      return;
    }
    opened = true;
    const day = openDay(days, today);
    if (day === days[0].day) {
      return; // the page's top shows it already
    }
    void tick().then(() => document.getElementById(`meetings-day-${day}`)?.scrollIntoView({ block: "start" }));
  });

  async function record(meeting: EventView) {
    if (pending || recording) {
      return;
    }
    pending = true;
    error = null;
    try {
      // The start too, so the shell records this occurrence and no other one of its id (R16).
      await invoke("notes_start", { into: null, event: meeting.id, start: meeting.startMs });
    } catch (e) {
      error = String(e);
    } finally {
      pending = false;
    }
  }

  onMount(() => {
    // Hidden, the page's meetings go from the shell, and are read again when the window comes back on screen.
    const visibility = () => {
      if (onScreen()) {
        void load();
      } else {
        release();
      }
    };
    document.addEventListener("visibilitychange", visibility);
    const stops = [listen("calendar-changed", () => void load()), listen("meeting-changed", () => void loadEvents())];
    return () => {
      document.removeEventListener("visibilitychange", visibility);
      for (const stop of stops) {
        void stop.then((unlisten) => unlisten());
      }
      mounted = false;
      release();
    };
  });
</script>

<div class="meetings">
  <h1>{S.pageMeetings()}</h1>
  {#if home !== null && !connected}
    <div class="connect">
      <span class="detail">{S.meetingsNotConnected()}</span>
      <button type="button" onclick={() => openSettingsAt("settings-calendar")}>{S.meetingsConnect()}</button>
    </div>
  {:else if home === null && homeFailed}
    <p class="detail" role="status">{S.meetingsReadFailed()}</p>
    <button type="button" onclick={() => openSettingsAt("settings-calendar")}>{S.summaryOpenSettings()}</button>
  {/if}
  {#if connected && failed}
    <p class="detail" role="status">{S.meetingsReadFailed()}</p>
    <button type="button" onclick={() => openSettingsAt("settings-calendar")}>{S.summaryOpenSettings()}</button>
  {/if}
  {#if error}
    <p class="error" role="alert">{error}</p>
  {/if}
  {#if connected && page === null && !failed}
    <p class="detail" role="status">{S.calendarMeetingsReading()}</p>
  {/if}
  {#if settled && !failed && !homeFailed && days.length === 0}
    <p class="detail">{connected ? S.meetingsNone(String(pastDays), String(aheadDays)) : S.meetingsNoCalls()}</p>
  {/if}
  {#each days as day (day.key)}
    <section class="day" aria-labelledby="meetings-day-{day.day}">
      <h2 class="header" id="meetings-day-{day.day}">{day.label}</h2>
      <ul>
        {#each day.meetings as meeting (meeting.id)}
          {@const notes = meeting.call ? [meeting.call] : recordedNotes(meeting, events, list.notes)}
          <!-- Once one note has it, the people are that call's, as edited; else the calendar's. -->
          {@const names = (notes.length === 1 ? people[notes[0].id] : undefined) ?? meeting.attendees}
          <li>
            <div class="text">
              <div class="when">
                {S.calendarMeetingTime(time.format(meeting.startMs), time.format(meeting.endMs))}
                {#if meeting.startMs <= now && now < meeting.endMs}
                  <span class="now">{S.calendarMeetingNow()}</span>
                {/if}
                {#if meeting.conference}
                  <span class="detail">{S.calendarMeetingCall()}</span>
                {/if}
                {#if meeting.call}
                  <span class="detail">{lengthText(minutes(meeting.startMs, meeting.endMs))}</span>
                {:else if notes.length > 0}
                  <span class="detail">{S.meetingsRecorded()}</span>
                {/if}
              </div>
              <div class="title">{meeting.title}</div>
              {#if names.length > 0}
                <div class="detail people" title={names.join(", ")}>{names.join(", ")}</div>
              {/if}
            </div>
            {#each notes as note (note.id)}
              {@const start = startText(note.startLocal, new Date(now))}
              <button
                type="button"
                title={start}
                aria-label={`${S.islandOpen()}: ${meeting.title}, ${start}`}
                onclick={() => onopen(note.id)}
              >
                {S.islandOpen()}
              </button>
            {/each}
            {#if notes.length > 0}
              <button
                type="button"
                onclick={() => (editing = editing === meeting.id ? null : meeting.id)}
                aria-expanded={editing === meeting.id}
                aria-label={S.meetingsPeopleLabel(meeting.title)}
              >
                {S.meetingsPeople()}
              </button>
            {/if}
            {#if !meeting.call && meeting.endMs > now}
              <button
                type="button"
                onclick={() => (briefing = briefing === meeting.id ? null : meeting.id)}
                aria-expanded={briefing === meeting.id}
                aria-label={S.briefLabel(meeting.title)}
              >
                {S.briefButton()}
              </button>
            {/if}
            {#if homeLists(homeListed, meeting)}
              <button
                type="button"
                onclick={() => record(meeting)}
                aria-disabled={pending || recording}
                aria-label={S.calendarMeetingRecord(meeting.title)}
              >
                {S.recordStart()}
              </button>
            {/if}
          </li>
          {#if editing === meeting.id}
            <!-- People R3: each note's own people. -->
            {#each notes as note (note.id)}
              <li class="brief">
                {#if notes.length > 1}
                  <p class="detail">{startText(note.startLocal, new Date(now))}</p>
                {/if}
                <People id={note.id} />
              </li>
            {/each}
          {/if}
          {#if briefing === meeting.id}
            <li class="brief" aria-label={S.briefLabel(meeting.title)}>
              <MeetingBrief {meeting} read={page?.read ?? 0} onclose={() => (briefing = null)} />
            </li>
          {/if}
        {/each}
      </ul>
    </section>
  {/each}
  {#if older !== null && settled}
    <button type="button" class="earlier" onclick={() => (earlier = older)}>{S.meetingsEarlier()}</button>
  {/if}
</div>

<style>
  .meetings {
    max-width: 860px;
  }
  .connect {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 12px;
    margin: 8px 0;
  }
  .earlier {
    margin: 16px 0;
  }
  .header {
    margin: 16px 0 4px;
    color: var(--delia-muted);
    font: 600 12px/16px var(--font-text);
    scroll-margin-top: 16px;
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
  .people {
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
