// Spec: docs/specs/summary.md
// The follow-up email as a draft in the user's mail app (R21): its subject line, its body and the call's people
// that are addresses, as one `mailto:` link of at most `mailto.maxChars` characters.
import config from "../../../../../shared/config/summary.json" with { type: "json" };

export const MAILTO = config.mailto;

const ADDRESS = /^[^\s@]+@[^\s@]+\.[^\s@]+$/u;

/** R21: the link, and whether the body was left out because the link would pass `maxChars`. */
export function mailDraft(
  text: string,
  people: readonly string[],
  maxChars: number = MAILTO.maxChars,
  subjectLabels: readonly string[] = MAILTO.subjectLabels,
): { url: string; bodyLeftOut: boolean } {
  const lines = text.trim().split(/\r?\n/u);
  const label = /^([^:]+):\s*(.*)$/u.exec(lines[0] ?? "");
  const titled = label !== null && subjectLabels.includes(label[1].trim().toLowerCase());
  const subject = titled ? label[2].trim() : "";
  const body = (titled ? lines.slice(1) : lines).join("\n").trim();
  const to = people
    .map((p) => p.trim())
    .filter((p) => ADDRESS.test(p))
    .map(encodeURIComponent)
    .join(",");
  const base = `mailto:${to}?subject=${encodeURIComponent(subject)}`;
  const whole = `${base}&body=${encodeURIComponent(body)}`;
  return whole.length <= maxChars ? { url: whole, bodyLeftOut: false } : { url: base, bodyLeftOut: true };
}
