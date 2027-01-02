// What each version changed, in the user's words, and whether this one's were seen (docs/specs/updates.md R6).
import { S } from "./strings.ts";

export interface Changes {
  version: string;
  lines: (() => string)[];
}

/** The versions given out, the newest first. Raising Delia's version adds its lines here (docs/operations/build.md). */
export const CHANGES: Changes[] = [
  {
    version: "0.7.0",
    lines: [
      S.changesSimplerWindow,
      S.changesAssistantSetup,
      S.changesModelChoices,
      S.changesNarrowWindow,
      S.changesArrowKeys,
      S.changesWhatsNew,
    ],
  },
  { version: "0.6.0", lines: [S.changesClaudeRequest, S.changesSidebarFits, S.changesInstallerNotesStay] },
  { version: "0.5.0", lines: [S.changesAssistantsPage, S.changesToolbarHidden, S.changesNextCallOffered] },
];

const KEY = "deliaChangesSeen";

/** Whether the sidebar offers what `version` changed. Keep the setup-at-launch gate: when it is false and there is
 * no marker, remember the version so completing Setup and relaunching is quiet. This gate is not proof of a fresh
 * install; preserve any existing marker while Setup is incomplete. Unavailable window storage must not block launch. */
export function changesUnseen(version: string, setUpBefore: boolean, storage?: Storage): boolean {
  try {
    const windowStorage = storage ?? globalThis.localStorage;
    const seen = windowStorage.getItem(KEY);
    if (!setUpBefore && seen === null) changesSeen(version, windowStorage);
    return setUpBefore && seen !== version;
  } catch {
    return false;
  }
}

/** Opening Settings records this version if window storage is available. */
export function changesSeen(version: string, storage?: Storage): void {
  try {
    (storage ?? globalThis.localStorage).setItem(KEY, version);
  } catch {
    // A storage restriction must not prevent Settings from opening.
  }
}
