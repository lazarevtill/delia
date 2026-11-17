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

  const saved = (which: "budget" | "days") => {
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
    <select value={budget} onchange={(event) => change(event.currentTarget, "budget")} aria-disabled={busy}>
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
    <select value={days} onchange={(event) => change(event.currentTarget, "days")} aria-disabled={busy}>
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
