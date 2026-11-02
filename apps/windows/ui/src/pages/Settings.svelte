<script lang="ts">
  import StepList from "../lib/StepList.svelte";
  import type { Action, StepView } from "../lib/setup.ts";
  import { S } from "../lib/strings.ts";

  let { steps, onAction }: { steps: StepView[]; onAction: (action: Action, id: string) => void } = $props();
</script>

<h1>{S.pageSettings()}</h1>
<section>
  <h2>{S.pageSetup()}</h2>
  <StepList {steps} {onAction} />
</section>

<style>
  h2 {
    margin: 0 0 12px;
    font-size: 16px;
    font-weight: 600;
  }
</style>
