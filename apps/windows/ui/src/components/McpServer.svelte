<script lang="ts">
  // Settings › AI apps (docs/specs/mcp.md R1): the local MCP server's switch; while it is on, the sentence that an app
  // the user connects can send what it reads to its own provider, and what to paste into each kind of app, with Copy.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { pillSwitch } from "../lib/pill.ts";
  import { S } from "../lib/strings.ts";

  type McpView = { on: boolean; claudeCode: string; json: string };

  let on = $state<boolean | null>(null);
  let texts = $state<McpView | null>(null);
  let error = $state<string | null>(null);
  let copied = $state<string | null>(null);

  // Saved in the order clicked, as the other switches are; the switch then shows what is saved.
  const saved = pillSwitch(
    async () => {
      texts = await invoke<McpView>("mcp_get");
      return texts.on;
    },
    (next) => invoke("mcp_set", { on: next }),
    (next) => (on = next),
    (e) => (error = e),
  );

  function change(next: boolean) {
    error = null;
    copied = null;
    void saved.change(next);
  }

  async function copy(key: string, text: string) {
    try {
      await navigator.clipboard.writeText(text);
      copied = key;
    } catch (e) {
      error = String(e);
    }
  }

  onMount(() => {
    void saved.refresh();
  });
</script>

<h2>{S.mcpHeading()}</h2>
<label>
  <input
    type="checkbox"
    role="switch"
    aria-describedby="mcp-detail"
    checked={on === true}
    disabled={on === null}
    onchange={(event) => change(event.currentTarget.checked)}
  />
  {S.mcpSwitch()}
</label>
<p class="detail" id="mcp-detail">{S.mcpDetail()}</p>
{#if on === true && texts !== null}
  <p class="warning">{S.mcpProvider()}</p>
  <p>{S.mcpClaudeCode()}</p>
  <div class="paste">
    <code>{texts.claudeCode}</code>
    <button type="button" onclick={() => copy("claudeCode", texts!.claudeCode)}>
      {copied === "claudeCode" ? S.mcpCopied() : S.mcpCopy()}
    </button>
  </div>
  <p>{S.mcpJson()}</p>
  <div class="paste">
    <code>{texts.json}</code>
    <button type="button" onclick={() => copy("json", texts!.json)}>
      {copied === "json" ? S.mcpCopied() : S.mcpCopy()}
    </button>
  </div>
{/if}
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}

<style>
  label {
    display: block;
    margin: 4px 0;
  }
  .detail {
    color: var(--delia-muted);
  }
  .warning {
    margin: 12px 0 8px;
  }
  .error {
    color: var(--delia-coral);
  }
  .paste {
    display: flex;
    align-items: flex-start;
    gap: 8px;
    margin: 4px 0 12px;
  }
  code {
    flex: 1;
    padding: 6px 8px;
    border-radius: 6px;
    background: var(--delia-surface);
    font: 12px/1.4 "Cascadia Mono", Consolas, monospace;
    overflow-wrap: anywhere;
    user-select: all;
  }
  h2 {
    margin: 0 0 12px;
    font-size: 16px;
    font-weight: 600;
  }
</style>
