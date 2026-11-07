<script lang="ts">
  // Every setup step with its state, its reason and its actions (setup R14); the Setup page and Settings both show it.
  // While microphone access is off, a failed microphone test is the permission's card (R20).
  import { progressbar } from "./notes.ts";
  import { actionLabel, actions, stateLabel, stepName } from "./setup.ts";
  import type { Action, StepView } from "./setup.ts";
  import { S } from "./strings.ts";

  let {
    steps,
    micDenied,
    onAction,
  }: { steps: StepView[]; micDenied: boolean; onAction: (action: Action, id: string) => void } = $props();
</script>

<ul>
  {#each steps as step (step.id)}
    <li class:failed={step.state === "failed"}>
      <div class="row">
        <span class="name">{stepName(step.id)}</span>
        <span class="state" class:done={step.state === "done"}>{stateLabel(step.state)}</span>
        {#if step.state === "running" && step.progress !== null}
          {@const percent = Math.round(step.progress * 100)}
          {@const text = S.unitPercent(String(percent))}
          <span class="state" {...progressbar(stepName(step.id), percent, 100, text)}>{text}</span>
        {/if}
        {#each actions(step, micDenied) as action (action)}
          <button onclick={() => onAction(action, step.id)}>{actionLabel(action)}</button>
        {/each}
      </div>
      {#if step.reason}
        <p class="reason">{step.reason}</p>
      {/if}
    </li>
  {/each}
</ul>

<style>
  ul {
    margin: 0;
    padding: 0;
    list-style: none;
  }
  li {
    margin-bottom: 8px;
    padding: 12px 16px;
    border-left: 3px solid transparent;
    border-radius: 6px;
    background: var(--delia-surface);
  }
  li.failed {
    border-left-color: var(--delia-coral);
  }
  .row {
    display: flex;
    align-items: center;
    gap: 12px;
  }
  .name {
    flex: 1;
  }
  .state {
    color: var(--delia-muted);
  }
  .state.done {
    color: var(--delia-success);
  }
  .reason {
    margin: 6px 0 0;
    color: var(--delia-muted);
  }
  button {
    padding: 4px 12px;
    border: 1px solid var(--delia-accent);
    border-radius: 6px;
    background: transparent;
    color: var(--delia-text);
    font: inherit;
    cursor: pointer;
  }
  button:hover {
    background: var(--delia-bg);
  }
  /* In a Windows contrast theme the transparent bars would show on every step: only a failed step's shows. */
  @media (forced-colors: active) {
    li {
      border-left-color: Canvas;
    }
    li.failed {
      border-left-color: CanvasText;
    }
  }
</style>
