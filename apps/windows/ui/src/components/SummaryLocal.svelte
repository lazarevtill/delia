<script lang="ts">
  // Settings > Summaries (docs/specs/summary.md R30): what Delia downloads by itself to write summaries on this PC,
  // in one sentence from the shell with the download's progress; Use On this PC, or Download and use it, while another
  // engine or none writes; Download anyway while the connection's cost holds it back; and Remove or Download. `compact`,
  // in a note, Ask or a Brief while On this PC is the engine and its file is not there: the sentence, Download anyway
  // and Download only.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { S } from "../lib/strings.ts";
  import { type LocalView, latestRead } from "../lib/summary.ts";

  let { compact = false }: { compact?: boolean } = $props();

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

  async function act(command: string, args: Record<string, boolean> = {}) {
    if (busy) {
      return;
    }
    busy = true;
    error = null;
    try {
      await invoke(command, args);
    } catch (e) {
      error = String(e);
    } finally {
      busy = false;
      await load();
    }
  }

  onMount(() => {
    const changed = listen("summary-local-changed", () => void load());
    // The engine chosen by itself, once the file landed, ends the offer.
    const chosen = listen("summary-auto-changed", () => void load());
    void load();
    return () => {
      void changed.then((unlisten) => unlisten());
      void chosen.then((unlisten) => unlisten());
    };
  });
</script>

{#if !compact}
  <h3>{S.summaryLocalTitle()}</h3>
{/if}
{#if view !== null}
  <div class={{ setting: !compact }}>
    <p class="detail" role="status">{view.sentence}</p>
    {#if view.download || view.anyway !== null || (!compact && (view.remove || view.offer !== null))}
      <div class="controls">
        {#if view.offer !== null && !compact}
          <button type="button" class="primary" onclick={() => act("summary_local_use")} aria-disabled={busy}>
            {view.offer === "use" ? S.summaryLocalUse() : S.summaryLocalDownloadAndUse()}
          </button>
        {/if}
        {#if view.anyway !== null}
          <button type="button" onclick={() => act("summary_local_download", { anyway: true })} aria-disabled={busy}>
            {S.summaryLocalAnyway(view.anyway)}
          </button>
        {/if}
        {#if view.download}
          <button type="button" onclick={() => act("summary_local_download", { anyway: false })} aria-disabled={busy}>
            {S.summaryLocalDownload()}
          </button>
        {/if}
        {#if view.remove && !compact}
          <button type="button" onclick={() => act("summary_local_remove")} aria-disabled={busy}>
            {S.summaryLocalRemove()}
          </button>
        {/if}
      </div>
    {/if}
  </div>
  {#if view.percent !== null}
    <progress max="100" value={view.percent} aria-label={S.summaryLocalTitle()}></progress>
  {/if}
{/if}
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}

<style>
  .controls {
    display: flex;
    gap: 8px;
    flex-wrap: wrap;
  }
  .detail {
    color: var(--delia-muted);
  }
  progress {
    width: 100%;
    max-width: 480px;
  }
</style>
