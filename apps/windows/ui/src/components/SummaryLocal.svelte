<script lang="ts">
  // Settings > Summaries (docs/specs/summary.md R30): what Delia downloads by itself to write summaries on this PC,
  // in one sentence from the shell with the download's progress, and Remove or Download.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { S } from "../lib/strings.ts";
  import { type LocalView, latestRead } from "../lib/summary.ts";

  let view = $state<LocalView | null>(null);
  let error = $state<string | null>(null);
  let busy = $state(false);

  const read = latestRead(() => invoke<LocalView>("summary_local"));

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

  async function act(command: string) {
    if (busy) {
      return;
    }
    busy = true;
    error = null;
    try {
      await invoke(command);
    } catch (e) {
      error = String(e);
    } finally {
      busy = false;
      await load();
    }
  }

  onMount(() => {
    const changed = listen("summary-local-changed", () => void load());
    void load();
    return () => void changed.then((unlisten) => unlisten());
  });
</script>

<h3>{S.summaryLocalTitle()}</h3>
{#if view !== null}
  <p class="detail" role="status">{view.sentence}</p>
  {#if view.percent !== null}
    <progress max="100" value={view.percent} aria-label={S.summaryLocalTitle()}></progress>
  {/if}
  {#if view.remove || view.download}
    <div class="row">
      {#if view.download}
        <button type="button" onclick={() => act("summary_local_download")} aria-disabled={busy}>
          {S.summaryLocalDownload()}
        </button>
      {/if}
      {#if view.remove}
        <button type="button" onclick={() => act("summary_local_remove")} aria-disabled={busy}>
          {S.summaryLocalRemove()}
        </button>
      {/if}
    </div>
  {/if}
{/if}
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}

<style>
  .row {
    display: flex;
    gap: 8px;
    flex-wrap: wrap;
    margin: 8px 0;
  }
  .detail {
    color: var(--delia-muted);
  }
  progress {
    width: 100%;
    max-width: 480px;
  }
</style>
