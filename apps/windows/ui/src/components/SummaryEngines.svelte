<script lang="ts" module>
  // R13: the check under way, the engine it asked, and how the last one ended, also for a page opened again meanwhile.
  const check = $state<{ engine: string | null; running: boolean; answer: string | null; error: string | null }>({
    engine: null,
    running: false,
    answer: null,
    error: null,
  });
</script>

<script lang="ts">
  // Settings > Summaries (docs/specs/summary.md R12, R13, R25, R26): the engine summaries go to, its address and model,
  // its key, which is saved in Credential Manager and never shown back, the check that sends the engine one fixed line,
  // and whether it writes a ready note's summary and title by itself, which choosing it or saving its address turns on,
  // with where they go named under the engine.
  import { onMount, tick } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { openOnKey } from "../lib/appearance.ts";
  import { S } from "../lib/strings.ts";
  import {
    type EngineView,
    type EnginesView,
    applyAutoChoice,
    autoChoice,
    autoSwitchOn,
    autoDestination,
    displayedKey,
    readKeyStatus,
    engineName,
    hostOf,
    keepsFields,
    latestRead,
    offersKeyPage,
    modelPreview,
    saveEngineFields,
  } from "../lib/summary.ts";

  let view = $state<EnginesView | null>(null);
  let baseUrl = $state("");
  let model = $state("");
  let key = $state("");
  let keyField = $state<HTMLInputElement>();
  let modelField = $state<HTMLInputElement>();
  let error = $state<string | null>(null);
  let saving = $state(false);
  let retrying = $state.raw<EngineView>();

  const chosen = $derived<EngineView | undefined>(view?.engines.find((e) => e.id === view?.chosen));
  const hasKeyDraft = $derived(!!chosen && !chosen.onThisPc && key.trim() !== "");
  // A check can end once another engine is chosen: what it said shows only with the engine it asked.
  const checked = $derived(check.engine === view?.chosen);
  const busy = $derived(saving || (checked && check.running));
  const destination = $derived(chosen ? autoDestination(chosen, baseUrl) : { saved: null, unsaved: null });

  // The key stays in reach. Open the settings for missing fields and paused engines.
  let fields = $state(false);
  // By the engine's id, so a read that changes nothing never opens what the user folded.
  const lacking = $derived(
    chosen && (chosen.baseUrl === "" || (chosen.keyNeeded && !chosen.model.trim()) || (view?.autoPaused ?? null) !== null)
      ? chosen.id
      : null,
  );
  $effect(() => {
    if (lacking !== null) {
      fields = true;
    }
  });

  // The first read and each action's read can overlap; only the latest one is shown.
  const read = latestRead(() => invoke<EnginesView>("summary_engines"));
  const status = (preset: string, baseUrl: string) => invoke<boolean | null>("summary_key_status", { preset, baseUrl });

  // `keepFields` after a refused action: the address and model typed stay, so they can be corrected.
  async function load(keepFields = false) {
    try {
      const answer = await read();
      if (answer === null) {
        return;
      }
      // Typed fields stay only for the engine they were typed for: the first read, and one that shows another engine,
      // fill them whatever asked for the read, a pause heard meanwhile included.
      const keep = keepsFields(view, answer, keepFields);
      if (view?.chosen !== answer.chosen) {
        // A refused choice keeps all drafts. A successful change must never carry the key across.
        key = "";
      }
      view = answer;
      // An unlock prompt may take as long as the user needs. Keep the picker usable.
      if (chosen) void readKeyStatus(chosen, status);
      if (keep) {
        return;
      }
      const engine = answer.engines.find((e) => e.id === answer.chosen);
      baseUrl = engine?.baseUrl ?? "";
      model = engine?.model ?? "";
    } catch (e) {
      error = String(e);
    }
  }

  // Serialize settings writes. A pending fixed-line check holds the server fields still but never the switch.
  async function act(action: () => Promise<void>, refresh: "replace" | "keep" | "switch" = "replace") {
    if (saving || (busy && refresh !== "switch")) return false;
    saving = true;
    error = null;
    if (refresh !== "switch") {
      check.answer = null;
      check.error = null;
    }
    let refused = false;
    try {
      await action();
    } catch (e) {
      error = e instanceof Error ? e.message : String(e);
      refused = true;
    } finally {
      await load(refused || refresh !== "replace");
      saving = false;
    }
    return !refused;
  }

  async function retryKey(button: HTMLButtonElement) {
    const engine = chosen;
    if (!engine || busy || retrying === engine) return;
    const focused = document.activeElement === button;
    const field = keyField;
    retrying = engine;
    await readKeyStatus(engine, status);
    if (retrying === engine) retrying = undefined;
    await tick();
    // When Retry disappears, keep keyboard focus by the updated status unless the user moved on.
    if (focused && chosen === engine && !button.isConnected && document.activeElement === document.body && field?.isConnected) {
      field.focus();
    }
  }

  function choose(select: HTMLSelectElement) {
    // The list shows the saved engine afterwards, also when the choice is not taken (an action waits) or fails.
    const showSaved = () => (select.value = view?.chosen ?? "");
    if (busy) {
      showSaved();
      return;
    }
    const engine = select.value === "" ? null : select.value;
    void act(async () => {
      await invoke("summary_engine_choose", { engine });
      key = ""; // Clear even if reading back the accepted choice fails.
    }).then(showSaved);
  }

  // Saving succeeded even if the check afterwards fails. Never put a saved key back into the field.
  async function saveShown(engine: EngineView) {
    const typed = key;
    if ((await saveEngineFields(engine, baseUrl, model, typed, invoke)) && key === typed) {
      key = "";
    }
  }

  async function openKeyPage(engine: EngineView) {
    if (busy) {
      return;
    }
    error = null;
    check.error = null;
    try {
      await invoke("summary_open_key_page", { id: engine.id });
    } catch (e) {
      error = String(e);
    }
  }

  function useModel(name: string) {
    model = name;
    modelField?.focus();
  }

  function removeKey(id: string) {
    void act(() => invoke("summary_key_clear", { preset: id }), "keep"); // saves no field, so it resets none
  }

  // R25: the switch affects only the saved engine, even halfway through typing a new server address.
  function setAuto(engine: EngineView, input: HTMLInputElement) {
    const on = input.checked;
    const showSaved = () => (input.checked = chosen ? autoSwitchOn(chosen) : false);
    if (saving) {
      showSaved();
      return;
    }
    void act(async () => {
      await invoke("summary_auto_set", autoChoice(engine, on));
      applyAutoChoice(chosen, engine, on);
    }, "switch").then(showSaved);
  }

  async function runCheck(engine: EngineView) {
    if (check.running || busy) return;
    const shown = { id: engine.id, baseUrl, model };
    // Reload the address and its automatic consent after saving, before the network wait.
    const saved = await act(async () => {
      if (!engine.onThisPc && !baseUrl.trim()) throw new Error(S.summaryUrlInvalid());
      await saveShown(engine);
    });
    if (!saved) return;
    check.engine = engine.id;
    check.running = true;
    try {
      check.answer = await invoke<string>("summary_check", shown);
    } catch (e) {
      check.error = e instanceof Error ? e.message : String(e);
    } finally {
      check.running = false;
      void load(true);
    }
  }

  onMount(() => {
    // R26: a pause, or its end, shows at once; the address and model typed and not saved stay.
    const paused = listen("summary-auto-changed", () => void load(true));
    void load();
    return () => void paused.then((unlisten) => unlisten());
  });
