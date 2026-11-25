<script lang="ts">
  // The transcript of the note shown (recording R34, R35, note R19, R20): its lines with their stars, speaker names and
  // suggestions, times and words, its Highlights (marks R2, R3) and Save clip (playback R4). The note page makes one
  // per note, so nothing typed here outlives its note.
  import { invoke } from "@tauri-apps/api/core";
  import type { NoteFile } from "../lib/note-file.ts";
  import { clock, jumpToLive, liveLines, speakerName } from "../lib/notes.ts";
  import { withoutFillers } from "../lib/fillers.ts";
  import { clipRange, heardIn, player } from "../lib/player.ts";
  import { markOf, type MarksView } from "../lib/marks.ts";
  import { saveEdit } from "../lib/edits.ts";
  import { S } from "../lib/strings.ts";
  import Highlights from "./Highlights.svelte";
  import SpeakerName from "./SpeakerName.svelte";
  import LineWords from "./LineWords.svelte";

  type Clip = { id: string; text: string } | null;

  let {
    detail,
    playable,
    hideFillers,
    editable,
    heard,
    marked,
    marks,
    markError,
    suggestions,
    following,
    pending,
    clip,
    act,
    onmark,
    onclip,
    tolive,
  }: {
    detail: NoteFile;
    playable: boolean;
    hideFillers: boolean;
    editable: boolean;
    heard: { note: string; line: string | null } | null;
    marked: { note: string; line: string | null } | null;
    marks: { note: string; view: MarksView };
    markError: { note: string; text: string } | null;
    suggestions: { note: string; names: Map<string, string> };
    following: boolean;
    pending: boolean;
    clip: Clip;
    act: (action: () => Promise<void>) => Promise<void>;
    onmark: (line: { id: string; startMs: number }, marked: boolean, comment: string | null) => Promise<boolean>;
    onclip: (clip: Clip) => void;
    tolive: () => void;
  } = $props();

  /** Summary R23: each speaker's first line the transcript shows, the one its suggestion shows on; worked out once a
   * change. */
  const firstLines = $derived.by(() => {
    const first = new Map<string, string>();
    for (const line of detail.lines) {
      if (!first.has(line.speaker) && (hideFillers ? withoutFillers(line.text) : line.text) !== "") {
        first.set(line.speaker, line.id);
      }
    }
    return first;
  });

  /** R23, note R19: a suggested name applied with one click, saved as a rename typed in the speaker's field is. */
  function nameSpeaker(id: string, speaker: string, name: string) {
    void saveEdit(id, `speaker/${id}/${speaker}`, name, () => invoke("notes_rename_speaker", { id, speaker, name }));
  }

  const shownMarks = $derived(marks.note === detail.id ? marks.view.marks : []);
  /** Marks R3: a highlight's time shows its line in the transcript and plays from it while the audio is kept. */
  function showLine(line: { id: string; startMs: number }) {
    document
      .querySelector(`ul.lines li[data-line-id="${CSS.escape(line.id)}"]`)
      ?.scrollIntoView({ block: "center" });
    if (playable) {
      player.playFrom(line.startMs);
    }
  }

  // Playback R4: the lines the user selected in the transcript, saved as a clip where the Save As dialog says.
  function saveClip(id: string) {
    const selection = window.getSelection();
    const chosen = new Set<string>();
    document.querySelectorAll<HTMLElement>("ul.lines li[data-line-id]").forEach((li) => {
      // A click that selected nothing leaves a collapsed selection inside a line, which picks no line.
      if (selection !== null && !selection.isCollapsed && selection.containsNode(li, true)) {
        chosen.add(li.dataset.lineId ?? "");
      }
    });
    const range = clipRange(detail.lines, chosen);
    if (range === null) {
      onclip({ id, text: S.playbackClipSelect() });
      return;
    }
    void act(async () => {
      const path = await invoke<string | null>("notes_save_clip", { id, ...range });
      onclip(path === null ? null : { id, text: S.playbackClipSaved(path) });
    });
  }
</script>

