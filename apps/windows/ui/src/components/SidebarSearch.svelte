<script lang="ts">
  // The sidebar's search (search R3, shortcuts R7, R8): one box at the top of the sidebar that Ctrl+K focuses from any
  // page, and a flyout under it while it is focused and holds words: the notes that match, title matches first, and
  // Ask about this for a question. Up and Down move through it, Enter opens, Esc closes.
  import { invoke } from "@tauri-apps/api/core";
  import type { NoteListItem } from "../lib/note-file.ts";
  import { startText } from "../lib/notes.ts";
  import { type FlyoutOption, type Hit, SEARCH, flyoutOptions, tooLong } from "../lib/search.ts";
  import { WINDOW, windowCommand } from "../lib/shortcuts.ts";
  import { S } from "../lib/strings.ts";

  let {
    list,
    onopen,
    onask,
  }: {
    list: { notes: NoteListItem[]; unreadable: number };
    onopen: (id: string) => void;
    onask: (question: string) => void;
  } = $props();

  const uid = $props.id();
  let box = $state<HTMLInputElement>();
  let text = $state("");
  let open = $state(false);
  let active = $state(0);
  // The newest search's answer and the words it was for: only an answer for the words shown lists notes.
  let found = $state<{ query: string; hits: Hit[] } | null>(null);
  let error = $state<string | null>(null);
  let searches = 0;
  let timer: ReturnType<typeof setTimeout> | undefined;
  // The words Enter was pressed on while their answer was on its way: it opens the active option once it comes.
  let entered: string | null = null;

  // Search R2's reasons to search again: a note added or gone, renamed or changed in status; never a live line.
  const listKey = $derived(JSON.stringify(list.notes.map((n) => [n.id, n.status, n.title])));
  type Option = FlyoutOption<NoteListItem>;
  const options = $derived<Option[]>(flyoutOptions(text, list.notes, found));
  const current = $derived(Math.min(active, options.length - 1));
  // A line under the options: the words are too long, the search failed, or it found none.
  const message = $derived(
    tooLong(text)
      ? { text: S.notesSearchLong(String(SEARCH.queryMaxChars)), alert: false }
      : error !== null
        ? { text: error, alert: true }
        : found?.query === text && !options.some((o) => o.kind === "note")
          ? { text: S.notesSearchNone(), alert: false }
          : null,
  );
  // The flyout shows while the box is focused and holds words, once there is something to show.
  const shown = $derived(open && (options.length > 0 || message !== null));

  // Search R3: over every note (R1), with no filter; only the newest answer shows.
  function search(query: string) {
    const mine = ++searches;
    invoke<Hit[]>("notes_search", { query, person: null, from: null, to: null }).then(
      (hits) => {
        if (mine === searches) {
          found = { query, hits };
          error = null;
          if (entered === query) {
            entered = null;
            if (current >= 0) {
              choose(options[current]);
            }
          }
        }
      },
      (e) => {
        if (mine === searches) {
          entered = null;
          error = String(e);
        }
      },
    );
  }

  // Only while the flyout is open, `search.delayMs` after the last change, and again when the list changes.
  $effect(() => {
    const query = text;
    void listKey;
    ++searches;
    if (!open || query.trim() === "" || tooLong(query)) {
      return;
    }
    timer = setTimeout(() => search(query), SEARCH.delayMs);
    return () => clearTimeout(timer);
  });

  function close() {
    open = false;
    entered = null;
  }

  function choose(option: Option) {
    close();
    if (option.kind === "ask") {
      onask(text.trim());
    } else {
      onopen(option.note.id);
    }
  }

  function onkeydown(event: KeyboardEvent) {
    // An input method composing keeps its keys: its Enter ends the word, never opens an option.
    if (event.isComposing) {
      return;
    }
    if (event.key === "ArrowDown" || event.key === "ArrowUp") {
      event.preventDefault();
      if (!open) {
        open = text.trim() !== "";
      } else if (options.length > 0) {
        active = (current + (event.key === "ArrowDown" ? 1 : -1) + options.length) % options.length;
      }
    } else if (event.key === "Enter" && open && found?.query !== text && !tooLong(text) && error === null) {
      // The answer for these words is on its way: searched at once, and its active option opened once it comes.
      event.preventDefault();
      entered = text;
      clearTimeout(timer);
      search(text);
    } else if (event.key === "Enter" && shown && current >= 0) {
      event.preventDefault();
      choose(options[current]);
    } else if (event.key === "Escape" && open) {
      // Only closes, also while the first answer is on its way, and drops an Enter that waits for it: a search box's
      // own Esc, which empties it, comes with the next press.
      event.preventDefault();
      close();
    }
  }

  // Shortcuts R7: Ctrl+K from any page; the words already there are selected, so typing replaces them.
  function onWindowKey(event: KeyboardEvent) {
    if (windowCommand(event) === "search") {
      box?.focus();
      box?.select();
    }
  }

  const optionId = (index: number) => `${uid}-option-${index}`;
  // The active option kept in view as Up and Down move through a list that scrolls.
  $effect(() => {
    if (shown) {
      document.getElementById(optionId(current))?.scrollIntoView({ block: "nearest" });
    }
  });
</script>

<svelte:window onkeydown={onWindowKey} />

