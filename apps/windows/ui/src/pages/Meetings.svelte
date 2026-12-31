<script lang="ts">
  // The Meetings page (docs/specs/calendar.md R16): the calls that took place, with or without a calendar, each with
  // its note and its people to edit, further back at Show earlier calls; and the connected calendar's meetings that start from `pastDays` before
  // today to `aheadDays` after it, under the Notes list's day headers, the latest day first, opening at today. A
  // recorded meeting has Open note for each listed note that recorded it; one under way or coming has Brief, and
  // Record while Home lists it; a past one with no note has no button. The page reads its days when it shows, at each
  // read of Home's (`calendar-changed`), when the window comes back on screen and when the day changes; never on a
  // timer. Its meetings stay in the shell only while it shows.
  // Calendar shows the same rows by month instead: each day with its meetings, and the picked day's rows under it.
  import { onMount, tick, untrack } from "svelte";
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
    dayAfterKey,
    monthDays,
    monthRange,
    nextChange,
    nextMidnight,
    openDay,
    ownCalls,
    pageRange,
    recordingsByMeeting,
    startLocalOf,
    stepMonth,
    todaysMeetings,
    weekStart,
  } from "../lib/calendar.ts";
  import type { NoteListItem, StatusView } from "../lib/note-file.ts";
  import { S } from "../lib/strings.ts";
  import { lengthText, minutes, startText, windowDateLocale } from "../lib/notes.ts";
  import { latestRead } from "../lib/summary.ts";
  import { asCalendar, withCalendar } from "../lib/view.ts";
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

  const { pastDays, aheadDays, dayRows } = calendarConfig;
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
  // The calendar view: whether it shows, its month, and the day whose rows are under it.
  let calendar = $state(asCalendar(new URL(location.href)));
  let month = $state(startLocalOf(Date.now()).slice(0, 7));
  let picked = $state<string | null>(startLocalOf(Date.now()).slice(0, 10));

  const connected = $derived(home?.connected === true);
  // A heads-up's meetings are listed on Home also when they start after midnight (R12).
  const ahead = calendarConfig.headsUpMinutes * 60_000;
  const homeListed = $derived(
    connected && home !== null && !homeFailed ? todaysMeetings(home.events, now, nextMidnight(now), ahead) : [],
  );
  const meetings = $derived(connected ? (page?.events ?? []) : []);
  // The days read: the month of the calendar view, else the list's. As one text, `now` alone never changes them.
  // Made again with `now` in either view, as Windows may have changed its time zone.
  const range = $derived.by(() => {
    void now;
    return calendar ? monthRange(month) : pageRange(now, pastDays, aheadDays);
  });
  const fromMs = $derived(range.fromMs);
  const toMs = $derived(range.toMs);
  const read = $derived(`${fromMs} ${toMs}`);
  const callsFrom = $derived(calendar ? fromMs : (earlier ?? fromMs));
  const recordings = $derived(recordingsByMeeting(events, list.notes));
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
    return new Intl.DateTimeFormat(windowDateLocale(), { hour: "numeric", minute: "2-digit" });
  });

  const firstDay = $derived(weekStart(windowDateLocale()));
  const weeks = $derived(monthDays(month, firstDay));
  const weekCount = $derived(Math.ceil((weeks.lead + weeks.days.length) / 7));
  // A day shows as many lines as its height has room for, `dayRows` at least: under the weekdays' 16 px and the 4 px
  // before each week, 30 px of a day are its edge, padding and number, and each line takes 18.
  let gridHeight = $state(0);
  const lines = $derived(Math.max(dayRows, Math.floor(((gridHeight - 16) / weekCount - 4 - 30) / 18)));
  const byDay = $derived(new Map(days.map((day) => [day.day, day])));
  // Named by the day's date alone, so no time zone moves it.
  const dateText = (options: Intl.DateTimeFormatOptions) =>
    new Intl.DateTimeFormat(windowDateLocale(), { ...options, timeZone: "UTC" });
  const monthName = $derived(dateText({ month: "long", year: "numeric" }).format(new Date(`${month}-01`)));
  // 1 January 2024 is a Monday, day 1 as the week's days are counted.
  const weekdays = $derived(
    Array.from({ length: 7 }, (_, i) =>
      dateText({ weekday: "short" }).format(Date.UTC(2024, 0, firstDay + i)),
    ),
  );
  const fullDate = $derived(dateText({ dateStyle: "full" }));
  const dayName = (day: string) => fullDate.format(new Date(day));

  // Another month's meetings are not these days', so they go until its read lands.
  function show(next: { calendar?: boolean; month?: string; picked?: string | null }) {
    const from = `${calendar} ${month}`;
    calendar = next.calendar ?? calendar;
    month = next.month ?? month;
    picked = next.picked === undefined ? picked : next.picked;
    editing = null;
    briefing = null;
    if (from !== `${calendar} ${month}`) {
      page = null;
    }
  }

  function showAs(asked: boolean) {
    if (asked !== calendar) {
      show({ calendar: asked });
      history.replaceState(null, "", withCalendar(new URL(location.href), asked));
    }
  }

  function pick(day: string) {
    show({ picked: day });
    void tick().then(() => {
      const rows = document.getElementById("meetings-picked");
      rows?.scrollTo({ top: 0 });
      rows?.scrollIntoView({ block: "nearest" });
    });
  }

  // The month is one Tab stop, as Windows' calendar is: the day the focus was on last, else the one picked, else today,
  // else the month's first.
  let focusedDay = $state<string | null>(null);
  const tabStop = $derived([focusedDay, picked, today].find((day) => day?.startsWith(month)) ?? `${month}-01`);
  function dayKey(event: KeyboardEvent, day: string) {
    const to = event.ctrlKey || event.altKey || event.shiftKey || event.metaKey ? null : dayAfterKey(day, event.key);
    if (to === null) {
      return;
    }
    event.preventDefault();
    if (!to.startsWith(month)) {
      show({ month: to.slice(0, 7), picked: null });
    }
    void tick().then(() => document.querySelector<HTMLElement>(`[data-day="${to}"]`)?.focus());
  }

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
  const readPage = keptRead(async () => invoke<PageView>("calendar_page", { lease: await leased(), fromMs, toMs }));
  const readEvents = latestRead(() => invoke<Record<string, NoteEvent>>("notes_events"));
  const readPeople = latestRead(() => invoke<Record<string, string[]>>("notes_attendees"));

  function onScreen(): boolean {
    return document.visibilityState === "visible";
  }

  // Home's read first, then the page's days, as R16 has it; a failed read of the page says so until one lands.
  let loads = 0;
  async function load() {
    loads += 1;
    try {
      await loadOnce();
    } finally {
      loads -= 1;
    }
  }

  async function loadOnce() {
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
    const asked = read;
    try {
      const answer = await readPage();
      now = Date.now();
      if (asked !== read) {
        return await loadOnce(); // the days changed meanwhile: these are not theirs
      }
      if (answer !== null) {
        page = answer;
        failed = answer.connected && answer.events === null;
      }
    } catch {
      if (asked !== read) {
        return await loadOnce();
      }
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

  // The page's days move with the day, the view and its month: each change reads them again, once a read under way,
  // which then reads the new days itself, has ended.
  $effect(() => {
    void today;
    void read;
    if (loads === 0) {
      void untrack(load);
    }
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
    if (calendar || days.length === 0) {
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

{#snippet rows(meetings: Row<NoteListItem>[])}
  <ul>
    {#each meetings as meeting (meeting.id)}
      {@const notes = meeting.call ? [meeting.call] : recordings(meeting)}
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
          <div class="title">
            {#if notes.length === 1}
              <!-- Its one note opens from anywhere on the row's text, as a row of Home's Recent notes does. -->
              <button
                type="button"
                class="open"
                title={[S.islandOpen(), names.join(", ")].filter(Boolean).join("\n")}
                aria-label={`${S.islandOpen()}: ${meeting.title}, ${startText(notes[0].startLocal, new Date(now))}`}
                onclick={() => onopen(notes[0].id)}>{meeting.title}</button
              >
            {:else}
              {meeting.title}
            {/if}
          </div>
          {#if names.length > 0}
            <div class="detail people" title={names.join(", ")}>{names.join(", ")}</div>
          {/if}
        </div>
        {#if notes.length > 1}
          {#each notes as note (note.id)}
            {@const start = startText(note.startLocal, new Date(now))}
            <button
              type="button"
              class="subtle"
              title={start}
              aria-label={`${S.islandOpen()}: ${meeting.title}, ${start}`}
              onclick={() => onopen(note.id)}
            >
              {S.islandOpen()}
            </button>
          {/each}
        {/if}
        {#if notes.length > 0}
          <button
            type="button"
            class="subtle"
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
            class="subtle"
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
{/snippet}

<div class="meetings" class:calendar>
  <div class="heading">
    <h1>{S.pageMeetings()}</h1>
    <div class="selector" role="group" aria-label={S.pageMeetings()}>
      <button type="button" aria-pressed={!calendar} onclick={() => showAs(false)}>{S.meetingsViewList()}</button>
      <button type="button" aria-pressed={calendar} onclick={() => showAs(true)}>{S.calendarHeading()}</button>
    </div>
  </div>
  {#if home !== null && !connected}
    <div class="connect">
      <span class="detail">{S.meetingsNotConnected()}</span>
      <button type="button" onclick={() => openSettingsAt("settings-calendar")}>{S.meetingsConnect()}</button>
    </div>
  {:else if home === null && homeFailed}
    <div class="connect">
      <span class="detail" role="status">{S.meetingsReadFailed()}</span>
      <button type="button" onclick={() => openSettingsAt("settings-calendar")}>{S.summaryOpenSettings()}</button>
    </div>
  {/if}
  {#if connected && failed}
    <div class="connect">
      <span class="detail" role="status">{S.meetingsReadFailed()}</span>
      <button type="button" onclick={() => openSettingsAt("settings-calendar")}>{S.summaryOpenSettings()}</button>
    </div>
  {/if}
  {#if error}
    <p class="error" role="alert">{error}</p>
  {/if}
  {#if !calendar && connected && page === null && !failed}
    <p class="detail" role="status">{S.calendarMeetingsReading()}</p>
  {/if}
  {#if !calendar && settled && !failed && !homeFailed && days.length === 0}
    <p class="detail">{connected ? S.meetingsNone(String(pastDays), String(aheadDays)) : S.meetingsNoCalls()}</p>
  {/if}
  {#if calendar}
    <div class="month">
      <h2 aria-live="polite">{monthName}</h2>
      {#if connected && page === null && !failed}
        <span class="detail" role="status">{S.calendarMeetingsReading()}</span>
      {/if}
      <span class="steps">
        <button
          type="button"
          aria-label={S.meetingsMonthPrevious()}
          title={S.meetingsMonthPrevious()}
          onclick={() => show({ month: stepMonth(month, -1), picked: null })}
        >
          <span class="icon" aria-hidden="true">&#xE76B;</span>
        </button>
        <button type="button" onclick={() => show({ month: today.slice(0, 7), picked: today })}>
          {S.notesDayToday()}
        </button>
        <button
          type="button"
          aria-label={S.meetingsMonthNext()}
          title={S.meetingsMonthNext()}
          onclick={() => show({ month: stepMonth(month, 1), picked: null })}
        >
          <span class="icon" aria-hidden="true">&#xE76C;</span>
        </button>
      </span>
    </div>
    <div class="split" style:--weeks={weekCount}>
      <div class="grid" bind:clientHeight={gridHeight}>
        <!-- Each day's own name has its weekday. -->
        {#each weekdays as weekday, i (i)}
          <span class="weekday" aria-hidden="true">{weekday}</span>
        {/each}
        {#each weeks.days as day, i (day)}
          {@const held = byDay.get(day)?.meetings ?? []}
          {@const preview = held.length > lines ? held.slice(0, lines - 1) : held}
          <button
            type="button"
            class="cell"
            class:today={day === today}
            style:grid-column-start={i === 0 ? weeks.lead + 1 : null}
            aria-pressed={day === picked}
            aria-current={day === today ? "date" : undefined}
            data-day={day}
            tabindex={day === tabStop ? 0 : -1}
            onfocus={() => (focusedDay = day)}
            onkeydown={(event) => dayKey(event, day)}
            onclick={() => pick(day)}
          >
            <!-- Speak just the preview while moving by day. Picking the day opens every row below. -->
            <span class="unseen">{dayName(day)}</span>
            <span class="number" aria-hidden="true">{i + 1}</span>
            {#each preview as meeting (meeting.id)}
              {@const start = time.format(meeting.startMs)}
              {@const recorded = !!meeting.call || recordings(meeting).length > 0}
              <span
                class="entry"
                class:recorded
                title={`${start} ${meeting.title}` + (recorded ? "\n" + S.meetingsRecorded() : "")}
                ><span class="unseen">{start} {recorded ? S.meetingsRecorded() : ""}</span><span class="at" aria-hidden="true">{start}</span> {meeting.title}</span
              >
            {/each}
            {#if held.length > preview.length}
              {@const more = held.length - preview.length}
              <span class="more">
                <span class="unseen">{S.meetingsDayMore(String(more))}</span>
                <span aria-hidden="true">+{more}</span>
              </span>
            {/if}
            {#if held.length > 0}
              <span class="count"><span class="unseen">{S.pageMeetings()}</span>{held.length}</span>
            {/if}
          </button>
        {/each}
      </div>
      {#if picked !== null}
        {@const held = byDay.get(picked)?.meetings ?? []}
        <section id="meetings-picked" aria-labelledby="meetings-picked-day">
          <h2 class="header" id="meetings-picked-day">{dayName(picked)}</h2>
          {#if held.length > 0}
            {@render rows(held)}
          {:else if settled && !failed && !homeFailed}
            <p class="detail">{S.meetingsDayNone()}</p>
          {/if}
        </section>
      {/if}
    </div>
  {:else}
    {#each days as day (day.key)}
      <section class="day" aria-labelledby="meetings-day-{day.day}">
        <h2 class="header" id="meetings-day-{day.day}">{day.label}</h2>
        {@render rows(day.meetings)}
      </section>
    {/each}
  {/if}
  {#if !calendar && older !== null && settled}
    <button type="button" class="earlier" onclick={() => (earlier = older)}>{S.meetingsEarlier()}</button>
  {/if}
</div>

<style>
  .meetings {
    max-width: 860px;
  }
  /* The month takes the page's whole width. */
  .meetings.calendar {
    max-width: none;
  }
  .heading {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 8px 12px;
    margin-bottom: 20px;
  }
  .heading h1 {
    margin: 0;
  }
  .steps {
    display: flex;
    gap: 4px;
  }
  .month {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 12px;
    margin: 16px 0 8px;
  }
  .month h2 {
    margin: 0;
  }
  /* The month's name as its locale writes it, with a capital as a heading has. */
  .month h2::first-letter {
    text-transform: uppercase;
  }
  .steps {
    margin-left: auto;
  }
  .grid {
    display: grid;
    grid-template-columns: repeat(7, minmax(0, 1fr));
    grid-template-rows: 16px;
    grid-auto-rows: minmax(min-content, 1fr);
    gap: 4px;
    container-type: inline-size;
  }
  .weekday {
    color: var(--delia-muted);
    font: 12px/16px var(--font-text);
    text-align: center;
  }
  .cell {
    display: flex;
    flex-direction: column;
    gap: 2px;
    min-height: 92px;
    padding: 4px;
    overflow: hidden;
    text-align: left;
  }
  .cell[aria-pressed="true"] {
    border-color: var(--accent-strong);
  }
  /* A contrast theme draws every button's edge in one colour. */
  @media (forced-colors: active) {
    .cell[aria-pressed="true"] {
      border-color: Highlight;
    }
  }
  .number,
  .count {
    font: 12px/20px var(--font-text);
    font-variant-numeric: tabular-nums;
  }
  .number {
    align-self: flex-start;
    min-width: 20px;
    border-radius: 10px;
    text-align: center;
  }
  .today .number {
    background: var(--delia-coral);
    color: var(--text-on-accent);
    outline: 1px solid var(--accent-strong);
    outline-offset: -1px;
    font-weight: 600;
  }
  .entry {
    padding-left: 4px;
    overflow: hidden;
    border-left: 2px solid var(--stroke-strong);
    font: 12px/16px var(--font-text);
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .entry.recorded {
    border-left: 4px double var(--accent-strong);
    padding-left: 2px;
  }
  @media (forced-colors: active) {
    .today .number {
      forced-color-adjust: none;
      background: Highlight;
      color: HighlightText;
      outline-color: Highlight;
    }
  }
  .more {
    padding-left: 6px;
    color: var(--delia-muted);
    font: 12px/16px var(--font-text);
  }
  .count,
  .at {
    display: none;
  }
  /* Room for the start beside the title. */
  @container (min-width: 1200px) {
    .at {
      display: inline;
      color: var(--delia-muted);
      font-variant-numeric: tabular-nums;
    }
  }
  /* Too narrow for titles: each day says how many it has. */
  @container (max-width: 559px) {
    .cell {
      align-items: center;
      min-height: 52px;
    }
    .number {
      align-self: center;
    }
    .entry,
    .more {
      display: none;
    }
    .count {
      display: block;
      color: var(--delia-muted);
    }
  }
  /* A wide window: the month down to the window's foot, at least as high as its days need, and the picked day's rows
     beside it, scrolling on their own. */
  @media (min-width: 1400px) {
    .meetings.calendar {
      display: flex;
      flex-direction: column;
      height: 100%;
    }
    .split {
      display: grid;
      flex: 1 0 calc(var(--weeks) * 96px + 16px);
      grid-template-columns: minmax(0, 1fr) clamp(340px, 24%, 480px);
      grid-template-rows: minmax(0, 1fr);
      gap: 24px;
      min-height: 0;
    }
    .grid {
      grid-auto-rows: minmax(0, 1fr);
    }
    /* 8 px around the rows, so the scrolling never clips their fill and focus ring. */
    #meetings-picked {
      margin: -8px;
      padding: 8px;
      overflow-y: auto;
    }
    #meetings-picked .header {
      margin-top: 0;
    }
    /* A row's buttons together under its text, whatever their language makes of their width. */
    #meetings-picked li {
      row-gap: 8px;
    }
    #meetings-picked .text {
      flex-basis: 100%;
    }
    /* A subtle button's text where the row's starts. */
    #meetings-picked .text + .subtle {
      margin-left: -12px;
    }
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
    position: relative;
    flex: 1 1 200px;
    min-width: 0;
  }
  /* The title of a row with one note opens it: the row's text is its place, with a list item's subtle fill. */
  .open {
    min-height: 0;
    padding: 0;
    border: none;
    background: none;
    font-weight: inherit;
    text-align: left;
    overflow-wrap: anywhere;
  }
  .open::after {
    content: "";
    position: absolute;
    inset: -6px -8px;
    border-radius: var(--radius-control);
  }
  .open:hover::after {
    background: var(--fill-subtle-hover);
  }
  .open:active::after {
    background: var(--fill-subtle-pressed);
  }
  .open:focus-visible {
    outline: none;
  }
  .open:focus-visible::after {
    outline: 2px solid var(--focus-outer);
    outline-offset: -2px;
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