{#if detail.lines.length === 0 && detail.status === "ready"}
  <p class="empty">{S.notesNoSpeech()}</p>
{:else}
  <!-- R34, R35: a new list when the note stops recording, so the final transcript is never announced; note R19,
       R20: and for each note, so a name or words still being typed end in the note they were typed in. -->
  {#key `${detail.id} ${liveLines(detail)}`}
    <ul
      class="lines"
      aria-live={liveLines(detail)}
      aria-relevant={liveLines(detail) === undefined ? undefined : "additions"}
    >
      {#each detail.lines as line (line.id)}
        {@const text = hideFillers ? withoutFillers(line.text) : line.text}
        {#if text !== ""}
          {@const starred = markOf(shownMarks, line) !== null}
          {@const who = detail.speakers.find((s) => s.id === line.speaker)}
          <li
            data-line-id={line.id}
            class:heard={playable && heardIn(heard, detail.id) === line.id}
            class:marked={heardIn(marked, detail.id) === line.id}
            class:highlighted={starred}
          >
            {#if detail.status === "ready" && marks.note === detail.id && !marks.view.newer}
              <button
                type="button"
                class="mark"
                aria-pressed={starred}
                aria-label={starred ? S.notesUnhighlight() : S.notesHighlight()}
                onclick={() => onmark(line, !starred, markOf(shownMarks, line)?.comment ?? null)}
                ><span aria-hidden="true">{starred ? "" : ""}</span></button
              >
            {/if}
            {#if who === undefined}
              <span class="speaker">{speakerName(detail, line.speaker)}</span>
            {:else}
              <SpeakerName note={detail.id} line={line.id} speaker={who} {editable} />
              {@const suggestion = suggestions.note === detail.id ? suggestions.names.get(who.id) : undefined}
              {#if suggestion !== undefined && editable && firstLines.get(who.id) === line.id}
                <button
                  type="button"
                  class="suggest link"
                  aria-label={S.noteSpeakerSuggest(suggestion, who.name)}
                  onclick={() => nameSpeaker(detail.id, who.id, suggestion)}>{S.noteSpeakerSuggestion(suggestion)}</button
                >
              {/if}
            {/if}
            {#if playable}
              <button
                type="button"
                class="time link"
                onclick={() => player.playFrom(line.startMs)}
                aria-label={S.playbackSeek(clock(line.startMs))}>{clock(line.startMs)}</button
              >
            {:else}
              <span class="time">{clock(line.startMs)}</span>
            {/if}
            <LineWords note={detail.id} {line} shown={text} {editable} />
          </li>
        {/if}
      {/each}
    </ul>
  {/key}
  {#if detail.status === "ready"}
    <Highlights
      note={detail.id}
      lines={hideFillers
        ? detail.lines
            .map((l) => ({ ...l, text: withoutFillers(l.text) }))
            .filter((l) => l.text !== "")
        : detail.lines}
      marks={shownMarks}
      speakerName={(speaker) => speakerName(detail, speaker)}
      onshow={showLine}
      {onmark}
    />
    {#if marks.view.newer && marks.note === detail.id}
      <p class="error" role="alert">{S.marksErrorNewer()}</p>
    {/if}
    {#if markError !== null && markError.note === detail.id}
      <p class="error" role="alert">{markError.text}</p>
    {/if}
  {/if}
  {#if jumpToLive(detail, following)}
    <button type="button" class="jump" onclick={tolive}>{S.notesJumpToLive()}</button>
  {/if}
{/if}
{#if playable}
  <div class="clip">
    <button type="button" onclick={() => saveClip(detail.id)} aria-disabled={pending}>{S.playbackClip()}</button>
    {#if clip !== null && clip.id === detail.id}
      <span class="exported" role="status">{clip.text}</span>
    {/if}
  </div>
{/if}

<style>
  .empty {
    color: var(--delia-muted);
  }
  /* The lines' own width decides how a line lays out, so a narrow note column reads as well as a wide one. */
  .lines {
    container-type: inline-size;
    list-style: none;
    margin: 16px 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 10px;
  }
  .lines li {
    display: flex;
    gap: 8px;
    align-items: baseline;
  }
  /* A narrow column: the star, the speaker, a suggestion and the time on one line, the words under them at the
     column's width, with Edit text after them; the page's order is the same either way. */
  @container (max-width: 480px) {
    .lines li {
      flex-wrap: wrap;
      row-gap: 2px;
    }
    .lines li :global(.words) {
      flex: 1 1 calc(100% - 32px);
    }
  }
  /* A name the summary engine suggests: muted until the pointer is on it, a question until a click gives it (summary
     R23). */
  .lines button.suggest {
    color: var(--delia-muted);
  }
  .lines button.suggest:hover {
    color: var(--delia-text);
  }
  .lines .speaker {
    font-weight: 600;
    white-space: nowrap;
  }
  .lines span.time {
    color: var(--delia-muted);
    font-variant-numeric: tabular-nums;
  }
  /* A highlighted line is tinted, its star filled. */
  .lines li.highlighted {
    margin: 0 -6px;
    padding: 2px 6px;
    border-radius: var(--radius-control);
    background: color-mix(in srgb, var(--delia-peach) 16%, transparent);
  }
  /* The star: Windows' own icon font, FavoriteStar and FavoriteStarFill. */
  .lines .mark {
    min-height: 0;
    padding: 0 4px 0 0;
    border: none;
    background: none;
    color: var(--delia-accent);
    font: 14px/20px "Segoe Fluent Icons", "Segoe MDL2 Assets";
  }
  .lines li.heard {
    background: var(--delia-surface);
    border-radius: 4px;
  }
  .lines li.marked {
    outline: 2px solid var(--delia-accent);
    border-radius: 4px;
  }
  .clip {
    display: flex;
    align-items: center;
    gap: 8px;
    margin: 8px 0;
  }
  /* Floats over the transcript, with a flyout's shadow. */
  button.jump {
    position: sticky;
    bottom: 16px;
    background: var(--delia-surface);
    box-shadow: 0 8px 16px rgb(0 0 0 / 0.14);
  }
  .exported {
    color: var(--delia-muted);
  }
</style>
