<script lang="ts" module>
  // A note opened from elsewhere, as from the sidebar's search or a source of an answer on Home: once the page shows
  // it, its title takes the focus (search R3) and the moment it opens at, if any, shows (ask R8).
  let opening = $state<{ note: string; ms: number | null; rename?: boolean } | null>(null);

  // How many notes were opened from elsewhere, which Notes follows to show the note in a narrow window (note R7); a
  // count, as the page takes `opening` back once it shows the note.
  let opened = $state(0);

  /** The note being opened from elsewhere until the page shows it, or null. */
  export function openingNote(): string | null {
    return opening?.note ?? null;
  }

  /** How many notes were opened from elsewhere so far. */
  export function openCount(): number {
    return opened;
  }

  /** Shows `opened` as a note opened from elsewhere; null for one picked in the list, which keeps the focus there. */
  export function showOnOpen(next: { note: string; ms: number | null; rename?: boolean } | null) {
    opening = next;
    if (next !== null) {
      opened++;
    }
  }
</script>

<script lang="ts">
  // The note shown on the Notes page (recording R22 to R25, R30, note R9). Its whole markup is made again for each
  // note, so no part of one note (My notes, its people, its collection, its summary, Ask, the edits) ever outlives it;
  // this script lives as long as the page, so what it keeps per note (highlights, errors, questions, messages) is kept
  // with the note's id.
  import { invoke } from "@tauri-apps/api/core";
  import { listen } from "@tauri-apps/api/event";
  import { onMount, tick } from "svelte";
  import type { NoteFile, ProgressView } from "../lib/note-file.ts";
  import {
    atBottom,
    canExport,
    canTrash,
    clock,
    errorLabel,
    lengthText,
    lossLength,
    lossLines,
    minutes,
    runningProgress,
    shownWarnings,
    sourceLabel,
    startText,
    startsInMyNotes,
    statusLabel,
    stoppedLine,
    transcribeBar,
    warningsLabel,
  } from "../lib/notes.ts";
  import type { Loss, NoteTab } from "../lib/notes.ts";
  import { withoutFillers } from "../lib/fillers.ts";
  import type { Action } from "../lib/setup.ts";
  import { ignoreHeld, WINDOW, windowCommand } from "../lib/shortcuts.ts";
  import { S } from "../lib/strings.ts";
  import MyNotes from "./MyNotes.svelte";
  import People from "./People.svelte";
  import CollectionPick from "./CollectionPick.svelte";
  import SummaryPanel from "./SummaryPanel.svelte";
  import SpeakerInsights from "./SpeakerInsights.svelte";
  import Player, { audioDeleting, audioDeletion, deleteAudio } from "./Player.svelte";
  import { playbackTimeline, player } from "../lib/player.ts";
  import { NO_MARKS, markQueue, type MarksView } from "../lib/marks.ts";
  import { lineForTime } from "../lib/times.ts";
  import Ask from "./Ask.svelte";
  import AudioCopyLine from "./AudioCopyLine.svelte";
  import NoteTitle from "./NoteTitle.svelte";
  import Transcript from "./Transcript.svelte";
  import NoteTabs from "./NoteTabs.svelte";
  import { labels as speakerLabels } from "../lib/speakers.ts";
  import { askRetranscribe, editsSaved, noteShown } from "../lib/edits.ts";
  import MenuButton, { type MenuItem } from "./MenuButton.svelte";
  import { myNotes } from "./MyNotes.svelte";
  import { peopleQueue } from "./People.svelte";
  import {
    clipboardTurn,
    copyNotes,
    copySummary,
    copyTranscript,
    shareMenu,
    toClipboard,
    type Copied,
    type ShareItem,
  } from "../lib/copy.ts";
  import type { SummaryView } from "../lib/summary.ts";

  let {
    detail,
    progress,
    audioKept,
    audioLeft,
    stopped,
    losses,
    waiting,
    editError,
    exported,
    pending,
    error = $bindable(),
    act,
    onexport,
    ondelete,
    onAction,
    onSelect,
    shown = true,
  }: {
    detail: NoteFile | null;
    progress: ProgressView | null;
    audioKept: boolean;
    /** Recording R31: whether any of its audio files is left. */
    audioLeft: boolean;
    /** Note R25: why the note's recording stopped by itself, or null. */
    stopped: string | null;
    /** Note R29: where the note's recording lost sound, or null when that is not known. */
    losses: Loss[] | null;
    waiting: { step: string; label: string; action: Action | null } | null;
    editError: { note: string; text: string } | null;
    exported: { id: string; text: string } | null;
    pending: boolean;
    error: string | null;
    act: (action: () => Promise<void>) => Promise<void>;
    onexport: (id: string) => void;
    /** Note R17: Delete, which asks nothing: the note leaves the list with an Undo notice. */
    ondelete: (id: string) => void;
    onAction: (action: Action, id: string) => void;
    onSelect: (id: string) => void;
    /** Whether the page shows the note, which a narrow window's list alone hides; its keys act only then (note R7). */
    shown?: boolean;
  } = $props();

  // Playback R2: the line being heard, marked in the transcript while the player plays.
  let heard = $state<{ note: string; line: string | null } | null>(null);

  // Marks R2: the highlights of the ready note shown, read again when they change; only the newest read shows.
  let marks = $state<{ note: string; view: MarksView }>({ note: "", view: NO_MARKS });
  let markError = $state<{ note: string; text: string } | null>(null);
  // Summary R23: the names the speakers answer of the note shown suggests, by speaker id.
  let suggestions = $state<{ note: string; names: Map<string, string> }>({ note: "", names: new Map() });

  let marksRead = 0;
  async function loadMarks(id: string) {
    const mine = ++marksRead;
    try {
      const view = await invoke<MarksView>("notes_marks", { id });
      if (mine === marksRead) {
        marks = { note: id, view };
      }
    } catch (e) {
      if (mine === marksRead) {
        markError = { note: id, text: String(e) };
      }
    }
  }
  $effect(() => {
    if (detail !== null && detail.status === "ready") {
      void loadMarks(detail.id);
    }
  });
  onMount(() => {
    const stop = listen<{ id: string }>("marks-changed", (event) => {
      if (detail !== null && event.payload.id === detail.id) {
        void loadMarks(detail.id);
      }
    });
    // A save that fails says why, and one saved is read, also on a page opened while it ran, which may have missed its
    // `marks-changed` while it started listening.
    const unwatch = markQueue.watch((id, error) => {
      if (error !== null) {
        markError = { note: id, text: error };
      } else if (detail !== null && detail.id === id) {
        void loadMarks(id);
      }
    });
    return () => {
      unwatch();
      void stop.then((unlisten) => unlisten());
    };
  });
  /** R2: highlights the line, by its id and start, with its comment, or takes its highlight off; the note is the one
   * shown at the click. Whether it was saved comes back. */
  async function mark(
    line: { id: string; startMs: number },
    marked: boolean,
    comment: string | null,
  ): Promise<boolean> {
    if (detail === null) {
      return false;
    }
    const id = detail.id;
    markError = null;
    const saved = await markQueue.run(id, () =>
      invoke("notes_mark", { id, line: line.id, startMs: line.startMs, marked, comment }),
    );
    // A note opened meanwhile keeps its own read.
    if (detail?.id === id) {
      await loadMarks(id);
    }
    return saved;
  }

  // Note R23: the shown note's tabs, made again with the rest of the note.
  let tabs = $state<NoteTabs | null>(null);
  // Note R26: the shown note's transcript, which has the find bar.
  let finder = $state<Transcript | null>(null);

  /** Note R26, shortcuts R7: Ctrl+F finds in the transcript, selecting Transcript first; a draft has none. */
  function onKey(event: KeyboardEvent) {
    if (shown && windowCommand(event) === "find" && detail !== null && detail.status !== "draft") {
      // The bar reads where the focus is before the tab's change can move it.
      void finder?.find();
      tabs?.select("transcript");
    }
  }

  // Summary R22: the line a time in the summary or an answer showed, marked in the transcript of its note.
  let marked = $state<{ note: string; line: string | null } | null>(null);
  function showTime(ms: number) {
    if (detail === null) {
      return;
    }
    // A line the transcript shows: one of only filler words is hidden while the switch is on (fillers R2).
    const shownLines = hideFillers ? detail.lines.filter((l) => withoutFillers(l.text) !== "") : detail.lines;
    const line = lineForTime(shownLines, ms);
    if (line === null) {
      return;
    }
    marked = { note: detail.id, line: line.id };
    // Note R23: the line is in the Transcript tab.
    tabs?.select("transcript");
    void tick().then(() =>
      document
        .querySelector(`ul.lines [data-line-id="${CSS.escape(line.id)}"]`)
        ?.scrollIntoView({ block: "center" }),
    );
    if (audible) {
      player.playFrom(line.startMs);
    }
  }
  // A note opened from elsewhere, once it and its tabs show: its title, then its moment (ask R8).
  let title = $state<NoteTitle | null>(null);

  /** Note R7, R18: a row's Rename opens the shown note's title for editing. */
  export function rename() {
    title?.rename();
  }
  $effect(() => {
    // Only once the page shows the note, so its title can take the focus (note R7).
    if (opening !== null && shown && detail?.id === opening.note && tabs !== null) {
      const { ms, rename } = opening;
      opening = null;
      // Note R22: Home's Rename opens the title's field instead.
      if (rename === true) {
        title?.rename();
      } else {
        title?.focus();
      }
      if (ms !== null) {
        showTime(ms);
      }
    }
  });
  const heardAt = $derived(playbackTimeline(detail?.lines ?? []));
  onMount(() =>
    player.listen((ms) => {
      if (detail === null) {
        heard = null;
        return;
      }
      const line = heardAt(ms);
      if (heard?.note !== detail.id || heard.line !== line) heard = { note: detail.id, line };
    }),
  );
  const playable = $derived(detail !== null && detail.status === "ready" && audioKept);
  // The shown note's player could not play it: its times and speakers no longer offer to.
  let gone = $state(false);
  const shownId = $derived(detail?.id);
  $effect.pre(() => {
    void shownId;
    gone = false;
  });
  const audible = $derived(playable && !gone);
  /** Recording R32: Re-transcribe is offered for a ready note whose audio is kept. */
  const retranscribable = $derived(playable);

  // Playback R4: the message of the last clip saved, shown only with the note it was made from.
  let clip = $state<{ id: string; text: string } | null>(null);
  // Fillers R2: the transcript is shown without filler words while the switch is on; the saved lines keep them.
  let hideFillers = $state(true);
  onMount(() => {
    // The listener is up before the first read, and a change it hears wins over a read that answers later.
    let heard = false;
    const stop = listen<boolean>("fillers-changed", (event) => {
      heard = true;
      hideFillers = event.payload;
    });
    void stop
      .then(() => invoke<boolean>("fillers_get"))
      .then((on) => {
        if (!heard) {
          hideFillers = on;
        }
      });
    return () => void stop.then((unlisten) => unlisten());
  });

  // What takes the focus back after the Re-transcribe question's Cancel: the button on Transcript, else More.
  let more = $state<MenuButton | null>(null);
  let askedFrom: HTMLElement | null = null;

  // Note R20: the note whose transcript Re-transcribe closed to changes while it decides, and the question it waits on,
  // which asks on the page with the focus on its answer; leaving the note is Cancel.
  let closed = $state<string | null>(null);
  let asking = $state<{ id: string; answer: (yes: boolean) => void } | null>(null);
  let againButton = $state<HTMLButtonElement | null>(null);
  // R18 to R20: each read of the note shown holds the changes saved before it, or a transcript made since.
  $effect(() => {
    if (detail !== null) {
      noteShown(detail.id);
    }
  });
  /** R19, R20: a ready note's speaker names and words take changes, except while Re-transcribe closed them. */
  const transcriptEditable = $derived(detail !== null && detail.status === "ready" && closed !== detail.id);
  $effect(() => {
    if (asking !== null && detail?.id !== asking.id) {
      asking.answer(false);
    }
  });

  /** Esc answers a question under the command bar as its Cancel does. */
  const onEscape = (cancel: () => void) => (event: KeyboardEvent) => {
    if (event.key === "Escape") {
      event.preventDefault();
      cancel();
    }
  };

  function retranscribe(id: string, from: HTMLElement | null = null) {
    if (pending) {
      return;
    }
    askedFrom = from;
    error = null;
    sending = null; // one question at a time
    askRetranscribe(id, {
      close: () => {
        if (closed === id) {
          return false;
        }
        closed = id;
        return true;
      },
      reopen: () => {
        if (closed === id) {
          closed = null;
        }
      },
      read: () => invoke<NoteFile | null>("notes_get", { id }),
      ask: () =>
        new Promise<boolean>((resolve) => {
          // A request whose note is no longer shown asks nothing, and never takes the place of the question shown, as
          // Send to webhook's asked while this one waited for the note's saves.
          if (detail?.id !== id || sending !== null) {
            resolve(false);
            return;
          }
          asking?.answer(false);
          asking = {
            id,
            answer: (yes) => {
              asking = null;
              resolve(yes);
            },
          };
          void tick().then(() => againButton?.focus());
        }),
      start: () => invoke("notes_retranscribe", { id }),
    }).catch((e: unknown) => (error = String(e)));
  }

  // Note R27: Share and its menu. Whether the ready note shown has a summary, read again when it changes; the rest is
  // read off the note and what My notes holds as typed.
  let summaryOf = $state<{ note: string; has: boolean; running: string | null }>({
    note: "",
    has: false,
    running: null,
  });
  let summaryRead = 0;
  async function loadSummary(id: string) {
    // Only the newest read counts, so one that answers late never takes back a summary saved since.
    const mine = ++summaryRead;
    const view = await invoke<SummaryView>("notes_summary", { id }).catch(() => null);
    if (view !== null && mine === summaryRead && detail?.id === id) {
      summaryOf = { note: id, has: view.summary !== null, running: view.running };
    }
  }
  // The listener is up before the first read, so a summary saved meanwhile is never missed.
  let summaryHeard = $state(false);
  $effect(() => {
    if (summaryHeard && detail !== null && detail.status === "ready") {
      void loadSummary(detail.id);
    }
  });
  onMount(() => {
    const stop = listen<string>("summary-changed", (event) => {
      if (detail !== null && event.payload === detail.id) {
        void loadSummary(detail.id);
      }
    });
    void stop.then(() => (summaryHeard = true));
    return () => void stop.then((unlisten) => unlisten());
  });
  // Whether a line of the note shown shows, apart from what My notes hold, so typing never reads the transcript again;
  // it stops at the first line that does.
  const transcriptShows = $derived(
    detail !== null && detail.lines.some((l) => (hideFillers ? withoutFillers(l.text) : l.text).trim() !== ""),
  );
  /** What the note shown has to copy now. */
  function copyable(note: NoteFile): Record<NoteTab, boolean> {
    return {
      summary: note.status === "ready" && summaryOf.note === note.id && summaryOf.has,
      notes: myNotes.text(note.id, note.myNotes).trim() !== "",
      transcript: transcriptShows,
    };
  }
  // Note R27, webhook R4: what Share did last, a line under the bar for its note until another Share or export.
  let shared = $state<{ note: string; text: string; failed: boolean } | null>(null);
  // An export saved since takes the line.
  $effect(() => {
    if (exported !== null) {
      shared = null;
    }
  });
  /** Copies one part as saved: the changes still saving go first, as for the export (R4). */
  async function copy(what: NoteTab) {
    if (detail === null) {
      return;
    }
    const id = detail.id;
    const current = clipboardTurn();
    shared = null;
    try {
      let text: Copied;
      if (what === "summary") {
        text = copySummary((await invoke<SummaryView>("notes_summary", { id })).summary?.text ?? "");
      } else {
        if (what === "notes" ? !(await myNotes.saved(id)) : !(await editsSaved(id))) {
          throw what === "notes" ? S.notesMyNotesUnsaved() : S.noteChangeFailed();
        }
        const note = await invoke<NoteFile | null>("notes_get", { id });
        text =
          note === null
            ? { plain: "", html: "" }
            : what === "notes"
              ? copyNotes(note.myNotes)
              : copyTranscript(note, hideFillers);
      }
      if (text.plain !== "" && current()) {
        await toClipboard(text, current);
        shared = { note: id, text: S.summaryCopied(), failed: false };
      }
    } catch (e) {
      shared = { note: id, text: String(e), failed: true };
    }
  }

  // Webhook R4: the webhook as read for the note shown, so Share names its host before the click; the question Send to
  // webhook asks under the bar, which keeps what it named; and whether a send is under way.
  type WebhookView = { host: string | null; format: "json" | "slack"; revision: number };
  let webhook = $state<WebhookView | null>(null);
  let sending = $state<{ note: string; view: WebhookView & { host: string } } | null>(null);
  // Its question goes with its note.
  $effect.pre(() => {
    void shownId;
    sending = null;
  });
  let sendBusy = $state(false);
  let sendButton = $state<HTMLButtonElement | null>(null);
  let share = $state<MenuButton | null>(null);
  function loadWebhook() {
    invoke<WebhookView>("webhook_get").then(
      (view) => (webhook = view),
      () => {},
    );
  }
  // Read again for each note shown, as a webhook saved or removed in Settings meanwhile changes what Share offers.
  $effect(() => {
    if (detail !== null) {
      loadWebhook();
    }
  });
  /** Whether Share can send the note shown to the webhook: a ready note while an address is saved. */
  const sendable = (note: NoteFile) => note.status === "ready" && webhook !== null && webhook.host !== null;

  /** R4: sends the note the question was asked for, to the address and in the format it named, once its changes are
   * saved; what goes is what is saved, the note's own changes as they are at the click. */
  async function send(asked: { note: string; view: WebhookView }) {
    if (sendBusy) {
      return;
    }
    const { note, view } = asked;
    sending = null;
    sendBusy = true;
    // Said while it goes, as Share offers no second Send meanwhile.
    shared = { note, text: S.notesWebhookSending(), failed: false };
    share?.focus();
    try {
      const edits = editsSaved(note);
      if (!(await myNotes.saved(note))) {
        throw S.notesMyNotesUnsaved();
      }
      if (!(await peopleQueue.saved(note))) {
        throw S.peopleUnsaved();
      }
      if (!(await edits)) {
        throw S.noteChangeFailed();
      }
      await invoke("notes_webhook", { id: note, revision: view.revision });
      shared = { note, text: S.notesWebhookSent(), failed: false };
    } catch (e) {
      shared = { note, text: String(e), failed: true };
      loadWebhook();
    } finally {
      sendBusy = false;
    }
  }

  /** Summary R27: Name the call, which writes the title from the saved summary; why it could not start shows on the
   * line under the bar, and a run's failure in Summary, as a run's does. */
  async function nameCall(id: string) {
    if (summaryOf.running !== null) {
      return;
    }
    shared = null;
    try {
      // A title typed just before is saved first, so the click, the later action, is the one that names the call.
      if (!(await editsSaved(id))) {
        throw S.noteChangeFailed();
      }
      await invoke("notes_title", { id });
    } catch (e) {
      shared = { note: id, text: String(e), failed: true };
    }
  }

  /** Share's menu, read as it opens (R27, webhook R4). */
  function shareItems(): MenuItem[] {
    if (detail === null) {
      return [];
    }
    const id = detail.id;
    const view = webhook;
    const run = (item: ShareItem) => {
      if (item.kind === "copy") {
        void copy(item.part);
      } else if (item.kind === "send") {
        if (view !== null && view.host !== null && !sendBusy) {
          shared = null;
          asking?.answer(false); // one question at a time
          sending = { note: id, view: { ...view, host: view.host } };
          void tick().then(() => sendButton?.focus());
        }
      } else if (!pending) {
        shared = null;
        onexport(id);
      }
    };
    const labels: Record<NoteTab, () => string> = {
      summary: S.noteCopySummary,
      notes: S.noteCopyNotes,
      transcript: S.noteCopyTranscript,
    };
    return shareMenu(copyable(detail), sendable(detail) && !sendBusy, canExport(detail)).map(({ item, apart }) => ({
      label: item.kind === "copy" ? labels[item.part]() : item.kind === "send" ? S.notesWebhook() : S.notesActionExport(),
      shortcut: item.kind === "export" ? WINDOW.export : undefined,
      apart,
      onselect: () => run(item),
    }));
  }
  /** More: Re-transcribe while it can run, and Delete, which moves to the Recycle Bin after its Undo notice. */
  function moreMenu(): MenuItem[] {
    if (detail === null) {
      return [];
    }
    const id = detail.id;
    const items: MenuItem[] = [];
    if (retranscribable && !pending && closed !== id) {
      items.push({ label: S.notesActionRetranscribe(), onselect: () => retranscribe(id) });
    }
    if (canTrash(detail)) {
      items.push({ label: S.noteDelete(), apart: items.length > 0, onselect: () => ondelete(id) });
    }
    return items;
  }

  function retry(id: string) {
    void act(() => invoke("notes_retry", { id }));
  }

  const detailProgress = $derived(runningProgress(detail, progress));

  // R34: the page scrolls in the window's `main`. The live transcript follows its bottom only when it was there before
  // the update, so reading older lines keeps its place; Jump to live brings it back.
  let scroller: HTMLElement | null = null;
  let following = $state(true);
  const shownBottom = () =>
    scroller === null || atBottom(scroller.scrollTop, scroller.clientHeight, scroller.scrollHeight);

  function toLive() {
    scroller?.scrollTo({ top: scroller.scrollHeight });
  }

  // R34, note R23: while the note records, Transcript keeps its own follow and place while another tab shows, whatever
  // that panel scrolls: shown again, it follows the live lines if it did, else comes back where it was.
  let transcriptPlace: { note: string; follow: boolean; top: number } | null = null;
  function tabShown(tab: NoteTab) {
    if (detail?.status !== "recording") {
      transcriptPlace = null;
      return;
    }
    if (tab !== "transcript") {
      transcriptPlace = { note: detail.id, follow: following, top: scroller?.scrollTop ?? 0 };
      return;
    }
    // Kept for its own note only: this script outlives each note shown.
    const place = transcriptPlace?.note === detail.id ? transcriptPlace : null;
    void tick().then(() => {
      if (place === null || place.follow) {
        toLive();
        following = true;
      } else {
        scroller?.scrollTo({ top: place.top });
        following = shownBottom();
      }
    });
  }

  onMount(() => {
    scroller = document.querySelector("main");
    const onScroll = () => (following = shownBottom());
    scroller?.addEventListener("scroll", onScroll);
    return () => scroller?.removeEventListener("scroll", onScroll);
  });

  $effect.pre(() => {
    // Read before the new lines reach the page.
    if (detail?.status === "recording" && detail.lines && shownBottom()) {
      void tick().then(toLive);
    }
  });
