<script lang="ts" module>
  /** One item of a button's menu: its words, the shortcut shown at its end, and what it does. */
  export interface MenuItem {
    label: string;
    /** Shown at the item's end and named as its `aria-keyshortcuts`, as `{ text: "Ctrl+E", aria: "Control+E" }`. */
    shortcut?: { text: string; aria: string };
    /** Set apart from the items above it by a line. */
    apart?: boolean;
    onselect: () => void;
  }
</script>

<script lang="ts">
  // A command bar's button that opens a menu under it (WinUI's DropDownButton and a SplitButton's arrow): a click,
  // Enter, Space or Down opens it on its first item; Up, Down, Home and End move, Enter or a click runs an item, Esc and
  // Tab close it and give the focus back to the button, as does a run item; a click elsewhere, a scroll of the page or
  // a new window size closes it.
  import { tick, type Snippet } from "svelte";
  import { tabAfterKey } from "../lib/notes.ts";

  let {
    label,
    title,
    menu,
    disabled = false,
    split = false,
    children,
  }: {
    /** The button's name for screen readers. */
    label: string;
    title?: string;
    /** The items, read as the menu opens, so each shows only while it can run then. */
    menu: () => readonly MenuItem[];
    disabled?: boolean;
    /** The arrow half of a split button, joined to the button before it. */
    split?: boolean;
    children: Snippet;
  } = $props();

  let open = $state(false);
  let items = $state<readonly MenuItem[]>([]);
  let button = $state<HTMLButtonElement | null>(null);
  let box = $state<HTMLElement | null>(null);
  let place = $state({ x: 0, y: 0 });

  const menuItems = () => [...(box?.querySelectorAll<HTMLElement>("[role='menuitem']") ?? [])];

  async function show() {
    items = disabled ? [] : menu();
    if (items.length === 0 || button === null) {
      return;
    }
    const at = button.getBoundingClientRect();
    place = { x: at.left, y: at.bottom + 4 };
    open = true;
    await tick();
    if (box !== null) {
      // Kept inside the window, as Windows keeps a menu on the screen.
      const size = box.getBoundingClientRect();
      place = {
        x: Math.max(0, Math.min(place.x, innerWidth - size.width)),
        y: place.y + size.height > innerHeight ? Math.max(0, at.top - 4 - size.height) : place.y,
      };
      menuItems()[0]?.focus();
    }
  }

  /** Gives the focus to the button, as after a question its item asked is cancelled. */
  export function focus() {
    button?.focus();
  }

  function close(back: boolean) {
    open = false;
    if (back) {
      button?.focus();
    }
  }

  // A scroll of the page under it, or a new window size, closes the menu, which would stay where it was, and leaves the
  // focus where it is; a scroll of the menu itself, taller than the window, keeps it.
  $effect(() => {
    if (!open) {
      return;
    }
    const away = (event: Event) => {
      if (!box?.contains(event.target as Node)) {
        open = false;
      }
    };
    const resized = () => (open = false);
    document.addEventListener("scroll", away, true);
    window.addEventListener("resize", resized);
    return () => {
      document.removeEventListener("scroll", away, true);
      window.removeEventListener("resize", resized);
    };
  });

  function buttonKey(event: KeyboardEvent) {
    if (event.key === "ArrowDown" && !open) {
      event.preventDefault();
      void show();
    }
  }

  function menuKey(event: KeyboardEvent) {
    const next = tabAfterKey(event.key, menuItems(), document.activeElement as HTMLElement, ["ArrowUp", "ArrowDown"]);
    if (next !== null) {
      event.preventDefault();
      next.focus();
    } else if (event.key === "Escape" || event.key === "Tab") {
      event.preventDefault();
      close(true);
    }
  }

  function run(item: MenuItem) {
    close(true);
    item.onselect();
  }
</script>

<button
  type="button"
  class={{ split }}
  bind:this={button}
  aria-label={label}
  {title}
  aria-haspopup="menu"
  aria-expanded={open}
  aria-disabled={disabled}
  onclick={() => (open ? close(true) : void show())}
  onkeydown={buttonKey}
>
  {@render children()}
</button>
{#if open}
  <div
    class="menu"
    role="menu"
    tabindex="-1"
    aria-label={label}
    bind:this={box}
    style:left="{place.x}px"
    style:top="{place.y}px"
    onkeydown={menuKey}
    onfocusout={(event) => {
      const to = event.relatedTarget as Node | null;
      if (!box?.contains(to) && to !== button) {
        close(false);
      }
    }}
  >
    {#each items as item (item.label)}
      {#if item.apart}<div class="line" role="separator"></div>{/if}
      <button
        type="button"
        role="menuitem"
        tabindex="-1"
        aria-keyshortcuts={item.shortcut?.aria}
        onclick={() => run(item)}
      >
        <span>{item.label}</span>
        {#if item.shortcut}<span class="key" aria-hidden="true">{item.shortcut.text}</span>{/if}
      </button>
    {/each}
  </div>
{/if}

<style>
  /* The arrow half of a split button: joined to the half before it. */
  .split {
    margin-left: -1px;
    padding-inline: 8px;
    border-top-left-radius: 0;
    border-bottom-left-radius: 0;
  }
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
    display: flex;
    justify-content: space-between;
    gap: 24px;
    width: calc(100% - 8px);
    margin: 0 4px;
    padding: 5px 12px 6px;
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
  .key {
    color: var(--delia-muted);
  }
  .line {
    margin: 4px 0;
    border-top: 1px solid var(--stroke-control);
  }
</style>
