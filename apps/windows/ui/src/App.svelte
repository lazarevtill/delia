<script lang="ts">
  // The main window (design 7.9): a sidebar with the search (search R3), every page, Setup only until setup completes,
  // all usable during setup (setup R13), and the collections (collections R5); the recorder status, the note list and
  // the collections shared by the pages.
  import { invoke } from "@tauri-apps/api/core";
  import { listen, TauriEvent } from "@tauri-apps/api/event";
  import { getCurrentWindow } from "@tauri-apps/api/window";
  import { onMount, tick } from "svelte";
  import { MediaQuery } from "svelte/reactivity";
  import { NO_COLLECTIONS, counts, keptFilter, type CollectionsView } from "./lib/collections.ts";
  import { latestRead } from "./lib/summary.ts";
  import { COMPLETE_AT_LAUNCH, newest } from "./lib/setup.ts";
  import type { Action, SetupChanged, StepView } from "./lib/setup.ts";
  import type { Line, NoteFile, NoteListItem, NotesChanged, NotesLine, ProgressView, StatusView } from "./lib/note-file.ts";
  import { activity, latest, newerStatus, recordingElsewhere, withLive } from "./lib/notes.ts";
  import type { Loss } from "./lib/notes.ts";
  import { followPermissions } from "./lib/permissions.ts";
  import { S } from "./lib/strings.ts";
  import { changesUnseen } from "./lib/changes.ts";
  import type { UpdateView } from "./lib/update.ts";
  import { version } from "./lib/version.ts";
  import { WINDOW, windowCommand, windowKey } from "./lib/shortcuts.ts";
  import { followingShown, noteOf, pageOf, sidebar, withNote } from "./lib/view.ts";
  import type { Page } from "./lib/view.ts";
  import { showOnOpen } from "./components/NoteDetail.svelte";
  import Home from "./pages/Home.svelte";
  import Meetings from "./pages/Meetings.svelte";
  import Notes, { askNewNote, notesListAlone, showNotesList } from "./pages/Notes.svelte";
  import Assistants from "./pages/Assistants.svelte";
  import Settings from "./pages/Settings.svelte";
  import Setup from "./pages/Setup.svelte";
  import SidebarSearch from "./components/SidebarSearch.svelte";
  import DeleteNotice, { deleting } from "./components/DeleteNotice.svelte";

  const COMMAND: Record<Action, string> = {
    retry: "setup_retry",
    skip: "setup_skip",
    runAgain: "setup_rerun",
    openMicSettings: "permissions_open_settings",
  };
  const TITLE: Record<Page, () => string> = {
    home: S.pageHome,
    meetings: S.pageMeetings,
    notes: S.pageNotes,
    assistants: S.mcpOpenAssistants,
    settings: S.pageSettings,
    setup: S.pageSetup,
  };
  // Each page's glyph in Segoe Fluent Icons: Home, Calendar, QuickNote, Link, Setting and CheckList.
  const ICON: Record<Page, string> = {
    home: "\uE80F",
    meetings: "\uE787",
    notes: "\uE70B",
    assistants: "\uE71B",
    settings: "\uE713",
    setup: "\uE9D5",
  };

  // Windows' navigation view in a narrow window: the pane is a strip of icons, and its button, or the search taking the
  // focus, opens it over the page until a page is picked, Esc, or a press or the focus elsewhere.
  const strip = new MediaQuery("max-width: 800px");
  let paneOpen = $state(false);
  let pane = $state<HTMLElement>();
  let toggle = $state<HTMLButtonElement>();
  // The strip hides what the pane showed, so its button takes the focus.
  function closePane() {
    paneOpen = false;
    toggle?.focus();
  }
  /** The Settings page, the sidebar opened over a narrow window's page closed first. */
  function openSettings() {
    if (paneOpen) {
      closePane();
    }
    location.hash = "#settings";
  }
  function leavePane(event: Event) {
    if (!pane?.contains(event.target as Node)) {
      paneOpen = false;
    }
  }

  // The page and the selected note live in the URL: a window made again after a close opens at the closed one's URL.
  let page = $state(pageOf(new URL(location.href)));
  let shown = $state<SetupChanged | null>(null);
  const steps = $derived(shown?.steps ?? []);

  let status = $state<StatusView>({
    seq: 0,
    recording: null,
    elapsedMs: 0,
    paused: false,
    sources: [],
    progress: null,
  });
  // Both answers are replaced as a whole, even for live lines (withLive). No field-by-field
  // subscriptions on thousands of saved lines when the user opens or plays a long recording.
  let list = $state.raw<{ notes: NoteListItem[]; unreadable: number }>({ notes: [], unreadable: 0 });
  // Whether `list` holds an answer of `notes_list` yet: before the first, no note is not "no note at all" (note R7).
  let listLoaded = $state(false);
  let detail = $state.raw<NoteFile | null>(null);
  // Note R17: the list and the note as the pages show them, without the notes deleted, also while their notice shows.
  const shownList = $derived({ notes: list.notes.filter((n) => !deleting.hidden.has(n.id)), unreadable: list.unreadable });
  const shownDetail = $derived(detail !== null && deleting.hidden.has(detail.id) ? null : detail);
  // Recording R32: whether the shown note's audio is still in its folder, asked with the note.
  let audioKept = $state(false);
  // Recording R31: whether any of its audio is left, as a file Delete audio could not move.
  let audioLeft = $state(false);
  // Note R25: why the shown note's recording stopped by itself, asked with the note.
  let stopped = $state<string | null>(null);
  // Note R29: where the shown note's recording lost sound, asked with the note; null when that is not known.
  let losses = $state<Loss[] | null>(null);
  let progress = $state<ProgressView | null>(null);
  // Note R24: the sidebar's line of what is transcribed, from the list and the last report; its text holds no time.
  const busy = $derived(activity(list.notes, progress, steps));
  // Recording R46: the recording, named at the sidebar's foot on every page but the one showing its note.
  const recordingFoot = $derived(recordingElsewhere(status, page, notesListAlone() ? null : (shownDetail?.id ?? null)));
  // An elapsed-time update changes the button, but only a new recording or a new list needs a title lookup.
  const recordingId = $derived(status.recording);
  const recordingTitle = $derived(recordingId === null ? undefined : list.notes.find((note) => note.id === recordingId)?.title);
  // Setup R20: microphone access is off in Windows' privacy settings, as the last check found it.
  let micDenied = $state(false);

  // Updates R4: the version downloaded and ready to install, offered at the sidebar's foot.
  let update = $state<string | null>(null);
  let updateError = $state<string | null>(null);
  async function readUpdate() {
    const { phase } = await invoke<UpdateView>("update_get");
    update = phase.kind === "ready" ? phase.version : null;
  }
  function restartToUpdate() {
    updateError = null;
    invoke("update_install").catch((e: unknown) => (updateError = String(e)));
  }

  // Updates R6: what this version changed, offered at the sidebar's foot until Settings has shown it.
  let news = $state(changesUnseen(version, COMPLETE_AT_LAUNCH));
  $effect(() => {
    if (page === "settings") {
      news = false;
    }
  });

  // Collections R5: the user's collections, for the sidebar and the Notes list, and the Notes list's collection filter
  // ("" for every note), which the sidebar's collections set; it goes when the window leaves Notes, as the other
  // filters do. Their counts come from the note list the window already has.
  let collections = $state<CollectionsView>(NO_COLLECTIONS);
  let collection = $state("");
  const counted = $derived(counts(shownList.notes, collections));
  const askCollections = latestRead(() => invoke<CollectionsView>("collections_get"));
  async function readCollections() {
    try {
      const answer = await askCollections();
      if (answer !== null) {
        collections = answer;
        collection = keptFilter(answer, collection);
      }
    } catch {
      // The sidebar and the list show no collection; Settings says why they cannot be read.
    }
  }

  // Collections R5: Add collection in the sidebar, with the name typed while it is open (null while closed).
  let adding = $state<string | null>(null);
  let addError = $state<string | null>(null);
  let addBusy = false;
  // Each opening of the form: an answer that comes after its form was closed changes nothing.
  let addOpened = 0;
  let addBox = $state<HTMLInputElement>();
  let addButton = $state<HTMLButtonElement>();
  function openAdd() {
    addOpened++;
    adding = "";
    addError = null;
    void tick().then(() => addBox?.focus());
  }
  function closeAdd() {
    adding = null;
    addError = null;
    void tick().then(() => addButton?.focus());
  }
  async function addCollection() {
    if (addBusy || adding === null) {
      return;
    }
    const mine = addOpened;
    addBusy = true;
    try {
      await invoke("collections_change", { change: { kind: "add", name: adding } });
      if (mine === addOpened && adding !== null) {
        closeAdd();
      }
    } catch (e) {
      if (mine === addOpened && adding !== null) {
        addError = String(e);
      }
    } finally {
      addBusy = false;
    }
  }

  // Search R3: the question the sidebar's Ask about this puts in Home's Ask; nothing is sent until Ask is clicked.
  let question = $state<{ text: string } | null>(null);
  function askAbout(text: string) {
    question = { text };
    location.hash = "#home";
  }

  // Commands answer in any order: two changes in a row ask twice, and only the newer answer is shown.
  const askList = latest<{ notes: NoteListItem[]; unreadable: number }>();
  const askDetail = latest<[NoteFile | null, boolean, string | null, boolean, Loss[] | null]>();

  async function reloadList() {
    const answer = await askList(() => invoke("notes_list"));
    if (answer !== undefined) {
      list = answer;
      listLoaded = true;
    }
  }

  async function openDetail(id: string) {
    const answer = await askDetail(() =>
      Promise.all([
        invoke<NoteFile | null>("notes_get", { id }),
        invoke<boolean>("notes_audio_kept", { id }),
        invoke<string | null>("notes_stopped", { id }),
        invoke<boolean>("notes_audio_left", { id }),
        invoke<Loss[] | null>("notes_losses", { id }),
      ]),
    );
    if (answer !== undefined) {
      const [note, ...rest] = answer;
      // A live line told while the answer was on its way may be missing from it.
      detail = note !== null && note.id === live.id ? withLive(note, live.lines) : note;
      [audioKept, stopped, audioLeft, losses] = rest;
    }
  }

  // Recording R34: the live lines told of the note selected while it records, each joining it without reading it again.
  let live: { id: string | null; lines: Line[] } = { id: null, lines: [] };

  function liveLine({ id, line }: NotesLine) {
    if (id !== selected) {
      return;
    }
    if (live.id !== id) {
      live = { id, lines: [] };
    }
    live.lines.push(line);
    if (detail?.id === id) {
      detail = withLive(detail, [line]);
    }
  }

  // The recorder's status, asked at launch and after a note change; `recorder-status` events keep it current.
  function refreshStatus() {
    void invoke<StatusView>("notes_status").then((view) => {
      status = newerStatus(status, view);
      // A note resumed at launch reports progress before this page listens: the answer fills in until an event.
      progress ??= view.progress;
    });
  }

  // The note the user picked last: only its changes are asked for again, so a change to the note still shown never
  // overrides the newer pick while that answer is on its way.
  let selected = $state<string | null>(noteOf(new URL(location.href)));

  function selectNote(id: string) {
    selected = id;
    showOnOpen(null);
    history.replaceState(null, "", withNote(new URL(location.href), id));
    void openDetail(id);
  }

  // A note opened from elsewhere, as a click in the list and the sidebar's search (search R3): Open last note in the
  // tray (recording R37), Home's Recent notes (note R22) and a source of an answer on Home, at its moment when it has
  // one (ask R8). Its title takes the focus once it shows.
  function openNote(id: string, ms: number | null = null, rename = false) {
    selectNote(id);
    showOnOpen({ note: id, ms, rename });
    location.hash = "#notes";
    // From Home scrolled down to Recent notes: Notes opens at its top, the note's heading in view.
    void tick().then(() => document.querySelector("main")?.scrollTo({ top: 0 }));
  }

  onMount(() => {
    const onHistory = () => {
      const url = new URL(location.href);
      const before = page;
      page = pageOf(url);
      if (page !== before) {
        // Every page shares one scroller: the next one opens at its top, before it scrolls to a place of its own.
        document.querySelector("main")?.scrollTo({ top: 0 });
      }
      if (page !== "notes") {
        collection = "";
      }
      if (page !== "home") {
        question = null;
      }
      const next = followingShown(url, selected);
      if (next !== null) {
        history.replaceState(null, "", next);
      }
    };
    window.addEventListener("hashchange", onHistory);
    window.addEventListener("popstate", onHistory);
    // Setup R20: checked when the window starts and each time it gets the focus, as after Windows Settings: the page's
    // focus event and Windows' activation of the window, which a shown window can get without the page's. No timer.
    const stopPermissions = followPermissions(
      () => invoke<boolean>("permissions_check"),
      (heard) => {
        window.addEventListener("focus", heard);
        const activated = getCurrentWindow().listen(TauriEvent.WINDOW_FOCUS, heard);
        return () => {
          window.removeEventListener("focus", heard);
          void activated.then((stop) => stop());
        };
      },
      (denied) => (micDenied = denied),
    );
    // Every listener is up before its first ask, so no change is missed; the asks only fill in until the
    // first event arrives.
    const unlistens = [
      listen<SetupChanged>("setup-changed", (event) => {
        shown = newest(shown, event.payload);
      }),
      listen<NotesChanged>("notes-changed", (event) => {
        void reloadList();
        if (selected === event.payload.id) {
          void openDetail(event.payload.id);
        }
        refreshStatus();
      }),
      listen<NotesLine>("notes-line", (event) => liveLine(event.payload)),
      listen<ProgressView>("notes-progress", (event) => (progress = event.payload)),
      listen<StatusView>("recorder-status", (event) => (status = newerStatus(status, event.payload))),
      // Import R5: a file dropped on any page is imported on Notes, which says how it goes.
      listen<{ importing: string | null }>("import-changed", (event) => {
        if (event.payload.importing !== null) {
          location.hash = "#notes";
        }
      }),
      listen<NotesChanged>("open-note", (event) => openNote(event.payload.id)),
      // Calendar R12: a heads-up of meetings starting together opens Home, where each has its Record.
      listen("open-home", () => (location.hash = "#home")),
      listen("collections-changed", () => void readCollections()),
      listen("update-changed", () => void readUpdate()),
    ];
    void Promise.all(unlistens).then(() => {
      void invoke<StepView[]>("setup_view").then((view) => {
        if (view) {
          shown = newest(shown, { seq: 0, steps: view });
        }
      });
      void reloadList();
      void readCollections();
      void readUpdate();
      refreshStatus();
      if (selected !== null) {
        void openDetail(selected);
      }
    });
    return () => {
      window.removeEventListener("hashchange", onHistory);
      window.removeEventListener("popstate", onHistory);
      stopPermissions();
      for (const stop of unlistens) {
        void stop.then((unlisten) => unlisten());
      }
    };
  });

  // Shortcuts R7: Ctrl+, opens Settings from any page. A window shortcut never does what WebView2 would with its keys:
  // Ctrl+R reloads the page there. Ctrl+R and Ctrl+E act in the Record control and Notes, Ctrl+K in the sidebar's search.
  function onKey(event: KeyboardEvent) {
    // Repeats too: a held Ctrl+R runs once and never reaches WebView2's reload.
    if (windowKey(event) !== null) {
      event.preventDefault();
    }
    const command = windowCommand(event);
    if (command === "settings") {
      openSettings();
    } else if (command === "newNote") {
      askNewNote();
      location.hash = "#notes";
    }
  }

  // The new list arrives as a setup-changed event; the command's own answer is not shown.
  function onAction(action: Action, id: string) {
    void invoke(COMMAND[action], { id });
  }
