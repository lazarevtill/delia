<script lang="ts" module>
  import { invoke as invokeShell } from "@tauri-apps/api/core";
  import { listSaved, opensList } from "../lib/appearance.ts";
  import { pillSwitch } from "../lib/pill.ts";
  import { captureCommands } from "../lib/shortcuts.ts";

  // Shortcuts R5, R6: one queue for every Settings page, so a page's late return never lands under the next page's
  // recording; each command names this window, so one that comes after the window closed changes nothing.
  const windowNumber = (globalThis as { deliaWindow?: number }).deliaWindow ?? 0;
  const capture = captureCommands((on) =>
    invokeShell<{ combination: string; registered: boolean }>("shortcut_capture", { on, window: windowNumber }),
  );

  // The group another page opens Settings at: the URL hash is the page (lib/view.ts), so the group waits here until
  // the page shows.
  let opening: string | null = null;
  /** Opens Settings as the sidebar's link does, with `group`'s heading brought to the top and given the focus as a
   * section's button does; a summary's Open Settings opens Summaries. */
  export function openSettingsAt(group: string) {
    opening = group;
    location.hash = "#settings";
  }

  // Setup R24: a new language makes the page again (main.ts); the focus comes back to the list it was chosen in.
  let speaking = false;
  /** Setup R24: the shell speaks a new language; `remade`, the page is made again in it. The focus goes back to
   * Language only when the page made again is Settings. */
  export function languageChanged(remade: boolean) {
    speaking &&= remade && location.hash === "#settings";
  }

  type Appearance = { theme: string | null; language: string | null };
  const appearance = () => invokeShell<Appearance>("appearance_get");
  // Setup R24: each list's saves, in the order picked, outlive the page a new language makes again; the page shown
  // hears them.
  const themeSaved = listSaved(
    () => appearance().then((saved) => saved.theme),
    (theme) => invokeShell("theme_set", { theme }),
  );
  const languageSaved = listSaved(
    () => appearance().then((saved) => saved.language),
    (language) => invokeShell("language_set", { language }),
    () => (speaking = false),
  );
</script>

