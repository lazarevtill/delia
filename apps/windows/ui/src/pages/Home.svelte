<script lang="ts">
  // Home: Record, today's meetings of a connected calendar, Recent notes (note R22) and Ask.
  import { tick } from "svelte";
  import type { StepView } from "../lib/setup.ts";
  import type { NoteListItem, ProgressView, StatusView } from "../lib/note-file.ts";
  import { canTrash, recent, rowMeta, tabAfterKey } from "../lib/notes.ts";
  import { noteDeletes } from "../components/DeleteNotice.svelte";
  import { S } from "../lib/strings.ts";
  import Ask from "../components/Ask.svelte";
  import RecordControl from "../components/RecordControl.svelte";
  import MicrophonePick from "../components/MicrophonePick.svelte";
  import UpcomingMeetings from "../components/UpcomingMeetings.svelte";
  import SetupSummary from "../components/SetupSummary.svelte";

  let {
    steps,
    status,
    micDenied,
    list,
    progress,
    question,
    onopen,
  }: {
    steps: StepView[];
    status: StatusView;
    micDenied: boolean;
    list: { notes: NoteListItem[]; unreadable: number };
    progress: ProgressView | null;
    question: { text: string } | null;
    /** Opens a note in Notes, at a moment, or with its title's field open (`rename`). */
    onopen: (id: string, ms?: number | null, rename?: boolean) => void;
  } = $props();

  // Note R22: a recent row's menu, as a Notes row's (R7), where the pointer was or, from the keyboard, at the row's
  // middle, as Chromium places it: Rename, and Delete while the note can go (R17).
  let menu = $state<{ note: NoteListItem; x: number; y: number } | null>(null);
  let menuBox = $state<HTMLElement | null>(null);
  let opener: HTMLElement | null = null;

  function openMenu(event: MouseEvent, note: NoteListItem) {
    event.preventDefault();
    opener = event.currentTarget as HTMLElement;
    menu = { note, x: event.clientX, y: event.clientY };
    void tick().then(() => {
      if (menu === null || menuBox === null) {
        return;
      }
      // Kept inside the window, as Windows keeps a menu on the screen.
      const box = menuBox.getBoundingClientRect();
      menu.x = Math.max(0, Math.min(menu.x, innerWidth - box.width));
      menu.y = Math.max(0, Math.min(menu.y, innerHeight - box.height));
      menuBox.querySelector<HTMLElement>("[role='menuitem']")?.focus();
    });
  }

  function closeMenu(back: boolean) {
    menu = null;
    if (back) {
      opener?.focus();
    }
  }

  // R17: Delete leaves the focus on the next recent note, else the one before, else the section's heading, else Home's,
  // as the Notes list puts it on a row.
  function removeRecent(id: string) {
    const rows = recent(list.notes).map((n) => n.id);
    const at = rows.indexOf(id);
    const next = rows[at + 1] ?? rows[at - 1];
    noteDeletes.remove([id]);
    void tick().then(() => {
      const row = next === undefined ? null : document.querySelector<HTMLElement>(`[data-note-id="${CSS.escape(next)}"]`);
      // With no recent note left the section goes too: Home's own heading takes it.
      (row ?? document.getElementById(heading) ?? document.getElementById(`${heading}-home`))?.focus();
    });
  }

  function menuKey(event: KeyboardEvent) {
    const items = [...(menuBox?.querySelectorAll<HTMLElement>("[role='menuitem']") ?? [])];
    const next = tabAfterKey(event.key, items, document.activeElement as HTMLElement, ["ArrowUp", "ArrowDown"]);
    if (next !== null) {
      event.preventDefault();
      next.focus();
    } else if (event.key === "Escape" || event.key === "Tab") {
      event.preventDefault();
      closeMenu(true);
    }
  }

  let pending = $state(false);
  let error = $state<string | null>(null);
  const heading = $props.id();
</script>

<!-- A turn of the wheel outside a recent row's menu closes it, which would stay where it was. -->
<svelte:window onwheel={(event) => menu !== null && !menuBox?.contains(event.target as Node) && closeMenu(false)} />

<div class="home">
<!-- Record beside the heading, a card of its own only while it has more to show, as in the Notes toolbar. -->
<div class="head">
  <h1 id="{heading}-home" tabindex="-1">{S.pageHome()}</h1>
  <RecordControl {status} {micDenied} compact bind:pending bind:error />
