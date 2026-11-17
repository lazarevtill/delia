<script lang="ts">
  // Settings > Summaries (docs/specs/summary.md R12, R13): the engine summaries go to, its address and model, its key,
  // which is saved in Credential Manager and never shown back, and the check that sends the engine one fixed line.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { S } from "../lib/strings.ts";
  import { type EngineView, type EnginesView, engineName, latestRead } from "../lib/summary.ts";

  let view = $state<EnginesView | null>(null);
  let baseUrl = $state("");
  let model = $state("");
  let key = $state("");
  let error = $state<string | null>(null);
  let answer = $state<string | null>(null);
  let busy = $state(false);

  const chosen = $derived<EngineView | undefined>(view?.engines.find((e) => e.id === view?.chosen));

  // The first read and each action's read can overlap; only the latest one is shown.
  const read = latestRead(() => invoke<EnginesView>("summary_engines"));

  // `keepFields` after a refused action: the address and model typed stay, so they can be corrected.
  async function load(keepFields = false) {
    try {
      const answer = await read();
      if (answer === null) {
        return;
      }
      view = answer;
      if (keepFields) {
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
    answer = null;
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
    if (baseUrl !== engine.baseUrl || model !== engine.model) {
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

  function check(engine: EngineView) {
    void act(async () => {
      await saveShown(engine);
      answer = await invoke<string>("summary_check", { id: engine.id });
    });
  }

  onMount(() => {
    void load();
  });
</script>

<h2>{S.summarySettingsHeading()}</h2>
<p class="detail">{S.summarySettingsDetail()}</p>
{#if view !== null}
  <label class="field">
    {S.summaryEngine()}
    <select value={view.chosen ?? ""} onchange={(event) => choose(event.currentTarget)} aria-disabled={busy}>
      <option value="">{S.summaryEngineNone()}</option>
      {#each view.engines as engine (engine.id)}
        <option value={engine.id}>{engineName(engine.id)}</option>
      {/each}
    </select>
  </label>
  {#if chosen}
    {@const engine = chosen}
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
    <div class="row">
      <button type="button" onclick={() => saveKey(engine)} aria-disabled={busy || key.trim() === ""}>
        {S.summaryKeySave()}
      </button>
      {#if engine.keySaved}
        <button type="button" onclick={() => removeKey(engine.id)} aria-disabled={busy}>{S.summaryKeyRemove()}</button>
      {/if}
      <button type="button" onclick={() => check(engine)} aria-disabled={busy}>{S.summaryCheck()}</button>
    </div>
  {/if}
{/if}
{#if answer !== null}
  <p class="detail" role="status">{S.summaryCheckOk(answer)}</p>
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
  .row {
    display: flex;
    gap: 8px;
    flex-wrap: wrap;
    margin: 8px 0;
  }
  .detail {
    color: var(--delia-muted);
  }
  .error {
    color: var(--delia-coral);
  }
  button[aria-disabled="true"],
  select[aria-disabled="true"] {
    opacity: 0.5;
    cursor: default;
  }
</style>
