// Spec: docs/specs/ask.md R3, R5, R6
/** Unique for a click that reached the shell, even when another page asks or the window is made again. */
export type QuestionTurn = { window: number; pageLoad: number; number: number };

/** Home, a note and a brief share one sequence per window. Dropping a page stops just its own request.
 * Finish telling the shell about a Cancel before letting a new page ask, without waiting for a late answer. */
export function questions(window: number, stop: (turn: QuestionTurn) => Promise<void>) {
  let number = 0;
  let stopping = Promise.resolve();
  return function begin(pageLoad: number) {
    let current: QuestionTurn | null = null;
    let closed = false;
    return {
      async cancel() {
        if (closed) return;
        closed = true;
        if (current !== null) {
          const done = stop(current);
          // Report a failure to this caller. It must not stop future clicks from trying again.
          stopping = Promise.allSettled([stopping, done]).then(() => {});
          await done;
        }
      },
      async send<T>(saved: Promise<void> | null, ask: (turn: QuestionTurn) => Promise<T>): Promise<T | undefined> {
        try {
          if (saved) await saved;
          await stopping;
          if (closed) return;
          current = { window, pageLoad, number: ++number };
          const answer = await ask(current);
          if (!closed) return answer;
        } catch (error) {
          if (!closed) throw error;
        } finally {
          current = null;
        }
      },
    };
  };
}
