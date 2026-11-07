<script lang="ts">
  // Setup's progress as Home and the Notes page show it (setup R13): a summary that links to Setup, then "Ready" until
  // the next launch. It asks nothing; the steps and their actions are on Setup and in Settings (R14).
  import { COMPLETE_AT_LAUNCH, summary } from "../lib/setup.ts";
  import type { StepView } from "../lib/setup.ts";
  import { S } from "../lib/strings.ts";

  let { steps }: { steps: StepView[] } = $props();

  const shown = $derived(summary(steps, COMPLETE_AT_LAUNCH));
</script>

{#if shown?.kind === "progress"}
  <p class="setup-summary"><a href="#setup">{S.setupSummary(String(shown.done), String(shown.total))}</a></p>
{:else if shown?.kind === "ready"}
  <p class="setup-summary" role="status">{S.setupReady()}</p>
{/if}

<style>
  .setup-summary {
    margin: 0 0 16px;
    color: var(--delia-muted);
  }
</style>
