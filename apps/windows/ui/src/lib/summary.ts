// Spec: docs/specs/summary.md
// The names the summary pages show for the engines, templates and follow-ups of shared/config/summary.json, and what the
// commands answer.
import { S } from "./strings.ts";

/** One engine as `summary_engines` gives it (R12), with whether it writes a ready note's summary by itself (R25). */
export interface EngineView {
  id: string;
  protocol: string;
  baseUrl: string;
  model: string;
  keyNeeded: boolean;
  /** Set only in Settings. Undefined while waiting, null when the OS could not answer. */
  keySaved?: boolean | null;
  keyPageHost?: string | null;
  suggestedModel?: string | null;
  modelOptions?: { base: string; choices: string[]; endpoint: string; other: string } | null;
  endpoint: string | null;
  auto: boolean;
  autoWhenSaved: boolean;
  /** R29: the engine on this PC, which has no address, AI or key to change. */
  onThisPc: boolean;
}

/** R9 R12. Update only the engine object that started the lookup. A reload replaces
 * the whole view, so even a delayed OS reply cannot change a newer view. */
export async function readKeyStatus(
  engine: EngineView,
  read: (preset: string, baseUrl: string) => Promise<boolean | null>,
): Promise<void> {
  if (!engine.onThisPc) {
    engine.keySaved = await read(engine.id, engine.baseUrl).catch(() => null);
  }
}

/** R9 R12. A saved key is shown only beside the address it was saved for. */
export function displayedKey(engine: EngineView, address: string): "saved" | "none" | "unavailable" | "reading" {
  if (engine.keySaved === undefined) {
    return "reading";
  }
  if (engine.keySaved === null) {
    return "unavailable";
  }
  const host = hostOf(address);
  return engine.keySaved && host !== null && host === hostOf(engine.baseUrl) ? "saved" : "none";
}

/** R5 R16: preview the endpoint for a draft without sending or saving anything. Keep a
 * gateway's own endpoint, even if the model name is the same as a provider's. */
export function modelPreview(engine: EngineView, address: string, model: string): { choices: string[]; endpoint: string | null } {
  const options = engine.modelOptions;
  const base = address.trim().replace(/^https:/i, "https:").replace(/\/+$/, "");
  // Match the native R7 checks without letting URL parsing rewrite the path. Show the address as saved.
  const provider = base.replace(/^https:\/\/([a-zA-Z0-9.-]+)(?::443)?(?=\/|$)/, (_, host: string) => "https://" + host.toLowerCase());
  if (options && provider === options.base) {
    const url = options.choices.includes(model.trim()) ? options.endpoint : options.other;
    return { choices: options.choices, endpoint: base + url.slice(options.base.length) };
  }
  return { choices: [], endpoint: address === engine.baseUrl ? engine.endpoint : null };
}

/** R12: a key made at the provider's site belongs to that provider, never a custom gateway. */
export function offersKeyPage(engine: EngineView, address: string): boolean {
  if (!engine.keyPageHost) {
    return false;
  }
  try {
    const url = new URL(address);
    return url.protocol === "https:" && url.hostname === engine.keyPageHost && !url.username && !url.password;
  } catch {
    return false;
  }
}

/** R12 R13: Save key and Check use the fields as they were at the click. A failed save stops the check.
 * Returns true only once the typed key is saved for the shown address. */
export async function saveEngineFields(
  engine: EngineView,
  baseUrl: string,
  model: string,
  key: string,
  send: (name: string, args: Record<string, string>) => Promise<unknown>,
): Promise<boolean> {
  if (engine.onThisPc) {
    return false;
  }
  if (key.trim() && !baseUrl.trim()) {
    throw new Error(S.summaryUrlInvalid());
  }
  if (baseUrl !== engine.baseUrl || model !== engine.model) {
    await send("summary_engine_edit", { id: engine.id, baseUrl, model });
  }
  if (!key.trim()) {
    return false;
  }
  await send("summary_key_set", { preset: engine.id, key, baseUrl, model });
  return true;
}

/** R30: what the download for the engine on this PC is doing, as `summary_local` gives it: one sentence, the share
 * downloaded while it runs, whether Remove and Download are offered, Download anyway with the download's size while the
 * connection's cost holds it back, Use On this PC or Download and use it while another engine or none writes,
 * whether the sentence is why this PC cannot run it, and whether the file is in place. */
export interface LocalView {
  sentence: string;
  percent: number | null;
  remove: boolean;
  download: boolean;
  anyway: string | null;
  offer: "use" | "downloadAndUse" | null;
  unfit: boolean;
  ready: boolean;
}

/** R30: what a note's summary area says of the engine on this PC: how far its download is while it runs and it is the
 * engine or none is (`chosen`); with no engine, Use On this PC once its file is in place, or why this PC cannot run it;
 * else nothing, as Settings says the rest. */