</script>

<svelte:head><meta name="description" content={S.appDescription()} /></svelte:head>
<svelte:window onkeydown={onKey} onpointerdown={leavePane} onfocusin={leavePane} />

<!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
<nav
  aria-label={S.navLabel()}
  class={{ open: paneOpen }}
  bind:this={pane}
  onfocusin={(event) => {
    if (event.target instanceof HTMLInputElement) {
      paneOpen = true;
    }
  }}
  onclick={(event) => {
    if (paneOpen && (event.target as Element).closest("a") !== null) {
      closePane();
    }
  }}
  onkeydown={(event) => {
    if (event.key === "Escape" && !event.defaultPrevented && paneOpen) {
      closePane();
    }
  }}
>
  {#if strip.current}
    <button
      type="button"
      class="toggle subtle"
      bind:this={toggle}
      aria-label={S.navLabel()}
      title={S.navLabel()}
      aria-expanded={paneOpen}
      onclick={() => (paneOpen = !paneOpen)}><span class="icon" aria-hidden="true">&#xE700;</span></button
    >
  {/if}
  <SidebarSearch list={shownList} onopen={openNote} onask={askAbout} />
  <!-- What scrolls when the window is too low for it, between the search and the pane's foot. -->
  <div class="items">
    {#each sidebar(steps, COMPLETE_AT_LAUNCH) as item (item)}
      <!-- Notes is every note: a collection chosen below is its own item (collections R5), which the strip of icons
           does not show. -->
      <a
        href="#{item}"
        data-page={item}
        aria-current={page === item && (item !== "notes" || collection === "" || (strip.current && !paneOpen)) ? "page" : undefined}
        title={strip.current && !paneOpen ? TITLE[item]() : item === "settings" ? WINDOW.settings.text : undefined}
        aria-keyshortcuts={item === "settings" ? WINDOW.settings.aria : undefined}
        onclick={() => {
          if (item === "notes") {
            collection = "";
            showNotesList();
          }
        }}
      >
        <span class="icon" aria-hidden="true">{ICON[item]}</span>
        {TITLE[item]()}
      </a>
    {/each}
    <!-- Collections R5: each collection with how many of the listed notes it holds, opening Notes filtered to it, and
         Add collection, which names a new one in place. -->
    <section class="collections" aria-labelledby="sidebar-collections">
      <h2 id="sidebar-collections">{S.settingsCollections()}</h2>
      <ul>
        {#each collections.collections as item (item.id)}
          <li>
            <a
              href="#notes"
              data-collection={item.id}
              title={S.settingsCollectionsItem(item.name, String(counted[item.id]))}
              aria-current={page === "notes" && collection === item.id ? "page" : undefined}
              onclick={() => {
                collection = item.id;
                showNotesList();
              }}
            >
              <span class="icon" aria-hidden="true">&#xE8B7;</span>
              <span class="name">{item.name}</span>
              <span class="count"><span class="unseen">{S.pageNotes()}</span>{counted[item.id]}</span>
            </a>
          </li>
        {/each}
      </ul>
      {#if adding === null}
        <button
          type="button"
          class="add"
          bind:this={addButton}
          onclick={openAdd}
        >
          <span class="icon" aria-hidden="true">&#xE710;</span>
          {S.settingsCollectionsAdd()}
        </button>
      {:else}
        <form
          class="adding"
          onsubmit={(event) => {
            event.preventDefault();
            void addCollection();
          }}
        >
          <input
            bind:this={addBox}
            bind:value={adding}
            aria-label={S.settingsCollectionsName()}
            placeholder={S.settingsCollectionsName()}
            onkeydown={(event) => {
              if (event.key === "Escape") {
                event.preventDefault();
                closeAdd();
              }
            }}
          />
          <div class="row">
            <button type="submit" class="primary">{S.settingsCollectionsAdd()}</button>
            <button type="button" onclick={closeAdd}>{S.noteCancel()}</button>
          </div>
          {#if addError !== null}
            <p class="error" role="alert">{addError}</p>
          {/if}
        </form>
      {/if}
    </section>
  </div>
  <!-- Recording R46: the recording, at the pane's foot, opening its note; its time is no live region, so it is read only
       when the button is. -->
  {#if recordingFoot !== null}
    {@const { id, text } = recordingFoot}
    <button
      type="button"
      class={["recording", { paused: status.paused }]}
      title={recordingTitle ? text + "\n" + recordingTitle : text}
      aria-describedby={recordingTitle ? "recording-note-title" : undefined}
      onclick={() => openNote(id)}
    >
      <span class="dot" aria-hidden="true"></span>{text}
      {#if recordingTitle}<span id="recording-note-title" hidden>{recordingTitle}</span>{/if}
    </button>
  {/if}
  <!-- Note R24: at the pane's foot, opening the note it names; not a live region, so no stage is read out by itself. -->
  {#if busy !== null}
    {@const { note, text } = busy}
    <button type="button" class="activity" title={note.title} onclick={() => openNote(note.id)}>{text}</button>
  {/if}
  <!-- Updates R4: quiet, and only once the update is ready. -->
  {#if update !== null}
    <button type="button" class="activity" title={S.updateReady(update)} onclick={restartToUpdate}>{S.updateRestart()}</button>
    {#if updateError !== null}
      <p class="error" role="alert">{updateError}</p>
    {/if}
  {/if}
  <!-- Updates R6 -->
  {#if news}
    <button type="button" class="activity" onclick={openSettings}>{S.updateNewsIn(version)}</button>
  {/if}
</nav>

<main>
  {#if page === "home"}
    <Home {steps} {status} {micDenied} list={shownList} {progress} {question} onopen={openNote} />
  {:else if page === "meetings"}
    <Meetings {status} list={shownList} onopen={openNote} />
  {:else if page === "notes"}
    <Notes
      {status}
      list={shownList}
      {listLoaded}
      detail={shownDetail}
      picked={selected}
      {audioKept}
      {audioLeft}
      {stopped}
      {losses}
      {progress}
      {steps}
      {micDenied}
      {collections}
      bind:collection
      {onAction}
      onSelect={selectNote}
    />
  {:else if page === "assistants"}
    <Assistants />
  {:else if page === "settings"}
    <Settings {steps} {micDenied} {onAction} />
  {:else}
    <Setup {steps} {micDenied} {onAction} />
  {/if}
</main>
<DeleteNotice titleOf={(id) => list.notes.find((n) => n.id === id)?.title ?? ""} />

<style>
  :global(body) {
    display: flex;
    height: 100vh;
  }
  /* Windows 11's navigation view: the pane on the window's base, the page on a raised layer with a rounded corner. */
  nav {
    position: relative;
    display: flex;
    flex-direction: column;
    gap: 4px;
    box-sizing: border-box;
    flex: none;
    width: max-content;
    min-width: 220px;
    min-height: 0;
    padding: 12px 4px;
  }
  /* 3 px around the items, so the scrolling never clips their focus ring. */
  .items {
    position: relative;
    display: flex;
    flex-direction: column;
    gap: 4px;
    min-height: 0;
    margin: -3px;
    padding: 3px;
    overflow: hidden auto;
    scrollbar-width: thin;
  }
  /* The pages' names set the pane's width, each on one line in every language; what else it holds takes that width. */
  nav > :global(:not(.items)),
  .collections {
    contain: inline-size;
  }
  /* NavigationViewItem: a 16 px glyph and the name, 12 px apart. */
  nav a {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: 36px;
    padding: 0 12px 0 16px;
    border-radius: var(--radius-control);
    text-decoration: none;
  }
  .items > a {
    white-space: nowrap;
  }
  nav a:hover {
    background: var(--fill-subtle-hover);
  }
  nav a:active {
    background: var(--fill-subtle-pressed);
    color: var(--delia-muted);
  }
  /* The collections: a header in Caption type, then the items. */
  .collections {
    display: flex;
    flex-direction: column;
    gap: 4px;
    margin-top: 12px;
  }
  .collections h2 {
    margin: 0 16px 4px;
    color: var(--delia-muted);
    font: 12px/16px var(--font-text);
  }
  .collections ul {
    display: flex;
    flex-direction: column;
    gap: 4px;
    margin: 0;
    padding: 0;
    list-style: none;
  }
  .name {
    flex: 1;
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
  }
  .count {
    color: var(--delia-muted);
    font: 12px/16px var(--font-text);
    font-variant-numeric: tabular-nums;
  }
  /* Add collection: a quiet item of the pane, its glyph where the items have theirs. */
  .add {
    display: flex;
    align-items: center;
    gap: 12px;
    min-height: 36px;
    padding: 0 12px 0 16px;
    border: none;
    background: transparent;
    color: var(--delia-muted);
    text-align: left;
  }
  .add:hover {
    background: var(--fill-subtle-hover);
    color: var(--delia-text);
  }
  .adding {
    display: flex;
    flex-direction: column;
    gap: 8px;
  }
  .adding .row {
    display: flex;
    flex-wrap: wrap;
    gap: 8px;
  }
  .adding p {
    margin: 0;
  }
  nav a[aria-current="page"] {
    background: var(--fill-subtle-hover);
  }
  .items > a[aria-current="page"] {
    anchor-name: --current-page;
  }
  /* Recording R46: the recording at the pane's foot, its time in tabular figures, a coral dot before it, hollow while
     paused; the activity line comes under it. */
  .recording {
    display: flex;
    align-items: center;
    gap: 8px;
    margin: auto 4px 0;
    padding: 6px 12px;
    border: none;
    background: transparent;
    font-variant-numeric: tabular-nums;
    text-align: left;
  }
  .recording:hover {
    background: var(--fill-subtle-hover);
  }
  .recording:active {
    background: var(--fill-subtle-pressed);
  }
  .dot {
    flex: none;
    width: 8px;
    height: 8px;
    box-sizing: border-box;
    border: 2px solid var(--accent-strong);
    border-radius: 50%;
    background: var(--accent-strong);
  }
  .paused .dot {
    background: transparent;
  }
  .recording + .activity,
  .activity + .activity {
    margin-top: 0;
  }
  /* Note R24: a quiet line in Caption type, as wide as the pane and wrapping, at its foot. */
  .activity {
    margin-top: auto;
    min-height: 36px;
    padding: 6px 12px 6px 16px;
    border: none;
    background: transparent;
    color: var(--delia-muted);
    font: 12px/16px var(--font-text);
    text-align: left;
    text-wrap: balance;
  }
  .activity + .error {
    margin: 0;
    padding: 0 12px 6px 16px;
    font: 12px/16px var(--font-text);
  }
  .activity:hover {
    background: var(--fill-subtle-hover);
  }
  .activity:active {
    background: var(--fill-subtle-pressed);
  }
  /* The selection indicator: a 3 by 16 pill at the current item's start, which takes no click from it. The pages
     share one, which slides to the page current next; a collection's is in its row. */
  .items:has(> a[aria-current="page"])::after,
  .collections a[aria-current="page"]::before {
    content: "";
    position: absolute;
    width: 3px;
    height: 16px;
    border-radius: 2px;
    background: var(--accent-strong);
    translate: 0 -50%;
    pointer-events: none;
  }
  .items:has(> a[aria-current="page"])::after {
    position-anchor: --current-page;
    left: anchor(left);
    top: anchor(center);
    transition: top var(--motion-slow) var(--motion-ease);
  }
  .collections a {
    position: relative;
  }
  .collections a[aria-current="page"]::before {
    left: 0;
    top: 50%;
  }
  main {
    /* Keep absolute screen-reader announcements inside the scrolling page. */
    position: relative;
    flex: 1;
    overflow: auto;
    padding: 28px 40px 40px;
    border-top: 1px solid var(--stroke-card);
    border-left: 1px solid var(--stroke-card);
    border-top-left-radius: var(--radius-overlay);
    background: var(--fill-layer);
  }
  /* Narrower than 1008 px, where Windows' navigation view stops showing its pane expanded: a narrower pane and less
     space around the page, so a note beside the list keeps its room. */
  @media (max-width: 1007px) {
    nav {
      min-width: 160px;
    }
    main {
      padding: 20px 24px 32px;
    }
  }
  /* Narrower still, the navigation view's compact pane: 48 px of icons, opened over the page as a flyout. */
  .toggle {
    align-self: flex-start;
    width: 40px;
    min-height: 36px;
    padding: 0;
  }
  @media (max-width: 800px) {
    nav {
      position: absolute;
      inset: 0 auto 0 0;
      z-index: 5;
      width: 48px;
      min-width: 0;
      padding: 8px 4px;
    }
    nav.open {
      width: 280px;
      border-right: 1px solid var(--stroke-divider);
      border-radius: 0 var(--radius-overlay) var(--radius-overlay) 0;
      background: var(--delia-surface);
      box-shadow: 0 8px 16px rgb(0 0 0 / 0.14);
    }
    main {
      margin-left: 48px;
    }
    /* The names stay in the page, for a screen reader, past the strip's edge. */
    nav:not(.open) .items > a {
      padding: 0 12px;
      overflow: hidden;
    }
    nav:not(.open) > .recording {
      margin-inline: 0;
      padding-inline: 16px;
      gap: 16px;
      overflow: hidden;
      white-space: nowrap;
    }
    nav:not(.open) :is(.collections, .activity, .error) {
      display: none;
    }
  }
  /* In a Windows contrast theme the indicator and the page's edge take the system colours. */
  @media (forced-colors: active) {
    /* System themes replace background fills, making a running recording look paused.
       Draw the same solid or hollow shape with the user's button ink. */
    .dot {
      forced-color-adjust: none;
      border-color: ButtonText;
      background: ButtonText;
    }
    .items:has(> a[aria-current="page"])::after,
    .collections a[aria-current="page"]::before {
      background: Highlight;
    }
    main {
      border-color: CanvasText;
    }
  }
</style>
