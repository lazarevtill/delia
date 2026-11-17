// Spec: docs/specs/summary.md
// The names the summary pages show for the engines, templates and follow-ups of shared/config/summary.json, and what the
// commands answer.
import { S } from "./strings.ts";

/** One engine as `summary_engines` gives it (R12). */
export interface EngineView {
  id: string;
  protocol: string;
  baseUrl: string;
  model: string;
  keyNeeded: boolean;
  keySaved: boolean;
  endpoint: string | null;
}

export interface EnginesView {
  chosen: string | null;
  engines: EngineView[];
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
  failure: string | null;
  newer: boolean;
}

/** The templates and follow-ups the config has, in its order (R2). */
export const TEMPLATES = ["general", "one-on-one", "standup"] as const;
export const FOLLOW_UPS = ["actions", "email"] as const;

export function engineName(id: string): string {
  switch (id) {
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
    case "custom":
      return S.summaryEngineCustom();
    default:
      return id;
  }
}

export function templateName(id: string): string {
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
