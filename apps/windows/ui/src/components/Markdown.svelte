<script lang="ts">
  // An engine's answer from the safe Markdown subset (docs/specs/summary.md R16): blocks and runs shown as elements,
  // never as HTML, so a tag, link or image in the text stays text. With `ontick`, its task boxes can be ticked (R18).
  import { type Block, type Item, type Run, blocks } from "../lib/markdown.ts";

  let { text, ontick }: { text: string; ontick?: (index: number, checked: boolean) => void } = $props();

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

{#snippet line(runs: Run[])}
  {#each runs as run, i (i)}{#if run.code}<code>{run.text}</code>{:else if run.strong}<strong>{run.text}</strong>{:else if run.em}<em>{run.text}</em>{:else}{run.text}{/if}{/each}
{/snippet}

{#each shown as block, i (i)}
  {#if block.kind === "heading"}
    <svelte:element this={`h${block.level + 3}`} class="heading">{@render line(block.runs)}</svelte:element>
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
  .heading {
    margin: 8px 0 4px;
    font-size: 14px;
    font-weight: 600;
  }
  .tasks {
    list-style: none;
    padding-left: 4px;
  }
</style>