</script>

<p class="detail" id="summary-consent">
  {chosen && !chosen.onThisPc && destination.saved !== null ? S.summaryAutoChoice() : S.summarySettingsDetail()}
</p>
{#if view !== null}
  <div class="setting">
    <label for="summary-engine">{S.summaryEngine()}</label>
    <span class="controls">
      <select
        id="summary-engine"
        aria-describedby="summary-consent"
        value={view.chosen ?? ""}
        onkeydown={openOnKey}
        onchange={(event) => choose(event.currentTarget)}
        aria-disabled={busy}
      >
        <option value="">{S.summaryEngineNone()}</option>
        {#each view.engines as engine (engine.id)}
          <option value={engine.id}>{engineName(engine.id)}</option>
        {/each}
      </select>
    </span>
  </div>
  {#if chosen}
    {@const engine = chosen}
    {@const saved = destination.saved}
    <!-- R25: choosing an engine or saving its address turns its switch on, so the host its calls go to without a click
         is named here, where the engine is chosen: the saved address's, with one typed and not saved named as such. -->
    {#if engine.onThisPc}
      <!-- R29: the engine on this PC sends nothing anywhere, and has no address, AI or key to change. -->
      <p class="detail" id="summary-auto-detail">{S.summaryOnThisPc()}</p>
    {:else if saved !== null}
      <p class="detail" id="summary-auto-detail">{engine.auto ? S.summaryAutoSends(saved) : S.summaryAutoManual(saved)}</p>
    {:else}
      <p class="detail" id="summary-auto-detail">{S.summaryAutoMissing()}</p>
    {/if}
    {@const provider = offersKeyPage(engine, baseUrl)}
    {@const preview = modelPreview(engine, baseUrl, model)}
    {@const canSave = !busy && (hasKeyDraft || baseUrl !== engine.baseUrl || model !== engine.model)}
    {@const keyStatus = displayedKey(engine, baseUrl)}
    {#if !engine.onThisPc}
      <details bind:open={fields}>
        <summary>
          <span>
            {S.summaryEngineDetails()}
            {#if !fields && model && !preview.choices.includes(model.trim())}<bdi class="detail">{model}</bdi>{/if}
          </span>
        </summary>
        <label class="field">
          {S.summaryBaseUrl()}
          <input type="url" bind:value={baseUrl} readonly={busy} spellcheck="false" autocomplete="off" />
        </label>
        <label class="field">
          {S.summaryModel()}
          <input type="text" bind:this={modelField} bind:value={model} readonly={busy} spellcheck="false" autocomplete="off" />
        </label>
        {#if provider && engine.suggestedModel && !model.trim() && (!engine.modelOptions || preview.choices.length)}
          {@const suggested = engine.suggestedModel}
          <button type="button" disabled={busy} onclick={() => useModel(suggested)}>
            {S.summaryUseModel(suggested)}
          </button>
        {/if}
        {#if preview.endpoint}
          <p class="detail">{S.summaryEndpoint(preview.endpoint)}</p>
        {/if}
      </details>
      <!-- The draft status and the provider picker change as the address is edited. Keep the fields still. -->
      {#if saved !== null && destination.unsaved !== null}
        <p class="detail">{S.summaryAutoUnsaved(saved, destination.unsaved)}</p>
      {:else if saved !== null && baseUrl !== engine.baseUrl && !hostOf(baseUrl)}
        <p class="detail">{S.summaryAutoDraft(saved)}</p>
      {/if}
      {#if preview.choices.length}
        {@const claude = engine.id === "anthropic"}
        {@const name = model.trim()}
        <div class="field">
          <label for="summary-model-choice">{claude ? S.summaryClaudeOptions() : S.summaryOpenaiOptions()}</label>
          <select
            id="summary-model-choice"
            aria-describedby="summary-model-cost"
            value={name}
            onkeydown={openOnKey}
            disabled={busy}
            onchange={(event) => (model = event.currentTarget.value)}
          >
            {#if !preview.choices.includes(name)}
              <option value={name}>{name ? S.summaryCustomName() : S.summaryChooseModel()}</option>
            {/if}
            {#each preview.choices as choice (choice)}
              <option value={choice}>{choice}</option>
            {/each}
          </select>
          <p class="detail" id="summary-model-cost">{claude ? S.summaryClaudeCost() : S.summaryOpenaiCost()}</p>
          <span class="detail" role="status">{name && name !== engine.model ? S.summaryModelUnsaved() : ""}</span>
        </div>
      {/if}
      {#if !fields && baseUrl !== engine.baseUrl}
        <p class="detail">{S.summaryBaseUrl()} <bdi>{baseUrl}</bdi></p>
      {/if}
      <div class="field">
        <div class="key-label">
          <label for="summary-key">{engine.keyNeeded ? S.summaryKey() : S.summaryKeyOptional()}</label>
          {#if provider}
            <button type="button" onclick={() => openKeyPage(engine)} aria-disabled={busy} aria-describedby="summary-key-cost">
              {S.summaryKeyGet()}
            </button>
          {/if}
        </div>
        <input
          id="summary-key"
          type="password"
          bind:this={keyField}
          bind:value={key}
          readonly={busy}
          spellcheck="false"
          autocomplete="off"
          aria-describedby="summary-key-status"
        />
        <div class="detail key-status">
          <span id="summary-key-status" role="status" class={{ error: keyStatus === "unavailable" && retrying !== engine }}>
            {#if keyStatus === "reading" || retrying === engine}
              {S.summaryKeyReading()}
            {:else}
              {keyStatus === "unavailable" ? S.summaryKeyUnavailable() : keyStatus === "saved" ? S.summaryKeySaved() : S.summaryKeyNone()}
            {/if}
          </span>
          {#if keyStatus === "unavailable"}
            <button type="button" aria-describedby="summary-key-status" onclick={(e) => retryKey(e.currentTarget)} aria-disabled={busy || retrying === engine}>
              {S.setupActionRetry()}
            </button>
          {/if}
        </div>
        {#if provider}
          <span class="detail" id="summary-key-cost">{S.summaryKeyCost()}</span>
        {/if}
      </div>
    {/if}
    <div class="row">
      <button
        type="button"
        onclick={() => runCheck(engine)}
        aria-disabled={busy || check.running}
        aria-describedby={engine.onThisPc ? undefined : "summary-check-detail"}
      >
        {hasKeyDraft ? S.summaryCheckWithKey() : S.summaryCheck()}
      </button>
      {#if !engine.onThisPc}
        <button type="button" onclick={() => canSave && act(() => saveShown(engine))} aria-disabled={!canSave}>
          {hasKeyDraft ? S.summaryKeySave() : S.summarySave()}
        </button>
        {#if keyStatus === "saved"}
          <button type="button" onclick={() => removeKey(engine.id)} aria-disabled={busy}>{S.summaryKeyRemove()}</button>
        {/if}
      {/if}
    </div>
    {#if !engine.onThisPc}
      <p class="detail" id="summary-check-detail">{S.summaryCheckSends()}</p>
    {/if}
    {#if check.running && checked}
      <p class="detail" role="status">{S.summaryChecking()}</p>
    {/if}
    {#if check.answer !== null && checked}
      <p class="detail" role="status">{S.summaryCheckOk(check.answer)}</p>
    {/if}
    {#if check.error && checked}
      <p class="error" role="alert">{check.error}</p>
    {/if}
    <label>
      <input
        type="checkbox"
        role="switch"
        aria-describedby="summary-auto-detail"
        checked={autoSwitchOn(engine)}
        aria-disabled={saving}
        onchange={(event) => setAuto(engine, event.currentTarget)}
      />
      {engine.endpoint === null ? S.summaryAutoAfterSave() : S.summaryAuto()}
    </label>
    {#if engine.auto && view.autoPaused !== null}
      <p class="error" role="status">{S.summaryAutoPaused(view.autoPaused)}</p>
    {/if}
  {/if}
{/if}
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}

<style>
  .field {
    display: flex;
    flex-direction: column;
    gap: 4px;
    margin: 8px 0;
    max-width: 480px;
  }
  .key-label {
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 8px;
    flex-wrap: wrap;
  }
  .key-status {
    display: flex;
    align-items: center;
    gap: 8px;
  }
  .key-status button {
    flex-shrink: 0;
  }
  summary bdi {
    display: block;
  }
  .row {
    display: flex;
    gap: 8px;
    flex-wrap: wrap;
    margin: 8px 0;
  }
  .detail {
    color: var(--delia-muted);
  }
</style>
