<script lang="ts" module>
  import { keptForm, sameForm } from "../lib/draft.ts";

  type Form = { id: string | null; name: string; instructions: string };
  const draft = keptForm<Form>();
</script>

<script lang="ts">
  // Settings > Templates (docs/specs/summary.md R19, R20): the built-in templates, the user's own with Edit and Delete,
  // Add template, and the default template the note's picker starts at.
  import { onMount, tick } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { S } from "../lib/strings.ts";
  import { TEMPLATES, type TemplatesView, latestRead, templateName } from "../lib/summary.ts";

  let view = $state<TemplatesView | null>(null);
  let error = $state<string | null>(null);
  let busy = $state(false);
  /** The form: a new template (`null` id) or the user's template being edited; closed when `undefined`. */
  const restored = draft.take();
  let editing = $state<string | null | undefined>(restored === null ? undefined : restored.id);
  let name = $state(restored?.name ?? "");
  let instructions = $state(restored?.instructions ?? "");
  let nameField = $state<HTMLInputElement | null>(null);
  let addButton = $state<HTMLButtonElement | null>(null);
  /** The template whose Delete waits for its confirmation. */
  let deleting = $state<string | null>(null);

  const read = latestRead(() => invoke<TemplatesView>("summary_templates"));

  async function load() {
    try {
      const answer = await read();
      if (answer !== null) {
        view = answer;
        // The template being edited is gone, as its Delete ended after the page that asked was left.
        const id = editing;
        if (typeof id === "string" && !answer.newer && !answer.templates.some((t) => t.id === id)) {
          editing = undefined;
        }
      }
    } catch (e) {
      error = String(e);
    }
  }

  // One action at a time; each reads the templates again, so the page shows what is saved. The form stays open with
  // what was typed when a save is refused, so it can be corrected.
  async function act(action: () => Promise<void>): Promise<boolean> {
    if (busy) {
      return false;
    }
    busy = true;
    error = null;
    let done = false;
    try {
      await action();
      done = true;
    } catch (e) {
      error = String(e);
    } finally {
      await load();
      busy = false;
    }
    return done;
  }

  // While an action runs nothing else opens, so what was typed in the form being saved stays its own.
  // One form at a time: opening another would drop what is typed in this one.
  function open(id: string | null) {
    if (busy || editing !== undefined) {
      return;
    }
    const mine = view?.templates.find((t) => t.id === id);
    editing = id;
    name = mine?.name ?? "";
    instructions = mine?.instructions ?? "";
    deleting = null;
    error = null;
    void tick().then(() => nameField?.focus());
  }

  function close() {
    editing = undefined;
    void tick().then(() => addButton?.focus());
  }

  async function save() {
    const id = editing ?? null;
    const written: Form = { id, name, instructions };
    const done = await act(async () => {
      if (id === null) {
        await invoke<string>("summary_template_add", { name: written.name, instructions: written.instructions });
      } else {
        await invoke("summary_template_edit", written);
      }
    });
    if (done) {
      draft.saved(written);
    }
  }

  function askDelete(id: string) {
    if (!busy) {
      deleting = id;
    }
  }

  async function remove(id: string) {
    if (await act(() => invoke("summary_template_delete", { id }))) {
      deleting = null;
      if (editing === id) {
        editing = undefined;
      }
      void tick().then(() => (addButton ?? nameField)?.focus());
    }
  }

  function chooseDefault(select: HTMLSelectElement) {
    const id = select.value;
    void act(() => invoke("summary_template_default", { id })).then(() => {
      select.value = view?.default ?? select.value;
    });
  }

  onMount(() => {
    // A form that holds just what a save wrote, asked for here or on a page left since, is done.
    const leave = draft.shownOn((written) => {
      if (editing !== undefined && sameForm({ id: editing, name, instructions }, written)) {
        close();
      }
    });
    const stop = listen("templates-changed", () => void load());
    void stop.then(() => load());
    return () => {
      leave();
      draft.keep(editing === undefined ? null : { id: editing, name, instructions });
      void stop.then((unlisten) => unlisten());
    };
  });
</script>

<h3>{S.summaryTemplatesHeading()}</h3>
{#if view !== null}
  {#if view.newer}
    <p class="detail">{S.summaryErrorTemplatesNewer()}</p>
  {:else}
    <label class="field">
      {S.summaryTemplatesDefault()}
      <select value={view.default} onchange={(event) => chooseDefault(event.currentTarget)} aria-disabled={busy}>
        {#each TEMPLATES as t (t)}
          <option value={t}>{templateName(t)}</option>
        {/each}
        {#each view.templates as t (t.id)}
          <option value={t.id}>{t.name}</option>
        {/each}
      </select>
    </label>
    <ul class="templates">
      {#each TEMPLATES as t (t)}
        <li><span class="name">{templateName(t)}</span> <span class="detail">{S.summaryTemplatesBuiltIn()}</span></li>
      {/each}
      {#each view.templates as t (t.id)}
        <li>
          <span class="name">{t.name}</span>
          {#if deleting === t.id}
            <span class="detail">{S.summaryTemplatesDeleteConfirm(t.name)}</span>
            <button type="button" onclick={() => remove(t.id)} aria-disabled={busy}>{S.summaryTemplatesDelete()}</button>
            <button type="button" onclick={() => (deleting = null)}>{S.summaryTemplatesCancel()}</button>
          {:else}
            <button type="button" onclick={() => open(t.id)} aria-disabled={busy || editing !== undefined} aria-label={`${S.summaryTemplatesEdit()} ${t.name}`}>{S.summaryTemplatesEdit()}</button>
            <button type="button" onclick={() => askDelete(t.id)} aria-disabled={busy} aria-label={`${S.summaryTemplatesDelete()} ${t.name}`}>
              {S.summaryTemplatesDelete()}
            </button>
          {/if}
        </li>
      {/each}
    </ul>
    {#if view.templates.length === 0}
      <p class="detail">{S.summaryTemplatesNone()}</p>
    {/if}
    {#if editing === undefined}
      <button type="button" bind:this={addButton} onclick={() => open(null)} aria-disabled={busy}>{S.summaryTemplatesAdd()}</button>
    {:else}
      <form
        class="form"
        onsubmit={(event) => {
          event.preventDefault();
          void save();
        }}
      >
        <label class="field">
          {S.summaryTemplatesName()}
          <input type="text" bind:this={nameField} bind:value={name} readonly={busy} autocomplete="off" />
        </label>
        <label class="field">
          {S.summaryTemplatesInstructions()}
          <textarea bind:value={instructions} readonly={busy} rows="6" aria-describedby="template-hint"></textarea>
        </label>
        <p class="detail" id="template-hint">{S.summaryTemplatesHint()}</p>
        <div class="row">
          <button type="submit" aria-disabled={busy}>{S.summaryTemplatesSave()}</button>
          <button type="button" onclick={close}>{S.summaryTemplatesCancel()}</button>
        </div>
      </form>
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
  .templates {
    list-style: none;
    margin: 8px 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 6px;
  }
  .templates li {
    display: flex;
    align-items: center;
    gap: 8px;
    flex-wrap: wrap;
  }
  .name {
    font-weight: 600;
  }
  textarea {
    font: inherit;
    resize: vertical;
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
