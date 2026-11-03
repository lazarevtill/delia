<script lang="ts">
  // The one Record/Stop button (recording R25, R26): pinned at the top of the Home and Notes pages, disabled
  // while an action is pending, keeping a failed action's error visible.
  import { invoke } from "@tauri-apps/api/core";
  import { S } from "../lib/strings.ts";
  import { clock, sourceLabel, warningLabel } from "../lib/notes.ts";
  import type { StatusView } from "../lib/note-file.ts";

  let {
    status,
    pending = $bindable(false),
    error = $bindable(null),
  }: { status: StatusView; pending?: boolean; error?: string | null } = $props();

  const recording = $derived(status.recording !== null);

  async function toggle() {
    if (pending) {
      return; // aria-disabled, not disabled: the button keeps keyboard focus while the action runs
    }
    pending = true;
    error = null;
    try {
      if (recording) {
        await invoke("notes_stop");
      } else {
        await invoke("notes_start");
      }
    } catch (e) {
      error = String(e);
    } finally {
      pending = false;
    }
  }
</script>

<div class="control">
  <button
    type="button"
    class="record"
    onclick={toggle}
    disabled={!recording && !status.canRecord}
    aria-disabled={pending}
    data-recording={recording ? "true" : undefined}
  >
    {recording ? S.recordStop() : S.recordStart()}
  </button>
  {#if recording}
    <span class="clock">{clock(status.elapsedMs)}</span>
  {/if}
  {#if !recording && status.needs !== null}
    <span class="model">{status.needs}</span>
  {/if}
  <div class="sources">
    {#each status.sources as source (source.kind)}
      <p class="source" data-source={source.kind}>
        <span class="name">{sourceLabel(source.kind)}</span>
        <span
          class="bar"
          data-level={source.level}
          role="meter"
          aria-label={sourceLabel(source.kind)}
          aria-valuemin={0}
          aria-valuemax={1000}
          aria-valuenow={source.level}
        >
          <span class="fill" style="width: {Math.min(100, source.level / 10)}%"></span>
        </span>
        <span class="state">{source.connected ? source.device : S.recordSourceOff()}</span>
        {#each source.warnings as code (code)}
          <span class="warning">{warningLabel(source.kind, code)}</span>
        {/each}
      </p>
    {/each}
  </div>
  {#if error}
    <p class="error" role="alert">{error}</p>
  {/if}
</div>

<style>
  .control {
    display: flex;
    flex-direction: column;
    gap: 8px;
    margin-bottom: 24px;
    padding: 12px 16px;
    background: var(--delia-surface);
    border-radius: 8px;
  }
  button.record {
    align-self: flex-start;
    padding: 8px 20px;
    border: none;
    border-radius: 999px;
    background: linear-gradient(135deg, var(--delia-coral), var(--delia-peach));
    color: #1c1917;
    font: 600 14px/1 "Segoe UI Variable Text", "Segoe UI", system-ui, sans-serif;
    cursor: pointer;
  }
  button.record[data-recording="true"] {
    background: var(--delia-text);
    color: var(--delia-bg);
  }
  button.record:disabled,
  button.record[aria-disabled="true"] {
    opacity: 0.5;
    cursor: default;
  }
  .clock {
    font-variant-numeric: tabular-nums;
  }
  .model,
  .warning,
  .error {
    color: var(--delia-muted);
  }
  .error {
    color: var(--delia-coral);
  }
  .source {
    display: flex;
    align-items: center;
    gap: 8px;
    margin: 0;
    flex-wrap: wrap;
  }
  .source .name {
    min-width: 130px;
  }
  .bar {
    width: 120px;
    height: 4px;
    border-radius: 2px;
    background: var(--delia-bg);
    overflow: hidden;
  }
  .bar .fill {
    display: block;
    height: 100%;
    background: var(--delia-peach);
  }
  .state {
    color: var(--delia-muted);
  }
</style>
