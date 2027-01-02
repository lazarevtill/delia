<script module lang="ts">
  // One queue and one set of row outcomes for this window, including across navigation and language changes.
  import { invoke } from "@tauri-apps/api/core";
  import { assistantSetup, setupState, type Connected, type McpView } from "../lib/ai-apps.ts";
  import { clipboardTurn } from "../lib/copy.ts";

  const state = $state(setupState());
  const actions = assistantSetup(state, {
    read: () => invoke<McpView>("mcp_get"),
    save: (on) => invoke<void>("mcp_set", { on }),
    connect: (id, choose, replace) => invoke<Connected>("mcp_connect", { id, choose, replace }),
    write: (text) => navigator.clipboard.writeText(text),
    clipboardTurn,
  });
</script>

<script lang="ts">
  // Connect AI assistants (docs/specs/mcp.md R1). Opening the page only reads the saved setting and installed apps.
  import { onMount, tick } from "svelte";
  import { appName, canReplace, manualSetup, setupButtons, setupHint, setupMessage } from "../lib/ai-apps.ts";
  import { S } from "../lib/strings.ts";

  onMount(() => { void actions.refresh(); });
  const switchDetails = $derived([
    "mcp-detail", "mcp-provider", "mcp-revoke",
    state.error && "mcp-error",
    state.known && state.restartRequired && "mcp-restart",
    state.known && !state.restartRequired && !state.helperReady && "mcp-missing",
  ].filter(Boolean).join(" "));

  // A message can appear just below the window. Reveal it without stealing focus or
  // pulling someone who scrolled away or moved to another action back to this row.
  async function showResult(event: Event, work: Promise<unknown>) {
    const control = event.currentTarget as HTMLElement;
    const before = document.activeElement;
    const row = control.closest("li");
    const page = document.getElementById("mcp-detail");
    await work;
    await tick();
    if (!page?.isConnected) return;
    const lostFocus = before === control && document.activeElement === document.body &&
      (!control.isConnected || control.matches(":disabled"));
    if (!row?.isConnected) {
      // A failed read can replace the whole list. Retry and Off also go away on success.
      if (lostFocus) {
        const next = document.getElementById("mcp-retry") ?? document.querySelector<HTMLElement>("#mcp-access:enabled") ??
          document.getElementById("mcp-restart") ?? document.getElementById("mcp-missing");
        next?.focus();
      }
      return;
    }
    if (!lostFocus && document.activeElement !== before) return;
    if (lostFocus) row.querySelector<HTMLButtonElement>(".row button")?.focus({ preventScroll: true });
    const bounds = row.getBoundingClientRect();
    if (bounds.top < innerHeight && bounds.bottom > 0) {
      const result = state.error ? document.getElementById("mcp-error") : row;
      result?.scrollIntoView({ block: "nearest", inline: "nearest" });
    }
  }
</script>