export function localLine(
  local: LocalView | null,
  chosen: EngineView | undefined,
): "progress" | "use" | "unfit" | null {
  if (local === null || (chosen !== undefined && !chosen.onThisPc)) {
    return null;
  }
  if (local.percent !== null) {
    return "progress";
  }
  if (chosen !== undefined) {
    return null;
  }
  return local.offer === "use" ? "use" : local.unfit ? "unfit" : null;
}

/** Summary R29, R30, ask R3, R5, R6: what a page says of where a click's request goes: how far the download of the
 * engine on this PC is while it runs and that engine is the engine or none is (as `localLine`); for that engine while its
 * file is not there and no download runs, why, as Settings says it, and nothing can be sent; that it stays on this PC,
 * never its loopback address; the host of the engine's address; or, with no engine or no address, to choose one. */
export function whereLine(
  engine: EngineView | undefined,
  local: LocalView | null,
): "progress" | "missing" | "here" | "host" | "choose" {
  if (localLine(local, engine) === "progress") {
    return "progress";
  }
  if (engine === undefined || hostOf(engine.endpoint) === null) {
    return "choose";
  }
  if (engine.onThisPc && local !== null && !local.ready) {
    return "missing";
  }
  return engine.onThisPc ? "here" : "host";
}

/** Where a click's request goes, as the note (`summary`), Ask across calls (`ask`) or about one call (`askCall`) and a
 * meeting's Brief (`brief`) name it before the click: for On this PC (`here`) that it stays on this PC and nothing is
 * sent anywhere, never its address; else `host`. */
export function sendsLine(
  where: "here" | "host",
  host: string,
  destination: { kind: "summary" } | { kind: "ask"; calls: number } | { kind: "askCall"; withoutTranscript: boolean } | { kind: "brief"; calls: number },
): string {
  const here = where === "here";
  switch (destination.kind) {
    case "summary":
      return here ? S.summaryOnThisPc() : S.summarySends(host);
    case "ask":
      return here
        ? S.askOnThisPcChosen(String(destination.calls))
        : S.askSendsChosen(String(destination.calls), host);
    case "askCall":
      if (destination.withoutTranscript) {
        return here ? S.askCallOnThisPcNoTranscript() : S.askCallSendsNoTranscript(host);
      }
      return here ? S.askCallOnThisPc() : S.askCallSends(host);
    case "brief":
      return here
        ? S.briefOnThisPc(String(destination.calls))
        : S.briefSends(String(destination.calls), host);
  }
}

/** The engines, the one chosen, and why automatic summaries are paused, if they are (R26). */
export interface EnginesView {
  chosen: string | null;
  engines: EngineView[];
  autoPaused: string | null;
}

/** One saved answer of `notes_summary` (R10). */
export interface SavedAnswer {
  text: string;
  template?: string;
  preset: string;
  model: string;
  createdMs: number;
}

/** A note's summary file and its run, as `notes_summary` gives it (R10, R11, R14). */
export interface SummaryView {
  summary: SavedAnswer | null;
  followUps: Record<string, SavedAnswer>;
  running: string | null;
  /** R24: what the note's automatic run waits for: a call on, or the notes saved ready before it; null for none. */
  waiting: "call" | "queue" | null;
  failure: string | null;
  newer: boolean;
}

/** The user's own templates, the default and whether a newer Delia wrote them, as `summary_templates` gives them
 * (R19, R20). */
export interface TemplatesView {
  templates: { id: string; name: string; instructions: string }[];
  default: string;
  newer: boolean;
}

/** The templates and follow-ups the config has, in its order (R2). */
export const TEMPLATES = ["general", "one-on-one", "standup"] as const;
export const FOLLOW_UPS = ["actions", "email"] as const;

export function engineName(id: string): string {
  switch (id) {
    case "delia":
      return S.summaryEngineDelia();
    case "anthropic":
      return S.summaryEngineAnthropic();
    case "openai":
      return S.summaryEngineOpenai();
    case "litellm":
      return S.summaryEngineLitellm();
    case "llamacpp":
      return S.summaryEngineLlamacpp();
    case "ollama":
      return S.summaryEngineOllama();
    case "lmstudio":
      return S.summaryEngineLmstudio();
    case "responses":
      return S.summaryEngineResponses();
    case "custom":
      return S.summaryEngineCustom();
    default:
      return id;
  }
}

/** R16, R20, collections R4: where the picker starts: the saved summary's template while it is there, else the
 * template of the note's collection while it is there, else the default while it is there, else the first built-in
 * template. */
