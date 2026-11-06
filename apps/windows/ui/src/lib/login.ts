// The Settings switch's reads of launch at login (docs/specs/setup.md R19): it listens for `login-changed` before its
// first read, so a registration while the page opens is not missed, and every answer goes through `latest`, so an
// older read that lands last never replaces a newer one.
import { latest } from "./notes.ts";

export interface FollowedLogin {
  /** Reads the state again, as when the window gets the focus back. */
  refresh(): void;
  /** The switch's own change: runs `set`, says why when it fails, then reads the state Windows has after it, so a
   * read made during the change never decides what the switch shows. */
  change(set: () => Promise<unknown>): Promise<void>;
  /** Stops listening for `login-changed`. */
  stop(): void;
}

export async function followLogin(
  read: () => Promise<string>,
  subscribe: (heard: () => void) => Promise<() => void>,
  show: (state: string) => void,
  fail: (error: string) => void,
): Promise<FollowedLogin> {
  const ask = latest<string>();
  const run = async (asked: () => Promise<string>) => {
    try {
      const state = await ask(asked);
      if (state !== undefined) {
        show(state);
      }
    } catch (e) {
      fail(String(e));
    }
  };
  const refresh = () => void run(read);
  const change = async (set: () => Promise<unknown>) => {
    try {
      await set();
    } catch (e) {
      fail(String(e));
    }
    await run(read);
  };
  const stop = await subscribe(refresh);
  refresh();
  return { refresh, change, stop };
}
