// Spec: docs/specs/summary.md
// The follow-up email as a draft in the user's mail app (R21): its subject line, its body and the call's people
// that are addresses, as one `mailto:` link of at most `mailto.maxChars` characters.
import config from "../../../../../shared/config/summary.json" with { type: "json" };

export const MAILTO = config.mailto;

const ADDRESS = /^[^\s@]+@[^\s@]+\.[^\s@]+$/u;

/** R21: the link, and whether something was left out because the link would pass `maxChars`: the body first, then
 * the recipients, then the subject, until it fits. */
export function mailDraft(
  text: string,
  people: readonly string[],
  maxChars: number = MAILTO.maxChars,
  subjectLabels: readonly string[] = MAILTO.subjectLabels,
): { url: string; cut: boolean } {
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
  const tries = [
    `mailto:${to}?subject=${encodeURIComponent(subject)}&body=${encodeURIComponent(body)}`,
    `mailto:${to}?subject=${encodeURIComponent(subject)}`,
    `mailto:?subject=${encodeURIComponent(subject)}`,
    "mailto:",
  ];
  const at = tries.findIndex((url) => url.length <= maxChars);
  const index = at < 0 ? tries.length - 1 : at;
  return { url: tries[index], cut: index > 0 };
}