<script lang="ts">
  import { onMount, tick } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import StepList from "../lib/StepList.svelte";
  import CalendarSettings from "../components/CalendarSettings.svelte";
  import McpServer from "../components/McpServer.svelte";
  import WebhookSettings from "../components/WebhookSettings.svelte";
  import RetentionSettings from "../components/RetentionSettings.svelte";
  import SummaryEngines from "../components/SummaryEngines.svelte";
  import SummaryLocal from "../components/SummaryLocal.svelte";
  import SummaryTemplates from "../components/SummaryTemplates.svelte";
  import VocabularySettings from "../components/VocabularySettings.svelte";
  import CollectionsSettings from "../components/CollectionsSettings.svelte";
  import MicrophonePick from "../components/MicrophonePick.svelte";
  import { type FollowedLogin, followLogin } from "../lib/login.ts";
  import { failed, progress } from "../lib/setup.ts";
  import type { Action, StepView } from "../lib/setup.ts";
  import { endsOnWindowBlur, recorded } from "../lib/shortcuts.ts";
  import { S } from "../lib/strings.ts";

  let {
    steps,
    micDenied,
    onAction,
  }: {
    steps: StepView[];
    micDenied: boolean;
    onAction: (action: Action, id: string) => void;
  } = $props();

  // R14: Setup opens by itself when a step fails; otherwise it stays as the user left it.
  let setupOpen = $state(false);
  const anyFailed = $derived(failed(steps));
  $effect(() => {
    if (anyFailed) {
      setupOpen = true;
    }
  });

  // Launch at login as Windows has it (setup R19): `on`, `off` or `windowsOff`; null until read.
  let login = $state<string | null>(null);
  let loginError = $state<string | null>(null);
  // The global Record/Stop combination and whether Windows gave it to Delia (shortcuts R3); null until read.
  let shortcut = $state<{ combination: string; registered: boolean } | null>(null);
  // Change is recording a new combination (R5), and why the last key press or change was refused.
  let capturing = $state(false);
  let shortcutError = $state<string | null>(null);
  // Stops listening for the window losing the focus, which ends a recording (R5).
  let stopBlur = () => {};
  // Whether the floating pill shows (recording R40); null until read.
  let pill = $state<boolean | null>(null);
  let pillError = $state<string | null>(null);
  // Whether the computer's sound is recorded (recording R41); null until read.
  let callSound = $state<boolean | null>(null);
  let callSoundError = $state<string | null>(null);
  // Whether a notification says a note is ready (recording R44); null until read.
  let toast = $state<boolean | null>(null);
  let toastError = $state<string | null>(null);
  let fillers = $state<boolean | null>(null);
  let fillersError = $state<string | null>(null);
  // Whether meetings are detected, and recorded with no question (detection R6); null until read.
  let detect = $state<boolean | null>(null);
  let record = $state<boolean | null>(null);
  let detectionError = $state<string | null>(null);
  // Setup R24: the theme and the language chosen, "" for Windows' own; null until read.
  let theme = $state<string | null>(null);
  let language = $state<string | null>(null);
  let themeError = $state<string | null>(null);
  let languageError = $state<string | null>(null);

  // R40: the pill appears or goes at once. Changes are saved in the order clicked, and the switch then shows what is
  // saved; a choice that could not be saved is shown.
  const pillSaved = pillSwitch(
    () => invoke<boolean>("pill_get"),
    (on) => invoke("pill_set", { on }),
    (on) => (pill = on),
    (e) => (pillError = e),
  );

  function switchPill(on: boolean) {
    pillError = null;
    void pillSaved.change(on);
  }

  // R41: saved in the order clicked, as the pill's switch is; a recording closes or opens the computer's sound at its
  // next check.
  const callSoundSaved = pillSwitch(
    () => invoke<boolean>("call_sound_get"),
    (on) => invoke("call_sound_set", { on }),
    (on) => (callSound = on),
    (e) => (callSoundError = e),
  );

  function switchCallSound(on: boolean) {
    callSoundError = null;
    void callSoundSaved.change(on);
  }

  // R44: saved in the order clicked, as the pill's switch is.
  const toastSaved = pillSwitch(
    () => invoke<boolean>("toast_get"),
    (on) => invoke("toast_set", { on }),
    (on) => (toast = on),
    (e) => (toastError = e),
  );

  function switchToast(on: boolean) {
    toastError = null;
    void toastSaved.change(on);
  }

  // Fillers R2: saved in the order clicked, as the pill's switch is.
  const fillersSaved = pillSwitch(
    () => invoke<boolean>("fillers_get"),
    (on) => invoke("fillers_set", { on }),
    (on) => (fillers = on),
    (e) => (fillersError = e),
  );

  function switchFillers(on: boolean) {
    fillersError = null;
    void fillersSaved.change(on);
  }

  // Detection R6: each switch saves in the order clicked, as the pill's does; Record meetings automatically acts only
  // while detection is on, so it shows off and disabled while detection is off.
  let detectionAvailable = $state(true);
  const switches = async () => {
    const saved = await invoke<{ detect: boolean; record: boolean; available: boolean }>("detection_get");
    detectionAvailable = saved.available !== false;
    return saved;
  };
  const detectSaved = pillSwitch(
    () => switches().then((saved) => saved.detect),
    (on) => invoke("detection_set", { on }),
    (on) => (detect = on),
    (e) => (detectionError = e),
  );
  const recordSaved = pillSwitch(
    () => switches().then((saved) => saved.record),
    (on) => invoke("record_meetings_set", { on }),
    (on) => (record = on),
    (e) => (detectionError = e),
  );

  function switchDetect(on: boolean) {
    detectionError = null;
    void detectSaved.change(on);
  }

  function switchRecord(on: boolean) {
    detectionError = null;
    void recordSaved.change(on);
  }

  function chooseTheme(chosen: string) {
    themeError = null;
    void themeSaved.change(chosen);
  }

  function chooseLanguage(chosen: string) {
    languageError = null;
    speaking = true;
    void languageSaved.change(chosen);
  }

  // Setup R24: a key that would pick at once on the closed list opens it, so arrowing past a language never makes the
  // page again in it.
  function languageKey(event: KeyboardEvent & { currentTarget: HTMLSelectElement }) {
    if (opensList(event)) {
      event.preventDefault();
      event.currentTarget.showPicker();
    }
  }

  let followed: FollowedLogin | null = null;

  // R3: reading it registers again a combination Windows refused, as the program that held it may have quit.
  async function loadShortcut() {
    try {
      shortcut = await invoke("shortcut_get");
    } catch (e) {
      shortcutError = String(e);
    }
  }

  // R5: Change records the next key press, in this window only; a click on it while it records ends the recording.
  function change() {
    if (capturing) {
      void endCapture();
      return;
    }
    shortcutError = null;
    capturing = true;
    stopBlur = endsOnWindowBlur(window, () => void endCapture());
    capture.begin();
  }

  async function endCapture() {
    if (!capturing) {
      return;
    }
    capturing = false;
    stopBlur();
    shortcut = await capture.end();
  }

  // R5: while Change records, a key press is never a window shortcut (R7) nor typing; Tab moves the focus on, and the
  // blur ends the recording.
  async function captureKey(event: KeyboardEvent) {
    if (!capturing) {
      return;
    }
    const made = recorded(event);
    if (made.kind === "pass") {
      return;
    }
    event.preventDefault();
    event.stopPropagation();
    if (made.kind === "cancel") {
      await endCapture();
    } else if (made.kind === "invalid") {
      shortcutError = S.settingsShortcutInvalid();
    } else if (made.kind === "combination") {
      capturing = false;
      stopBlur();
      shortcutError = null;
      try {
        shortcut = await capture.run(() => invoke("shortcut_set", { combination: made.text, window: windowNumber }));
      } catch (e) {
        // R6: refused, and the old combination is in use again; the page reads it back.
        shortcutError = String(e);
        await loadShortcut();
      }
    }
  }

  // Read again each time the page is shown, when the window comes back, as from Windows' own switch, and when setup
  // registers Delia while the page is open (`login-changed`).
  onMount(() => {
    void pillSaved.refresh();
    void toastSaved.refresh();
    void callSoundSaved.refresh();
    void fillersSaved.refresh();
    void detectSaved.refresh();
    void recordSaved.refresh();
    const leaveTheme = themeSaved.shownOn({ show: (chosen) => (theme = chosen), fail: (e) => (themeError = e) });
    void themeSaved.refresh();
    const leaveLanguage = languageSaved.shownOn({
      show: (chosen) => (language = chosen),
      fail: (e) => (languageError = e),
    });
    // Setup R24: made again in a new language, the page gives the focus back to Language once it is read and enabled.
    void languageSaved.refresh().then(async () => {
      if (speaking) {
        speaking = false;
        await tick();
        document.getElementById("settings-language")?.focus();
      }
    });
    void loadShortcut();
    let gone = false;
    const refresh = () => {
      followed?.refresh();
      if (!capturing) {
        void loadShortcut();
      }
    };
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
      leaveTheme();
      leaveLanguage();
      window.removeEventListener("focus", refresh);
      followed?.stop();
      // Leaving Settings while Change records gives the old combination back, after its release.
      void endCapture();
    };
  });

  // The switch then shows what Windows has after the change, which is off when Windows has Delia turned off.
  async function switchLogin(input: HTMLInputElement) {
    loginError = null;
    const on = input.checked;
    await followed?.change(() => invoke("login_set", { on }));
    input.checked = login === "on";
  }

  // The groups, in the page's order, each with its heading's id.
  const GROUPS = [
    ["settings-general", S.settingsGeneral()],
    ["settings-appearance", S.settingsAppearance()],
    ["settings-recording", S.settingsRecording()],
    ["settings-summaries", S.summarySettingsHeading()],
    ["settings-calendar", S.calendarHeading()],
    ["settings-words", S.settingsWords()],
    ["settings-sharing", S.settingsSharing()],
    ["settings-storage", S.settingsStorage()],
    ["settings-setup", S.pageSetup()],
  ] as const;

  // A group's heading brought to the top at once, no motion of Delia's own, and given the focus; never a `#anchor`,
  // as the URL hash is the page (lib/view.ts).
  function jump(id: string) {
    const heading = document.getElementById(id);
    heading?.scrollIntoView({ block: "start" });
    heading?.focus({ preventScroll: true });
  }
  // Opened at a group from another page; what loads above it later keeps it in place (the browser's scroll anchoring).
  onMount(() => {
    if (opening !== null) {
      jump(opening);
      opening = null;
    }
  });

  async function openStartupApps() {
    loginError = null;
    try {
      await invoke("login_open_startup_apps");
    } catch (e) {
      loginError = String(e);
    }
  }
