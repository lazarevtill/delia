<script lang="ts">
  // The main window (design 7.9): a sidebar with every page, all usable during setup (setup R13).
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { onMount } from "svelte";
  import { newest } from "./lib/setup.ts";
  import type { Action, SetupChanged, StepView } from "./lib/setup.ts";
  import { S } from "./lib/strings.ts";
  import Home from "./pages/Home.svelte";
  import Notes from "./pages/Notes.svelte";
  import Settings from "./pages/Settings.svelte";
  import Setup from "./pages/Setup.svelte";

  type Page = "home" | "notes" | "settings" | "setup";
  const PAGES: Page[] = ["home", "notes", "settings", "setup"];
  const COMMAND: Record<Action, string> = { retry: "setup_retry", skip: "setup_skip", runAgain: "setup_rerun" };

  // The page is the URL hash; the shell opens the window on #setup while setup is not complete.
  function pageFromHash(): Page {
    const hash = location.hash.slice(1);
    return PAGES.find((p) => p === hash) ?? "home";
  }

  let page = $state(pageFromHash());
  let shown = $state<SetupChanged | null>(null);
  const steps = $derived(shown?.steps ?? []);

  onMount(() => {
    const onHash = () => (page = pageFromHash());
    window.addEventListener("hashchange", onHash);
    // The window shows the steps only from setup-changed. It listens before asking for the current list, so
    // no change is missed, and that answer only fills in until the first event arrives.
    const listening = listen<SetupChanged>("setup-changed", (event) => (shown = newest(shown, event.payload)));
    listening
      .then(() => invoke<StepView[]>("setup_view"))
      .then((view) => (shown = newest(shown, { seq: 0, steps: view })));
    return () => {
      window.removeEventListener("hashchange", onHash);
      listening.then((stop) => stop());
    };
  });

  // The new list arrives as a setup-changed event; the command's own answer is not shown.
  function onAction(action: Action, id: string) {
    void invoke(COMMAND[action], { id });
  }
</script>

<nav>
  <p class="app">{S.appName()}</p>
  <a href="#home" aria-current={page === "home" ? "page" : undefined}>{S.pageHome()}</a>
  <a href="#notes" aria-current={page === "notes" ? "page" : undefined}>{S.pageNotes()}</a>
  <a href="#settings" aria-current={page === "settings" ? "page" : undefined}>{S.pageSettings()}</a>
  <a href="#setup" aria-current={page === "setup" ? "page" : undefined}>{S.pageSetup()}</a>
</nav>

<main>
  {#if page === "home"}
    <Home {steps} />
  {:else if page === "notes"}
    <Notes />
  {:else if page === "settings"}
    <Settings {steps} {onAction} />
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
