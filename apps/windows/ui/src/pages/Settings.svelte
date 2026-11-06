<script lang="ts">
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import StepList from "../lib/StepList.svelte";
  import { type FollowedLogin, followLogin } from "../lib/login.ts";
  import type { Action, StepView } from "../lib/setup.ts";
  import { S } from "../lib/strings.ts";

  let {
    steps,
    onAction,
  }: {
    steps: StepView[];
    onAction: (action: Action, id: string) => void;
  } = $props();

  let meetingLanguage = $state("auto");
  let error = $state<string | null>(null);
  // Launch at login as Windows has it (setup R19): `on`, `off` or `windowsOff`; null until read.
  let login = $state<string | null>(null);
  let loginError = $state<string | null>(null);

  async function load() {
    try {
      meetingLanguage = await invoke<string>("settings_get");
    } catch (e) {
      error = String(e);
    }
  }

  let followed: FollowedLogin | null = null;

  // Read again each time the page is shown, when the window comes back, as from Windows' own switch, and when setup
  // registers Delia while the page is open (`login-changed`).
  onMount(() => {
    void load();
    let gone = false;
    const refresh = () => followed?.refresh();
    void followLogin(
      () => invoke<string>("login_get"),
      (heard) => listen("login-changed", heard),
      (state) => (login = state),
      (e) => (loginError = e),
    ).then((started) => {
      if (gone) {
        started.stop();
      } else {
        followed = started;
      }
    });
    window.addEventListener("focus", refresh);
    return () => {
      gone = true;
      window.removeEventListener("focus", refresh);
      followed?.stop();
    };
  });

  // The switch then shows what Windows has, which is off when Windows has Delia turned off; a failed change reads it
  // back.
  async function switchLogin(input: HTMLInputElement) {
    loginError = null;
    const on = input.checked;
    await followed?.run(() =>
      invoke<string>("login_set", { on }).catch((e) => {
        loginError = String(e);
        return invoke<string>("login_get");
      }),
    );
    input.checked = login === "on";
  }

  async function openStartupApps() {
    loginError = null;
    try {
      await invoke("login_open_startup_apps");
    } catch (e) {
      loginError = String(e);
    }
  }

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
  <label>
    <input
      type="checkbox"
      role="switch"
      checked={login === "on"}
      disabled={login === null || login === "windowsOff"}
      onchange={(event) => switchLogin(event.currentTarget)}
    />
    {S.settingsLaunchAtLogin()}
  </label>
  {#if login === "windowsOff"}
    <p class="detail">{S.settingsLaunchAtLoginWindowsOff()}</p>
    <button type="button" onclick={openStartupApps}>{S.settingsLaunchAtLoginOpen()}</button>
  {/if}
  {#if loginError}
    <p class="error" role="alert">{loginError}</p>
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