</script>

<svelte:window onkeydown={onKey} />

{#if detail === null}
  <p class="empty">{S.notesSelect()}</p>
{:else}
  <!-- Everything of one note, made again when another note is shown (note R12, R18 to R20, R23): its header, then the
       Summary, My notes and Transcript tabs. -->
  {#key detail.id}
    <NoteTitle bind:this={title} id={detail.id} title={detail.title} />
    {@const copies = copyable(detail)}
    <div class="head">
      <p class="meta">
        {detail.status === "draft"
          ? S.notesMetaDraft(startText(detail.startLocal, new Date()), statusLabel(detail.status))
          : S.notesMeta(startText(detail.startLocal, new Date()), lengthText(minutes(detail.startMs, detail.endMs)))}
      </p>
      <!-- The command bar, one row beside the start and length (R27): Share, whose menu copies each part, sends to
           the webhook and exports, Name the call while the note has a summary (summary R27), then More with Re-transcribe
           and Delete. A question of either opens under it, and its Cancel gives the focus back to its button. -->
      <div class="commands">
        {#if shareMenu(copies, sendable(detail), canExport(detail)).length > 0}
          <MenuButton bind:this={share} label={S.noteShare()} menu={shareItems}>
            <span class="labelled">
              <span class="icon" aria-hidden="true">{"\uE72D"}</span>
              {S.noteShare()}
              <span class="icon chevron" aria-hidden="true">{"\uE70D"}</span>
            </span>
          </MenuButton>
        {/if}
        {#if detail.status === "ready" && summaryOf.note === detail.id && summaryOf.has}
          {@const id = detail.id}
          <!-- Summary R27: held while a run of the note goes, this one's included. -->
          <button
            type="button"
            title={S.noteTitleWriteTip()}
            aria-disabled={summaryOf.running !== null}
            onclick={() => void nameCall(id)}
          >
            <span class="labelled">
              <span class="icon" aria-hidden="true">{"\uE8AC"}</span>
              {S.noteTitleWrite()}
            </span>
          </button>
        {/if}
        {#if retranscribable || canTrash(detail)}
          <MenuButton bind:this={more} label={S.noteMore()} title={S.noteMore()} menu={moreMenu}>
            <span class="icon" aria-hidden="true">{"\uE712"}</span>
          </MenuButton>
        {/if}
      </div>
    </div>
    {#if retranscribable && asking !== null && asking.id === detail.id}
      {@const { answer } = asking}
      {@const cancel = () => {
        answer(false);
        (askedFrom?.isConnected ? askedFrom : more)?.focus();
      }}
      <!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
      <div class="ask" role="group" aria-labelledby="retranscribe-ask" onkeydown={onEscape(cancel)}>
        <p id="retranscribe-ask">{S.noteRetranscribeAsk()}</p>
        <button type="button" bind:this={againButton} onkeydown={ignoreHeld} onclick={() => answer(true)}>
          {S.notesActionRetranscribe()}
        </button>
        <button type="button" onclick={cancel}>{S.noteCancel()}</button>
      </div>
    {/if}
    {#if sending !== null && sending.note === detail.id}
      {@const asked = sending}
      <!-- Webhook R4: what goes and to which host, named before the click; only Send sends. -->
      {@const cancel = () => {
        sending = null;
        share?.focus();
      }}
      <!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
      <div class="ask" role="group" aria-labelledby="webhook-ask" onkeydown={onEscape(cancel)}>
        <p id="webhook-ask">
          {asked.view.format === "slack"
            ? S.notesWebhookSendsSlack(asked.view.host)
            : S.notesWebhookSends(asked.view.host)}
        </p>
        <button type="button" bind:this={sendButton} onkeydown={ignoreHeld} onclick={() => void send(asked)}>
          {S.briefSend()}
        </button>
        <button type="button" onclick={cancel}>{S.noteCancel()}</button>
      </div>
    {/if}
    <!-- What Share or the export did last for this note: Copied, Sent or Saved to, said as it changes; why not, as an
         alert. -->
    {@const said = shared?.note === detail.id ? shared : null}
    {@const saved = said === null && exported?.id === detail.id ? exported.text : ""}
    <p class="shared" role="status">{said !== null && !said.failed ? said.text : saved}</p>
    {#if said !== null && said.failed}
      <p class="error" role="alert">{said.text}</p>
    {/if}
    <div class="about">
      <People id={detail.id} />
      <CollectionPick id={detail.id} />
    </div>
    {#if editError !== null && editError.note === detail.id}
      <p class="error" role="alert">{editError.text}</p>
    {/if}
    <!-- One quiet line per warning, the same one of both sources as one sentence (R23). -->
    {#each shownWarnings(detail, losses) as { code, kinds } (code)}
      <p class="warning">{warningsLabel(code, kinds)}</p>
    {/each}
    <!-- Note R29: where each source lost sound; a place shows its line in the transcript. -->
    {#each lossLines(losses ?? []) as { source, places, more } (source)}
      <p class="warning losses">
        <span>{S.notesLosses(sourceLabel(source))}</span>
        {#each places as place (place.startMs)}
          {@const at = clock(place.startMs)}
          <button
            type="button"
            class="time"
            onclick={() => showTime(place.startMs)}
            title={S.summaryTimeShow(at)}>{S.notesLossesPlace(at, lossLength(place.lengthMs))}</button
          >
        {/each}
        {#if more > 0}<span>{S.notesLossesMore(String(more))}</span>{/if}
      </p>
    {/each}
    <!-- Note R25: one quiet line when the recording stopped by itself at its call's end. -->
    {@const stopLine = stoppedLine(stopped, detail.endMs)}
    {#if stopLine !== null}
      <p class="meta">{stopLine}</p>
    {/if}
    <AudioCopyLine id={detail.id} />
    {#if detail.error !== null}
      <p class="error" role="alert">
        {errorLabel(detail.error.code, detail.error.detail)}
      </p>
      {#if detail.status === "failed" && detail.error.code !== "audio-missing"}
        <button type="button" onclick={() => retry(detail.id)} aria-disabled={pending}>
          {S.notesActionRetry()}
        </button>
      {/if}
    {/if}
    {#if waiting !== null}
      <p class="progress" role="status">{waiting.label}</p>
      {#if waiting.action !== null}
        {@const { action, step } = waiting}
        <button type="button" onclick={() => onAction(action, step)}>
          {S.notesActionRetryDownload()}
        </button>
      {/if}
    {:else if detailProgress !== null}
      {@const bar = transcribeBar(detailProgress)}
      <!-- R24: the stage's words name the bar, which is the transcribed time of the source's length; a stage with
           nothing to count has a still, full, muted bar, hidden from screen readers, as it says no amount. -->
      <div class="progress">
        <label for="note-progress">{bar.text}</label>
        <progress
          id="note-progress"
          class={{ still: bar.still }}
          value={bar.value}
          max={bar.max}
          aria-hidden={bar.still ? "true" : undefined}
        ></progress>
      </div>
    {/if}
    <NoteTabs bind:this={tabs} id={detail.id} status={detail.status} transcriptControl={playable} onselect={tabShown}>
      {#snippet summary()}
        <!-- A ready note's summary first, what it is opened for, then Ask about this call. -->
        <SummaryPanel
          id={detail.id}
          ontime={showTime}
          speakers={speakerLabels(detail.speakers)}
          onsuggest={(names) => (suggestions = { note: detail?.id ?? "", names })}
        />
        <Ask only={detail.id} ontime={showTime} />
      {/snippet}
      {#snippet notes()}
        <MyNotes
          id={detail.id}
          saved={detail.myNotes}
          focus={startsInMyNotes(detail)}
          named={detail.status === "draft"}
        />
      {/snippet}
      {#snippet transcript()}
        {#if playable}
          <Player id={detail.id} bind:gone />
        {:else if audioDeletion()?.note === detail.id}
          {@const { error: failed } = audioDeletion()!}
          <!-- Recording R31: where the player was, the audio moved, or why not with Delete audio again for what is
               left, as when one of its two files went and the other did not. -->
          {#if failed === null}
            <p class="meta" role="status">{S.playbackAudioDeleted()}</p>
          {:else}
            <p class="error" role="alert">{failed}</p>
          {/if}
        {/if}
        {#if !playable && detail.status === "ready" && audioLeft}
          <!-- Recording R31: a file left of the audio, as one Delete audio could not move or a sweep could not delete,
               with Delete audio for it, whenever the note shows. -->
          <p class="meta">
            {S.playbackAudioLeft()}
            <button
              type="button"
              aria-disabled={audioDeleting() !== null}
              onclick={() => void deleteAudio(detail.id)}>{S.playbackDeleteAudio()}</button
            >
          </p>
        {/if}
        {#if detail.status === "ready"}
          <SpeakerInsights note={detail} playable={audible} />
        {/if}
        <Transcript
          bind:this={finder}
          {detail}
          playable={audible}
          clippable={playable}
          {hideFillers}
          editable={transcriptEditable}
          {heard}
          {marked}
          {marks}
          {markError}
          {suggestions}
          {following}
          {pending}
          {clip}
          {act}
          onmark={mark}
          onclip={(made) => (clip = made)}
          onretranscribe={retranscribable ? (from) => retranscribe(detail.id, from) : null}
          tolive={toLive}
        />
      {/snippet}
    </NoteTabs>
  {/key}
{/if}

<style>
  .meta {
    color: var(--delia-muted);
    font-size: 13px;
  }
  /* People and Collection on one row, wrapping in a narrow column. */
  .about {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px 24px;
    margin: 0 0 4px;
  }
  /* Quiet, in the size of the line under the title; a wrap never leaves one word alone. */
  .warning {
    color: var(--delia-muted);
    margin: 0 0 4px;
    font-size: 13px;
    text-wrap: pretty;
  }
  .losses {
    display: flex;
    flex-wrap: wrap;
    align-items: baseline;
    gap: 4px 6px;
  }
  .progress {
    max-width: 360px;
    margin: 0 0 8px;
    color: var(--delia-muted);
    font-variant-numeric: tabular-nums;
  }
  .progress label {
    display: block;
    margin-bottom: 6px;
  }
  /* No note picked: the line in the middle of the note's place, as Windows' list-and-detail pages have it. */
  .empty {
    margin: 20vh 0 0;
    color: var(--delia-muted);
    text-align: center;
  }
  /* The start and length, and the command bar at the row's end, or under them in a narrow column. */
  .head {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    justify-content: space-between;
    gap: 4px 12px;
    margin-bottom: 8px;
  }
  .head .meta {
    margin: 0;
  }
  /* AppBarButton: no edge or fill until the pointer is on one. */
  .commands {
    display: flex;
    flex-wrap: wrap;
    gap: 4px;
    margin: 0 -8px;
  }
  .commands > :global(button) {
    padding-inline: 8px;
    border-color: transparent;
    background: transparent;
  }
  .commands > :global(button:hover) {
    background: var(--fill-subtle-hover);
  }
  .commands > :global(button:active) {
    background: var(--fill-subtle-pressed);
  }
  /* Share's icon, its name and its arrow. */
  .labelled {
    display: inline-flex;
    align-items: center;
    gap: 8px;
  }
  .chevron {
    font-size: 12px;
  }
  .ask {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 8px;
    margin-bottom: 12px;
  }
  .ask p {
    flex-basis: 100%;
    margin: 0;
  }
  .shared {
    margin: 0 0 8px;
    color: var(--delia-muted);
  }
  /* Kept in the accessibility tree while empty, so what it says next is announced. */
  .shared:empty {
    margin: 0;
  }
</style>
