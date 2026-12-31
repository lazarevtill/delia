<script lang="ts">
  // An engine's answer from the safe Markdown subset (docs/specs/summary.md R16): blocks and runs shown as elements,
  // never as HTML, so a tag, link or image in the text stays text. With `ontick`, its task boxes can be ticked (R18);
  // with `ontime`, its transcript times are buttons that show that moment (R22); with `sources`, an answer across calls,
  // each mark of a call is a button that opens it (docs/specs/ask.md R8). Its headings go under the page's heading of
  // level `under`.
  import { type Block, type Item, type Run, blocks, headingLevel } from "../lib/markdown.ts";
  import { splitTimes } from "../lib/times.ts";
  import { splitSources } from "../lib/sources.ts";
  import { S } from "../lib/strings.ts";

  let {
    text,
    ontick,
    ontime,
    sources,
    under = 3,
  }: {
    text: string;
    ontick?: (index: number, checked: boolean) => void;
    ontime?: (ms: number) => void;
    sources?: Sources;
    under?: number;
  } = $props();

  /** Ask R8: the calls an answer was asked with, `count` of them, each named and opened by its number from 1. */
  type Sources = {
    count: number;
    name: (call: number, time: string | null) => string;
    open: (call: number, ms: number | null) => void;
  };

  // Each task numbered in the order of the text, as the shell counts them when one is ticked (R18).
  type Numbered = Item & { index: number | null };
  const shown = $derived.by(() => {
    let next = 0;
    return blocks(text).map((block): Block | (Block & { kind: "list"; items: Numbered[] }) =>
      block.kind === "list"
        ? { ...block, items: block.items.map((item) => ({ ...item, index: item.task === null ? null : next++ })) }
        : block,
    );
  });

  // The box shows what is saved: it goes back at once and takes the new tick when the saved answer comes back.
  function tickBox(event: Event & { currentTarget: HTMLInputElement }, index: number) {
    const box = event.currentTarget;
    const checked = box.checked;
    box.checked = !checked;
    ontick?.(index, checked);
  }
</script>

{#snippet cited(text: string, sources: Sources)}
  {#each splitSources(text, sources.count) as part, k (k)}{#if "call" in part}<button
        type="button"
        class="source"
        onclick={() => sources.open(part.call, part.ms)}
        aria-label={sources.name(part.call, part.time)}
        title={sources.name(part.call, part.time)}>{part.call}</button
      >{:else}{part.text}{/if}{/each}
{/snippet}

{#snippet timed(text: string)}
  {#if sources}{@render cited(text, sources)}{:else if ontime}{#each splitTimes(text) as part, k (k)}{#if "time" in part}<button
          type="button"
          class="time link"
          onclick={() => ontime(part.ms)}
          aria-label={S.summaryTimeShow(part.time)}>{part.time}</button
        >{:else}{part.text}{/if}{/each}{:else}{text}{/if}
{/snippet}

{#snippet line(runs: Run[])}
  {#each runs as run, i (i)}{#if run.code}<code>{run.text}</code>{:else if run.literal}{run.text}{:else if run.strong}<strong
        >{@render timed(run.text)}</strong
      >{:else if run.em}<em>{@render timed(run.text)}</em>{:else}{@render timed(run.text)}{/if}{/each}
{/snippet}

{#each shown as block, i (i)}
  {#if block.kind === "heading"}
    {@const level = headingLevel(shown, block.level, under)}
    <!-- R16: the answer's own levels, each smaller than the one above it, so a part of a summary reads apart from
         its sections. -->
    <svelte:element this={`h${level}`} class="heading depth-{Math.min(level - under - 1, 2)}"
      >{@render line(block.runs)}</svelte:element
    >
  {:else if block.kind === "paragraph"}
    <p>{@render line(block.runs)}</p>
  {:else}
    <svelte:element this={block.ordered ? "ol" : "ul"} class:tasks={block.items.some((item) => item.task !== null)}>
      {#each block.items as item, j (j)}
        {@const index = (item as Numbered).index}
        <li>
          {#if item.task !== null && index !== null}
            <label>
              <input
                type="checkbox"
                checked={item.task}
                disabled={!ontick}
                onchange={(event) => tickBox(event, index)}
              />{@render line(item.runs)}
            </label>
          {:else}
            {@render line(item.runs)}
          {/if}
        </li>
      {/each}
    </svelte:element>
  {/if}
{/each}

<style>
  /* The type ramp's Body Large, then Body Strong, then Body Strong in the muted colour, each with less space before. */
  .depth-0 {
    margin: 20px 0 8px;
    font: 600 18px/24px var(--font-display);
  }
  .depth-1 {
    margin: 16px 0 4px;
    font: 600 14px/20px var(--font-text);
  }
  .depth-2 {
    margin: 12px 0 4px;
    font: 600 14px/20px var(--font-text);
    color: var(--delia-muted);
  }
  .heading:first-child {
    margin-top: 0;
  }
  .tasks {
    list-style: none;
    padding-left: 4px;
  }
  .tasks > :global(li + li) {
    margin-top: 6px;
  }
  .tasks input {
    margin-right: 8px;
  }
</style>
