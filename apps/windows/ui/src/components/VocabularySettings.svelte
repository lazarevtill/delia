<script lang="ts">
  // Settings > Vocabulary (docs/specs/vocabulary.md R1, R3): each word or phrase as it is heard and as the user writes
  // it, which every call transcribed from now on is written by; Add, Remove and Save.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { S } from "../lib/strings.ts";

  type Entry = { heard: string; written: string };
  type VocabularyView = { entries: Entry[]; newer: boolean };

  let view = $state<VocabularyView | null>(null);
  let entries = $state<Entry[]>([]);
  let busy = $state(false);
  let error = $state<string | null>(null);
  let done = $state(false);

  async function load() {
    try {
      view = await invoke<VocabularyView>("vocabulary_get");
      entries = view.entries.map((e) => ({ ...e }));
    } catch (e) {
      error = String(e);
    }
  }

  async function save() {
    if (busy) {
      return;
    }
    busy = true;
    error = null;
    done = false;
    try {
      await invoke("vocabulary_set", { entries });
      done = true;
      await load();
    } catch (e) {
      // What was typed stays, to be corrected.
      error = String(e);
    } finally {
      busy = false;
    }
  }

  onMount(() => {
    void load();
  });
</script>

<h2>{S.settingsVocabulary()}</h2>
<p class="detail">{S.settingsVocabularyDetail()}</p>
{#if view !== null && view.newer}
  <p class="error" role="alert">{S.vocabularyErrorNewer()}</p>
{:else if view !== null}
  {#each entries as entry, index (index)}
    <div class="row">
      <input
        bind:value={entry.heard}
        readonly={busy}
        placeholder={S.settingsVocabularyHeard()}
        aria-label={S.settingsVocabularyHeard()}
      />
      <span aria-hidden="true">→</span>
      <input
        bind:value={entry.written}
        readonly={busy}
        placeholder={S.settingsVocabularyWritten()}
        aria-label={S.settingsVocabularyWritten()}
      />
      <button
        type="button"
        aria-disabled={busy}
        onclick={() => {
          if (!busy) {
            entries = entries.filter((_, i) => i !== index);
          }
        }}>{S.settingsVocabularyRemove()}</button
      >
    </div>
  {/each}
  <div class="row">
    <button
      type="button"
      aria-disabled={busy}
      onclick={() => {
        if (!busy) {
          entries = [...entries, { heard: "", written: "" }];
        }
      }}>{S.settingsVocabularyAdd()}</button
    >
    <button type="button" aria-disabled={busy} onclick={save}>{S.settingsVocabularySave()}</button>
  </div>
  {#if done}
    <p class="detail" role="status">{S.settingsVocabularySaved()}</p>
  {/if}
{/if}
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}

<style>
  .row {
    display: flex;
    gap: 8px;
    align-items: center;
    flex-wrap: wrap;
    margin: 6px 0;
  }
  .row input {
    font: inherit;
  }
  .detail {
    color: var(--delia-muted);
  }
  .error {
    color: var(--delia-coral);
  }
  button[aria-disabled="true"] {
    opacity: 0.5;
    cursor: default;
  }
</style>
