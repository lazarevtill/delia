<script lang="ts">
  // An engine's answer from the safe Markdown subset (docs/specs/summary.md R16): blocks and runs shown as elements,
  // never as HTML, so a tag, link or image in the text stays text.
  import { type Run, blocks } from "../lib/markdown.ts";

  let { text }: { text: string } = $props();
</script>

{#snippet line(runs: Run[])}
  {#each runs as run, i (i)}{#if run.code}<code>{run.text}</code>{:else if run.strong}<strong>{run.text}</strong>{:else if run.em}<em>{run.text}</em>{:else}{run.text}{/if}{/each}
{/snippet}

{#each blocks(text) as block, i (i)}
  {#if block.kind === "heading"}
    <svelte:element this={`h${block.level + 3}`} class="heading">{@render line(block.runs)}</svelte:element>
  {:else if block.kind === "paragraph"}
    <p>{@render line(block.runs)}</p>
  {:else}
    <svelte:element this={block.ordered ? "ol" : "ul"} class:tasks={block.items.some((item) => item.task !== null)}>
      {#each block.items as item, j (j)}
        <li>
          {#if item.task !== null}<input type="checkbox" checked={item.task} disabled />{/if}{@render line(item.runs)}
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
