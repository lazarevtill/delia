<script lang="ts" module>
  type Entry = { heard: string; written: string };
  // Rows typed and not saved, kept while the window lives, as leaving Settings unmakes the page.
  let draft: Entry[] | null = null;
</script>

<script lang="ts">
  // Settings > Vocabulary (docs/specs/vocabulary.md R1, R3): each word or phrase as it is heard and as the user writes
  // it, which every call transcribed from now on is written by; Add, Remove and Save.
  import { onMount, tick } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { S } from "../lib/strings.ts";

  type VocabularyView = { entries: Entry[]; newer: boolean };

  let view = $state<VocabularyView | null>(null);
  let entries = $state<Entry[]>([]);
  let busy = $state(false);
  let error = $state<string | null>(null);
  let done = $state(false);
  let list = $state<HTMLDivElement | null>(null);
  let addButton = $state<HTMLButtonElement | null>(null);

  async function add() {
    if (busy) {
      return;
    }
    done = false;
    entries = [...entries, { heard: "", written: "" }];
    await tick();
    list?.querySelector<HTMLInputElement>(".entry:last-child input")?.focus();
  }

  // The focus goes to Add, so a second Enter never removes the row that took this one's place.
  function remove(index: number) {
    if (!busy) {
      done = false;
      entries = entries.filter((_, i) => i !== index);
      addButton?.focus();
    }
  }

  let gone = false;
  async function load() {
    try {
      const answer = await invoke<VocabularyView>("vocabulary_get");
      if (gone) {
        return; // the draft waits for the page that shows it
      }
      view = answer;
      entries = draft ?? view.entries.map((e) => ({ ...e }));
      draft = null;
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
      if (gone) {
        draft = null; // the page was left while it saved, and what it left as a draft is saved now
      }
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
    return () => {
      gone = true;
      const unsaved = view !== null && !view.newer && JSON.stringify(entries) !== JSON.stringify(view.entries);
      draft = unsaved ? $state.snapshot(entries) : draft;
    };
  });
</script>

<h3>{S.settingsVocabulary()}</h3>
<p class="detail">{S.settingsVocabularyDetail()}</p>
{#if view !== null && view.newer}
  <p class="error" role="alert">{S.vocabularyErrorNewer()}</p>
{:else if view !== null}
  <div bind:this={list} oninput={() => (done = false)}>
  {#each entries as entry, index (entry)}
    <div class="row entry">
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
        aria-label={`${S.settingsVocabularyRemove()} ${entry.written || entry.heard}`.trim()}
        onclick={() => remove(index)}>{S.settingsVocabularyRemove()}</button
      >
    </div>
  {/each}
  </div>
  <div class="row">
    <button type="button" bind:this={addButton} aria-disabled={busy} onclick={add}>{S.settingsVocabularyAdd()}</button>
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
</style>
