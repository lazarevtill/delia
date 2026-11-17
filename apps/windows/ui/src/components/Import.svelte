<script lang="ts">
  // Import audio or video… (docs/specs/import.md R1, R5): the Open dialog, a file dropped on the window, the file under
  // way and why one failed; each new note opens when it is made.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { S } from "../lib/strings.ts";
  import { NO_IMPORT, importStatus, newerView, type ImportView } from "../lib/import.ts";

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

<div class="import">
  <button type="button" onclick={choose} aria-disabled={choosing}>{S.notesImport()}</button>
  <span class="detail">{S.notesImportHint()}</span>
  {#if status}
    <p class="detail" role="status">{status}</p>
  {/if}
  {#if error ?? view.error}
    <p class="error" role="alert">{error ?? view.error}</p>
  {/if}
</div>

<style>
  .import {
    margin: 8px 0 12px;
  }
  .detail {
    color: var(--delia-muted);
    margin: 4px 8px;
  }
  .error {
    color: var(--delia-coral);
    margin: 4px 0;
  }
  button[aria-disabled="true"] {
    opacity: 0.5;
    cursor: default;
  }
</style>
