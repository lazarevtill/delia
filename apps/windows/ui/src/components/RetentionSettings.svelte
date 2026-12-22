<script lang="ts">
  // Settings > Recordings' audio (docs/specs/recording.md R43): the most audio kept and the days kept, each saved
  // before it is taken; the audio over them goes at once. Then the folder each call's audio is also saved to (R47),
  // by its name, with Choose folder… and Stop saving copies.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import config from "../../../../../shared/config/retention.json" with { type: "json" };
  import { openOnKey } from "../lib/appearance.ts";
  import { S } from "../lib/strings.ts";

  type RetentionView = { budgetGb: number | null; unlimited: boolean; keepDays: number | null; defaultBytes: number };
  type CopyView = { folder: string | null; path: string | null };

  // Keep up to's No limit, by which the budget sweeps nothing.
  const UNLIMITED = "unlimited";

  let view = $state<RetentionView | null>(null);
  let error = $state<string | null>(null);
  let busy = $state(false);
  let copy = $state<CopyView | null>(null);
  let copying = $state(false);

  const GIB = 2 ** 30;

  async function load() {
    try {
      view = await invoke<RetentionView>("retention_get");
    } catch (e) {
      error = String(e);
    }
  }

  async function loadCopy() {
    try {
      copy = await invoke<CopyView>("audio_copy_get");
    } catch (e) {
      error = String(e);
    }
  }

  // R47: the folder dialog on the click only; Stop saving copies on its own click. One at a time.
  async function changeCopy(command: "audio_copy_choose" | "audio_copy_clear") {
    if (copying) {
      return;
    }
    copying = true;
    error = null;
    try {
      copy = await invoke<CopyView>(command);
    } catch (e) {
      error = String(e);
      await loadCopy();
    } finally {
      copying = false;
    }
  }

  const saved = (which: "budget" | "days") => {
    if (which === "budget" && view?.unlimited === true) {
      return UNLIMITED;
    }
    const value = which === "budget" ? view?.budgetGb : view?.keepDays;
    return value === null || value === undefined ? "" : String(value);
  };

  // "" for the default. A change while another saves is not taken, and after each the select shows what is saved,
  // also when the change was refused: the page sets it, as the saved value may be the one it showed before.
  async function change(select: HTMLSelectElement, which: "budget" | "days") {
    const chosen = select.value;
    if (!busy) {
      await save(which === "budget" ? chosen : saved("budget"), which === "days" ? chosen : saved("days"));
    }
    select.value = saved(which);
  }

  async function save(budget: string, days: string) {
    busy = true;
    error = null;
    try {
      await invoke("retention_set", {
        budgetGb: budget === "" || budget === UNLIMITED ? null : Number(budget),
        unlimited: budget === UNLIMITED,
        keepDays: days === "" ? null : Number(days),
      });
    } catch (e) {
      error = String(e);
    } finally {
      await load();
      busy = false;
    }
  }

  onMount(() => {
    void load();
    void loadCopy();
  });
</script>

<h3>{S.settingsRetention()}</h3>
<p class="detail">{S.settingsRetentionDetail()}</p>
{#if view !== null}
  {@const current = view}
  {@const budget = current.unlimited ? UNLIMITED : current.budgetGb === null ? "" : String(current.budgetGb)}
  {@const days = current.keepDays === null ? "" : String(current.keepDays)}
  <label class="field">
    {S.settingsRetentionBudget()}
    <select
      value={budget}
      onkeydown={openOnKey}
      onchange={(event) => change(event.currentTarget, "budget")}
      aria-disabled={busy}
    >
      <option value="">
        {S.settingsRetentionDefault(S.settingsRetentionGb(String(Math.round(current.defaultBytes / GIB))))}
      </option>
      {#each config.budgetChoicesGb as gb (gb)}
        <option value={String(gb)}>{S.settingsRetentionGb(String(gb))}</option>
      {/each}
      <option value={UNLIMITED}>{S.settingsAudioBudgetUnlimited()}</option>
    </select>
  </label>
  <label class="field">
    {S.settingsRetentionDays()}
    <select
      value={days}
      onkeydown={openOnKey}
      onchange={(event) => change(event.currentTarget, "days")}
      aria-disabled={busy}
    >
      <option value="">{S.settingsRetentionNever()}</option>
      {#each config.keepDaysChoices as count (count)}
        <option value={String(count)}>{S.settingsRetentionDaysCount(String(count))}</option>
      {/each}
    </select>
  </label>
{/if}
{#if copy !== null}
  <div class="copy">
    <span>{S.settingsAudioCopy()}</span>
    {#if copy.folder !== null}
      <span class="folder" title={copy.path ?? undefined}>{copy.folder}</span>
    {/if}
    <button type="button" onclick={() => changeCopy("audio_copy_choose")} aria-disabled={copying}>
      {S.settingsAudioCopyChoose()}
    </button>
    {#if copy.folder !== null}
      <button type="button" onclick={() => changeCopy("audio_copy_clear")} aria-disabled={copying}>
        {S.settingsAudioCopyClear()}
      </button>
    {/if}
  </div>
{/if}
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}

<style>
  .field {
    display: flex;
    flex-direction: column;
    gap: 4px;
    margin: 8px 0;
    max-width: 320px;
  }
  .detail {
    color: var(--delia-muted);
  }
  .copy {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
    margin: 8px 0;
  }
  .folder {
    font-weight: 600;
    overflow-wrap: anywhere;
  }
</style>
