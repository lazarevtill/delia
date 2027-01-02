<svelte:options runes />

<script lang="ts">
  import { onMount } from "svelte";
  import McpServer from "../components/McpServer.svelte";
  import { S } from "../lib/strings.ts";
  import { openSettingsAt } from "./Settings.svelte";

  let heading: HTMLHeadingElement;
  onMount(() => heading.focus({ preventScroll: true }));
</script>

<div class="assistants">
  <h1 bind:this={heading} tabindex="-1">{S.mcpOpenAssistants()}</h1>
  <p>
    {S.mcpAssistantsIntro()} <span>{S.mcpSeparateSummaryEngine()}</span>
    <a
      href="#settings"
      id="assistant-summary-settings"
      onclick={(event) => {
        event.preventDefault();
        openSettingsAt("settings-summaries");
      }}>{S.mcpSummarySettings()}</a
    >
  </p>
  <div class="card"><McpServer /></div>
</div>

<style>
  .assistants {
    max-width: 860px;
  }
  .card {
    padding: 12px 16px;
    border: 1px solid var(--stroke-card);
    border-radius: var(--radius-control);
    background: var(--fill-card);
  }
  h1 { margin-bottom: 6px; }
  p { margin-bottom: 12px; }
  span { color: var(--delia-muted); }
</style>
