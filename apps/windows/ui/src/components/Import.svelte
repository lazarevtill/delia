<script lang="ts">
  // Import audio or video… (docs/specs/import.md R1, R5): the Open dialog, a file dropped on the window, the file under
  // way and why one failed; each new note opens when it is made. In the Notes toolbar's row: the button, which says a
  // file can be dropped too as its description, and what it says under the row.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { S } from "../lib/strings.ts";
  import { NO_IMPORT, importStatus, newerView, type ImportView } from "../lib/import.ts";

  const hint = $props.id();
  let view = $state<ImportView>(NO_IMPORT);
  let choosing = $state(false);
  let error = $state<string | null>(null);

  const status = $derived(importStatus(view, { importing: S.notesImporting, waiting: S.notesImportWaiting }));

  async function choose() {
    if (choosing) {
      return;
    }
    choosing = true;
    error = null;
    try {
      await invoke("notes_import_choose");
    } catch (e) {
      error = String(e);
    } finally {
      choosing = false;
    }
  }

  onMount(() => {
    let gone = false;
    let heard = false;
    let stop: (() => void) | null = null;
    // Listening before the first read, so an import that moves on between the two is not missed.
    void listen<ImportView>("import-changed", (event) => {
      heard = true;
      view = event.payload;
    }).then((unlisten) => {
      if (gone) {
        unlisten();
        return;
      }
      stop = unlisten;
      invoke<ImportView>("import_get").then(
        (read) => (view = newerView(view, heard, read)),
        () => {},
      );
    });
    return () => {
      gone = true;
      stop?.();
    };
  });
</script>

<button type="button" onclick={choose} aria-disabled={choosing} aria-describedby={hint} title={S.notesImportHint()}>
  {S.notesImport()}
</button>
<span id={hint} hidden>{S.notesImportHint()}</span>
{#if status}
  <p class="detail below" role="status">{status}</p>
{/if}
{#if error ?? view.error}
  <p class="error below" role="alert">{error ?? view.error}</p>
{/if}

<style>
  /* A line of its own under the row's controls. */
  .below {
    order: 1;
    flex-basis: 100%;
    margin: 0;
  }
</style>
