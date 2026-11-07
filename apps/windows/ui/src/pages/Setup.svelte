<script lang="ts">
  // The guided setup page (design 7.11): automatic steps run on their own; the page shows how far they are.
  import StepList from "../lib/StepList.svelte";
  import { progress } from "../lib/setup.ts";
  import type { Action, StepView } from "../lib/setup.ts";
  import { S } from "../lib/strings.ts";

  let {
    steps,
    micDenied,
    onAction,
  }: { steps: StepView[]; micDenied: boolean; onAction: (action: Action, id: string) => void } = $props();
  const p = $derived(progress(steps));
</script>

<h1>{S.setupTitle()}</h1>
<p class="progress" role="status">{S.setupProgress(String(p.done), String(p.total))}</p>
<StepList {steps} {micDenied} {onAction} />

<style>
  .progress {
    color: var(--delia-muted);
  }
</style>