export function startTemplate(
  builtIn: readonly string[],
  custom: readonly string[],
  chosenDefault: string | null,
  saved: string | null,
  collection: string | null = null,
): string {
  const there = (id: string | null): id is string => id !== null && (builtIn.includes(id) || custom.includes(id));
  if (there(saved)) {
    return saved;
  }
  if (there(collection)) {
    return collection;
  }
  return there(chosenDefault) ? chosenDefault : builtIn[0];
}

/** The note's template picker: the template it shows, whether the user chose it, and the saved summary it started
 * from. */
export interface Picker {
  template: string;
  chosen: boolean;
  pickedFrom: number | null;
}

/** R16, R20: the picker after a read of the note's summary, with the user's templates last read (`own`, null until one
 * read succeeded) and the default then. Until the user chooses, it follows the start, so a start made before the
 * templates could be read is made again once they are; a choice stays until a newer summary is saved or the template
 * it names is no longer there. */
export function pickTemplate(
  picker: Picker,
  saved: { template?: string; createdMs: number } | null,
  own: readonly string[] | null,
  chosenDefault: string | null,
  collection: string | null = null,
): Picker {
  const newer = saved !== null && saved.createdMs !== picker.pickedFrom;
  const pickedFrom = saved !== null && newer ? saved.createdMs : picker.pickedFrom;
  const listed =
    own === null || (TEMPLATES as readonly string[]).includes(picker.template) || own.includes(picker.template);
  if (picker.chosen && !newer && listed) {
    return { ...picker, pickedFrom };
  }
  return {
    template: startTemplate(TEMPLATES, own ?? [], chosenDefault, saved?.template ?? null, collection),
    chosen: false,
    pickedFrom,
  };
}

/** A template's name: a built-in one's from the catalog, the user's own as they named it (R19). */
export function templateName(id: string, own: TemplatesView["templates"] = []): string {
  const mine = own.find((t) => t.id === id);
  if (mine !== undefined) {
    return mine.name;
  }
  switch (id) {
    case "general":
      return S.summaryTemplateGeneral();
    case "one-on-one":
      return S.summaryTemplateOneOnOne();
    case "standup":
      return S.summaryTemplateStandup();
    default:
      return id;
  }
}

export function followUpName(id: string): string {
  switch (id) {
    case "actions":
      return S.summaryFollowUpActions();
    case "email":
      return S.summaryFollowUpEmail();
    default:
      return id;
  }
}

/** The host a request of `endpoint` goes to, as the page names it before the first send (R14); null when unknown. */
export function hostOf(endpoint: string | null): string | null {
  if (endpoint === null) {
    return null;
  }
  try {
    return new URL(endpoint).host;
  } catch {
    return null;
  }
}

/** R25: name the saved destination even when the switch is off. Editing the address never moves the switch. */
export function autoDestination(engine: EngineView, typed: string): { saved: string | null; unsaved: string | null } {
  const saved = hostOf(engine.endpoint);
  const shown = hostOf(typed.trim());
  return { saved, unsaved: saved !== null && shown !== saved ? shown : null };
}

/** R25: no saved address can send anything until the first save. Never show a preference as active consent. */
export function autoSwitchOn(engine: EngineView): boolean {
  return engine.endpoint === null ? engine.autoWhenSaved : engine.auto;
}

/** A successful save is authoritative even if the following refresh fails. An intervening edit takes precedence. */
export function applyAutoChoice(now: EngineView | undefined, saved: EngineView, on: boolean): void {
  if (!now || now.id !== saved.id || now.baseUrl !== saved.baseUrl || now.model !== saved.model) return;
  now.autoWhenSaved = on;
  now.auto = now.endpoint !== null && on;
}

/** R25: the saved fields are preconditions checked under the settings lock. Drafts stay on the page. */
export function autoChoice(engine: EngineView, on: boolean) {
  return { id: engine.id, on, expectedBaseUrl: engine.baseUrl, expectedModel: engine.model };
}

/** R16, R26: whether a read of the engines, `after`, keeps the address and model typed on the page: only when the
 * caller asked to (`keep`), as a pause heard does, and the page already showed the same engine, so another engine
 * chosen meanwhile always gets its own fields. */
export function keepsFields(before: EnginesView | null, after: EnginesView, keep: boolean): boolean {
  return keep && before !== null && before.chosen === after.chosen;
}

/** Wraps a read of the page's state so only the latest call's answer counts: an earlier call that answers or fails
 * later gives null, so a page refreshed at a run's start and again at its end never goes back to the start (R16). */
export function latestRead<T>(load: () => Promise<T>): () => Promise<T | null> {
  let latest = 0;
  return async () => {
    const mine = ++latest;
    try {
      const value = await load();
      return mine === latest ? value : null;
    } catch (e) {
      if (mine === latest) {
        throw e;
      }
      return null;
    }
  };
}
