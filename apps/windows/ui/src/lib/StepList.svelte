<script lang="ts">
  // Every setup step with its state, its reason and its actions (setup R14); the Setup page and Settings both show it.
  // While microphone access is off, a failed microphone test is the permission's card (R20).
  import { progressbar } from "./notes.ts";
  import { actionLabel, actions, shownState, stateLabel, stepName } from "./setup.ts";
  import type { Action, StepView } from "./setup.ts";
  import { S } from "./strings.ts";
  import AssistantsInvitation from "../components/AssistantsInvitation.svelte";

  let {
    steps,
    micDenied,
    onAction,
  }: { steps: StepView[]; micDenied: boolean; onAction: (action: Action, id: string) => void } = $props();
</script>

<ul>
  {#each steps as step (step.id)}
    {#if step.id === "ai-assistants" && step.state === "waitingForUser"}
      <li class="optional"><AssistantsInvitation /></li>
    {:else}
      <li class={{ failed: step.state === "failed" }}>
        <div class="row">
          <span class="name">{stepName(step.id)}</span>
          <span class={["state", { done: shownState(step) === "done" }]}>{stateLabel(shownState(step))}</span>
          {#if shownState(step) === "running" && step.progress !== null}
            {@const percent = Math.round(step.progress * 100)}
            {@const text = S.unitPercent(String(percent))}
            <span class="state" {...progressbar(stepName(step.id), percent, 100, text)}>{text}</span>
          {/if}
          {#each actions(step, micDenied) as action (action)}
            <button
              aria-label={`${actionLabel(action)}: ${stepName(step.id)}`}
              onclick={() => onAction(action, step.id)}>{actionLabel(action)}</button
            >
          {/each}
        </div>
        {#if step.reason}
          <p class="reason">{step.reason}</p>
        {/if}
      </li>
    {/if}
  {/each}
</ul>

<style>
  ul {
    margin: 0;
    padding: 0;
    list-style: none;
  }
  /* A card per step, as Windows Settings draws a setting; a failed one has its edge in the error colour. */
  li {
    margin-bottom: 4px;
    padding: 12px 16px;
    border: 1px solid var(--stroke-card);
    border-radius: var(--radius-control);
    background: var(--fill-card);
  }
  li.optional {
    padding: 0;
    border: 0;
    background: transparent;
  }
  li.failed {
    border-color: var(--delia-danger);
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
</style>
