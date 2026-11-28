// The microphone's permission as the window shows it (docs/specs/setup.md R20): one card while access is off, the
// Record control's wording, and a check each time the window starts or gets the focus, never on a timer.
import type { SourceStatusView } from "./note-file.ts";
import { latest } from "./notes.ts";
import { S } from "./strings.ts";

/** The card shows on Home and the Notes page while access is off and no recording runs. */
export function showsMicCard(micDenied: boolean, recording: string | null): boolean {
  return micDenied && recording === null;
}

/** A source's line while recording: its device, or why it is not recording, a microphone off by the user's choice
 * apart from one that is not connected. */
export function sourceState(source: SourceStatusView, micDenied: boolean): string {
  if (source.connected) {
    // Recording R41: the default stands in for a chosen microphone that is not connected.
    return source.standIn === undefined ? source.device : S.microphoneFallback(source.standIn, source.device);
  }
  return source.kind === "microphone" && micDenied ? S.recordSourceDenied() : S.recordSourceOff();
}

/**
 * Reads whether access is off now, then again on every event `subscribe` hears, the window's focus. Every answer goes
 * through `latest`, so an older read that lands last never replaces a newer one; a failed read keeps what is shown.
 * Returns the stop.
 */
export function followPermissions(
  read: () => Promise<boolean>,
  subscribe: (heard: () => void) => () => void,
  show: (micDenied: boolean) => void,
): () => void {
  const ask = latest<boolean>();
  const check = () => {
    void ask(read).then(
      (denied) => {
        if (denied !== undefined) {
          show(denied);
        }
      },
      () => {},
    );
  };
  const stop = subscribe(check);
  check();
  return stop;
}
