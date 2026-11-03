<script lang="ts">
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import StepList from "../lib/StepList.svelte";
  import type { Action, StepView } from "../lib/setup.ts";
  import { S } from "../lib/strings.ts";

  let { steps, onAction }: { steps: StepView[]; onAction: (action: Action, id: string) => void } = $props();

  let meetingLanguage = $state("auto");

  onMount(async () => {
    meetingLanguage = await invoke<string>("settings_get");
  });

  async function choose(language: string) {
    meetingLanguage = language;
    await invoke("settings_set_meeting_language", { language });
  }
</script>

<h1>{S.pageSettings()}</h1>
<section>
  <h2>{S.settingsMeetingLanguage()}</h2>
  <label>
    <input type="radio" name="meeting-language" value="auto" checked={meetingLanguage === "auto"} onchange={() => choose("auto")} />
    {S.settingsMeetingLanguageAuto()}
  </label>
  <label>
    <input type="radio" name="meeting-language" value="ru" checked={meetingLanguage === "ru"} onchange={() => choose("ru")} />
    {S.settingsMeetingLanguageRu()}
  </label>
  <p class="detail">{S.settingsMeetingLanguageDetail()}</p>
</section>
<section>
  <h2>{S.pageSetup()}</h2>
  <StepList {steps} {onAction} />
</section>

<style>
  label {
    display: block;
    margin: 4px 0;
  }
  .detail {
    color: var(--delia-muted);
  }
  h2 {
    margin: 0 0 12px;
    font-size: 16px;
    font-weight: 600;
  }
</style>
