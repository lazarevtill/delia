<script lang="ts">
  // Speaker insights of a ready note (docs/specs/insights.md R1, R2), read from the shell: each speaker's share of
  // the talk, talk time, longest monologue, pace and questions, and a timeline of when they spoke, folded until opened.
  import { invoke } from "@tauri-apps/api/core";
  import type { NoteFile } from "../lib/note-file.ts";
  import { clock, speakerName } from "../lib/notes.ts";
  import { player } from "../lib/player.ts";
  import { S } from "../lib/strings.ts";

  /** One speaker's insights as `notes_insights` gives them (R1). */
  interface SpeakerInsight {
    speaker: string;
    talkMs: number;
    share: number;
    words: number;
    wpm: number | null;
    fast: boolean;
    longestMs: number;
    questions: number;
    segments: [number, number][];
  }

  let { note, playable = false }: { note: NoteFile; playable?: boolean } = $props();

  // Read again when the shown note or its transcript changes, as after Re-transcribe; only the newest read shows.
  let rows = $state<SpeakerInsight[]>([]);
  let reads = 0;
  $effect(() => {
    const id = note.id;
    void note.lines;
    const mine = ++reads;
    invoke<SpeakerInsight[]>("notes_insights", { id }).then(
      (answer) => {
        if (mine === reads) {
          rows = answer;
        }
      },
      () => {
        if (mine === reads) {
          rows = [];
        }
      },
    );
  });
  // The timeline spans the recording, or the last line when the note has no end.
  const span = $derived(
    Math.max(note.endMs === null ? 0 : note.endMs - note.startMs, ...note.lines.map((l) => l.endMs), 1),
  );
  const pct = (ms: number) => `${Math.min(100, Math.max(0, (100 * ms) / span))}%`;
</script>

{#if rows.length > 0}
  <details class="insights">
    <summary><h3>{S.insightsHeading()}</h3></summary>
    <ul>
      {#each rows as row (row.speaker)}
        {@const name = speakerName(note, row.speaker)}
        <li>
          <div class="head">
            <span class="name">{name}</span>
            <span class="share">{S.insightsShare(String(row.share))}</span>
          </div>
          <div class="timeline" role="img" aria-label={S.insightsTimeline(name)}>
            {#each row.segments as [start, end], i (i)}
              <span class="run" style:left={pct(start)} style:width={pct(end - start)}></span>
            {/each}
          </div>
          {#if playable}
            <button type="button" class="play" onclick={() => player.playRuns(row.segments)}>
              {S.playbackPlaySpeaker(name)}
            </button>
          {/if}
          <p class="facts">
            {S.insightsTalk(clock(row.talkMs))} · {S.insightsMonologue(clock(row.longestMs))}
            {#if row.wpm !== null}
              · <span class:fast={row.fast}>
                {row.fast ? S.insightsPaceFast(String(row.wpm)) : S.insightsPace(String(row.wpm))}
              </span>
            {/if}
            · {S.insightsQuestions(String(row.questions))}
          </p>
        </li>
      {/each}
    </ul>
  </details>
{/if}

<style>
  .insights {
    margin: 16px 0;
  }
  /* A part of the note, as its other parts are: its heading in Body Strong. */
  summary {
    cursor: pointer;
  }
  summary h3 {
    display: inline;
    margin: 0;
  }
  ul {
    list-style: none;
    margin: 8px 0 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 12px;
  }
  .head {
    display: flex;
    justify-content: space-between;
    gap: 8px;
  }
  .name {
    font-weight: 600;
  }
  .share,
  .facts {
    color: var(--delia-muted);
    font-size: 13px;
  }
  .facts {
    margin: 4px 0 0;
  }
  /* The track: the whole recording, a quiet bar behind the speaker's runs in either theme. */
  .timeline {
    position: relative;
    height: 8px;
    margin-top: 4px;
    border-radius: 4px;
    background: color-mix(in srgb, var(--delia-muted) 24%, transparent);
    overflow: hidden;
  }
  .run {
    position: absolute;
    top: 0;
    bottom: 0;
    min-width: 2px;
    background: var(--delia-accent);
  }
  .play {
    margin-top: 4px;
  }
  .fast {
    color: var(--delia-recording);
  }
  /* In a Windows contrast theme the runs take the highlight colour and the track its edge, as background colours are
     dropped. */
  @media (forced-colors: active) {
    .timeline {
      border: 1px solid CanvasText;
    }
    .run {
      forced-color-adjust: none;
      background: Highlight;
    }
  }
</style>
