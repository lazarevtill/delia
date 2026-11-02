<script lang="ts">
  import { progress } from "../lib/setup.ts";
  import type { StepView } from "../lib/setup.ts";
  import { S } from "../lib/strings.ts";

  let { steps }: { steps: StepView[] } = $props();
  const p = $derived(progress(steps));
</script>

<h1>{S.pageHome()}</h1>
{#if !p.complete}
  <p><a href="#setup">{S.setupProgress(String(p.done), String(p.total))}</a></p>
{/if}
