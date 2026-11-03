<script lang="ts">
  import { progress } from "../lib/setup.ts";
  import type { StepView } from "../lib/setup.ts";
  import type { StatusView } from "../lib/note-file.ts";
  import { S } from "../lib/strings.ts";
  import RecordControl from "../components/RecordControl.svelte";

  let {
    steps,
    status,
  }: { steps: StepView[]; status: StatusView } = $props();

  const p = $derived(progress(steps));
  let pending = $state(false);
  let error = $state<string | null>(null);
</script>

<h1>{S.pageHome()}</h1>
<RecordControl {status} bind:pending bind:error />
{#if !p.complete}
  <p><a href="#setup">{S.setupProgress(String(p.done), String(p.total))}</a></p>
{/if}
