<script lang="ts" module>
  import { invoke } from "@tauri-apps/api/core";
  import { peopleSaves } from "../lib/people.ts";

  // One queue for the page: a change outlives the note page that made it, a page opening meanwhile shows it, and the
  // window's close waits for it (MyNotes.svelte).
  export const peopleQueue = peopleSaves((id, list) => invoke("notes_set_attendees", { id, attendees: list }));
</script>

<script lang="ts">
  // A call's people (docs/specs/people.md R3): each with Remove, and Add person, a field Return adds from. Each change
  // is saved at once, in the order made; the page then shows what the shell saved.
  import { onMount, untrack } from "svelte";
  import { listen } from "@tauri-apps/api/event";
  import { LIMITS, addPerson, removePerson } from "../lib/people.ts";
  import { latestRead } from "../lib/summary.ts";
  import { S } from "../lib/strings.ts";

  type MeetingView = { attendees: string[]; agenda: string | null; newer: boolean };

  let { id }: { id: string } = $props();
  // The note this list belongs to, taken once: a change still queued when another note opens goes to this one.
  const note = untrack(() => id);

  let people = $state<string[]>([]);
  let field = $state<HTMLInputElement | null>(null);
  let newer = $state(false);
  let error = $state<string | null>(null);
  // Edits wait for the first read, so a list not read yet never replaces the saved one.
  let loaded = $state(false);

  // Only the latest read shows, and none while a newer change of this note is still to save.
  const read = latestRead(() => invoke<MeetingView>("notes_meeting", { id: note }));

  async function refresh() {
    try {
      const view = await read();
      if (view === null) {
        return;
      }
      newer = view.newer;
      people = peopleQueue.pending(note) ?? view.attendees;
      loaded = true;
    } catch (e) {
      error = String(e);
    }
  }

  // How it ended comes through `watch`, also to a page opened on the note after the change was made.
  function save(next: string[]) {
    error = null;
    people = next;
    void peopleQueue.change(note, next).catch(() => {});
  }

  function add(input: HTMLInputElement) {
    const added = addPerson(people, input.value);
    if (added.error === "tooLong") {
      error = S.peopleErrorTooLong(String(LIMITS.maxNameChars));
      return;
    }
    if (added.error === "tooMany") {
      error = S.peopleErrorTooMany(String(LIMITS.maxAttendees));
      return;
    }
    input.value = "";
    if (added.people !== people) {
      save(added.people);
    }
  }

  onMount(() => {
    const unwatch = peopleQueue.watch(note, (failed) => {
      if (failed !== null) {
        error = failed;
      }
      // After the newest change of the note, the page shows what is saved.
      if (peopleQueue.pending(note) === undefined) {
        void refresh();
      }
    });
    // A recording of a calendar event fills the file (R4): the page shows what it brought, unless a change of its own
    // is still to save. Listening before the first read, so a fill between the two is not missed.
    let gone = false;
    let stop: (() => void) | null = null;
    void listen<{ id: string }>("meeting-changed", (event) => {
      if (event.payload.id === note && peopleQueue.pending(note) === undefined) {
        void refresh();
      }
    }).then((unlisten) => {
      if (gone) {
        unlisten();
        return;
      }
      stop = unlisten;
      void refresh();
    });
    return () => {
      gone = true;
      stop?.();
      unwatch();
    };
  });
</script>

<section class="people" aria-label={S.peopleHeading()}>
  <h3>{S.peopleHeading()}</h3>
  {#if newer}
    <p class="detail">{S.peopleErrorNewer()}</p>
  {:else if loaded}
    <ul>
      {#each people as name, i (name)}
        <li>
          {name}
          <button type="button" aria-label={S.peopleRemove(name)} onclick={() => {
              save(removePerson(people, i));
              // Its button goes with it, so Add person takes the focus.
              field?.focus();
            }}>×</button>
        </li>
      {/each}
      <li class="add">
        <input
          bind:this={field}
          type="text"
          placeholder={S.peopleAdd()}
          aria-label={S.peopleAdd()}
          spellcheck="false"
          autocomplete="off"
          onkeydown={(event) => {
            if (event.key === "Enter") {
              event.preventDefault();
              add(event.currentTarget);
            }
          }}
        />
      </li>
    </ul>
  {/if}
  {#if error}
    <p class="error" role="alert">{error}</p>
  {/if}
</section>

<style>
  /* The heading as a label before the names, which wrap beside it in a narrow column. */
  .people {
    display: grid;
    /* minmax(0, …): the names' column never grows past the note column, whatever is typed. */
    grid-template-columns: auto minmax(0, 1fr);
    align-items: baseline;
    gap: 6px 8px;
  }
  h3 {
    margin: 0;
  }
  .people > :not(h3, ul) {
    grid-column: 1 / -1;
  }
  ul {
    min-width: 0;
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px;
    margin: 0;
    padding: 0;
    list-style: none;
  }
  /* A name as a Windows token: the control's fill and edge, so each reads as one with its Remove. */
  li {
    display: flex;
    align-items: center;
    gap: 2px;
    padding: 1px 2px 1px 8px;
    border: 1px solid var(--stroke-control);
    border-radius: var(--radius-control);
    background: var(--fill-control);
  }
  li.add {
    min-width: 0;
    max-width: 100%;
    padding: 0;
    border: none;
    background: none;
  }
  li button {
    min-height: 0;
    padding: 0 6px;
    border: none;
    background: none;
    color: var(--delia-muted);
  }
  li button:hover {
    color: var(--delia-text);
  }
  /* As wide as its placeholder or what is typed, so it follows the last name or wraps whole, never clipped. */
  input {
    field-sizing: content;
    max-width: 100%;
  }
  .detail {
    color: var(--delia-muted);
  }
</style>
