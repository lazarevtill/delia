<script lang="ts" module>
  // R13: the check under way and how the last one ended, also for a page opened again meanwhile.
  const check = $state<{ running: boolean; answer: string | null; error: string | null }>({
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
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { openOnKey } from "../lib/appearance.ts";
  import { S } from "../lib/strings.ts";
  import {
    type EngineView,
    type EnginesView,
    autoDestination,
    engineName,
    keepsFields,
    latestRead,
  } from "../lib/summary.ts";

  let view = $state<EnginesView | null>(null);
  let baseUrl = $state("");
  let model = $state("");
  let key = $state("");
  let error = $state<string | null>(null);
  let busy = $state(false);

  const chosen = $derived<EngineView | undefined>(view?.engines.find((e) => e.id === view?.chosen));
  // R25: the switch's sentence names the host of the address shown, which the switch saves first.
  // R25: where ready calls go without a click is the saved address's host; one typed and not saved is named as such.
  const destination = $derived(chosen ? autoDestination(chosen, baseUrl) : { sends: null, unsaved: null });

  // The first read and each action's read can overlap; only the latest one is shown.
  const read = latestRead(() => invoke<EnginesView>("summary_engines"));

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
      view = answer;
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

  // One action at a time; each shows its own result and reads the engines again, so the page shows what is saved.
  async function act(action: () => Promise<void>, keepFields = false) {
    if (busy) {
      return;
    }
    busy = true;
    error = null;
    check.answer = null;
    check.error = null;
    let refused = false;
    try {
      await action();
    } catch (e) {
      error = String(e);
      refused = true;
    } finally {
      await load(refused || keepFields); // the fields stay read-only until then, so the reload replaces nothing typed
      busy = false;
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
    key = ""; // a key typed for one engine is never saved for, or sent to, another
    void act(() => invoke("summary_engine_choose", { engine })).then(showSaved);
  }

  function saveEngine(id: string) {
    void act(() => invoke("summary_engine_edit", { id, baseUrl, model }));
  }

  // Save key and Check act on the address and model the page shows: those are saved first when they were changed,
  // so a key is never bound to, or sent to, a host other than the one on screen (R12).
  async function saveShown(engine: EngineView) {
    if (!engine.onThisPc && (baseUrl !== engine.baseUrl || model !== engine.model)) {
      await invoke("summary_engine_edit", { id: engine.id, baseUrl, model });
    }
  }

  // An empty field never saves: an empty key would remove the saved one, which Remove key does on purpose.
  function saveKey(engine: EngineView) {
    const typed = key; // what was typed at the click, whatever happens to the field while the address saves
    if (typed.trim() === "") {
      return;
    }
    void act(async () => {
      await saveShown(engine);
      await invoke("summary_key_set", { preset: engine.id, key: typed });
      key = "";
    });
  }

  function removeKey(id: string) {
    void act(() => invoke("summary_key_clear", { preset: id }), true); // saves no field, so it resets none
  }

  // R25: the choice is saved for the host of the address shown; the switch then shows what is saved, also when the
  // change is refused.
  function setAuto(engine: EngineView, input: HTMLInputElement) {
    const on = input.checked;
    const showSaved = () => (input.checked = chosen?.auto ?? false);
    if (busy) {
      showSaved();
      return;
    }
    // The address and model shown are saved with the switch in one save, so one typed as it is turned off never turns
    // it on for that address meanwhile (R25).
    // R29: the engine on this PC has no address or AI to save with it.
    const shown = engine.onThisPc ? {} : { baseUrl, model };
    void act(() => invoke("summary_auto_set", { id: engine.id, on, ...shown })).then(showSaved);
  }

  function runCheck(engine: EngineView) {
    if (check.running || busy) {
      return;
    }
    void act(async () => {
      check.running = true;
      try {
        await saveShown(engine);
        check.answer = await invoke<string>("summary_check", { id: engine.id });
      } catch (e) {
        check.error = String(e);
        throw e; // so an address typed and refused stays
      } finally {
        check.running = false;
      }
    });
  }

  onMount(() => {
    // R26: a pause, or its end, shows at once; the address and model typed and not saved stay.
    const paused = listen("summary-auto-changed", () => void load(true));
    void load();
    return () => void paused.then((unlisten) => unlisten());
  });
</script>

<p class="detail">{S.summarySettingsDetail()}</p>
{#if view !== null}
  <label class="field">
    {S.summaryEngine()}
    <select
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
  </label>
  {#if chosen}
    {@const engine = chosen}
    {@const sends = destination.sends}
    <!-- R25: choosing an engine or saving its address turns its switch on, so the host its calls go to without a click
         is named here, where the engine is chosen: the saved address's, with one typed and not saved named as such. -->
    {#if engine.onThisPc}
      <!-- R29: the engine on this PC sends nothing anywhere, and has no address, AI or key to change. -->
      <p class="detail" id="summary-auto-detail">{S.summaryOnThisPc()}</p>
    {:else if sends !== null}
      <p class="detail" id="summary-auto-detail">{S.summaryAutoSends(sends)}</p>
      {#if destination.unsaved !== null}
        <p class="detail">{S.summaryAutoUnsaved(sends, destination.unsaved)}</p>
      {/if}
    {/if}
    {#if !engine.onThisPc}
    <label class="field">
      {S.summaryBaseUrl()}
      <input type="url" bind:value={baseUrl} readonly={busy} spellcheck="false" autocomplete="off" />
    </label>
    <label class="field">
      {S.summaryModel()}
      <input type="text" bind:value={model} readonly={busy} spellcheck="false" autocomplete="off" />
    </label>
    <button type="button" onclick={() => saveEngine(engine.id)} aria-disabled={busy}>{S.summarySave()}</button>
    {#if engine.endpoint}
      <p class="detail">{S.summaryEndpoint(engine.endpoint)}</p>
    {/if}
    <label class="field">
      {S.summaryKey()}
      <input type="password" bind:value={key} readonly={busy} spellcheck="false" autocomplete="off" />
    </label>
    <p class="detail">{engine.keySaved ? S.summaryKeySaved() : S.summaryKeyNone()}</p>
    {/if}
    <div class="row">
      {#if !engine.onThisPc}
        <button type="button" onclick={() => saveKey(engine)} aria-disabled={busy || key.trim() === ""}>
          {S.summaryKeySave()}
        </button>
        {#if engine.keySaved}
          <button type="button" onclick={() => removeKey(engine.id)} aria-disabled={busy}>{S.summaryKeyRemove()}</button>
        {/if}
      {/if}
      <button type="button" onclick={() => runCheck(engine)} aria-disabled={busy || check.running}>{S.summaryCheck()}</button>
    </div>
    <label>
      <input
        type="checkbox"
        role="switch"
        aria-describedby={sends !== null ? "summary-auto-detail" : undefined}
        checked={engine.auto}
        aria-disabled={busy}
        onchange={(event) => setAuto(engine, event.currentTarget)}
      />
      {S.summaryAuto()}
    </label>
    {#if engine.auto && view.autoPaused !== null}
      <p class="error" role="status">{S.summaryAutoPaused(view.autoPaused)}</p>
    {/if}
  {/if}
{/if}
<!-- R13: a check can take minutes, as a server or this PC loads its model. -->
{#if check.running}
  <p class="detail" role="status">{S.summaryChecking()}</p>
{/if}
{#if check.answer !== null}
  <p class="detail" role="status">{S.summaryCheckOk(check.answer)}</p>
{/if}
{#if check.error ?? error}
  <p class="error" role="alert">{check.error ?? error}</p>
{/if}

<style>
  .field {
    display: flex;
    flex-direction: column;
    gap: 4px;
    margin: 8px 0;
    max-width: 480px;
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
