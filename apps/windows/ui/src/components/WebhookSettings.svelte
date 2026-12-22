<script lang="ts">
  // Settings > Webhook (docs/specs/webhook.md R1, R3): the address, kept in Credential Manager and never shown back,
  // only its host; the format; Test, which sends one fixed line; and Remove.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { S } from "../lib/strings.ts";

  type WebhookView = { host: string | null; format: "json" | "slack"; revision: number };

  let view = $state<WebhookView | null>(null);
  let url = $state("");
  let format = $state<"json" | "slack">("json");
  let error = $state<string | null>(null);
  let done = $state<string | null>(null);
  let busy = $state(false);

  // The address typed and the format picked are not saved yet: Test would answer for the ones saved before.
  const unsaved = $derived(view !== null && (url.trim() !== "" || format !== view.format));

  // `keepFormat` after a refused action: the format picked stays with the address typed, to be saved together.
  async function load(keepFormat = false) {
    try {
      view = await invoke<WebhookView>("webhook_get");
      if (!keepFormat) {
        format = view.format;
      }
    } catch (e) {
      error = String(e);
    }
  }

  // One action at a time; each reads the webhook again, so the page shows what is saved.
  async function act(action: () => Promise<void>, success: string | null = null) {
    if (busy) {
      return;
    }
    busy = true;
    error = null;
    done = null;
    let refused = false;
    try {
      await action();
      done = success;
    } catch (e) {
      error = String(e);
      refused = true;
    } finally {
      await load(refused);
      busy = false;
    }
  }

  function save() {
    const typed = url;
    void act(async () => {
      await invoke("webhook_set", { url: typed, format });
      url = "";
    });
  }

  onMount(() => {
    void load();
  });
</script>

<h3>{S.settingsWebhook()}</h3>
<p class="detail">{S.settingsWebhookDetail()}</p>
{#if view !== null}
  <p class="detail">{view.host === null ? S.settingsWebhookNone() : S.settingsWebhookSaved(view.host)}</p>
  <label class="field">
    {S.settingsWebhookUrl()}
    <input type="password" bind:value={url} readonly={busy} spellcheck="false" autocomplete="off" />
  </label>
  <label class="field">
    {S.settingsWebhookFormat()}
    <select bind:value={format} aria-disabled={busy}>
      <option value="json">{S.settingsWebhookJson()}</option>
      <option value="slack">{S.settingsWebhookSlack()}</option>
    </select>
  </label>
  <div class="row">
    <button type="button" onclick={save} aria-disabled={busy}>{S.settingsWebhookSave()}</button>
    {#if view.host !== null}
      <button
        type="button"
        onclick={() => {
          if (!unsaved) {
            void act(() => invoke("webhook_test"), S.settingsWebhookTested());
          }
        }}
        aria-disabled={busy || unsaved}
      >
        {S.settingsWebhookTest()}
      </button>
      <button type="button" onclick={() => act(() => invoke("webhook_clear"))} aria-disabled={busy}>
        {S.settingsWebhookRemove()}
      </button>
    {/if}
  </div>
{/if}
{#if done}
  <p class="detail" role="status">{done}</p>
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
</style>
