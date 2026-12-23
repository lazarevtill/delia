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

export type NoteStatus = "draft" | "recording" | "processing" | "ready" | "failed";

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
  /** The user's own notes, plain text as typed. */
  myNotes: string;
  /** Whether the user renamed a speaker or changed a line's words since the last transcript (note R19, R20). */
  edited: boolean;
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
  /** The setup step of the engine the note waits for (recording R30), or null. */
  waitingFor: string | null;
}

/** One source of the recorder as `recorder-status` sends it. */
export interface SourceStatusView {
  kind: "microphone" | "system";
  connected: boolean;
  device: string;
  level: number;
  warnings: string[];
  /** Recording R41: the chosen microphone `device` stands in for, by name, while it is not connected. */
  standIn?: string;
}

/** The payload of `notes-changed`: the note that changed. */
export interface NotesChanged {
  id: string;
}

/** The payload of `notes-line`: a live line that joined the note being recorded (recording R34). */
export interface NotesLine {
  id: string;
  line: Line;
}

/** The progress of a note being transcribed, as `notes-progress` sends it. */
export interface ProgressView {
  id: string;
  stage: "microphone" | "system" | "speakers" | "saving" | "paused";
  doneMs: number;
  totalMs: number;
}

/** The recorder and the runner as `recorder-status` and `notes_status` send them. `seq` grows with each one, so
 * the newest wins whichever arrives last. `elapsedMs` counts a pause (recording R36). */
export interface StatusView {
  seq: number;
  recording: string | null;
  elapsedMs: number;
  paused: boolean;
  /** Recording R36: a Resume opens the devices again; a Stop was taken and the recording is being saved. */
  resuming?: boolean;
  saving?: boolean;
  sources: SourceStatusView[];
  progress: ProgressView | null;
}
