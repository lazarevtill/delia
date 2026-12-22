<script module lang="ts">
  /** The page's last merge, for its Undo on the turn with the line it was asked from, until the page goes on to another note. */
  let merged = $state.raw<{ note: string; line: string; gone: string; from: string; into: string; speaker: string } | null>(
    null,
  );

  /** The transcript went: its last merge has no Undo any more. */
  export function forgetMerge() {
    merged = null;
  }
</script>

<script lang="ts">
  // A speaker's name on a turn of the transcript (docs/specs/note.md R19). In a ready note it is a button, Rename speaker as its
  // tooltip, that opens a field filled with the name in its place, with a line saying the name stays in this note and
  // which name an empty field gives back: Enter or a click away saves it, in this note's speakers only, Esc closes it
  // unsaved. Every line of the speaker then shows the name. A save that fails says why on the page.
  import { invoke } from "@tauri-apps/api/core";
  import { onDestroy, tick } from "svelte";
  import { automaticName, nameToSave, openEdit, saveEdit, startsFrom } from "../lib/edits.ts";
  import { S } from "../lib/strings.ts";

  let {
    note,
    lines,
    speaker,
    speakers,
    ready,
    editable,
  }: {
    note: string;
    /** The lines of the turn it shows the name on: the field opens on that turn only. */
    lines: string[];
    speaker: { id: string; name: string; isMe: boolean };
    /** The note's speakers, whom this one can turn out to be. */
    speakers: { id: string; name: string; isMe: boolean }[];
    /** Whether the note is ready: a run that writes its transcript again makes it not. */
    ready: boolean;
    /** Also false while Re-transcribe asks, which Cancel ends. */
    editable: boolean;
  } = $props();

  /** The turn, as its first line. */
  const line = $derived(lines[0]);
  const undoable = $derived(
    merged !== null && merged.note === note && lines.includes(merged.line) && merged.speaker === speaker.id,
  );
  let typed = $state<string | null>(null);
  let input = $state<HTMLInputElement | null>(null);
  let shown = $state<HTMLButtonElement | null>(null);
  let editing: { end: () => void; cancel: () => void } | null = null;

  let destroyed = false;
  let naming = $state<HTMLSpanElement | null>(null);
  /** Who this speaker turned out to be, picked and not merged yet. */
  let same = $state("");
  let undoing = false;
  /** A merge joins turns, so its Undo can be made again in another one: it takes the focus the merge's button had. */
  function focusLost(button: HTMLButtonElement) {
    if (document.activeElement === null || document.activeElement === document.body) {
      button.focus();
    }
  }

  // R19: every line of this speaker goes to the one picked. What was typed as the name is dropped: the other's stays.
  async function merge() {
    const into = speakers.find((s) => s.id === same);
    if (into === undefined) {
      return;
    }
    const [id, at, from] = [note, line, { ...speaker }];
    editing?.cancel();
    editing = null;
    typed = null;
    same = "";
    if (await saveEdit(id, `merge/${id}`, into.id, () => invoke("notes_merge_speakers", { id, from: from.id, into: into.id }))) {
      merged = { note: id, line: at, gone: from.id, from: from.name, into: into.name, speaker: into.id };
    }
  }

  async function takeBack() {
    const last = merged;
    if (last === null || undoing) {
      return;
    }
    undoing = true;
    const { note: id, gone: from } = last;
    const saved = await saveEdit(id, `merge/${id}`, "", () => invoke("notes_unmerge_speakers", { id, from }));
    undoing = false;
    // One that failed keeps its Undo, and a merge made meanwhile its own.
    if (saved && merged === last) {
      merged = null;
      await tick();
      document
        .querySelector(`ul.lines [data-line-id="${CSS.escape(last.line)}"]`)
        ?.closest("li")
        ?.querySelector<HTMLElement>("button.speaker")
        ?.focus();
    }
  }

  /** How many changes were asked for here: only the newest one's failure brings back what was typed. */
  let asked = 0;

  /** Opens the field on `text`, what a refused save brought back, else on the speaker's name. */
  async function begin(text: string | null = null) {
    // The note and speaker as they are now: a list kept across a switch of note may hand this field to another note.
    const id = note;
    const field = `speaker/${id}/${speaker.id}`;
    // A name still saving, typed on this line or another, is the one a new change starts from.
    const at = { ...speaker, name: startsFrom(field, speaker.name) };
    typed = text ?? at.name;
    editing = openEdit(`speaker/${id}/${line}`, () => typed ?? at.name, (last) => {
      editing = null;
      typed = null;
      // Read again at the end: a change it started from that failed meanwhile is no change of it.
      const name = nameToSave(last, { ...at, name: startsFrom(field, speaker.name) });
      if (name !== null) {
        const value = name === "" ? automaticName(at) : name;
        const mine = ++asked;
        void saveEdit(id, field, value, () => invoke("notes_rename_speaker", { id, speaker: at.id, name })).then(
          (saved) => {
            // What was typed comes back to its line, without taking the focus, unless the page shows another by now.
            if (!saved && mine === asked && !destroyed && editable && editing === null && note === id && speaker.id === at.id) {
              void begin(last);
            }
          },
        );
      }
    });
    if (text === null) {
      await tick();
      input?.focus();
      input?.select();
    }
  }

  async function close(cancel: boolean) {
    if (cancel) {
      editing?.cancel();
      editing = null;
      typed = null;
    } else {
      editing?.end();
    }
    await tick();
    shown?.focus();
  }

  function onkeydown(event: KeyboardEvent) {
    if (event.key === "Enter" && !event.isComposing) {
      event.preventDefault();
      void close(false);
    } else if (event.key === "Escape") {
      event.preventDefault();
      void close(true);
    }
  }

  function escape(event: KeyboardEvent) {
    if (event.key === "Escape") {
      event.preventDefault();
      void close(true);
    }
  }

  // Transcribe again, or a run that took the transcript, closes the field unsaved: the shell would refuse it.
  $effect(() => {
    if (!editable) {
      editing?.cancel();
      editing = null;
      typed = null;
    }
  });

  $effect(() => {
    // A new transcript has no Undo of a merge in the old one.
    if (merged !== null && (merged.note !== note || !ready)) {
      merged = null;
    }
  });

  onDestroy(() => {
    destroyed = true;
    editing?.end();
  });
