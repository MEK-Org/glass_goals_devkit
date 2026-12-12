import { GoalLogEntry, WireDocShownSourcesLogEntry } from "@thkp-eng/goals-types";

export type { WireDocShownSourcesLogEntry };

export const DOC_SHOWN_SOURCES_ENTRY_TYPE = "dSS";
export const DOC_SHOWN_SOURCES_JSON_KEY = "src";

/**
 * Pretty format for Doc Shown Sources Log Entry: which sources' page and time
 * chips a document goal draws. Each string is a `source` as in a gg-doc `src`
 * mark. The newest entry on a goal wins; an empty list, like no entry at all,
 * shows none. Renderers pass it to `deriveDocSeams`.
 */
export interface DocShownSourcesLogEntry extends GoalLogEntry {
  type: typeof DOC_SHOWN_SOURCES_ENTRY_TYPE;
  sources: string[];
}

/** The non-empty strings of [value], or none when it is not a list. */
const sourceList = (value: unknown): string[] =>
  Array.isArray(value)
    ? value.filter((s): s is string => typeof s === "string" && s.length > 0)
    : [];

export function docShownSourcesLogEntryFromWire(
  wire: any,
): DocShownSourcesLogEntry | null {
  if (wire?.t === DOC_SHOWN_SOURCES_ENTRY_TYPE || wire?.type === DOC_SHOWN_SOURCES_ENTRY_TYPE) {
    return {
      id: wire.i ?? wire.id,
      creationTime: wire.cT ?? wire.creationTime,
      path: wire.p || wire.path,
      type: DOC_SHOWN_SOURCES_ENTRY_TYPE,
      sources: sourceList(wire[DOC_SHOWN_SOURCES_JSON_KEY] ?? wire.sources),
    };
  }
  return null;
}

export function docShownSourcesLogEntryToWire(
  pretty: DocShownSourcesLogEntry,
): WireDocShownSourcesLogEntry {
  const wire: any = {
    i: pretty.id,
    cT: pretty.creationTime,
    t: DOC_SHOWN_SOURCES_ENTRY_TYPE,
  };
  if (pretty.path) wire.p = pretty.path;
  wire[DOC_SHOWN_SOURCES_JSON_KEY] = [...pretty.sources];
  return wire as WireDocShownSourcesLogEntry;
}

/**
 * The sources whose chips the newest shown-sources entry of [log], a goal's
 * log newest first, draws; empty when none is set (the default).
 */
export function getDocShownSources(
  log: Iterable<{ type?: unknown; [field: string]: unknown }>,
): Set<string> {
  for (const entry of log) {
    if (entry.type === DOC_SHOWN_SOURCES_ENTRY_TYPE) return new Set(sourceList(entry.sources));
  }
  return new Set();
}
