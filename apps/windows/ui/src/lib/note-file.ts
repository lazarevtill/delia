// The note file `notes/<id>/note.json` as the UI reads it (docs/specs/note.md): the canonical JSON the shell's
// `notes_get` returns, verbatim.

export interface NoteError {
  code: string;
  detail: string;
}

export type CaptureWarning =
  | "interrupted"
  | "disconnected"
  | "unavailable"
  | "overrun"
  | "write-failed";

export interface SourceInfo {
  kind: "microphone" | "system";
  devices: string[];
  received: boolean;
  peakPermille: number;
  warnings: CaptureWarning[];
}

export interface Speaker {
  id: string;
  name: string;
  color: number;
  isMe: boolean;
  voicePrint: { model: string; q15: number[] } | null;
}

export interface Line {
  id: string;
  speaker: string;
  startMs: number;
  endMs: number;
  text: string;
}

export type NoteStatus = "recording" | "processing" | "ready" | "failed";

export interface NoteFile {
  schemaVersion: number;
  id: string;
  title: string;
  startMs: number;
  endMs: number | null;
  startLocal: string;
  status: NoteStatus;
  language: "auto" | "ru";
  error: NoteError | null;
  sources: SourceInfo[];
  speakers: Speaker[];
  lines: Line[];
}

/** One note as the list command sends it. */
export interface NoteListItem {
  id: string;
  title: string;
  startMs: number;
  endMs: number | null;
  startLocal: string;
  status: NoteStatus;
  audioKept: boolean;
}

/** One source of the recorder as `recorder-status` sends it. */
export interface SourceStatusView {
  kind: "microphone" | "system";
  connected: boolean;
  device: string;
  level: number;
  warnings: string[];
}

/** The progress of a note being transcribed. */
export interface ProgressView {
  id: string;
  stage: "microphone" | "system" | "speakers" | "saving";
  doneMs: number;
  totalMs: number;
}

/** The recorder and the runner as `recorder-status` sends them. */
export interface StatusView {
  recording: string | null;
  elapsedMs: number;
  canRecord: boolean;
  /** Why Record is off, already localized; null when Record is available. */
  needs: string | null;
  sources: SourceStatusView[];
  progress: ProgressView | null;
}
