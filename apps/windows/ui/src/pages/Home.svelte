<script lang="ts">
  import type { StepView } from "../lib/setup.ts";
  import type { StatusView } from "../lib/note-file.ts";
  import { S } from "../lib/strings.ts";
  import Ask from "../components/Ask.svelte";
  import RecordControl from "../components/RecordControl.svelte";
  import UpcomingMeetings from "../components/UpcomingMeetings.svelte";
  import SetupSummary from "../components/SetupSummary.svelte";

  let {
    steps,
    status,
    micDenied,
  }: { steps: StepView[]; status: StatusView; micDenied: boolean } = $props();

  let pending = $state(false);
  let error = $state<string | null>(null);
</script>

<h1>{S.pageHome()}</h1>
<SetupSummary {steps} />
<RecordControl {status} {micDenied} bind:pending bind:error />
<UpcomingMeetings {status} bind:pending bind:error />
<Ask />
