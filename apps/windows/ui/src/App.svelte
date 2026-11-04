<script lang="ts">
  // The main window (design 7.9): a sidebar with every page, all usable during setup (setup R13), the recorder
  // status and the note list shared by the Home and Notes pages.
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { onMount } from "svelte";
  import { newest } from "./lib/setup.ts";
  import type { Action, SetupChanged, StepView } from "./lib/setup.ts";
  import type { NoteFile, NoteListItem, NotesChanged, ProgressView, StatusView } from "./lib/note-file.ts";
  import { latest, newerStatus } from "./lib/notes.ts";
  import { S } from "./lib/strings.ts";
  import { followingShown, noteOf, pageOf, withNote } from "./lib/view.ts";
  import Home from "./pages/Home.svelte";
  import Notes from "./pages/Notes.svelte";
  import Settings from "./pages/Settings.svelte";
  import Setup from "./pages/Setup.svelte";

  const COMMAND: Record<Action, string> = { retry: "setup_retry", skip: "setup_skip", runAgain: "setup_rerun" };

  // The page and the selected note live in the URL: a window made again after a close opens at the closed one's URL.
  let page = $state(pageOf(new URL(location.href)));
  let shown = $state<SetupChanged | null>(null);
  const steps = $derived(shown?.steps ?? []);

  let status = $state<StatusView>({
    seq: 0,
    recording: null,
    elapsedMs: 0,
    canRecord: false,
    needs: null,
    sources: [],
    progress: null,
  });
  let list = $state<{ notes: NoteListItem[]; unreadable: number }>({ notes: [], unreadable: 0 });
  let detail = $state<NoteFile | null>(null);
  let progress = $state<ProgressView | null>(null);

  // Commands answer in any order: two changes in a row ask twice, and only the newer answer is shown.
  const askList = latest<{ notes: NoteListItem[]; unreadable: number }>();
  const askDetail = latest<NoteFile | null>();

  async function reloadList() {
    const answer = await askList(() => invoke("notes_list"));
    if (answer !== undefined) {
      list = answer;
    }
  }

  async function openDetail(id: string) {
    const answer = await askDetail(() => invoke("notes_get", { id }));
    if (answer !== undefined) {
      detail = answer;
    }
  }

  // Record's availability follows the models and the meeting language, so it is asked again after a setup change,
  // a note change and a language change (recording R30).
  function refreshStatus() {
    void invoke<StatusView>("notes_status").then((view) => {
      status = newerStatus(status, view);
      // A note resumed at launch reports progress before this page listens: the answer fills in until an event.
      progress ??= view.progress;
    });
  }

  // The note the user picked last: only its changes are asked for again, so a change to the note still shown never
  // overrides the newer pick while that answer is on its way.
  let selected: string | null = noteOf(new URL(location.href));

  function selectNote(id: string) {
    selected = id;
    history.replaceState(null, "", withNote(new URL(location.href), id));
    void openDetail(id);
  }

  onMount(() => {
    const onHistory = () => {
      const url = new URL(location.href);
      page = pageOf(url);
      const next = followingShown(url, selected);
      if (next !== null) {
        history.replaceState(null, "", next);
      }
    };
    window.addEventListener("hashchange", onHistory);
    window.addEventListener("popstate", onHistory);
    // Every listener is up before its first ask, so no change is missed; the asks only fill in until the
    // first event arrives.
    const unlistens = [
      listen<SetupChanged>("setup-changed", (event) => {
        shown = newest(shown, event.payload);
        refreshStatus();
      }),
      listen<NotesChanged>("notes-changed", (event) => {
        void reloadList();
        if (selected === event.payload.id) {
          void openDetail(event.payload.id);
        }
        refreshStatus();
      }),
      listen<ProgressView>("notes-progress", (event) => (progress = event.payload)),
      listen<StatusView>("recorder-status", (event) => (status = newerStatus(status, event.payload))),
    ];
    void Promise.all(unlistens).then(() => {
      void invoke<StepView[]>("setup_view").then((view) => {
        if (view) {
          shown = newest(shown, { seq: 0, steps: view });
        }
      });
      void reloadList();
      refreshStatus();
      if (selected !== null) {
        void openDetail(selected);
      }
    });
    return () => {
      window.removeEventListener("hashchange", onHistory);
      window.removeEventListener("popstate", onHistory);
      for (const stop of unlistens) {
        void stop.then((unlisten) => unlisten());
      }
    };
  });

  // The new list arrives as a setup-changed event; the command's own answer is not shown.
  function onAction(action: Action, id: string) {
    void invoke(COMMAND[action], { id });
  }
</script>

<nav aria-label={S.navLabel()}>
  <p class="app">{S.appName()}</p>
  <a href="#home" data-page="home" aria-current={page === "home" ? "page" : undefined}>{S.pageHome()}</a>
  <a href="#notes" data-page="notes" aria-current={page === "notes" ? "page" : undefined}>{S.pageNotes()}</a>
  <a href="#settings" data-page="settings" aria-current={page === "settings" ? "page" : undefined}>{S.pageSettings()}</a>
  <a href="#setup" data-page="setup" aria-current={page === "setup" ? "page" : undefined}>{S.pageSetup()}</a>
</nav>

<main>
  {#if page === "home"}
    <Home {steps} {status} />
  {:else if page === "notes"}
    <Notes {status} {list} bind:detail {progress} onSelect={selectNote} />
  {:else if page === "settings"}
    <Settings {steps} {onAction} onLanguageChanged={refreshStatus} />
  {:else}
    <Setup {steps} {onAction} />
  {/if}
</main>

<style>
  :global(body) {
    margin: 0;
    display: flex;
    height: 100vh;
    background: var(--delia-bg);
    color: var(--delia-text);
    font: 14px/1.5 "Segoe UI Variable Text", "Segoe UI", system-ui, sans-serif;
  }
  :global(h1) {
    margin: 0 0 16px;
    font-size: 24px;
    font-weight: 600;
  }
  :global(a) {
    color: inherit;
  }
  nav {
    display: flex;
    flex-direction: column;
    gap: 2px;
    width: 200px;
    padding: 16px 8px;
    background: var(--delia-surface);
  }
  .app {
    margin: 0 12px 16px;
    font-size: 18px;
    font-weight: 600;
  }
  nav a {
    padding: 8px 12px;
    border-left: 3px solid transparent;
    border-radius: 4px;
    text-decoration: none;
  }
  nav a:hover {
    background: var(--delia-bg);
  }
  nav a[aria-current="page"] {
    border-image: linear-gradient(to bottom, var(--delia-coral), var(--delia-peach)) 1;
    background: var(--delia-bg);
    font-weight: 600;
  }
  main {
    flex: 1;
    overflow: auto;
    padding: 24px 32px;
  }
</style>
