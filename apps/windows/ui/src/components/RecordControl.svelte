<script lang="ts">
  // The one Record/Stop button (recording R25, R26, R30) and Pause/Resume (R36): pinned at the top of the Home and
  // Notes pages, whatever the speech models are doing, disabled while an action is pending, keeping a failed action's
  // error visible. Record records into the draft `into` names, else into a new note (note R14).
  import { invoke } from "@tauri-apps/api/core";
  import { S } from "../lib/strings.ts";
  import { clock, pauseAction, sourceLabel, warningLabel } from "../lib/notes.ts";
  import { WINDOW, windowCommand } from "../lib/shortcuts.ts";
  import type { StatusView } from "../lib/note-file.ts";

  let {
    status,
    into = null,
    pending = $bindable(false),
    error = $bindable(null),
  }: { status: StatusView; into?: string | null; pending?: boolean; error?: string | null } = $props();

  const recording = $derived(status.recording !== null);
  const pause = $derived(pauseAction(status));

  async function run(command: string, args?: Record<string, unknown>) {
    if (pending) {
      return; // aria-disabled, not disabled: the button keeps keyboard focus while the action runs
    }
    pending = true;
    error = null;
    try {
      await invoke(command, args);
    } catch (e) {
      error = String(e);
    } finally {
      pending = false;
    }
  }

  function recordOrStop() {
    void (recording ? run("notes_stop") : run("notes_start", { into }));
  }

  // Shortcuts R7: Ctrl+R is this button, with its rules: into the draft shown, and nothing while an action runs.
  function onKey(event: KeyboardEvent) {
    if (windowCommand(event) === "record") {
      recordOrStop();
    }
  }
</script>

<svelte:window onkeydown={onKey} />

<div class="control">
  <div class="buttons">
    <button
      type="button"
      class="record"
      onclick={recordOrStop}
      aria-disabled={pending}
      title={WINDOW.record.text}
      aria-keyshortcuts={WINDOW.record.aria}
      data-recording={recording ? "true" : undefined}
    >
      {recording ? S.recordStop() : S.recordStart()}
    </button>
    {#if pause !== null}
      <button type="button" class="pause" onclick={() => run(pause.command)} aria-disabled={pending}>
        {pause.label}
      </button>
    {/if}
  </div>
  {#if recording}
    <span class="clock">
      {clock(status.elapsedMs)}
      {#if status.paused}<span class="paused">{S.recordPaused()}</span>{/if}
    </span>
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
        <!-- R36: a paused source is closed on purpose, not "not connected". -->
        {#if !status.paused}
          <span class="state">{source.connected ? source.device : S.recordSourceOff()}</span>
        {/if}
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
  .buttons {
    display: flex;
    gap: 8px;
  }
  button.pause {
    padding: 8px 20px;
    border: 1px solid var(--delia-muted);
    border-radius: 999px;
    background: transparent;
    color: var(--delia-text);
    font: 600 14px/1 "Segoe UI Variable Text", "Segoe UI", system-ui, sans-serif;
    cursor: pointer;
  }
  button.pause[aria-disabled="true"] {
    opacity: 0.5;
    cursor: default;
  }
  .paused {
    margin-left: 8px;
    color: var(--delia-muted);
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
  button.record[aria-disabled="true"] {
    opacity: 0.5;
    cursor: default;
  }
  .clock {
    font-variant-numeric: tabular-nums;
  }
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