<div class="find" role="search" aria-label={S.searchSidebar()}>
  <span class="icon glass" aria-hidden="true">&#xE721;</span>
  <input
    bind:this={box}
    type="search"
    role="combobox"
    bind:value={text}
    aria-label={S.searchSidebar()}
    placeholder={S.searchSidebar()}
    title={WINDOW.search.text}
    aria-keyshortcuts={WINDOW.search.aria}
    aria-expanded={shown}
    aria-controls="{uid}-results"
    aria-autocomplete="list"
    aria-activedescendant={shown && current >= 0 ? optionId(current) : undefined}
    oninput={(event) => {
      // The box's own value: this handler may run before the binding updates `text`.
      text = event.currentTarget.value;
      active = 0;
      entered = null;
      open = text.trim() !== "";
    }}
    onfocus={() => (open = text.trim() !== "")}
    onblur={close}
    {onkeydown}
  />
  <!-- A press on the flyout keeps the focus in the box, so the box's blur never closes it before the click. -->
  <div class="flyout" hidden={!shown} role="presentation" onmousedown={(event) => event.preventDefault()}>
    <ul id="{uid}-results" role="listbox" aria-label={S.searchSidebar()}>
      {#each options as option, index (option.kind === "ask" ? "ask" : option.note.id)}
        <!-- Each option a button the box's keys reach through aria-activedescendant, never the tab order. -->
        <li role="none">
          <button
            type="button"
            id={optionId(index)}
            role="option"
            aria-selected={index === current}
            tabindex="-1"
            class={{ active: index === current }}
            onclick={() => choose(option)}
          >
            {#if option.kind === "ask"}
              <span class="icon" aria-hidden="true">&#xE8BD;</span>
              <span class="text"><span class="title">{S.searchAsk()}</span><span class="meta">{text.trim()}</span></span>
            {:else}
              <span class="icon" aria-hidden="true">&#xE70B;</span>
              <span class="text">
                <span class="title">{option.note.title}</span>
                <span class="meta">{option.note.snippet ?? startText(option.note.startLocal, new Date())}</span>
              </span>
            {/if}
          </button>
        </li>
      {/each}
    </ul>
    {#if message !== null}
      <p class={message.alert ? "error" : "meta"} role={message.alert ? "alert" : "status"}>{message.text}</p>
    {/if}
  </div>
</div>

<style>
  .find {
    position: relative;
    margin: 0 0 8px;
  }
  /* The search glyph inside the box's start, as Windows' AutoSuggestBox has it at its end. */
  .glass {
    position: absolute;
    left: 10px;
    top: 8px;
    color: var(--delia-muted);
    pointer-events: none;
  }
  input {
    width: 100%;
    padding-left: 34px;
  }
  /* A flyout: the surface, a hairline and a shadow, at least wide enough for a title beside the narrow pane. It starts
     at most 89 px down the window, under the pane's padding, its button in a narrow window and the focused box, and ends
     16 px above its bottom at most, its options scrolling past that. */
  .flyout {
    display: flex;
    flex-direction: column;
    max-height: calc(100vh - 105px);
    position: absolute;
    z-index: 10;
    top: calc(100% + 4px);
    left: 0;
    width: max(100%, 22rem);
    max-width: calc(100vw - 24px);
    box-sizing: border-box;
    padding: 4px;
    border: 1px solid var(--stroke-divider);
    border-radius: var(--radius-overlay);
    background: var(--delia-surface);
    box-shadow: 0 8px 16px rgb(0 0 0 / 0.14);
    animation: fade-in var(--motion-normal) var(--motion-ease);
  }
  .flyout[hidden] {
    display: none;
  }
  ul {
    min-height: 0;
    margin: 0;
    padding: 0;
    overflow-y: auto;
    list-style: none;
  }
  /* An option: a list item of the pane's kind, the glyph beside a title and a line under it. */
  [role="option"] {
    position: relative;
    display: flex;
    align-items: flex-start;
    gap: 12px;
    width: 100%;
    min-height: 0;
    padding: 6px 12px 6px 16px;
    border: none;
    background: transparent;
    text-align: left;
  }
  [role="option"] .icon {
    margin-top: 2px;
  }
  [role="option"]:hover,
  .active {
    background: var(--fill-subtle-hover);
  }
  [role="option"]:active {
    background: var(--fill-subtle-pressed);
    color: inherit;
  }
  /* The option Enter opens: the pane's own 3 by 16 coral pill. */
  .active::before {
    content: "";
    position: absolute;
    left: 0;
    top: 50%;
    width: 3px;
    height: 16px;
    border-radius: 2px;
    background: var(--accent-strong);
    translate: 0 -50%;
  }
  .text {
    display: flex;
    flex-direction: column;
    min-width: 0;
  }
  .title {
    overflow-wrap: anywhere;
  }
  .meta {
    color: var(--delia-muted);
    font: 12px/16px var(--font-text);
    overflow-wrap: anywhere;
  }
  /* An option's line under its title: two lines at most, so a long snippet never makes the list run long. */
  .text .meta {
    display: -webkit-box;
    -webkit-box-orient: vertical;
    -webkit-line-clamp: 2;
    line-clamp: 2;
    overflow: hidden;
  }
  p {
    margin: 4px 12px;
  }
  @media (forced-colors: active) {
    .active {
      outline: 2px solid Highlight;
    }
    .active::before {
      background: Highlight;
    }
  }
</style>
