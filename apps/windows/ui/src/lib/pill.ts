// A Settings switch saved through the shell, the pill's (docs/specs/recording.md R40), the ready notification's (R44)
// and detection's two (docs/specs/detection.md R6): each change is saved in its turn, in the order the
// switch was clicked, as the shortcut's commands are (`captureCommands`), and after the newest one the switch shows
// what is saved, as the launch at login switch does (`followLogin`). A quick second click never loses to the first,
// and neither an older change's failure nor a read that lands late replaces a newer choice.

export interface PillSwitch {
  /** Reads the saved state, as when the page shows. */
  refresh(): Promise<void>;
  /** The switch's own change: shown at once, saved after every change before it, then the saved state shown. */
  change(on: boolean): Promise<void>;
}

export function pillSwitch(
  read: () => Promise<boolean>,
  save: (on: boolean) => Promise<unknown>,
  show: (on: boolean) => void,
  fail: (error: string) => void,
): PillSwitch {
  // Every read and every change takes the next number; only the newest may show what it learns.
  let newest = 0;
  let saving: Promise<unknown> = Promise.resolve();
  const refresh = async () => {
    const mine = ++newest;
    try {
      const saved = await read();
      if (mine === newest) {
        show(saved);
      }
    } catch (e) {
      if (mine === newest) {
        fail(String(e));
      }
    }
  };
  const change = async (on: boolean) => {
    const mine = ++newest;
    show(on);
    const saved = saving.catch(() => {}).then(() => save(on));
    saving = saved;
    try {
      await saved;
    } catch (e) {
      if (mine === newest) {
        fail(String(e));
      }
    }
    if (mine === newest) {
      await refresh();
    }
  };
  return { refresh, change };
}
