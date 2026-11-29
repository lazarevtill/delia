<script module lang="ts">
  // The apps whose Connect runs, and each row's line, kept while the window lives, so a Settings page made again, as
  // after a new language, shows a Connect still running and then what it did; the shell refuses a second one beside
  // it in any case.
  const running = $state<Record<string, boolean>>({});
  // What each row's last Connect or Copy did, worded when shown, so the line follows the language Delia shows.
  const outcomes = $state<Record<string, Connected | "copied" | undefined>>({});
</script>

<script lang="ts">
  // Settings › AI apps (docs/specs/mcp.md R1): the local MCP server's switch, the sentence that an app the user
  // connects can send what it reads to its own provider, and a row for each AI app, the ones found on this PC first:
  // Connect runs the app's own command or opens its install link, Choose… names its program when it was not found,
  // and Copy gives what to paste into it. Connect and Copy turn the switch on first.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { pillSwitch } from "../lib/pill.ts";
  import { appName, connectedLine, pasteLine, type AppRow, type Connected, type McpView } from "../lib/ai-apps.ts";
  import { clipboardTurn } from "../lib/copy.ts";
  import { S } from "../lib/strings.ts";

  let on = $state<boolean | null>(null);
  let rows = $state<AppRow[]>([]);
  let error = $state<string | null>(null);

  // Saved in the order clicked, as the other switches are; the switch then shows what is saved.
  const saved = pillSwitch(
    async () => {
      const view = await invoke<McpView>("mcp_get");
      rows = view.rows;
      return view.on;
    },
    (next) => invoke("mcp_set", { on: next }),
    (next) => (on = next),
    (e) => (error = e),
  );

  function change(next: boolean) {
    error = null;
    void saved.change(next);
  }

  async function connect(row: AppRow, choose: boolean) {
    if (running[row.id]) {
      return;
    }
    running[row.id] = true;
    error = null;
    outcomes[row.id] = undefined;
    try {
      // Turned on as a click on the switch does, in its order, so a later Off revokes it; a failed save stops here.
      if (await saved.change(true)) {
        const connected = await invoke<Connected>("mcp_connect", { id: row.id, choose });
        outcomes[row.id] = connected;
      }
    } catch (e) {
      error = String(e);
    } finally {
      running[row.id] = false;
    }
  }

  // Turned on first, as Connect does; nothing is copied unless that was saved.
  async function copy(row: AppRow) {
    error = null;
    // Its turn at the clipboard starts at the click, so a later copy anywhere wins (note R27).
    const current = clipboardTurn();
    try {
      if ((await saved.change(true)) && current()) {
        await navigator.clipboard.writeText(row.copy);
        outcomes[row.id] = "copied";
      }
    } catch (e) {
      error = String(e);
    }
  }

  onMount(() => {
    void saved.refresh();
  });
</script>

<h3>{S.mcpHeading()}</h3>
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
<p class="warning">{S.mcpProvider()}</p>
<ul class="apps">
  {#each rows as row (row.id)}
    {@const name = appName(row.id)}
    {@const outcome = outcomes[row.id]}
    {@const line =
      outcome === undefined
        ? null
        : outcome === "copied"
          ? { text: `${S.mcpCopied()}. ${pasteLine(row)}`, choose: false }
          : connectedLine(row, outcome)}
    <li>
      <div class="row">
        <span class="name">{name}</span>
        {#if row.kind !== "copy"}
          <button
            type="button"
            aria-label={S.mcpConnectLabel(name)}
            aria-disabled={running[row.id] === true}
            onclick={() => connect(row, false)}>{S.mcpConnect()}</button
          >
        {/if}
        <button type="button" aria-label={S.mcpCopyLabel(name)} onclick={() => copy(row)}>{S.mcpCopy()}</button>
      </div>
      {#if row.kind === "copy"}
        <ol class="steps">
          <li>{S.mcpClaudeStep1()}</li>
          <li>{S.mcpClaudeStep2()}</li>
          <li>{S.mcpClaudeStep3()}</li>
          <li>{S.mcpClaudeStep4()}</li>
        </ol>
      {/if}
      {#if line}
        <p class="line" role="status">
          {line.text}
          {#if line.choose}
            <button
              type="button"
              aria-label={S.mcpChooseLabel(name)}
              aria-disabled={running[row.id] === true}
              onclick={() => connect(row, true)}>{S.mcpChoose()}</button
            >
          {/if}
        </p>
      {/if}
    </li>
  {/each}
</ul>
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}

<style>
  .apps {
    list-style: none;
    margin: 8px 0 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
  }
  /* Named in Body Strong, as People is. */
  .name {
    flex: 1 1 auto;
    font-weight: 600;
  }
  .steps {
    margin: 4px 0 0;
    padding-left: 20px;
  }
  .line {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
    margin: 4px 0 0;
    color: var(--delia-muted);
  }
</style>