</script>

{#if !editable}
  <span class="speaker">{speaker.name}</span>
{:else if typed === null}
  <button bind:this={shown} type="button" class="speaker link" title={S.noteSpeakerRename()} onclick={() => begin()}
    >{speaker.name}</button
  >
  {#if merged !== null && undoable}
    <span class="detail" role="status">{S.noteSpeakerMerged(merged.from, merged.into)}</span>
    <button type="button" {@attach focusLost} onclick={takeBack}>{S.noteSpeakerUndo()}</button>
  {/if}
{:else}
  <span
    class="naming"
    bind:this={naming}
    onfocusout={(event) => {
      // A move within the field's own controls keeps it open; a click away saves the name.
      if (!(event.relatedTarget instanceof Node && naming?.contains(event.relatedTarget))) {
        editing?.end();
      }
    }}
  >
    <input
      bind:this={input}
      bind:value={typed}
      aria-label={S.noteSpeakerName()}
      aria-describedby="speaker-hint-{line}"
      {onkeydown}
    />
    <span id="speaker-hint-{line}" class="detail">{S.noteSpeakerHint(automaticName(speaker))}</span>
    {#if !speaker.isMe && speakers.length > 1}
      <span class="same">
        <select bind:value={same} aria-label={S.noteSpeakerSame()} onkeydown={escape}>
          <option value="">{S.noteSpeakerSame()}</option>
          {#each speakers.filter((s) => s.id !== speaker.id) as other (other.id)}
            <option value={other.id}>{other.name}</option>
          {/each}
        </select>
        <button type="button" onclick={merge} aria-disabled={same === ""} onkeydown={escape}>
          {S.noteSpeakerMerge()}
        </button>
      </span>
    {/if}
  </span>
{/if}

<style>
  .speaker {
    font-weight: 600;
    /* The line gives it its column (Transcript.svelte). */
    overflow-wrap: anywhere;
  }
  button.speaker {
    text-decoration-color: var(--delia-muted);
  }
  .naming {
    display: inline-flex;
    flex-direction: column;
    gap: 2px;
  }
  .same {
    display: flex;
    flex-wrap: wrap;
    gap: 4px;
  }
  .naming input {
    width: 16em;
  }
  .detail {
    font-size: 12px;
    line-height: 16px;
  }
</style>
