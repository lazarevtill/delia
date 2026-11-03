<script lang="ts">
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import StepList from "../lib/StepList.svelte";
  import type { Action, StepView } from "../lib/setup.ts";
  import { S } from "../lib/strings.ts";

  let {
    steps,
    onAction,
    onLanguageChanged,
  }: {
    steps: StepView[];
    onAction: (action: Action, id: string) => void;
    onLanguageChanged: () => void;
  } = $props();

  let meetingLanguage = $state("auto");
  let error = $state<string | null>(null);

  async function load() {
    try {
      meetingLanguage = await invoke<string>("settings_get");
    } catch (e) {
      error = String(e);
    }
  }

  onMount(load);

  // A setting that could not be saved is shown and the saved one is read back, so the page never shows a choice
  // that the next launch would not have.
  async function choose(language: string) {
    meetingLanguage = language;
    error = null;
    try {
      await invoke("settings_set_meeting_language", { language });
    } catch (e) {
      error = String(e);
      await load();
    }
    onLanguageChanged();
  }
</script>

<h1>{S.pageSettings()}</h1>
<section>
  <fieldset>
    <legend>{S.settingsMeetingLanguage()}</legend>
    <label>
      <input type="radio" name="meeting-language" value="auto" checked={meetingLanguage === "auto"} onchange={() => choose("auto")} />
      {S.settingsMeetingLanguageAuto()}
    </label>
    <label>
      <input type="radio" name="meeting-language" value="ru" checked={meetingLanguage === "ru"} onchange={() => choose("ru")} />
      {S.settingsMeetingLanguageRu()}
    </label>
  </fieldset>
  <p class="detail">{S.settingsMeetingLanguageDetail()}</p>
  {#if error}
    <p class="error" role="alert">{error}</p>
  {/if}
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
  .error {
    color: var(--delia-coral);
  }
  fieldset {
    margin: 0;
    padding: 0;
    border: none;
  }
  legend {
    margin: 0 0 12px;
    padding: 0;
    font-size: 16px;
    font-weight: 600;
  }
  h2 {
    margin: 0 0 12px;
    font-size: 16px;
    font-weight: 600;
  }
</style>
