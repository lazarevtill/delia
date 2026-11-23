<script lang="ts">
  // A ready note's Send to webhook (docs/specs/webhook.md R4): shown while an address is saved, naming its host and
  // what goes before the click; nothing is sent without it.
  import { onMount } from "svelte";
  import { invoke } from "@tauri-apps/api/core";
  import { S } from "../lib/strings.ts";
  import { myNotes } from "./MyNotes.svelte";
  import { peopleQueue } from "./People.svelte";
  import { editsSaved } from "../lib/edits.ts";

  let { id }: { id: string } = $props();

  type WebhookView = { host: string | null; format: "json" | "slack"; revision: number };

  let view = $state<WebhookView | null>(null);
  let busy = $state(false);
  let sent = $state(false);
  let error = $state<string | null>(null);

  async function send() {
    if (busy || view === null) {
      return;
    }
    // What goes is what the page shows now: a webhook changed in Settings meanwhile sends nothing, and another note
    // opened meanwhile is not the one sent.
    const shown = view.revision;
    const note = id;
    busy = true;
    sent = false;
    error = null;
    try {
      // What goes is what is saved: My notes typed a moment ago, people changes still saving and the note's own changes
      // (note R18 to R20) go first, the note's as they are at the click.
      const edits = editsSaved(note);
      if (!(await myNotes.saved(note))) {
        throw S.notesMyNotesUnsaved();
      }
      if (!(await peopleQueue.saved(note))) {
        throw S.peopleUnsaved();
      }
      if (!(await edits)) {
        throw S.noteChangeFailed();
      }
      await invoke("notes_webhook", { id: note, revision: shown });
      sent = true;
    } catch (e) {
      error = String(e);
      load();
    } finally {
      busy = false;
    }
  }

  function load() {
    invoke<WebhookView>("webhook_get").then(
      (answer) => (view = answer),
      () => {},
    );
  }

  onMount(load);
</script>

{#if view !== null && view.host !== null}
  <div class="webhook">
    <button type="button" onclick={send} aria-disabled={busy}>{S.notesWebhook()}</button>
    <p class="detail">
      {view.format === "slack" ? S.notesWebhookSendsSlack(view.host) : S.notesWebhookSends(view.host)}
    </p>
    {#if sent}
      <p class="detail" role="status">{S.notesWebhookSent()}</p>
    {/if}
    {#if error}
      <p class="error" role="alert">{error}</p>
    {/if}
  </div>
{/if}

<style>
  .webhook {
    margin: 12px 0;
  }
  .detail {
    color: var(--delia-muted);
    margin: 4px 0;
  }
</style>
