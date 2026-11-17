<script lang="ts">
  // A call's people (docs/specs/people.md R3): each with Remove, and Add person, a field Return adds from. Each change
  // is saved at once, in the order made; the page shows what the shell saved.
  import { onMount, untrack } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { LIMITS, addPerson, removePerson } from "../lib/people.ts";
  import { pillSwitch } from "../lib/pill.ts";
  import { S } from "../lib/strings.ts";

  type MeetingView = { attendees: string[]; agenda: string | null; newer: boolean };

  let { id }: { id: string } = $props();
  // The note this list belongs to, taken once: a save still queued when another note opens goes to this one.
  const note = untrack(() => id);

  let people = $state<string[]>([]);
  let newer = $state(false);
  let error = $state<string | null>(null);
  // Edits wait for the first read, so a list not read yet never replaces the saved one.
  let loaded = $state(false);

  // Saved in the order made; after the newest change the page shows what is saved, so an older save's answer never
  // shows over a newer change, nor does a change made from such a list save it.
  const saved = pillSwitch<string[]>(
    async () => {
      const view = await invoke<MeetingView>("notes_meeting", { id: note });
      newer = view.newer;
      loaded = true;
      return view.attendees;
    },
    (next) => invoke("notes_set_attendees", { id: note, attendees: next }),
    (next) => (people = next),
    (e) => (error = e),
  );

  function save(next: string[]) {
    error = null;
    void saved.change(next);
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
    void saved.refresh();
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
          <button type="button" aria-label={S.peopleRemove(name)} onclick={() => save(removePerson(people, i))}>×</button>
        </li>
      {/each}
      <li class="add">
        <input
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
  .people {
    margin: 12px 0;
  }
  h3 {
    margin: 0 0 6px;
    font-size: 15px;
    font-weight: 600;
  }
  ul {
    display: flex;
    flex-wrap: wrap;
    gap: 6px;
    margin: 0;
    padding: 0;
    list-style: none;
  }
  li {
    display: flex;
    align-items: center;
    gap: 4px;
    padding: 2px 4px 2px 10px;
    border-radius: 999px;
    background: var(--delia-surface);
  }
  li.add {
    padding: 0;
    background: none;
  }
  li button {
    border: none;
    background: none;
    color: var(--delia-muted);
    font: inherit;
    cursor: pointer;
  }
  input {
    min-width: 160px;
  }
  .detail {
    color: var(--delia-muted);
  }
  .error {
    color: var(--delia-coral);
  }
</style>