</div>
<!-- Recording R41: under Record; while a call records, the recording's card holds it. -->
{#if status.recording === null}
  <div class="microphone"><MicrophonePick /></div>
{/if}
{#if error}
  <p class="error" role="alert">{error}</p>
{/if}
<SetupSummary {steps} />
<UpcomingMeetings {status} bind:pending bind:error />
{#if list.notes.length > 0}
  <section class="recent" aria-labelledby={heading}>
    <h2 id={heading} tabindex="-1">{S.homeRecent()}</h2>
    <ul>
      {#each recent(list.notes) as note (note.id)}
        <li>
          <button
            type="button"
            data-note-id={note.id}
            onclick={() => onopen(note.id)}
            oncontextmenu={(event) => openMenu(event, note)}
          >
            <span class="title">{note.title}</span>
            <span class="meta">{rowMeta(note, steps, new Date(), progress)}</span>
          </button>
        </li>
      {/each}
    </ul>
  </section>
{/if}
{#if menu !== null}
  {@const note = menu.note}
  <div
    class="menu"
    role="menu"
    tabindex="-1"
    aria-label={note.title}
    bind:this={menuBox}
    style:left="{menu.x}px"
    style:top="{menu.y}px"
    onkeydown={menuKey}
    onfocusout={(event) => {
      if (!menuBox?.contains(event.relatedTarget as Node | null)) {
        closeMenu(false);
      }
    }}
  >
    <button
      type="button"
      role="menuitem"
      tabindex="-1"
      onclick={() => {
        // Read before the menu closes, which ends what `note` reads.
        const id = note.id;
        closeMenu(false);
        onopen(id, null, true);
      }}
    >
      {S.noteRename()}
    </button>
    {#if canTrash(note)}
      <button
        type="button"
        role="menuitem"
        tabindex="-1"
        title={S.noteRecycle()}
        onclick={() => {
          const id = note.id;
          closeMenu(false);
          removeRecent(id);
        }}
      >
        {S.noteDelete()}
      </button>
    {/if}
  </div>
{/if}
<Ask {onopen} fill={question} />
</div>

<style>
  /* A recent row's menu, as a Notes row's. */
  .menu {
    position: fixed;
    z-index: 10;
    min-width: 200px;
    max-width: 320px;
    box-sizing: border-box;
    padding: 4px 0;
    border: 1px solid var(--stroke-control);
    border-radius: var(--radius-overlay);
    background: var(--delia-surface);
    box-shadow: 0 8px 16px #00000042;
    animation: fade-in var(--motion-fast) var(--motion-ease);
  }
  .menu button {
    display: block;
    width: calc(100% - 8px);
    margin: 0 4px;
    padding: 5px 12px 6px 32px;
    border: none;
    background: transparent;
    text-align: left;
    overflow-wrap: anywhere;
  }
  .menu button:hover,
  .menu button:focus-visible {
    background: var(--fill-subtle-hover);
  }
  .menu button:focus-visible {
    outline-offset: -2px;
  }
  /* A reading column, so a wide window keeps lines short. */
  .home {
    max-width: 860px;
  }
  .head {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 12px;
    margin-bottom: 16px;
  }
  .head h1 {
    margin: 0;
  }
  .microphone {
    margin-bottom: 16px;
  }
  .recent {
    margin: 16px 0 24px;
  }
  ul {
    list-style: none;
    margin: 0;
    padding: 0;
    display: flex;
    flex-direction: column;
    gap: 4px;
  }
  /* A list item, as a row of the Notes list: the subtle fill on hover. */
  button {
    display: flex;
    flex-direction: column;
    align-items: flex-start;
    gap: 2px;
    width: 100%;
    padding: 8px 12px;
    border: none;
    background: transparent;
    color: inherit;
    text-align: left;
  }
  button:hover {
    background: var(--fill-subtle-hover);
  }
  button:active {
    background: var(--fill-subtle-pressed);
    color: inherit;
  }
  .title {
    font-weight: 600;
    overflow-wrap: anywhere;
  }
  .meta {
    color: var(--delia-muted);
    font-size: 13px;
  }
</style>
