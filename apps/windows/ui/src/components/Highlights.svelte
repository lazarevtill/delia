<script lang="ts">
  // A ready note's Highlights (docs/specs/marks.md R2, R3): the lines the user highlighted, in the transcript's order,
  // each with its time, which shows the line, its comment with Save, and Remove.
  import { openEdit } from "../lib/edits.ts";
  import { S } from "../lib/strings.ts";
  import { clock } from "../lib/notes.ts";
  import { commentDrafts, draftKey, dropSaved, highlights, type Mark } from "../lib/marks.ts";

  type Line = { id: string; speaker: string; startMs: number; text: string };

  let {
    note,
    lines,
    marks,
    speakerName,
    onshow,
    onmark,
  }: {
    note: string;
    lines: Line[];
    marks: Mark[];
    speakerName: (speaker: string) => string;
    onshow: (line: Line) => void;
    onmark: (line: Line, marked: boolean, comment: string | null) => Promise<boolean>;
  } = $props();

  const shown = $derived(highlights(lines, marks));
  /** What is typed in each comment until it is saved, kept by note and line while another note or page is shown. */
  let drafts = $state<Record<string, string>>({});
  /** The comment typed for `line` and not saved, here or before the note was left; none when nothing is typed. */
  function draft(line: Line): string | undefined {
    const key = draftKey(note, line);
    return drafts[key] ?? commentDrafts.get(key);
  }
  // A comment saves as every other text of the page does: at Enter, a click away, or the window's close, which ends the
  // edits still being typed (edits.ts); Save comment does it too.
  const editing = new Map<string, { end: () => void; cancel: () => void }>();
  function typed(line: Line, mark: Mark, text: string) {
    const key = draftKey(note, line);
    drafts[key] = text;
    commentDrafts.set(key, text);
    if (!editing.has(key)) {
      const edit = openEdit(`comment/${key}`, () => text, () => {
        editing.delete(key);
        save(line, mark);
      });
      editing.set(key, edit);
    }
  }

  function save(line: Line, mark: Mark) {
    // The note is the one shown now: a field still typed in when it left keeps its draft for its next show.
    const at = note;
    const key = draftKey(at, line);
    editing.get(key)?.cancel();
    editing.delete(key);
    const sent = draft(line) ?? mark.comment;
    // The draft goes once it is saved and nothing was typed meanwhile, here or on a page opened since; a refused one
    // stays to correct.
    void onmark(line, true, sent).then((saved) => {
      if (saved && dropSaved(at, line, sent)) {
        delete drafts[key];
      }
    });
  }

  function remove(line: Line) {
    const key = draftKey(note, line);
    editing.get(key)?.cancel();
    editing.delete(key);
    void onmark(line, false, null);
  }

  // Another note, or the page left: nothing here saves to it any more; its drafts stay in `commentDrafts`.
  $effect(() => {
    void note;
    return () => {
      editing.forEach((edit) => edit.cancel());
      editing.clear();
    };
  });
</script>

{#if shown.length > 0}
  <section class="highlights" aria-label={S.notesHighlights()}>
    <h3>{S.notesHighlights()}</h3>
    <ul>
      {#each shown as { line, mark } (line.id)}
        <li>
          <button
            type="button"
            class="time link"
            onclick={() => onshow(line)}
            aria-label={S.notesHighlightShow(clock(line.startMs))}>{clock(line.startMs)}</button
          >
          <span class="speaker">{speakerName(line.speaker)}</span>
          <span>{line.text}</span>
          <div class="row">
            <input
              value={draft(line) ?? mark.comment ?? ""}
              oninput={(event) => typed(line, mark, event.currentTarget.value)}
              onchange={() => editing.get(draftKey(note, line))?.end()}
              placeholder={S.notesHighlightComment()}
              aria-label={S.notesHighlightComment()}
            />
            <button type="button" onclick={() => save(line, mark)}>{S.notesHighlightSave()}</button>
            <button type="button" onclick={() => remove(line)}>{S.notesUnhighlight()}</button>
          </div>
        </li>
      {/each}
    </ul>
  </section>
{/if}

<style>
  .highlights {
    margin: 16px 0;
  }
  h3 {
    margin: 0 0 8px;
  }
  ul {
    list-style: none;
    padding: 0;
    margin: 0;
  }
  li {
    padding: 6px 0;
  }
  .speaker {
    font-weight: 600;
    margin: 0 4px;
  }
  /* The comment and its buttons, which go under it when the column is too narrow for all three. */
  .row {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    margin-top: 4px;
  }
  .row input {
    flex: 1 1 12rem;
    min-width: 0;
    font: inherit;
  }
</style>
