// Spec: docs/specs/recording.md
// R41: the microphone the recorder takes: Automatic, the default of R15, or one the user chose, kept while it is not
// connected.

import { S } from "./strings.ts";

export interface MicrophoneChoice {
  uid: string;
  name: string;
}

/** The answer of `microphone_get`. */
export interface MicrophoneView {
  /** The choice saved; null is Automatic. */
  chosen: MicrophoneChoice | null;
  /** The name of what Automatic records now. */
  automatic: string | null;
  /** The microphones Windows lists now, by name. */
  choices: MicrophoneChoice[];
}

/** An option of the picker: `value` is a microphone's id, "" Automatic. */
export interface MicrophoneOption {
  value: string;
  label: string;
}

/** R41: Automatic, with what it records now, then each microphone Windows lists, then a chosen one it does not. */
export function microphoneOptions(view: MicrophoneView): MicrophoneOption[] {
  const automatic = view.automatic === null ? S.microphoneAutomatic() : S.microphoneAutomaticNow(view.automatic);
  const options = [{ value: "", label: automatic }, ...view.choices.map((c) => ({ value: c.uid, label: c.name }))];
  const chosen = view.chosen;
  if (chosen !== null && !view.choices.some((c) => c.uid === chosen.uid)) {
    options.push({ value: chosen.uid, label: S.microphoneNotConnected(chosen.name) });
  }
  return options;
}

/** The choice an option stands for, by the name Windows gives it now: null for Automatic, and for a microphone the
 * list no longer has unless it is the one chosen. */
export function choiceOf(view: MicrophoneView, value: string): MicrophoneChoice | null {
  const listed = view.choices.find((c) => c.uid === value);
  if (listed !== undefined) {
    return listed;
  }
  return value !== "" && value === view.chosen?.uid ? view.chosen : null;
}
