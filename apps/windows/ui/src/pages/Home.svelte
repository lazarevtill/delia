<script lang="ts">
  // Home: Record, today's meetings of a connected calendar, Recent notes (note R22) and Ask.
  import type { StepView } from "../lib/setup.ts";
  import type { NoteListItem, ProgressView, StatusView } from "../lib/note-file.ts";
  import { recent, rowMeta } from "../lib/notes.ts";
  import { S } from "../lib/strings.ts";
  import Ask from "../components/Ask.svelte";
  import RecordControl from "../components/RecordControl.svelte";
  import MicrophonePick from "../components/MicrophonePick.svelte";
  import UpcomingMeetings from "../components/UpcomingMeetings.svelte";
  import SetupSummary from "../components/SetupSummary.svelte";

  let {
    steps,
    status,
    micDenied,
    list,
    progress,
    question,
    onopen,
  }: {
    steps: StepView[];
    status: StatusView;
    micDenied: boolean;
    list: { notes: NoteListItem[]; unreadable: number };
    progress: ProgressView | null;
    question: { text: string } | null;
    onopen: (id: string, ms?: number | null) => void;
  } = $props();

  let pending = $state(false);
  let error = $state<string | null>(null);
  const heading = $props.id();
</script>

<div class="home">
<!-- Record beside the heading, a card of its own only while it has more to show, as in the Notes toolbar. -->
<div class="head">
  <h1>{S.pageHome()}</h1>
  <RecordControl {status} {micDenied} compact bind:pending bind:error />
</div>
<!-- Recording R41: under Record; while a call records, the recording's card holds it. -->
{#if status.recording === null}
  <div class="microphone"><MicrophonePick /></div>
{/if}
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}
<SetupSummary {steps} />
<UpcomingMeetings {status} bind:pending bind:error />
{#if list.notes.length > 0}
  <section class="recent" aria-labelledby={heading}>
    <h2 id={heading}>{S.homeRecent()}</h2>
    <ul>
      {#each recent(list.notes) as note (note.id)}
        <li>
          <button type="button" onclick={() => onopen(note.id)}>
            <span class="title">{note.title}</span>
            <span class="meta">{rowMeta(note, steps, new Date(), progress)}</span>
          </button>
        </li>
      {/each}
    </ul>
  </section>
{/if}
<Ask {onopen} fill={question} />
</div>

<style>
  /* A reading column, so a wide window keeps lines short. */
  .home {
    max-width: 860px;
  }
  .head {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    margin-bottom: 16px;
  }
  .head h1 {
    margin: 0;
  }
  .microphone {
    margin-bottom: 16px;
  }
  .recent {
    margin: 16px 0 24px;
  }
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  /* A list item, as a row of the Notes list: the subtle fill on hover. */
  button {
    display: flex;
    flex-direction: column;
    align-items: flex-start;
    gap: 2px;
    width: 100%;
    padding: 8px 12px;
    border: none;
    background: transparent;
    color: inherit;
    text-align: left;
  }
  button:hover {
    background: var(--fill-subtle-hover);
  }
  button:active {
    background: var(--fill-subtle-pressed);
    color: inherit;
  }
  .title {
    font-weight: 600;
    overflow-wrap: anywhere;
  }
  .meta {
    color: var(--delia-muted);
    font-size: 13px;
  }
</style>
