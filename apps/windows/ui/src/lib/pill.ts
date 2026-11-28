// A Settings switch saved through the shell, the pill's (docs/specs/recording.md R40), the ready notification's (R44)
// and detection's two (docs/specs/detection.md R6), and a Settings list as Theme and Language (docs/specs/setup.md R24):
// each change is saved in its turn, in the order the switch was clicked, as the shortcut's commands are (`captureCommands`), and after the newest one the switch shows
// what is saved, as the launch at login switch does (`followLogin`). A quick second click never loses to the first,
// and neither an older change's failure nor a read that lands late replaces a newer choice.

export interface PillSwitch<T = boolean> {
  /** Reads the saved state, as when the page shows. */
  refresh(): Promise<void>;
  /** The switch's own change: shown at once, saved after every change before it, then the saved state shown. */
  change(on: T): Promise<void>;
  /** Once every change asked for so far was saved or refused, so another write of the same setting comes after them. */
  settled(): Promise<void>;
}

export function pillSwitch<T = boolean>(
  read: () => Promise<T>,
  save: (on: T) => Promise<unknown>,
  show: (on: T) => void,
  fail: (error: string) => void,
): PillSwitch<T> {
  // Every read and every change takes the next number; only the newest may show what it learns.
  let newest = 0;
  let saving: Promise<unknown> = Promise.resolve();
  // Changes not saved yet: a read that starts meanwhile, as a page shown again does, reads after them and says why the
  // last of them failed, since it takes the newest number and their own read and failure would not show.
  let unsaved = 0;
  const refresh = async () => {
    const mine = ++newest;
    if (unsaved > 0) {
      try {
        await saving;
      } catch (e) {
        if (mine === newest) {
          fail(String(e));
        }
      }
    }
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
  const change = async (on: T) => {
    const mine = ++newest;
    show(on);
    const saved = saving.catch(() => {}).then(() => save(on));
    saving = saved;
    unsaved += 1;
    try {
      await saved;
    } catch (e) {
      if (mine === newest) {
        fail(String(e));
      }
    } finally {
      unsaved -= 1;
    }
    if (mine === newest) {
      await refresh();
    }
  };
  const settled = () => saving.then(
    () => {},
    () => {},
  );
  return { refresh, change, settled };
}
