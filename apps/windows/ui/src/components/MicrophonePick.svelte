<script lang="ts">
  // Recording R41: the microphone the recorder takes, Automatic or one Windows lists, saved at once; a recording takes
  // it at its next check, a paused one at Resume. The list is read when the picker shows and again as it gets the
  // focus, so a microphone plugged in since is there; nothing watches it meanwhile.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { S } from "../lib/strings.ts";
  import { choiceOf, microphoneOptions, type MicrophoneView } from "../lib/microphone.ts";
  import { latestRead } from "../lib/summary.ts";

  let view = $state<MicrophoneView | null>(null);
  let error = $state<string | null>(null);
  let busy = $state(false);

  // Only the newest read shows, whichever answers last.
  const read = latestRead(() => invoke<MicrophoneView>("microphone_get"));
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

  async function choose(select: HTMLSelectElement) {
    if (view === null) {
      return;
    }
    if (busy) {
      select.value = view.chosen?.uid ?? "";
      return;
    }
    busy = true;
    error = null;
    try {
      await invoke("microphone_set", { chosen: choiceOf(view, select.value) });
    } catch (e) {
      error = String(e);
    } finally {
      await load();
      busy = false;
      // A choice that could not be saved shows what is saved again.
      select.value = view.chosen?.uid ?? "";
    }
  }

  onMount(() => void load());
</script>

{#if view !== null}
  <label class="microphone">
    <span>{S.recordSourceMicrophone()}</span>
    <select
      value={view.chosen?.uid ?? ""}
      aria-disabled={busy}
      onfocus={() => void load()}
      onchange={(event) => choose(event.currentTarget)}
    >
      {#each microphoneOptions(view) as option (option.value)}
        <option value={option.value}>{option.label}</option>
      {/each}
    </select>
  </label>
{/if}
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}

<style>
  .microphone {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    align-items: center;
  }
  /* A long device name never pushes the page wider than the window. */
  select {
    max-width: 100%;
  }
</style>
