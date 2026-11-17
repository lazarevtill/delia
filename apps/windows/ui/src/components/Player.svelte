<script lang="ts">
  // A ready note's recording (docs/specs/playback.md R2): the system's audio controls over the two tracks the shell
  // mixes, a speed from 1x to 2x, and the page's one player, which the transcript and the insights play through.
  import { onDestroy } from "svelte";
  import { SPEEDS, audioUrl, player } from "../lib/player.ts";
  import { S } from "../lib/strings.ts";

  let { id }: { id: string } = $props();

  let audio = $state<HTMLAudioElement | null>(null);
  let speed = $state(SPEEDS[0]);
  let gone = $state(false);

  $effect(() => {
    player.attach(audio);
  });
  $effect(() => {
    if (audio !== null) {
      audio.playbackRate = speed;
    }
  });
  onDestroy(() => player.attach(null));
</script>

<div class="player" role="group" aria-label={S.playbackPlayer()}>
  {#if gone}
    <p class="detail">{S.playbackGone()}</p>
  {:else}
    <audio
      bind:this={audio}
      src={audioUrl(id)}
      controls
      preload="metadata"
      ontimeupdate={() => audio !== null && player.heard(audio.currentTime * 1000)}
      onplaying={() => audio !== null && player.heard(audio.currentTime * 1000)}
      onpause={() => player.paused()}
      onratechange={() => {
        if (audio !== null) {
          speed = audio.playbackRate;
          player.heard(audio.currentTime * 1000);
        }
      }}
      onerror={() => (gone = true)}
    ></audio>
    <label>
      {S.playbackSpeed()}
      <select bind:value={speed}>
        {#each SPEEDS as option (option)}
          <option value={option}>{option}×</option>
        {/each}
      </select>
    </label>
  {/if}
</div>

<style>
  .player {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 12px;
    margin: 8px 0;
  }
  audio {
    flex: 1;
    min-width: 240px;
  }
  label {
    display: flex;
    align-items: center;
    gap: 6px;
    color: var(--delia-muted);
    font-size: 13px;
  }
  .detail {
    color: var(--delia-muted);
  }
</style>
