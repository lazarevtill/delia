// The guided setup as the UI shows it (docs/specs/setup.md): the shell's StepView, progress (R8) and the actions of R14.
import { S } from "./strings.ts";

export type StepState = "pending" | "running" | "waitingForUser" | "done" | "failed" | "skipped";

/** One step as the shell's setup commands and the `setup-changed` event send it. */
export interface StepView {
  id: string;
  state: StepState;
  reason: string | null;
  needsUser: boolean;
  /** The share done, from 0 to 1, of a running step that reports it, and of the engine's done step while its set
   * downloads in the background (speech R12). */
  progress: number | null;
}

/** The payload of the shell's `setup-changed` event: every step, and a number that starts at 1 and grows with each change. */
export interface SetupChanged {
  seq: number;
  steps: StepView[];
}

export type Action = "retry" | "skip" | "runAgain" | "openMicSettings";

/**
 * The step list to show. Events can arrive out of order, so the higher `seq` wins. The answer of `setup_view()`
 * goes in as seq 0, so it is shown only until the first event arrives.
 */
export function newest(shown: SetupChanged | null, incoming: SetupChanged): SetupChanged {
  return shown !== null && shown.seq >= incoming.seq ? shown : incoming;
}

export function progress(steps: StepView[]): { done: number; total: number; complete: boolean } {
  const done = steps.filter((s) => s.state === "done" || s.state === "skipped").length;
  return { done, total: steps.length, complete: done === steps.length };
}

/** R14: Settings' Setup opens by itself while a step has failed. */
export function failed(steps: StepView[]): boolean {
  return steps.some((s) => s.state === "failed");
}

/** Whether setup was complete when Delia started, as the shell sets it when it makes the window (R13). */
export const COMPLETE_AT_LAUNCH =
  (globalThis as { deliaSetupCompleteAtLaunch?: boolean }).deliaSetupCompleteAtLaunch === true;

/**
 * R13: what Home and the Notes page say of setup: how far it is until it is complete, then "Ready" until the next
 * launch, then nothing. No steps yet is nothing too, so the window never shows a Ready it has not seen.
 */
export function summary(
  steps: StepView[],
  completeAtLaunch: boolean,
): { kind: "progress"; done: number; total: number } | { kind: "ready" } | null {
  if (steps.length === 0) {
    return null;
  }
  const { done, total, complete } = progress(steps);
  if (!complete) {
    return { kind: "progress", done, total };
  }
  return completeAtLaunch ? null : { kind: "ready" };
}

/** Speech R12: the engine's done step shows the background download of its set as running; it still counts done. */
export function shownState(step: StepView): StepState {
  return step.state === "done" && step.progress !== null ? "running" : step.state;
}

/** R14; R20: a microphone test failed while access is off offers the settings instead of Retry, as it runs again by
 * itself once access is back on. */
export function actions(step: StepView, micDenied = false): Action[] {
  switch (shownState(step)) {
    case "failed":
      return step.id === "mic-test" && micDenied ? ["openMicSettings", "skip"] : ["retry", "skip"];
    case "waitingForUser":
      return ["skip"];
    case "done":
    case "skipped":
      return ["runAgain"];
    default:
      return [];
  }
}

/** The step's name; every step the shell defines has a case here. */
export function stepName(id: string): string {
  switch (id) {
    case "os-version":
      return S.setupStepOsVersion();
    case "disk-space":
      return S.setupStepDiskSpace();
    case "model-diarizer":
      return S.setupStepModelDiarizer();
    case "model-parakeet":

      return S.setupStepModelParakeet();
    case "mic-test":
      return S.setupStepMicTest();
    case "system-audio-test":
      return S.setupStepSystemAudioTest();
    default:
      return id;
  }
}

export function stateLabel(state: StepState): string {
  switch (state) {
    case "pending":
      return S.setupStatePending();
    case "running":
      return S.setupStateRunning();
    case "waitingForUser":
      return S.setupStateWaitingForUser();
    case "done":
      return S.setupStateDone();
    case "failed":
      return S.setupStateFailed();
    case "skipped":
      return S.setupStateSkipped();
  }
}

export function actionLabel(action: Action): string {
  switch (action) {
    case "retry":
      return S.setupActionRetry();
    case "skip":
      return S.setupActionSkip();
    case "runAgain":
      return S.setupActionRunAgain();
    case "openMicSettings":
      return S.permissionsOpenMicSettings();
  }
}
