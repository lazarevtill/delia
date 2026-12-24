<script lang="ts">
  // Settings' first lines: the version (docs/specs/setup.md R25) and, in a build that updates itself, where its update
  // is, Check for updates, Restart to update and the switch (docs/specs/updates.md R1, R4, R5).
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { onMount } from "svelte";
  import { pillSwitch } from "../lib/pill.ts";
  import { checking, phaseText, type UpdateView } from "../lib/update.ts";
  import { S } from "../lib/strings.ts";
  import { version } from "../lib/version.ts";

  let view = $state<UpdateView | null>(null);
  let auto = $state<boolean | null>(null);
  let error = $state<string | null>(null);
  const read = async () => (view = await invoke<UpdateView>("update_get"));
  const saved = pillSwitch(
    () => read().then((answer) => answer.auto),
    (on) => invoke("update_auto_set", { on }),
    (on) => (auto = on),
    (e) => (error = e),
  );

  onMount(() => {
    const heard = listen("update-changed", () => void read());
    void heard.then(() => saved.refresh());
    return () => void heard.then((stop) => stop());
  });

  function restart() {
    error = null;
    invoke("update_install").catch((e: unknown) => (error = String(e)));
  }
</script>

<p class="version">{S.appName()} {version}</p>
{#if view?.available}
  {@const phase = view.phase}
  <div class="updates">
    <p role="status">{phaseText(phase)}</p>
    <div class="row">
      {#if phase.kind === "ready"}
        <button type="button" class="primary" onclick={restart}>{S.updateRestart()}</button>
      {/if}
      <button
        type="button"
        aria-disabled={checking(phase)}
        onclick={() => !checking(phase) && void invoke("update_check")}>{S.updateCheck()}</button
      >
      <label>
        <input
          type="checkbox"
          role="switch"
          checked={auto === true}
          disabled={auto === null}
          onchange={(event) => {
            error = null;
            void saved.change(event.currentTarget.checked);
          }}
        />
        {S.updateAuto()}
      </label>
    </div>
    {#if error !== null}
      <p class="error" role="alert">{error}</p>
    {/if}
  </div>
{/if}

<style>
  .version {
    margin: 0 0 16px;
    color: var(--delia-muted);
    user-select: text;
  }
  .updates {
    margin: -8px 0 16px;
  }
  .updates p {
    margin: 0 0 8px;
  }
  /* Kept in the accessibility tree while empty, so what it says next is announced. */
  .updates p:empty {
    margin: 0;
  }
  .row {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 16px;
  }
</style>
