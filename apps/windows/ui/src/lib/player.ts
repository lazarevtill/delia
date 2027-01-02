// Spec: docs/specs/playback.md
// The note page's player (R2 to R4): where a call's audio is asked for, the line being heard, a speaker's runs played
// in turn, the lines a selection covers, and the one player the page has.
import config from "../../../../../shared/config/playback.json" with { type: "json" };

export const SPEEDS: number[] = config.speeds;

/** R1: the address the window asks the shell for the note's mixed audio. */
export function audioUrl(id: string): string {
  return `http://${config.scheme}.localhost/${encodeURIComponent(id)}`;
}

/** R2: the line heard in note `id`, as the page last heard it; none when it was heard in another note, as transcripts
 * share line ids. */
export function heardIn(heard: { note: string; line: string | null } | null, id: string): string | null {
  return heard !== null && heard.note === id ? heard.line : null;
}

type TimedLine = { id: string; startMs: number; endMs: number };

/** R2: prepare changes to the line heard once per transcript. A shorter reply can end
 * while an earlier line is still playing. Keep only lines that can be heard again. */
export function playbackTimeline(lines: readonly TimedLine[]): (ms: number) => string | null {
  const changes: { at: number; id: string | null }[] = [];
  const active: { end: number; id: string }[] = [];
  function finish() {
    const last = active.pop()!;
    changes.push({ at: last.end, id: active.at(-1)?.id ?? null });
  }
  let previous = -Infinity;
  for (const { startMs, endMs, id } of lines) {
    // Preserve the saved order of a transcript whose starts run backwards.
    if (startMs < previous) return (ms) => lineAt(lines, ms);
    previous = startMs;
    if (endMs <= startMs) continue;
    while (active.length && active[active.length - 1].end <= startMs) finish();
    while (active.length && active[active.length - 1].end <= endMs) active.pop();
    active.push({ end: endMs, id });
    changes.push({ at: startMs, id });
  }
  while (active.length) finish();

  return (ms) => {
    // Upper bound also handles a seek to the exact time when several lines start.
    let low = 0, high = changes.length;
    while (low < high) {
      const mid = Math.floor((low + high) / 2);
      if (changes[mid].at <= ms) low = mid + 1;
      else high = mid;
    }
    return low === 0 ? null : changes[low - 1].id;
  };
}

/** R2: the line being heard at `ms`: the last line that started at or before it and has not ended, else none. */
export function lineAt(lines: readonly TimedLine[], ms: number): string | null {
  let found: string | null = null;
  for (const line of lines) {
    if (line.startMs <= ms && ms < line.endMs) {
      found = line.id;
    }
  }
  return found;
}

/** R3: where a speaker's playback goes at `ms`: on (null) inside one of their runs, to the next run's start, or
 * "stop" after the last. */
export function nextRun(runs: readonly [number, number][], ms: number): number | "stop" | null {
  if (runs.some(([start, end]) => start <= ms && ms < end)) {
    return null;
  }
  const next = runs.find(([start]) => start > ms);
  return next === undefined ? "stop" : next[0];
}

/** R4: span all selected lines, including a longer one that continues beneath the last speaker. */
export function clipRange(
  lines: readonly TimedLine[],
  selected: ReadonlySet<string>,
): { startMs: number; endMs: number } | null {
  let span: { startMs: number; endMs: number } | null = null;
  for (const line of lines) {
    if (!selected.has(line.id)) continue;
    if (span === null) {
      span = { startMs: line.startMs, endMs: line.endMs };
    } else {
      span.startMs = Math.min(span.startMs, line.startMs);
      span.endMs = Math.max(span.endMs, line.endMs);
    }
  }
  return span;
}

/** The page's one player: the audio element that plays the shown note, a speaker's runs it plays in turn, and who
 * hears where it is. */
class Player {
  #audio: HTMLAudioElement | null = null;
  #runs: [number, number][] | null = null;
  #timer: ReturnType<typeof setTimeout> | undefined;
  #listeners = new Set<(ms: number) => void>();

  /** The element that plays now; one taken off the page is paused first, as leaving the page does not stop it. */
  attach(audio: HTMLAudioElement | null): void {
    if (this.#audio !== null && this.#audio !== audio) {
      this.#audio.pause();
    }
    this.#audio = audio;
    this.#stopRuns();
  }

  get ready(): boolean {
    return this.#audio !== null;
  }

  /** R2: plays from `ms`; a speaker's runs stop playing in turn. */
  playFrom(ms: number): void {
    this.#stopRuns();
    this.#start(ms);
  }

  /** R3: plays a speaker's runs in turn, from the first. */
  playRuns(runs: [number, number][]): void {
    if (runs.length === 0) {
      return;
    }
    this.#runs = runs;
    this.#start(runs[0][0]);
  }

  /** The element's time moved: listeners hear it, and a speaker's runs jump to the next or stop. */
  heard(ms: number): void {
    if (this.#runs !== null && this.#audio !== null) {
      const next = nextRun(this.#runs, ms);
      if (next === "stop") {
        this.#stopRuns();
        this.#audio.pause();
      } else if (next !== null) {
        this.#audio.currentTime = next / 1000;
        this.#watch(next);
      } else {
        this.#watch(ms);
      }
    }
    for (const listener of this.#listeners) {
      listener(ms);
    }
  }

  /** The element paused: a run's end needs no watching until it plays again. */
  paused(): void {
    clearTimeout(this.#timer);
  }

  /** Hears where the player is; the returned function stops hearing. */
  listen(listener: (ms: number) => void): () => void {
    this.#listeners.add(listener);
    return () => this.#listeners.delete(listener);
  }

  /** R3: the end of the run being played, at `ms`, kept by a timer at the playing speed, as the element reports its
   * time only now and then. */
  #watch(ms: number): void {
    clearTimeout(this.#timer);
    const audio = this.#audio;
    const run = this.#runs?.find(([start, end]) => start <= ms && ms < end);
    if (audio === null || run === undefined || audio.paused) {
      return;
    }
    const wait = (run[1] - ms) / (audio.playbackRate || 1);
    this.#timer = setTimeout(() => this.heard(audio.currentTime * 1000), Math.max(0, wait));
  }

  #stopRuns(): void {
    this.#runs = null;
    clearTimeout(this.#timer);
  }

  #start(ms: number): void {
    if (this.#audio === null) {
      return;
    }
    this.#audio.currentTime = ms / 1000;
    void this.#audio.play().catch(() => {});
  }
}

export const player = new Player();
