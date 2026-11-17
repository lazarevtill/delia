<script lang="ts">
  // Settings > Collections (docs/specs/collections.md R1 to R4): the user's collections in their order, each with its
  // name, the summary template its notes start at and the rules that sort a note that becomes ready into it; Add and
  // Delete. Every change is saved at once and read back.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { S } from "../lib/strings.ts";
  import { NO_COLLECTIONS, type CollectionsView, type Rule, keptDraft } from "../lib/collections.ts";
  import { TEMPLATES, type TemplatesView, latestRead, templateName } from "../lib/summary.ts";

  let view = $state<CollectionsView>(NO_COLLECTIONS);
  let own = $state<TemplatesView["templates"]>([]);
  let error = $state<string | null>(null);
  let busy = $state(false);
  let adding = $state("");
  /** What is typed in each collection's name and rules, until it is saved. */
  let names = $state<Record<string, string>>({});
  let rules = $state<Record<string, Rule[]>>({});

  // Only the newest read shows, whichever answers last.
  const read = latestRead(() => invoke<CollectionsView>("collections_get"));
  async function load() {
    try {
      const answer = await read();
      if (answer === null) {
        return;
      }
      // What is typed and not saved stays; a name or rules unchanged since the last read take what is saved now.
      const before = (id: string) => view.collections.find((c) => c.id === id);
      names = Object.fromEntries(answer.collections.map((c) => [c.id, keptDraft(names[c.id], before(c.id)?.name, c.name)]));
      rules = Object.fromEntries(
        answer.collections.map((c) => [
          c.id,
          keptDraft(
            rules[c.id],
            before(c.id)?.rules,
            c.rules.map((r) => ({ ...r })),
          ),
        ]),
      );
      view = answer;
    } catch (e) {
      error = String(e);
    }
  }

  // Only the newest read of the templates shows, whichever answers last.
  const readTemplates = latestRead(() => invoke<TemplatesView>("summary_templates"));
  function loadTemplates() {
    readTemplates().then(
      (answer) => {
        if (answer !== null) {
          own = answer.templates;
        }
      },
      () => {},
    );
  }

  // R4: the template's choice goes at once; one refused shows what is saved again.
  function chooseTemplate(select: HTMLSelectElement, id: string) {
    void change({ kind: "template", id, template: select.value || null }).then(() => {
      select.value = view.collections.find((c) => c.id === id)?.template ?? "";
    });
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
      // The field saved takes what is saved; what is typed in the collection's other fields stays.
      if (typeof change.id === "string") {
        if (change.kind === "rename") {
          delete names[change.id];
        }
        if (change.kind === "rules") {
          delete rules[change.id];
        }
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
    const stops: (() => void)[] = [];
    // A template added, renamed or deleted beside this section is offered at once.
    const listening = [
      listen("collections-changed", () => {
        if (!busy) {
          void load();
        }
      }),
      listen("templates-changed", loadTemplates),
    ];
    void Promise.all(listening).then((unlisten) => {
      if (gone) {
        unlisten.forEach((stop) => stop());
        return;
      }
      stops.push(...unlisten);
      void load();
      loadTemplates();
    });
    return () => {
      gone = true;
      stops.forEach((stop) => stop());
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
          onchange={(event) => chooseTemplate(event.currentTarget, collection.id)}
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
          <select bind:value={rule.kind} aria-label={S.settingsCollectionsRules()} disabled={busy}>
            <option value="title">{S.settingsCollectionsRuleTitle()}</option>
            <option value="person">{S.settingsCollectionsRulePerson()}</option>
          </select>
          <input bind:value={rule.text} readonly={busy} aria-label={S.settingsCollectionsRules()} />
          <button
            type="button"
            aria-disabled={busy}
            onclick={() => {
              // While a save runs, the rules it took stay as they are.
              if (!busy) {
                rules[collection.id] = (rules[collection.id] ?? []).filter((_, i) => i !== index);
              }
            }}
            >{S.settingsCollectionsRuleRemove()}</button
          >
        </div>
      {/each}
      <div class="row">
        <button
          type="button"
          aria-disabled={busy}
          onclick={() => {
            if (!busy) {
              rules[collection.id] = [...(rules[collection.id] ?? []), { kind: "title", text: "" }];
            }
          }}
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
