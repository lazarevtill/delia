<script lang="ts">
  // A note's collection (docs/specs/collections.md R5): the user puts the note in one of their collections, or in
  // none; saved at once. Shown while the user has collections.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { S } from "../lib/strings.ts";
  import { NO_COLLECTIONS, collectionOf, type CollectionsView } from "../lib/collections.ts";
  import { latestRead } from "../lib/summary.ts";

  let { id }: { id: string } = $props();

  let view = $state<CollectionsView>(NO_COLLECTIONS);
  let error = $state<string | null>(null);
  let busy = $state(false);

  // Only the newest read shows, whichever answers last.
  const read = latestRead(() => invoke<CollectionsView>("collections_get"));
  async function load() {
    try {
      const answer = await read();
      if (answer !== null) {
        view = answer;
      }
    } catch (e) {
      error = String(e);
    }
  }

  async function move(select: HTMLSelectElement) {
    const collection = select.value || null;
    if (busy) {
      return;
    }
    busy = true;
    error = null;
    // The note shown at the change is the one moved, whichever is shown when the save ends.
    const note = id;
    try {
      await invoke("collections_change", { change: { kind: "move", note, collection } });
    } catch (e) {
      error = String(e);
    } finally {
      await load();
      busy = false;
      // A choice that was refused shows what is saved again.
      select.value = collectionOf(view, note)?.id ?? "";
    }
  }

  onMount(() => {
    let gone = false;
    let stop: (() => void) | null = null;
    void listen("collections-changed", () => void load()).then((unlisten) => {
      if (gone) {
        unlisten();
        return;
      }
      stop = unlisten;
      void load();
    });
    return () => {
      gone = true;
      stop?.();
    };
  });
</script>

{#if view.collections.length > 0 && !view.newer}
  <label class="collection">
    {S.notesCollection()}
    <select
      value={collectionOf(view, id)?.id ?? ""}
      aria-disabled={busy}
      onchange={(event) => move(event.currentTarget)}
    >
      <option value="">{S.notesCollectionNone()}</option>
      {#each view.collections as collection (collection.id)}
        <option value={collection.id}>{collection.name}</option>
      {/each}
    </select>
  </label>
{/if}
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}

<style>
  .collection {
    display: flex;
    gap: 8px;
    align-items: center;
    margin: 8px 0;
  }
  .error {
    color: var(--delia-coral);
  }
  select[aria-disabled="true"] {
    opacity: 0.5;
    cursor: default;
  }
</style>
