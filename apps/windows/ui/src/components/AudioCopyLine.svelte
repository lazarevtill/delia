<script lang="ts">
  // Recording R47: the call's copy that could not be saved into the folder chosen, with Try again once the note's
  // audio is known kept; read when the note shows and again at each of its changes (`notes-changed`).
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import type { NotesChanged } from "../lib/note-file.ts";
  import { S } from "../lib/strings.ts";
  import { latestRead } from "../lib/summary.ts";

  let { id }: { id: string } = $props();

  let failed = $state<{ folder: string; retry: boolean } | null>(null);
  let busy = $state(false);

  // Wrapped, as the shell's none and a read overtaken are both null.
  const read = latestRead(async () => ({
    line: await invoke<{ folder: string; retry: boolean } | null>("audio_copy_note", { id }),
  }));

  async function load() {
    try {
      const answer = await read();
      if (answer !== null) {
        failed = answer.line;
      }
    } catch {
      // The line stays as it was until the next read.
    }
  }

  async function retry() {
    if (busy) {
      return;
    }
    busy = true;
    try {
      await invoke("audio_copy_retry", { id });
    } finally {
      busy = false;
      await load();
    }
  }

  $effect(() => {
    void id;
    failed = null;
    void load();
  });

  onMount(() => {
    const stop = listen<NotesChanged>("notes-changed", (event) => {
      if (event.payload.id === id) {
        void load();
      }
    });
    return () => void stop.then((unlisten) => unlisten());
  });
</script>

{#if failed !== null}
  <p class="line">
    {S.noteAudioCopyFailed(failed.folder)}
    {#if failed.retry}
      <button type="button" onclick={retry} aria-disabled={busy}>{S.homeTryAgain()}</button>
    {/if}
  </p>
{/if}

<style>
  .line {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
    margin: 0 0 4px;
    font-size: 13px;
    color: var(--delia-muted);
  }
</style>
