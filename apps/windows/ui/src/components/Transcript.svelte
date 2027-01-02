<script lang="ts">
  // The transcript of the note shown (recording R34, R35, note R19, R20, R28): its turns, each a speaker's name and the
  // lines they said in a row, read as paragraphs, each line with its star, time and Edit text over it, its Highlights (marks R2, R3), Save clip (playback R4) and the find bar (note R26).
  // The note page makes one per note, so nothing typed here outlives its note.
  import { invoke } from "@tauri-apps/api/core";
  import { onDestroy, tick } from "svelte";
  import type { NoteFile } from "../lib/note-file.ts";
  import { clock, jumpToLive, liveLines, speakerName } from "../lib/notes.ts";
  import { withoutFillers } from "../lib/fillers.ts";
  import { clipRange, heardIn, player } from "../lib/player.ts";
  import { commentDrafts, draftKey, dropSaved, markOf, takenOff, type MarksView } from "../lib/marks.ts";
  import { saveEdit } from "../lib/edits.ts";
  import { currentIndex, follow, matches, ranges, step, type Match } from "../lib/find.ts";
  import { WINDOW } from "../lib/shortcuts.ts";
  import { PARAGRAPH_CHARS, turnsOf } from "../lib/turns.ts";
  import { S } from "../lib/strings.ts";
  import Highlights from "./Highlights.svelte";
  import SpeakerName, { forgetMerge } from "./SpeakerName.svelte";
  import LineWords from "./LineWords.svelte";

  type Clip = { id: string; text: string } | null;

  let {
    detail,
    playable,
    clippable,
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
    onretranscribe,
    tolive,
  }: {
    detail: NoteFile;
    playable: boolean;
    /** Playback R4: whether its audio is kept, which Save clip reads by itself, also when the player cannot play it. */
    clippable: boolean;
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
    /** Recording R32: writes the transcript again; null while its audio is not kept. */
    onretranscribe: ((from: HTMLElement) => void) | null;
    tolive: () => void;
  } = $props();

  // How wide the names' column is, in characters: the longest name's.
  const longestName = $derived(Math.max(0, ...detail.speakers.map((speaker) => speaker.name.length)));

  /** R28: the lines as they read: without filler words while that switch is on, and so without a line of only those. */
  const turns = $derived(
    turnsOf(
      detail.lines
        .map((line) => ({ ...line, saved: line, text: hideFillers ? withoutFillers(line.text) : line.text }))
        .filter((line) => line.text !== ""),
      PARAGRAPH_CHARS,
    ),
  );
  /** Summary R23: each speaker's first line the transcript shows, whose turn its suggestion shows on. */
  const firstLines = $derived.by(() => {
    const first = new Map<string, string>();
    for (const turn of turns) {
      if (!first.has(turn.speaker)) {
        first.set(turn.speaker, turn.lines[0].line.id);
      }
    }
    return first;
  });
  onDestroy(forgetMerge);

  /** R23, note R19: a suggested name applied with one click, saved as a rename typed in the speaker's field is. */
  function nameSpeaker(id: string, speaker: string, name: string) {
    void saveEdit(id, `speaker/${id}/${speaker}`, name, () => invoke("notes_rename_speaker", { id, speaker, name }));
  }

  const shownMarks = $derived(marks.note === detail.id ? marks.view.marks : []);
  // R2: each row watches its own key. A seek updates only the old and new rows.
  // Prefix saved ids so even an id like "constructor" is an ordinary property.
  const playing = $state<Record<string, true>>({});
  $effect.pre(() => {
    const line = playable ? heardIn(heard, detail.id) : null;
    if (line === null) return;
    const key = `@${line}`;
    playing[key] = true;
    return () => {
      delete playing[key];
    };
  });
  const markedLine = $derived(heardIn(marked, detail.id));
  /** Marks R3: a highlight's time shows its line in the transcript and plays from it while the audio is kept. */
  function showLine(line: { id: string; startMs: number }) {
    document
      .querySelector(`ul.lines [data-line-id="${CSS.escape(line.id)}"]`)
      ?.scrollIntoView({ block: "center" });
    if (playable) {
      player.playFrom(line.startMs);
    }
  }

  // Note R26: the find bar, its text, kept while the note is shown, and the match the user is on.
  let finding = $state(false);
  let query = $state("");
  let current = $state<Match | null>(null);
  let bar = $state<HTMLElement | null>(null);
  let field = $state<HTMLInputElement | null>(null);
  let list = $state<HTMLElement | null>(null);
  // Where the focus was before the bar opened, for Esc to put it back.
  let before: Element | null = null;
  // What the counter's live region says: the counter as the user's own open, typing, Next or Previous leave it, or the
  // first match to arrive, so a live line that changes only the total is not read out.
  let said = $state("");
  /** R26: the matches in the words as the lines show them, found again as lines arrive or change. */
  const found = $derived(
    finding
      ? matches(
          detail.lines.map((l) => ({ ...l, text: hideFillers ? withoutFillers(l.text) : l.text })),
          query,
        )
      : [],
  );
  const at = $derived(currentIndex(found, current));
  // R26: the match found again is kept as current, so the first to arrive while there was none stays current as more
  // arrive, and a match that took a gone one's place stays too. The first to arrive is read out and shown.
  $effect.pre(() => {
    const next = follow(found, current);
    if (next?.line !== current?.line || next?.start !== current?.start) {
      const first = current === null;
      current = next;
      if (first) {
        said = counter;
        // Brought into view as a typed match is, so one that arrives below the page is seen.
        show();
      }
    }
  });
  const byLine = $derived(ranges(found, at));
  const counter = $derived(
    query.trim() === ""
      ? ""
      : found.length === 0
        ? S.noteFindNone()
        : S.noteFindCount(String(at + 1), String(found.length)),
  );

  /** R26: opens the find bar, or selects its text again, with the focus in its field. The focus it came from is read
   * here, before the note page selects Transcript, which may move it. */
  export async function find() {
    if (!finding) {
      before = document.activeElement;
      finding = true;
    }
    await tick();
    field?.focus();
    field?.select();
    said = counter;
    show();
  }

  /** R26: the current match brought to the middle of the page when the bar or the page's edge hides it; the focus
   * stays where it is. */
  function show() {
    void tick().then(() => {
      const mark = list?.querySelector("mark.current");
      const page = mark?.closest("main")?.getBoundingClientRect();
      if (!mark || !page || !bar) {
        return;
      }
      const shown = mark.getBoundingClientRect();
      if (shown.top < bar.getBoundingClientRect().bottom || shown.bottom > page.bottom) {
        mark.scrollIntoView({ block: "center" });
      }
    });
  }

  function typed(event: Event & { currentTarget: HTMLInputElement }) {
    query = event.currentTarget.value;
    // A changed text goes to its first match, which then stays current as lines arrive.
    current = found[0] ?? null;
    said = counter;
    show();
  }

  function go(by: 1 | -1) {
    if (found.length > 0) {
      current = found[step(at, found.length, by)];
      said = counter;
      show();
    }
  }

  /** R26: Esc closes the bar and takes its marks off; the focus goes back where it was when that still shows, else to
   * Transcript's tab, and the page stays where the find left it. The current match is kept for the bar opened again. */
  function close() {
    const tab = document.getElementById(bar?.closest('[role="tabpanel"]')?.getAttribute("aria-labelledby") ?? "");
    const back =
      before instanceof HTMLElement && before !== document.body && before.isConnected && before.checkVisibility()
        ? before
        : tab;
    finding = false;
    said = "";
    back?.focus({ preventScroll: true });
  }

  function keys(event: KeyboardEvent) {
    if (event.isComposing) {
      return;
    }
    if (event.key === "Escape") {
      event.preventDefault();
      close();
    } else if (event.key === "Enter" && event.currentTarget === field) {
      event.preventDefault();
      go(event.shiftKey ? -1 : 1);
    }
  }

  // Playback R4: the lines the user selected in the transcript, saved as a clip where the Save As dialog says.
  function saveClip(id: string) {
    const selection = window.getSelection();
    const chosen = new Set<string>();
    document.querySelectorAll<HTMLElement>("ul.lines [data-line-id]").forEach((line) => {
      // A click that selected nothing leaves a collapsed selection inside a line, which picks no line.
      if (selection !== null && !selection.isCollapsed && selection.containsNode(line, true)) {
        chosen.add(line.dataset.lineId ?? "");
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

  // Marks R2: the star, taken off by mistake, gives the comment back when it is put on again while the window lives.
  function star(line: { id: string; startMs: number }, starred: boolean) {
    if (detail === null) {
      return;
    }
    const note = detail.id;
    const key = draftKey(note, line);
    if (starred) {
      // What is typed and not saved is newer than the mark's own comment.
      const comment = commentDrafts.get(key) ?? markOf(shownMarks, line)?.comment;
      if (comment) {
        takenOff.set(key, comment);
      }
      void onmark(line, false, null);
    } else {
      const comment = takenOff.get(key) ?? commentDrafts.get(key) ?? null;
      void onmark(line, true, comment).then((saved) => {
        if (saved) {
          takenOff.delete(key);
          dropSaved(note, line, comment);
        }
      });
    }
  }
</script>

{#snippet time(line: { startMs: number })}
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
{/snippet}

<!-- Note R26: the counter's live region, in the page before the bar opens, so what it says first is read out. -->
<span class="said" role="status">{said}</span>
{#if finding}
  <!-- Note R26: at the top of the transcript, kept in view while the page scrolls. -->
  <div class="find" role="search" aria-label={S.noteFind()} bind:this={bar}>
    <input
      bind:this={field}
      type="text"
      autocomplete="off"
      spellcheck="false"
      value={query}
      oninput={typed}
      onkeydown={keys}
      aria-label={S.noteFind()}
      placeholder={S.noteFind()}
      aria-keyshortcuts={WINDOW.find.aria}
    />
    <span class="count" aria-hidden="true">{counter}</span>
    <button
      type="button"
      class="icon"
      aria-label={S.noteFindPrevious()}
      title={S.noteFindPrevious()}
      aria-keyshortcuts="Shift+Enter"
      aria-disabled={found.length === 0}
      onclick={() => go(-1)}
      onkeydown={keys}><span aria-hidden="true">{"\uE70E"}</span></button
    >
    <button
      type="button"
      class="icon"
      aria-label={S.noteFindNext()}
      title={S.noteFindNext()}
      aria-keyshortcuts="Enter"
      aria-disabled={found.length === 0}
      onclick={() => go(1)}
      onkeydown={keys}><span aria-hidden="true">{"\uE70D"}</span></button
    >
    <button
      type="button"
      class="icon"
      aria-label={S.noteFindClose()}
      title={S.noteFindClose()}
      aria-keyshortcuts="Escape"
      onclick={close}
      onkeydown={keys}><span aria-hidden="true">{"\uE711"}</span></button
    >
  </div>
{:else if detail.lines.length > 0 || onretranscribe !== null}
  <!-- Note R23, R26: what is done to the transcript, on buttons that show: the find bar without its key, and
       Re-transcribe. -->
  <div class="over">
    {#if detail.lines.length > 0}
      <button
        type="button"
        class="labelled"
        title={`${S.noteFind()} (${WINDOW.find.text})`}
        aria-keyshortcuts={WINDOW.find.aria}
        onclick={() => void find()}><span class="glyph" aria-hidden="true">{"\uE721"}</span>{S.noteFind()}</button
      >
    {/if}
    {#if onretranscribe !== null}
      <button
        type="button"
        class="labelled"
        aria-disabled={pending || !editable}
        onclick={(event) => !pending && editable && onretranscribe(event.currentTarget)}
        ><span class="glyph" aria-hidden="true">{"\uE72C"}</span>{S.notesActionRetranscribe()}</button
      >
    {/if}
  </div>
{/if}
{#if turns.length === 0 && detail.status === "ready"}
  <p class="empty">{detail.lines.length === 0 ? S.notesNoSpeech() : S.notesOnlyFillers()}</p>
{:else}
  <!-- R34, R35: a new list when the note stops recording, so the final transcript is never announced; note R19,
       R20: and for each note, so a name or words still being typed end in the note they were typed in. While the find
       bar is open the live lines are not read out, so neither are its marks (note R26). -->
  {#key `${detail.id} ${liveLines(detail)}`}
    <ul
      bind:this={list}
      class="lines"
      style:--name="{longestName}ch"
      aria-live={finding ? undefined : liveLines(detail)}
      aria-relevant={finding || liveLines(detail) === undefined ? undefined : "additions"}
    >
      {#each turns as turn (turn.lines[0].line.id)}
        {@const first = turn.lines[0].line.id}
        {@const who = detail.speakers.find((s) => s.id === turn.speaker)}
        <li>
          {#if who === undefined}
            <span class="speaker">{speakerName(detail, turn.speaker)}</span>
          {:else}
            <SpeakerName
              note={detail.id}
              lines={turn.lines.map(({ line }) => line.id)}
              speaker={who}
              speakers={detail.speakers}
              ready={detail.status === "ready"}
              {editable}
            />
          {/if}
          <div class="turn">
            {#if who !== undefined}
              {@const suggestion = suggestions.note === detail.id ? suggestions.names.get(who.id) : undefined}
              {#if suggestion !== undefined && editable && firstLines.get(who.id) === first}
                <button
                  type="button"
                  class="suggest link"
                  aria-label={S.noteSpeakerSuggest(suggestion, who.name)}
                  onclick={() => nameSpeaker(detail.id, who.id, suggestion)}>{S.noteSpeakerSuggestion(suggestion)}</button
                >
              {/if}
            {/if}
            {#each turn.lines as { line, starts } (line.id)}
              {@const starred = markOf(shownMarks, line) !== null}
              {#if starts}
                {#if line.id !== first}
                  <span class="gap"></span>
                {/if}
                {@render time(line)}
              {/if}
              <span
                class={["line", {
                  heard: playing[`@${line.id}`],
                  marked: markedLine === line.id,
                  highlighted: starred,
                }]}
                data-line-id={line.id}
                ><LineWords note={detail.id} line={line.saved} shown={line.text} {editable} found={byLine.get(line.id)}>
                  {#snippet tools()}
                    {#if detail.status === "ready" && marks.note === detail.id && !marks.view.newer}
                      <button
                        type="button"
                        class="mark"
                        aria-pressed={starred}
                        aria-label={`${starred ? S.notesUnhighlight() : S.notesHighlight()}, ${clock(line.startMs)}`}
                        title={starred ? S.notesUnhighlight() : S.notesHighlight()}
                        onclick={() => star(line, starred)}
                        ><span aria-hidden="true">{starred ? "\uE735" : "\uE734"}</span></button
                      >
                    {/if}
                    {#if !starts}
                      {@render time(line)}
                    {/if}
                  {/snippet}
                </LineWords></span
              >{" "}
            {/each}
          </div>
        </li>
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
  {/if}
  {#if jumpToLive(detail, following)}
    <button type="button" class="jump" onclick={tolive}>{S.notesJumpToLive()}</button>
  {/if}
{/if}
{#if marks.view.newer && marks.note === detail.id}
  <p class="error" role="alert">{S.marksErrorNewer()}</p>
{/if}
{#if markError !== null && markError.note === detail.id}
  <p class="error" role="alert">{markError.text}</p>
{/if}
{#if clippable}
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
  /* Note R26: a bar in a flyout's look, held at the top of the page while the transcript scrolls under it. */
  .find {
    position: sticky;
    top: 8px;
    z-index: 1;
    display: flex;
    align-items: center;
    gap: 4px;
    max-width: 480px;
    margin: 12px 0 0;
    padding: 4px;
    border: 1px solid var(--stroke-card);
    border-radius: var(--radius-overlay);
    background: var(--delia-surface);
    box-shadow: 0 8px 16px rgb(0 0 0 / 0.14);
    animation: fade-in var(--motion-normal) var(--motion-ease);
  }
  .find input {
    flex: 1;
    min-width: 0;
  }
  .over {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    margin: 12px 0 0;
  }
  .over .labelled {
    display: inline-flex;
    align-items: center;
    gap: 6px;
  }
  .over .glyph {
    font-family: "Segoe Fluent Icons", "Segoe MDL2 Assets", "Delia Fluent Icons";
  }
  .said {
    position: absolute;
    width: 1px;
    height: 1px;
    overflow: hidden;
    clip-path: inset(50%);
    white-space: nowrap;
  }
  .find .count {
    padding: 0 4px;
    color: var(--delia-muted);
    font-variant-numeric: tabular-nums;
    white-space: nowrap;
  }
  /* Windows' own ChevronUp, ChevronDown and Cancel icons, on subtle buttons. */
  .find button.icon {
    min-width: 32px;
    padding: 0;
    border-color: transparent;
    background: transparent;
    font: 14px/20px "Segoe Fluent Icons", "Segoe MDL2 Assets", "Delia Fluent Icons";
  }
  .find button.icon:hover {
    background: var(--fill-subtle-hover);
  }
  .find button.icon:active {
    background: var(--fill-subtle-pressed);
  }
  /* The transcript's own width decides how a turn lays out, so a narrow note column reads as well as a wide one. */
  .lines {
    container-type: inline-size;
    list-style: none;
    margin: 16px 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 16px;
  }
  .lines li {
    display: flex;
    gap: 8px;
    align-items: baseline;
  }
  /* A name keeps its width beside a long turn, and names a column as wide as the longest, so the words line up; one
     too long for the column wraps in it. The 2ch are what a semibold name of wide letters takes over its count. */
  .lines li > :global(.speaker) {
    flex: none;
    min-width: min(var(--name) + 2ch, 14rem, 30cqi);
    max-width: min(14rem, 30cqi);
    font-weight: 600;
    text-align: left;
  }
  /* A turn's paragraphs, each paragraph's time in a column before them, and at their end the room a line's tools need,
     which also keeps the lines from running the whole width. */
  .turn {
    position: relative;
    flex: 1;
    min-width: 0;
    padding: 0 120px 0 64px;
    line-height: 22px;
  }
  .turn > :global(.time) {
    position: absolute;
    left: 0;
    min-width: 48px;
    text-align: center;
  }
  .gap {
    display: block;
    height: 8px;
  }
  /* A narrow column: the name on a line of its own, the words under it. */
  @container (max-width: 480px) {
    .lines li {
      flex-wrap: wrap;
      row-gap: 2px;
    }
    .lines li > :global(.speaker) {
      min-width: 0;
      max-width: 14rem;
    }
    .turn {
      flex-basis: 100%;
      padding-right: 0;
    }
    /* No room kept at the end: the tools stay inside it. */
    .turn :global(.tools) {
      right: 0;
    }
  }
  /* A name the summary engine suggests: muted until the pointer is on it, a question until a click gives it (summary
     R23). */
  .turn button.suggest {
    display: block;
    color: var(--delia-muted);
  }
  .turn button.suggest:hover {
    color: var(--delia-text);
  }
  .lines span.time {
    color: var(--delia-muted);
    font-variant-numeric: tabular-nums;
  }
  /* A line in its paragraph: which one the pointer is on shows, as its tools are over its start. */
  .line {
    border-radius: 4px;
    box-decoration-break: clone;
    -webkit-box-decoration-break: clone;
  }
  .line:hover {
    background: var(--fill-subtle-hover);
  }
  .line.highlighted {
    background: color-mix(in srgb, var(--delia-peach) 16%, transparent);
  }
  .line.heard {
    background: color-mix(in srgb, var(--delia-coral) 28%, transparent);
  }
  .line.marked {
    outline: 2px solid var(--delia-accent);
  }
  /* The star: Windows' own icon font, FavoriteStar and FavoriteStarFill. */
  .lines .mark {
    min-height: 0;
    padding: 0 4px;
    border: none;
    background: none;
    color: var(--delia-accent);
    font: 14px/20px "Segoe Fluent Icons", "Segoe MDL2 Assets", "Delia Fluent Icons";
  }
  /* A contrast theme takes every fill away. */
  @media (forced-colors: active) {
    .line.heard {
      outline: 2px solid Highlight;
    }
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
