// Delia's own updates as Settings and the sidebar show them (docs/specs/updates.md R4, R5).
import { S } from "./strings.ts";

export type UpdatePhase =
  | { kind: "idle" | "checking" | "current" | "failed" }
  | { kind: "downloading"; version: string; percent: number }
  | { kind: "ready"; version: string };

/** The answer of `update_get`. */
export interface UpdateView {
  /** Whether this build updates itself; without it Settings shows the version alone. */
  available: boolean;
  auto: boolean;
  phase: UpdatePhase;
}

/** The line under the version; empty while there is nothing to say. */
export function phaseText(phase: UpdatePhase): string {
  switch (phase.kind) {
    case "idle":
      return "";
    case "checking":
      return S.updateChecking();
    case "current":
      return S.updateCurrent();
    case "failed":
      return S.updateFailed();
    case "downloading":
      return S.updateDownloading(phase.version, String(phase.percent));
    case "ready":
      return S.updateReady(phase.version);
  }
}

/** Whether Check for updates waits: a look or a download runs already. */
export function checking(phase: UpdatePhase): boolean {
  return phase.kind === "checking" || phase.kind === "downloading";
}
