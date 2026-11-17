<script lang="ts">
  // Settings > Collections (docs/specs/collections.md R1 to R4): the user's collections in their order, each with its
  // name, the summary template its notes start at and the rules that sort a note that becomes ready into it; Add and
  // Delete. Every change is saved at once and read back.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { S } from "../lib/strings.ts";
  import { NO_COLLECTIONS, type CollectionsView, type Rule } from "../lib/collections.ts";
  import { TEMPLATES, type TemplatesView, templateName } from "../lib/summary.ts";

  let view = $state<CollectionsView>(NO_COLLECTIONS);
  let own = $state<TemplatesView["templates"]>([]);
  let error = $state<string | null>(null);
  let busy = $state(false);
  let adding = $state("");
  /** What is typed in each collection's name and rules, until it is saved. */
  let names = $state<Record<string, string>>({});
  let rules = $state<Record<string, Rule[]>>({});

  async function load() {
    try {
      view = await invoke<CollectionsView>("collections_get");
      names = Object.fromEntries(view.collections.map((c) => [c.id, c.name]));
      rules = Object.fromEntries(view.collections.map((c) => [c.id, c.rules.map((r) => ({ ...r }))]));
    } catch (e) {
      error = String(e);
    }
    invoke<TemplatesView>("summary_templates").then(
      (answer) => (own = answer.templates),
      () => {},
    );
  }

  // One change at a time; each reads the collections again, so the page shows what is saved.
  async function change(change: Record<string, unknown>) {
    if (busy) {
      return;
    }
    busy = true;
    error = null;
    try {
      await invoke("collections_change", { change });
      if (change.kind === "add") {
        adding = "";
      }
    } catch (e) {
      error = String(e);
    } finally {
      await load();
      busy = false;
    }
  }

  onMount(() => {
    let gone = false;
    let stop: (() => void) | null = null;
    void listen("collections-changed", () => {
      if (!busy) {
        void load();
      }
    }).then((unlisten) => {
      if (gone) {
        unlisten();
        return;
      }
      stop = unlisten;
      void load();
    });
    return () => {
      gone = true;
      stop?.();
    };
  });
</script>

<h2>{S.settingsCollections()}</h2>
<p class="detail">{S.settingsCollectionsDetail()}</p>
{#if view.newer}
  <p class="error" role="alert">{S.collectionsErrorNewer()}</p>
{:else}
  {#if view.collections.length === 0}
    <p class="detail">{S.settingsCollectionsNone()}</p>
  {/if}
  {#each view.collections as collection (collection.id)}
    <fieldset class="collection">
      <legend>{collection.name}</legend>
      <div class="row">
        <label class="field">
          {S.settingsCollectionsName()}
          <input bind:value={names[collection.id]} readonly={busy} />
        </label>
        <button
          type="button"
          aria-disabled={busy}
          onclick={() => change({ kind: "rename", id: collection.id, name: names[collection.id] ?? "" })}
          >{S.settingsCollectionsRename()}</button
        >
        <button type="button" aria-disabled={busy} onclick={() => change({ kind: "delete", id: collection.id })}
          >{S.settingsCollectionsDelete()}</button
        >
      </div>
      <label class="field">
        {S.settingsCollectionsTemplate()}
        <select
          value={collection.template ?? ""}
          aria-disabled={busy}
          onchange={(event) =>
            change({ kind: "template", id: collection.id, template: event.currentTarget.value || null })}
        >
          <option value="">{S.settingsCollectionsTemplateDefault()}</option>
          {#each [...TEMPLATES, ...own.map((t) => t.id)] as id (id)}
            <option value={id}>{templateName(id, own)}</option>
          {/each}
        </select>
      </label>
      <p class="label">{S.settingsCollectionsRules()}</p>
      {#each rules[collection.id] ?? [] as rule, index (index)}
        <div class="row">
          <select bind:value={rule.kind} aria-label={S.settingsCollectionsRules()} aria-disabled={busy}>
            <option value="title">{S.settingsCollectionsRuleTitle()}</option>
            <option value="person">{S.settingsCollectionsRulePerson()}</option>
          </select>
          <input bind:value={rule.text} readonly={busy} aria-label={S.settingsCollectionsRules()} />
          <button
            type="button"
            aria-disabled={busy}
            onclick={() => (rules[collection.id] = (rules[collection.id] ?? []).filter((_, i) => i !== index))}
            >{S.settingsCollectionsRuleRemove()}</button
          >
        </div>
      {/each}
      <div class="row">
        <button
          type="button"
          aria-disabled={busy}
          onclick={() => (rules[collection.id] = [...(rules[collection.id] ?? []), { kind: "title", text: "" }])}
          >{S.settingsCollectionsRuleAdd()}</button
        >
        <button
          type="button"
          aria-disabled={busy}
          onclick={() => change({ kind: "rules", id: collection.id, rules: rules[collection.id] ?? [] })}
          >{S.settingsCollectionsRulesSave()}</button
        >
      </div>
    </fieldset>
  {/each}
  <div class="row">
    <label class="field">
      {S.settingsCollectionsName()}
      <input bind:value={adding} readonly={busy} />
    </label>
    <button type="button" aria-disabled={busy} onclick={() => change({ kind: "add", name: adding })}
      >{S.settingsCollectionsAdd()}</button
    >
  </div>
{/if}
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}

<style>
  .collection {
    border: 1px solid var(--delia-surface);
    border-radius: 8px;
    margin: 8px 0;
    padding: 8px 12px;
    max-width: 560px;
  }
  .field {
    display: flex;
    flex-direction: column;
    gap: 4px;
    margin: 6px 0;
  }
  .row {
    display: flex;
    gap: 8px;
    flex-wrap: wrap;
    align-items: end;
    margin: 6px 0;
  }
  .detail,
  .label {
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
