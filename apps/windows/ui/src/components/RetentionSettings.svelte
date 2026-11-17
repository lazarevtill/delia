<script lang="ts">
  // Settings > Recordings' audio (docs/specs/recording.md R43): the most audio kept and the days kept, each saved
  // before it is taken; the audio over them goes at once.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import config from "../../../../../shared/config/retention.json" with { type: "json" };
  import { S } from "../lib/strings.ts";

  type RetentionView = { budgetGb: number | null; keepDays: number | null; defaultBytes: number };

  let view = $state<RetentionView | null>(null);
  let error = $state<string | null>(null);
  let busy = $state(false);

  const GIB = 2 ** 30;

  async function load() {
    try {
      view = await invoke<RetentionView>("retention_get");
    } catch (e) {
      error = String(e);
    }
  }

  // "" for the default; the selects show what is saved once the save is done, also when it was refused.
  async function save(budget: string, days: string) {
    if (busy) {
      return;
    }
    busy = true;
    error = null;
    try {
      await invoke("retention_set", {
        budgetGb: budget === "" ? null : Number(budget),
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
  });
</script>

<h2>{S.settingsRetention()}</h2>
<p class="detail">{S.settingsRetentionDetail()}</p>
{#if view !== null}
  {@const current = view}
  {@const budget = current.budgetGb === null ? "" : String(current.budgetGb)}
  {@const days = current.keepDays === null ? "" : String(current.keepDays)}
  <label class="field">
    {S.settingsRetentionBudget()}
    <select value={budget} onchange={(event) => save(event.currentTarget.value, days)} aria-disabled={busy}>
      <option value="">
        {S.settingsRetentionDefault(S.settingsRetentionGb(String(Math.round(current.defaultBytes / GIB))))}
      </option>
      {#each config.budgetChoicesGb as gb (gb)}
        <option value={String(gb)}>{S.settingsRetentionGb(String(gb))}</option>
      {/each}
    </select>
  </label>
  <label class="field">
    {S.settingsRetentionDays()}
    <select value={days} onchange={(event) => save(budget, event.currentTarget.value)} aria-disabled={busy}>
      <option value="">{S.settingsRetentionNever()}</option>
      {#each config.keepDaysChoices as count (count)}
        <option value={String(count)}>{S.settingsRetentionDaysCount(String(count))}</option>
      {/each}
    </select>
  </label>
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
  .error {
    color: var(--delia-coral);
  }
  select[aria-disabled="true"] {
    opacity: 0.5;
    cursor: default;
  }
</style>