</script>


<h1>{S.pageSettings()}</h1>
<nav class="sections" aria-label={S.settingsSections()}>
  <ul>
    {#each GROUPS as [id, name] (id)}
      <li><button type="button" onclick={() => jump(id)}>{name}</button></li>
    {/each}
  </ul>
</nav>

<!-- Windows Settings: a heading for each group, then its cards. -->
<section class="group">
  <h2 id="settings-general" tabindex="-1">{S.settingsGeneral()}</h2>
  <div class="card">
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
  </div>
  <div class="card">
    <label>
      <input
        type="checkbox"
        role="switch"
        checked={pill === true}
        disabled={pill === null}
        onchange={(event) => switchPill(event.currentTarget.checked)}
      />
      {S.settingsPill()}
    </label>
    {#if pillError}
      <p class="error" role="alert">{pillError}</p>
    {/if}
  </div>
  <div class="card">
    <label>
      <input
        type="checkbox"
        role="switch"
        checked={toast === true}
        disabled={toast === null}
        onchange={(event) => switchToast(event.currentTarget.checked)}
      />
      {S.settingsReadyNotification()}
    </label>
    {#if toastError}
      <p class="error" role="alert">{toastError}</p>
    {/if}
  </div>
</section>

<section class="group">
  <h2 id="settings-appearance" tabindex="-1">{S.settingsAppearance()}</h2>
  <div class="card">
    <label class="field">
      {S.settingsTheme()}
      <select
        value={theme ?? ""}
        disabled={theme === null}
        onchange={(event) => chooseTheme(event.currentTarget.value)}
      >
        <option value="">{S.settingsThemeWindows()}</option>
        <option value="light">{S.settingsThemeLight()}</option>
        <option value="dark">{S.settingsThemeDark()}</option>
      </select>
    </label>
    {#if themeError}
      <p class="error" role="alert">{themeError}</p>
    {/if}
  </div>
  <div class="card">
    <label class="field">
      {S.settingsLanguage()}
      <!-- Each language is named in itself, and read so by a screen reader. -->
      <select
        id="settings-language"
        value={language ?? ""}
        disabled={language === null}
        onkeydown={languageKey}
        onchange={(event) => chooseLanguage(event.currentTarget.value)}
      >
        <option value="">{S.settingsLanguageWindows()}</option>
        <option value="en" lang="en">{S.settingsLanguageEnglish()}</option>
        <option value="ru" lang="ru">{S.settingsLanguageRussian()}</option>
        <option value="es" lang="es">{S.settingsLanguageSpanish()}</option>
      </select>
    </label>
    {#if languageError}
      <p class="error" role="alert">{languageError}</p>
    {/if}
  </div>
</section>

<section class="group">
  <h2 id="settings-recording" tabindex="-1">{S.settingsRecording()}</h2>
  <div class="card">
    <MicrophonePick />
    <label>
      <input
        type="checkbox"
        role="switch"
        checked={callSound === true}
        disabled={callSound === null}
        onchange={(event) => switchCallSound(event.currentTarget.checked)}
      />
      {S.settingsCallSound()}
    </label>
    {#if callSoundError}
      <p class="error" role="alert">{callSoundError}</p>
    {/if}
  </div>
  <div class="card">
    <h3>{S.settingsShortcut()}</h3>
    <p class="detail">{S.settingsShortcutDetail()}</p>
    {#if shortcut !== null}
      <p class="combination">
        <kbd id="shortcut-combination">{shortcut.combination}</kbd>
        <button
          type="button"
          class="change"
          aria-pressed={capturing}
          aria-describedby="shortcut-combination"
          onclick={change}
          onkeydown={captureKey}
          onblur={() => void endCapture()}
        >
          {S.settingsShortcutChange()}
        </button>
      </p>
    {/if}
    <p class="detail" role="status">{capturing ? S.settingsShortcutPress() : ""}</p>
    {#if shortcutError}
      <p class="error" role="alert">{shortcutError}</p>
    {/if}
    {#if shortcut !== null && !shortcut.registered && !capturing}
      <p class="error" role="alert">{S.settingsShortcutTaken(shortcut.combination)}</p>
    {/if}
  </div>
  <div class="card">
    <label>
      <input
        type="checkbox"
        role="switch"
        aria-describedby="detect-meetings-detail"
        checked={detect === true}
        disabled={detect === null || !detectionAvailable}
        onchange={(event) => switchDetect(event.currentTarget.checked)}
      />
      {S.settingsDetectMeetings()}
    </label>
    <p class="detail" id="detect-meetings-detail">{detectionAvailable ? S.settingsDetectMeetingsDetail() : S.linuxDetectionUnavailable()}</p>
    <label>
      <input
        type="checkbox"
        role="switch"
        aria-describedby="record-meetings-detail"
        checked={detect === true && record === true}
        disabled={detect !== true || record === null}
        onchange={(event) => switchRecord(event.currentTarget.checked)}
      />
      {S.settingsRecordMeetings()}
    </label>
    <p class="detail" id="record-meetings-detail">{S.settingsRecordMeetingsDetail()}</p>
    {#if detectionError}
      <p class="error" role="alert">{detectionError}</p>
    {/if}
  </div>
</section>

<section class="group">
  <h2 id="settings-summaries" tabindex="-1">{S.summarySettingsHeading()}</h2>
  <div class="card"><SummaryEngines /></div>
  <div class="card"><SummaryLocal /></div>
  <div class="card"><SummaryTemplates /></div>
</section>

<section class="group">
  <h2 id="settings-calendar" tabindex="-1">{S.calendarHeading()}</h2>
  <div class="card"><CalendarSettings /></div>
</section>

<!-- Hide filler words sits with Vocabulary: both change the transcript's words, neither the recording. -->
<section class="group">
  <h2 id="settings-words" tabindex="-1">{S.settingsWords()}</h2>
  <div class="card"><VocabularySettings /></div>
  <div class="card">
    <label>
      <input
        type="checkbox"
        role="switch"
        aria-describedby="fillers-detail"
        checked={fillers === true}
        disabled={fillers === null}
        onchange={(event) => switchFillers(event.currentTarget.checked)}
      />
      {S.settingsFillers()}
    </label>
    <p class="detail" id="fillers-detail">{S.settingsFillersDetail()}</p>
    {#if fillersError}
      <p class="error" role="alert">{fillersError}</p>
    {/if}
  </div>
  <div class="card"><CollectionsSettings /></div>
</section>

<section class="group">
  <h2 id="settings-sharing" tabindex="-1">{S.settingsSharing()}</h2>
  <div class="card"><WebhookSettings /></div>
  <div class="card"><McpServer /></div>
</section>

<section class="group">
  <h2 id="settings-storage" tabindex="-1">{S.settingsStorage()}</h2>
  <div class="card"><RetentionSettings /></div>
</section>

<section class="group">
  <h2 id="settings-setup" tabindex="-1">{S.pageSetup()}</h2>
  <!-- R14: closed unless a step has failed, as the Mac's Troubleshooting is; the Setup page has the same list. -->
  <details class="card setup" bind:open={setupOpen}>
    <summary>{S.setupProgress(String(progress(steps).done), String(progress(steps).total))}</summary>
    <StepList {steps} {micDenied} {onAction} />
  </details>
</section>

<style>
  /* One button per group, in a row that wraps. */
  .sections ul {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
    margin: 0;
    padding: 0;
    list-style: none;
  }
  /* Windows Settings: a group's heading in Subtitle, then its cards 4 px apart, each titled in Body Strong. */
  .group {
    max-width: 960px;
    margin-top: 32px;
  }
  /* Brought to the top by the sections' buttons, with room above it. */
  .group > h2 {
    margin: 0 0 8px;
    scroll-margin-top: 16px;
  }
  .card {
    padding: 12px 16px;
    border: 1px solid var(--stroke-card);
    border-radius: var(--radius-control);
    background: var(--fill-card);
  }
  .card + .card {
    margin-top: 4px;
  }
  .card :global(h3) {
    margin: 0 0 4px;
  }
  .card :global(p:last-child) {
    margin-bottom: 0;
  }
  /* A list under its name, as Windows Settings' drop-down in a card. */
  .field {
    display: flex;
    flex-direction: column;
    gap: 4px;
    max-width: 320px;
  }
  .combination {
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .setup summary {
    min-height: 20px;
  }
  .setup[open] summary {
    margin-bottom: 12px;
  }
</style>
