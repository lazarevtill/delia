<script lang="ts">
  // The one Record/Stop button (recording R25, R26, R30) and Pause/Resume (R36): pinned at the top of the Home and
  // Notes pages, whatever the speech models are doing, disabled while an action is pending, keeping a failed action's
  // error visible. Record records into the draft `into` names, else into a new note (note R14). While microphone
  // access is off, the microphone's card shows above Record until a recording runs, and then the microphone's line
  // says so (setup R20). `compact`, in the Notes toolbar's row: Record alone while there is nothing else to show, and
  // the whole card across the row while a call records, the microphone's card shows or an action failed. While a call
  // records, the card holds the microphone's picker too (recording R41).
  import { invoke } from "@tauri-apps/api/core";
  import MicrophonePick from "./MicrophonePick.svelte";
  import { S } from "../lib/strings.ts";
  import { clock, pauseAction, recordHeld, sourceLabel, warningLabel } from "../lib/notes.ts";
  import { showsMicCard, sourceState } from "../lib/permissions.ts";
  import { WINDOW, windowCommand } from "../lib/shortcuts.ts";
  import type { StatusView } from "../lib/note-file.ts";

  let {
    status,
    micDenied,
    into = null,
    compact = false,
    busy = false,
    pending = $bindable(false),
    error = $bindable(null),
  }: {
    status: StatusView;
    micDenied: boolean;
    into?: string | null;
    compact?: boolean;
    /** Another action of the page runs, which holds Record and never Stop or Pause. */
    busy?: boolean;
    pending?: boolean;
    error?: string | null;
  } = $props();

  const recording = $derived(status.recording !== null);

  // Recording R41: the headphones tip, once per note, while this card is the first to show its recording with the tip
  // due; it goes with the card, and its close button hides it for good.
  let tip = $state(false);
  // Asked again while it does not show, at each new recording and each change of its devices, as a headset unplugged
  // during the call leaves the speakers.
  let tipAsked: string | null = null;
  $effect(() => {
    const note = status.recording;
    const key = note === null ? null : [note, ...status.sources.map((source) => source.device)].join("\n");
    if (key === tipAsked) {
      return;
    }
    if (note === null || !tipAsked?.startsWith(`${note}\n`)) {
      tip = false;
    }
    tipAsked = key;
    if (note !== null && !tip) {
      void invoke<boolean>("tip_headphones", { note }).then(
        (due) => (tip ||= due && status.recording === note),
        () => {},
      );
    }
  });

  // Saved before it is taken (R28): the tip stays, with its close button, until the save went through.
  async function hideTip() {
    error = null;
    try {
      await invoke("tip_headphones_hide");
      tip = false;
    } catch (e) {
      error = String(e);
    }
  }
  const pause = $derived(pauseAction(status));
  const held = $derived(recordHeld(status, pending, busy));
  const micCard = $derived(showsMicCard(micDenied, status.recording));
  const bare = $derived(compact && !recording && !micCard);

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

  // Note R7: the empty Notes page's Record starts here too, so one path starts a recording.
  export function start() {
    return held ? Promise.resolve() : run("notes_start", { into });
  }

  // Recording R36: once a Stop is taken, Stop and Pause do nothing until the recording ends.
  function recordOrStop() {
    if (held) {
      return;
    }
    void (recording ? run("notes_stop") : start());
  }

  // Shortcuts R7: Ctrl+R is this button, with its rules: into the draft shown, and nothing while an action runs.
  function onKey(event: KeyboardEvent) {
    if (windowCommand(event) === "record") {
      recordOrStop();
    }
  }
</script>

<svelte:window onkeydown={onKey} />

