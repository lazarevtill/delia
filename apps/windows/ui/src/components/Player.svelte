<script lang="ts" module>
  // Recording R31: the note whose audio Delete audio moved last; its page says so where the player was.
  let deletedFor = $state<string | null>(null);
  export function audioDeletedOf(): string | null {
    return deletedFor;
  }
</script>

<script lang="ts">
  // A ready note's recording (docs/specs/playback.md R2): the system's audio controls over the two tracks the shell
  // mixes, a speed from 1x to 2x, and the page's one player, which the transcript and the insights play through.
  import { invoke } from "@tauri-apps/api/core";
  import { onDestroy } from "svelte";
  import { SPEEDS, audioUrl, player } from "../lib/player.ts";
  import { S } from "../lib/strings.ts";
  import MenuButton from "./MenuButton.svelte";

  let { id }: { id: string } = $props();

  // Recording R31: Delete audio, in the player's More, moves the note's audio to the Recycle Bin and keeps the note;
  // the player goes once the page hears the note changed. What it says stays with the note it was asked for.
  const windowNumber = (globalThis as { deliaWindow?: number }).deliaWindow ?? 0;
  let deleting = $state(false);
  let error = $state<string | null>(null);
  async function deleteAudio() {
    if (deleting) {
      return;
    }
    deleting = true;
    error = null;
    // Stopped and let go first, so nothing reads the files while they move.
    audio?.pause();
    audio?.removeAttribute("src");
    audio?.load();
    try {
      await invoke("notes_audio_recycle", { id, window: windowNumber });
      deletedFor = id;
    } catch (e) {
      error = String(e);
      audio?.setAttribute("src", audioUrl(id));
    } finally {
      deleting = false;
    }
  }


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
    <MenuButton
      label={S.playbackMore()}
      title={S.playbackMore()}
      disabled={deleting}
      menu={() => [{ label: S.playbackDeleteAudio(), onselect: () => void deleteAudio() }]}
    >
      <span class="icon" aria-hidden="true">{"\uE712"}</span>
    </MenuButton>
  {/if}
</div>
{#if error !== null}
  <p class="error" role="alert">{error}</p>
{/if}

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
