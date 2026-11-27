<script lang="ts">
  // Settings > Calendar (docs/specs/calendar.md R7, R9, R13): one calendar at a time. Its private link, saved in
  // Credential Manager and never shown back but for its host, with Remove link; or the user's own Google client, saved
  // there too and never shown back but for its ID, with Connect, which signs in in the browser, Cancel while the browser
  // has the sign-in, and Disconnect.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import type { CalendarView } from "../lib/calendar.ts";
  import { S } from "../lib/strings.ts";
  import { latestRead } from "../lib/summary.ts";

  let view = $state<CalendarView | null>(null);
  let id = $state("");
  let secret = $state("");
  let link = $state("");
  // A refused action's words; the view's own `error` is the last sign-in's or read's.
  let error = $state<string | null>(null);
  let busy = $state(false);

  // A change's read and an action's read can overlap; only the latest one is shown.
  const read = latestRead(() => invoke<CalendarView>("calendar_get"));

  async function load() {
    try {
      const answer = await read();
      if (answer !== null) {
        view = answer;
      }
    } catch (e) {
      error = String(e);
    }
  }

  // One action at a time; each reads the calendar again, so the page shows what is saved.
  async function act(action: () => Promise<unknown>) {
    if (busy) {
      return;
    }
    busy = true;
    error = null;
    try {
      await action();
    } catch (e) {
      error = String(e);
    } finally {
      await load();
      busy = false;
    }
  }

  // Both fields empty would remove the saved client, which Remove client does on purpose.
  function saveClient() {
    const typed = { id, secret };
    if (typed.id.trim() === "" && typed.secret.trim() === "") {
      return;
    }
    void act(async () => {
      await invoke("calendar_set_client", typed);
      id = "";
      secret = "";
    });
  }

  // The field keeps a refused link, so it can be corrected; a saved one is cleared and never shown again.
  function saveLink() {
    const typed = link;
    if (typed.trim() === "") {
      return;
    }
    void act(async () => {
      await invoke("calendar_set_link", { url: typed });
      link = "";
    });
  }

  function removeClient() {
    void act(() => invoke("calendar_set_client", { id: "", secret: "" }));
  }

  // A revoke still on its way to Google would end the new sign-in's grant too, so Connect waits for it (R9).
  function connect() {
    if (view?.disconnecting) {
      return;
    }
    void act(() => invoke("calendar_connect"));
  }

  // Not an action: Connect holds the page busy until the sign-in it waits for ends.
  function cancel() {
    invoke("calendar_cancel").catch((e) => (error = String(e)));
  }

  function disconnect() {
    void act(() => invoke("calendar_disconnect"));
  }

  onMount(() => {
    let gone = false;
    let stop: (() => void) | null = null;
    // Listening before the first read, so a change between the two is not missed.
    void listen("calendar-changed", () => void load()).then((unlisten) => {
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

<p class="detail">{S.calendarDetail()}</p>
{#if view !== null}
  {#if view.connected && view.linkHost !== null}
    <p role="status">{S.calendarLinkConnected(view.linkHost)}</p>
    <button type="button" onclick={disconnect} aria-disabled={busy}>{S.calendarLinkRemove()}</button>
  {:else if view.connected}
    <p role="status">{S.calendarConnected()}</p>
    {#if view.clientId !== null}
      <p class="detail">{S.calendarClient(view.clientId)}</p>
    {/if}
    <button type="button" onclick={disconnect} aria-disabled={busy}>{S.calendarDisconnect()}</button>
  {:else if view.signingIn}
    <p role="status">{S.calendarSigningIn()}</p>
    <button type="button" onclick={cancel}>{S.calendarCancel()}</button>
  {:else}
    <h3>{S.calendarLinkHeading()}</h3>
    <p>{S.calendarLinkHelp()}</p>
    <label class="field">
      {S.calendarLinkField()}
      <input type="password" bind:value={link} readonly={busy} spellcheck="false" autocomplete="off" />
    </label>
    <button type="button" onclick={saveLink} aria-disabled={busy || link.trim() === ""}>{S.calendarLinkSave()}</button>
    <h3>{S.calendarGoogleHeading()}</h3>
    {#if view.clientId !== null}
      <p class="detail">{S.calendarClient(view.clientId)}</p>
      {#if view.disconnecting}
        <p role="status">{S.calendarDisconnecting()}</p>
      {/if}
      <div class="row">
        <button type="button" onclick={connect} aria-disabled={busy || view.disconnecting}>{S.calendarConnect()}</button>
        <button type="button" onclick={removeClient} aria-disabled={busy}>{S.calendarRemoveClient()}</button>
      </div>
    {:else}
      <p>{S.calendarClientHelp()}</p>
      <label class="field">
        {S.calendarClientId()}
        <input type="text" bind:value={id} readonly={busy} spellcheck="false" autocomplete="off" />
      </label>
      <label class="field">
        {S.calendarClientSecret()}
        <input type="password" bind:value={secret} readonly={busy} spellcheck="false" autocomplete="off" />
      </label>
      <button
        type="button"
        onclick={saveClient}
        aria-disabled={busy || (id.trim() === "" && secret.trim() === "")}
      >
        {S.calendarSaveClient()}
      </button>
    {/if}
  {/if}
  {#if view.error}
    <p class="error" role="alert">{view.error}</p>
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