{#if state.known || state.on === true || !state.error}
  <label>
    <input
      id="mcp-access"
      type="checkbox"
      role="switch"
      aria-describedby={switchDetails}
      checked={state.on === true}
      disabled={state.restartRequired || state.on === null || (!state.on && !state.helperReady)}
      onchange={(event) => showResult(event, actions.change(event.currentTarget.checked))}
    />
    <span>
      {S.mcpSwitch()}
      <span role="status">
        {#if state.known && state.saving === 0}
          <span class="access-status">{state.on ? S.mcpAccessOn() : S.mcpAccessOff()}</span>
        {/if}
      </span>
    </span>
  </label>
{/if}
<p id="mcp-detail">{S.mcpReadOnlyScope()}</p>
<p id="mcp-provider">{S.mcpProvider()}</p>
<p id="mcp-revoke">{S.mcpRevokeDetail()}</p>
{#if state.error}
  <p class="error" role="alert" id="mcp-error">{state.error}</p>
  {#if !state.known}
    <button type="button" id="mcp-retry" onclick={(event) => showResult(event, actions.refresh())}>{S.setupActionRetry()}</button>
    {#if !state.restartRequired && state.on !== true}
      <button type="button" id="mcp-revoke-access" onclick={(event) => showResult(event, actions.change(false))}>{S.mcpRevoke()}</button>
    {/if}
  {/if}
{/if}
{#if state.known && state.restartRequired}
  <p class="error" role="alert" tabindex="-1" id="mcp-restart">{S.mcpSettingsRestart()}</p>
{:else if state.known && !state.helperReady}
  <p class="error" role="alert" tabindex="-1" id="mcp-missing">{S.mcpHelperMissing()}</p>
{:else if state.helperReady}
  <div class="heading">
    <h2 id="mcp-apps">{S.mcpHeading()}</h2>
    {#if state.on !== true}
      <p id="mcp-enables">{S.mcpSetupEnablesAccess()}</p>
    {/if}
  </div>
  <ul class="apps" aria-labelledby="mcp-apps">
    {#each state.rows as row (row.id)}
      {@const name = appName(row.id)}
      {@const action = state.running[row.id]}
      {@const outcome = state.outcomes[row.id]}
      {@const removed = state.removed[row.id]}
      {@const message = setupMessage(row, action, outcome)}
      {@const detail = state.on === true ? undefined : "mcp-enables"}
      {@const fallback = !action && state.on && state.known ? manualSetup(row, outcome) : undefined}
      {@const recovery = outcome === "notFound" || outcome === "existing" || outcome === "failed" || outcome === "slow" || outcome === "removed"}
      {@const other = row.id === "other-mcp"}
      {@const plugin = row.id === "chatgpt-desktop"}
      {@const hint = setupHint(row)}
      {@const hintId = plugin ? "mcp-plugin" : other ? "mcp-other" : row.kind === "prompt" ? "mcp-draft" : "mcp-" + row.id}
      {@const description = hint ? (detail ? detail + " " + hintId : hintId) : detail}
      {@const buttons = setupButtons(row)}
      <li>
        <div class="row" aria-busy={!!action}>
          <span class="name">{name}{#if row.found}<span class="detected">{row.kind === "command" || row.kind === "terminal" ? S.mcpCommandFound() : S.mcpDetected()}</span>{/if}</span>
          <div class="actions">
            {#snippet copyButton()}
              <button
                type="button"
                aria-label={buttons.copy.label}
                aria-describedby={description}
                title={detail ? S.mcpSetupEnablesAccess() : undefined}
                aria-disabled={!!action}
                onclick={(event) => showResult(event, actions.copy(row))}>{buttons.copy.title}</button
              >
            {/snippet}
            {#if row.kind === "terminal" && row.entry}
              <button
                type="button"
                aria-label={S.mcpCopyEntryLabel(name)}
                aria-describedby={detail}
                title={detail ? S.mcpSetupEnablesAccess() : undefined}
                aria-disabled={!!action}
                onclick={(event) => showResult(event, actions.copy(row, true))}>{S.mcpCopyEntry()}</button
              >
            {/if}
            {#if row.id === "vscode"}{@render copyButton()}{/if}
            {#if buttons.connect}
              <button
                type="button"
                aria-label={buttons.connect.label}
                aria-describedby={row.id === "codex" ? detail : description}
                title={detail ? S.mcpSetupEnablesAccess() : undefined}
                aria-disabled={!!action}
                onclick={(event) => showResult(event, actions.connect(row))}>{buttons.connect.title}</button
              >
            {/if}
            {#if row.id !== "vscode"}{@render copyButton()}{/if}
          </div>
        </div>
        {#if hint}<p class="line" id={hintId}>{hint}</p>{/if}
        <div id={"status-" + row.id} role="status" aria-atomic="true">
          {#if message}<p class="line">{message}</p>{/if}
          {#if removed && (outcome !== "removed" || action)}
            <p class="line">{S.mcpRemoved(name)}</p>
          {/if}
          {#if !action && (recovery || fallback) && state.on && state.known && state.saving === 0}
            <span class="access-status">{S.mcpAccessOn()}</span>
          {/if}
        </div>
        {#if fallback}
          <textarea
            readonly
            spellcheck="false"
            rows="3"
            aria-label={S.mcpSetupText(name)}
            value={fallback.text}
            onfocus={(event) => event.currentTarget.select()}
          ></textarea>
          <p class="line">{fallback.hint}</p>
        {/if}
        {#if canReplace(row, outcome) && !removed}
          {#if outcome === "failed"}<p id={"replace-" + row.id}>{S.mcpReplaceWarning()}</p>{/if}
          <button
            type="button"
            aria-label={S.mcpReplaceLabel(name)}
            aria-describedby={(outcome === "existing" ? "status-" : "replace-") + row.id}
            aria-disabled={!!action}
            onclick={(event) => showResult(event, actions.connect(row, false, true))}>{S.mcpReplace()}</button
          >
        {/if}
        {#if row.kind === "command" && (recovery || removed)}
          <button
            type="button"
            aria-label={S.mcpChooseLabel(name)}
            aria-describedby={detail}
            aria-disabled={!!action}
            onclick={(event) => showResult(event, actions.connect(row, true))}>{S.mcpChoose()}</button
          >
        {:else if row.kind === "prompt" && row.entry && outcome}
          <button
            type="button"
            aria-label={S.mcpCopyEntryLabel(name)}
            aria-disabled={!!action}
            onclick={(event) => showResult(event, actions.copy(row, true))}>{S.mcpCopyEntry()}</button
          >
        {/if}
      </li>
    {/each}
  </ul>
{/if}

<style>
  label {
    display: flex;
    justify-content: space-between;
    align-items: center;
    gap: 12px;
    font-weight: 600;
    margin-bottom: 6px;
  }
  label input {
    flex: none;
  }
  .access-status {
    display: block;
    font-weight: 400;
    color: var(--delia-muted);
  }
  p { margin: 0 0 4px; }
  #mcp-revoke, .line { color: var(--delia-muted); }
  .heading {
    display: flex;
    flex-wrap: wrap;
    align-items: baseline;
    gap: 4px 12px;
    margin: 14px 0 8px;
  }
  .heading h2, .heading p { margin: 0; }
  .apps { list-style: none; margin: 0; padding: 0; }
  /* The current action keeps focus during setup. Leave its status outside the busy group. */
  .apps button[aria-disabled="true"] { cursor: progress; }
  @media (forced-colors: none) {
    .apps button[aria-disabled="true"] { color: var(--delia-muted); }
  }
  li { padding: 8px 0; border-top: 1px solid var(--stroke-divider); }
  li:last-child { padding-bottom: 0; }
  .row, .actions, .name {
    display: flex;
    flex-wrap: wrap;
    gap: 4px 8px;
    align-items: center;
  }
  .name { flex: 1 1 auto; font-weight: 600; }
  .detected { font-weight: 400; color: var(--delia-muted); }
  .line { margin-top: 6px; }
  textarea { display: block; width: 100%; }
  @media (max-height: 500px) {
    .heading { margin: 8px 0 4px; }
    .heading h2 { font: inherit; font-weight: 600; }
  }
</style>