<div class="control" class:compact class:bare>
  {#if micCard}
    <div class="mic-card" role="status">
      <p>{S.permissionsMicDenied()}</p>
      <button type="button" onclick={() => run("permissions_open_settings")} aria-disabled={pending}>
        {S.permissionsOpenMicSettings()}
      </button>
    </div>
  {/if}
  <div class="buttons">
    <button
      type="button"
      class="record"
      onclick={recordOrStop}
      aria-disabled={held}
      title={WINDOW.record.text}
      aria-keyshortcuts={WINDOW.record.aria}
      data-recording={recording ? "true" : undefined}
    >
      {recording ? S.recordStop() : S.recordStart()}
    </button>
    {#if pause !== null}
      <button
        type="button"
        onclick={() => {
          if (!pause.held) {
            void run(pause.command);
          }
        }}
        aria-disabled={pending || pause.held}
      >
        {pause.label}
      </button>
    {/if}
    {#if recording}
      <!-- The elapsed time is a timer, which nobody announces each second; "Paused" is announced as it comes. -->
      <span class="clock">
        {#if status.saving}
          <span class="saving" role="status">{S.recordSavingElapsed(clock(status.elapsedMs))}</span>
        {:else}
          <span role="timer">{clock(status.elapsedMs)}</span>
          <span class="paused" role="status">{status.paused && !status.resuming ? S.recordPaused() : ""}</span>
        {/if}
      </span>
      <div class="pick"><MicrophonePick /></div>
    {/if}
  </div>
  {#if status.sources.length > 0}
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
          <!-- R36: a paused source is closed on purpose, not "not connected"; setup R20: so is a denied microphone. A
               change of state and a new warning are announced. -->
          <span class="status" role="status">
            {#if !status.paused}
              <span class="state">{sourceState(source, micDenied)}</span>
            {/if}
            {#each source.warnings as code (code)}
              <span class="warning">{warningLabel(source.kind, code)}</span>
            {/each}
          </span>
        </p>
      {/each}
    </div>
  {/if}
  {#if tip}
    <p class="tip">
      {S.tipHeadphones()}
      <button type="button" class="close" aria-label={S.tipClose()} title={S.tipClose()} onclick={hideTip}
        ><span aria-hidden="true">{"\uE711"}</span></button
      >
    </p>
  {/if}
  <!-- In the Notes toolbar the page shows the error on a line of its own, so a failure never reshapes the row. -->
  {#if error && !compact}
    <p class="error" role="alert">{error}</p>
  {/if}
</div>

<style>
  .control {
    container-type: inline-size;
    display: flex;
    flex-direction: column;
    gap: 12px;
    margin-bottom: 24px;
    padding: 16px;
    border: 1px solid var(--stroke-card);
    border-radius: var(--radius-control);
    background: var(--fill-card);
  }
  /* In the toolbar's row the card spans the row, and with nothing but Record it is the button alone. */
  .control.compact {
    flex: 1 1 100%;
    margin-bottom: 0;
  }
  /* Not a size container: one would be as narrow as nothing, its width no longer the button's. */
  .control.bare {
    container-type: normal;
    flex: none;
    padding: 0;
    border: none;
    background: none;
  }
  .buttons {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
  }
  /* The microphone at the row's end, under the buttons in a narrow window. */
  .pick {
    /* When the picker wraps onto its own line the whole card can show the device name. */
    --microphone-width: 100%;
    flex: 1 1 14rem;
    display: flex;
    flex-wrap: wrap;
    justify-content: flex-end;
    min-width: 0;
  }
  /* An info bar: a tinted card with a full edge. */
  .mic-card {
    display: flex;
    align-items: center;
    gap: 12px;
    padding: 8px 8px 8px 16px;
    border: 1px solid var(--stroke-card);
    border-radius: var(--radius-control);
    background: color-mix(in srgb, var(--delia-coral) 14%, transparent);
  }
  .mic-card p {
    flex: 1;
    margin: 0;
  }
  .paused {
    margin-left: 8px;
    color: var(--delia-muted);
  }
  .tip {
    display: flex;
    align-items: center;
    gap: 8px;
    margin: 0;
    color: var(--delia-muted);
  }
  /* As the find bar's icon buttons. */
  .tip .close {
    min-width: 32px;
    padding: 0;
    border-color: transparent;
    background: transparent;
    font: 14px/20px "Segoe Fluent Icons", "Segoe MDL2 Assets", "Delia Fluent Icons";
  }
  .tip .close:hover {
    background: var(--fill-subtle-hover);
  }
  .tip .close:active {
    background: var(--fill-subtle-pressed);
  }
  /* Record is the window's main action, in the brand gradient; Stop takes the text colour. */
  button.record {
    align-self: flex-start;
    border-color: transparent;
    background: linear-gradient(135deg, var(--delia-coral), var(--delia-peach));
    color: var(--text-on-accent);
    font-weight: 600;
  }
  button.record:hover {
    opacity: 0.9;
  }
  button.record:active {
    opacity: 0.8;
  }
  button.record[data-recording="true"] {
    background: var(--delia-text);
    color: var(--delia-bg);
  }
  button.record[aria-disabled="true"] {
    opacity: 0.5;
  }
  .clock {
    margin-left: 8px;
    font: 600 20px/28px var(--font-display);
    font-variant-numeric: tabular-nums;
  }
  /* Each source is a row of the grid: its name, its meter, then its device and warnings, which wrap in their cell. */
  .sources {
    display: grid;
    grid-template-columns: max-content 120px minmax(0, 1fr);
    align-items: center;
    gap: 8px 16px;
  }
  .source {
    display: contents;
  }
  .source .status {
    display: flex;
    flex-wrap: wrap;
    gap: 2px 12px;
  }
  /* A narrow window: the device and warnings go under the name and meter, across the card. */
  @container (max-width: 520px) {
    .sources {
      grid-template-columns: max-content minmax(0, 1fr);
    }
    .source .status {
      grid-column: 1 / -1;
      margin-bottom: 4px;
    }
  }
  .bar {
    height: 4px;
    border-radius: 2px;
    background: var(--stroke-control-bottom);
    overflow: hidden;
  }
  .bar .fill {
    display: block;
    height: 100%;
    background: var(--accent-strong);
  }
  .state {
    color: var(--delia-muted);
  }
  /* A Windows contrast theme paints every background in its window colour and drops gradients: the meter's fill and
     the track's extent take its system colours, and Stop while an action runs is drawn in GrayText, as Windows draws a
     disabled control, since its own colours outrank the shared disabled rule. */
  @media (forced-colors: active) {
    .bar {
      outline: 1px solid CanvasText;
    }
    .bar .fill {
      background: Highlight;
    }
    button.record[aria-disabled="true"] {
      opacity: 1;
      color: GrayText;
      border-color: GrayText;
    }
  }
</style>
