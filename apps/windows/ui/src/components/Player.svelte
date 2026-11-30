<script lang="ts" module>
  import { invoke } from "@tauri-apps/api/core";

  // Recording R31: Delete audio's last outcome, kept with the note it was asked for, outside the player, which goes
  // once the page hears the note changed: moved, or why not, with Delete audio again for what is left.
  let deletion = $state<{ note: string; error: string | null } | null>(null);
  let deleting = $state<string | null>(null);
  const windowNumber = (globalThis as { deliaWindow?: number }).deliaWindow ?? 0;

  export function audioDeletion(): { note: string; error: string | null } | null {
    return deletion;
  }
  export function audioDeleting(): string | null {
    return deleting;
  }

  /** Moves `note`'s audio to the Recycle Bin, once at a time; whether it went. */
  export async function deleteAudio(note: string): Promise<boolean> {
    if (deleting !== null) {
      return false;
    }
    deleting = note;
    deletion = null;
    try {
      await invoke("notes_audio_recycle", { id: note, window: windowNumber });
      deletion = { note, error: null };
      return true;
    } catch (e) {
      deletion = { note, error: String(e) };
      return false;
    } finally {
      deleting = null;
    }
  }
</script>

<script lang="ts">
  // A ready note's recording (docs/specs/playback.md R2): the system's audio controls over the two tracks the shell
  // mixes, a speed from 1x to 2x, and the page's one player, which the transcript and the insights play through.
  import { onDestroy } from "svelte";
  import { SPEEDS, audioUrl, player } from "../lib/player.ts";
  import { S } from "../lib/strings.ts";
  import MenuButton from "./MenuButton.svelte";

  let { id }: { id: string } = $props();

  // Recording R31: Delete audio, in the player's More: the player stops and lets go first, so nothing reads the files
  // while they move, and takes them up again when nothing moved.
  async function deleteHere() {
    const note = id;
    audio?.pause();
    audio?.removeAttribute("src");
    audio?.load();
    if (!(await deleteAudio(note)) && audio !== null && id === note) {
      audio.setAttribute("src", audioUrl(note));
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
  {/if}
  <!-- Its More stays when the recording cannot be played, so its audio can still go. -->
  <MenuButton
    label={S.playbackMore()}
    title={S.playbackMore()}
    disabled={audioDeleting() !== null}
    menu={() => [{ label: S.playbackDeleteAudio(), onselect: () => void deleteHere() }]}
  >
    <span class="icon" aria-hidden="true">{"\uE712"}</span>
  </MenuButton>
</div>
{#if deletion !== null && deletion.note === id && deletion.error !== null}
  <p class="error" role="alert">{deletion.error}</p>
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
