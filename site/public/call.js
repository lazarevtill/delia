// What the made-up call needs that can be tested without a page.

/** Her body, shared/brand/mascot/delia-base.svg, its bottom edge the wave of delia-listening.svg at `level`, 0 to 1. */
export function bodyWithWave(level) {
  const high = Math.min(Math.max(level, 0), 1) * 6;
  const low = (110 + high).toFixed(2);
  const up = (110 - high).toFixed(2);
  return `M55.34 21Q64 6 72.66 21L115.34 95Q124 110 106.68 110C92.45 110 92.45 ${low} 78.23 ${low}S64 ${up} 49.77 ${up}S35.55 110 21.32 110Q4 110 12.66 95Z`;
}

const PAUSE = 450;
const LENGTHS = [1300, 1700, 1300, 900, 1500, 1000];

/** When each line starts and ends, in milliseconds from the start of the call. */
export const SCRIPT = LENGTHS.map((length, line) => {
  const at = 600 + LENGTHS.slice(0, line).reduce((sum, before) => sum + before + PAUSE, 0);
  return { line, at, until: at + length };
});
