<script lang="ts">
  // Recording R41: the microphone the recorder takes, Automatic or one Windows lists, saved at once; a recording takes
  // it at its next check, a paused one at Resume. The list is read when the picker shows and again as it gets the
  // focus, so a microphone plugged in since is there; nothing watches it meanwhile. In Settings (`setting`) it is a row
  // with its name; beside Record its icon names it.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { S } from "../lib/strings.ts";
  import { choiceOf, microphoneOptions, type MicrophoneView } from "../lib/microphone.ts";
  import { latestRead } from "../lib/summary.ts";

  let { setting = false }: { setting?: boolean } = $props();

  let view = $state<MicrophoneView | null>(null);
  const options = $derived(view === null ? [] : microphoneOptions(view));
  const selected = $derived(options.find((item) => item.value === (view?.chosen?.uid ?? "")));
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
  <label class={setting ? "setting" : "microphone"} title={setting ? undefined : S.recordSourceMicrophone()}>
    {#if setting}
      {S.recordSourceMicrophone()}
    {:else}
      <span class="icon" aria-hidden="true">{"\uE720"}</span>
    {/if}
    <select
      aria-label={S.recordSourceMicrophone()}
      title={selected?.label}
      value={view.chosen?.uid ?? ""}
      aria-disabled={busy}
      onfocus={() => void load()}
      onchange={(event) => choose(event.currentTarget)}
    >
      {#each options as option (option.value)}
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
    gap: 4px;
    align-items: center;
    min-width: 0;
    max-width: 100%;
    color: var(--delia-muted);
  }
  /* WebKit includes the intrinsic width of long options in the page's scroll area
     even when the closed picker fits. Keep the overflow inside the control. */
  select {
    contain: paint;
    max-width: 100%;
    text-overflow: ellipsis;
  }
  /* A quiet control beside Record: no edge until the pointer is on it. */
  .microphone select {
    field-sizing: content;
    min-width: 0;
    max-width: var(--microphone-width, min(22rem, 40vw));
    padding-left: 6px;
    border-color: transparent;
    background: transparent;
  }
  .microphone select:hover {
    background: var(--fill-subtle-hover);
  }
</style>
