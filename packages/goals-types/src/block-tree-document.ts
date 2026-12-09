/**
 * Block-Tree Document JSON, version 1 (MEK-Org/glass_goals_devkit#86).
 *
 * A document is stored as a canonical JSON string inside the existing
 * `DocumentContentsEntry` text payload:
 *
 *     {"format":"gg-doc","v":1,"blocks":[...]}
 *
 * Legacy Markdown documents stay readable: anything that is not a JSON object
 * whose `format` is `"gg-doc"` is not a Block-Tree document. A gg-doc with an
 * integer `v` above 1 raises {@link UnsupportedBlockTreeDocumentVersionError},
 * and a malformed v1 gg-doc raises {@link InvalidBlockTreeDocumentError}, so
 * neither is ever mistaken for Markdown text.
 *
 * The Dart twin is `package:goals_types/src/block_tree_document.dart`. Both
 * validate in the same order and report the same JSON-pointer `path` for the
 * first problem; the shared fixtures in
 * `packages/goals_types/test/fixtures/block_tree_document_v1/` pin that parity.
 *
 * Offsets are UTF-16 code units, matching both a JS `string` and a Dart
 * `String`.
 */

export const BLOCK_TREE_DOCUMENT_FORMAT = "gg-doc";
export const BLOCK_TREE_DOCUMENT_VERSION = 1;

/** The kind segments a block or inline goal reference path ends in. */
export const DOC_REFERENCE_KINDS = [
  "comp",
  "name",
  "item",
  "tree",
  "citation",
] as const;

export type DocMarkKind =
  | "bold"
  | "italics"
  | "strikethrough"
  | "code"
  | "underline"
  | "link";

/** A styled range `[a, b)` of a {@link DocRichText}. */
export type DocMark =
  | {k: Exclude<DocMarkKind, "link">; a: number; b: number}
  | {k: "link"; a: number; b: number; href: string};

/** A zero-width point at offset `at` of a {@link DocRichText}. */
export type DocEmbed =
  | {k: "ref"; at: number; path: string; summary?: string}
  | {
      k: "page";
      at: number;
      source: string;
      pdfPage?: number;
      page?: string;
      inline?: true;
    }
  | {k: "timestamp"; at: number; source: string; time: number; inline?: true}
  | {k: "hl-start" | "hl-end"; at: number; id: string}
  /**
   * A note covering no text. A footnote is a note too: its kind and label
   * live on the note goal (`DocNoteLogEntry`), not in the document.
   */
  | {k: "note"; at: number; goal: string}
  /**
   * A ranged note covers the text between its `note-start` and the
   * `note-end` with the same id. A start or end whose partner is not in the
   * document is inert and tints nothing. A split note gets a complete range
   * on each side, both pointing at the same note goal.
   */
  | {k: "note-start" | "note-end"; at: number; id: string; goal: string};

export interface DocRichText {
  s: string;
  marks?: DocMark[];
  embeds?: DocEmbed[];
}

export interface DocParagraph {
  t: "paragraph";
  text: DocRichText;
}
export interface DocHeading {
  t: "heading";
  level: number;
  text: DocRichText;
}
export interface DocQuote {
  t: "quote";
  blocks: DocBlock[];
}
export interface DocListItem {
  blocks: DocBlock[];
}
/** A list item, or a page/timestamp boundary between two items. */
export type DocListChild = DocListItem | DocPageBreak | DocTimestamp;
export interface DocList {
  t: "list";
  ordered: boolean;
  start?: number;
  items: DocListChild[];
}
export interface DocCode {
  t: "code";
  text: string;
  lang?: string;
}
export interface DocRule {
  t: "hr";
}
export interface DocTable {
  t: "table";
  header: DocRichText[];
  rows: DocRichText[][];
}
export interface DocImage {
  t: "image";
  url: string;
  alt?: string;
}
/**
 * A PDF, drawn from page [startPage] to page [endPage] (1-based, inclusive).
 * A missing bound runs to that end of the document.
 */
export interface DocPdf {
  t: "pdf";
  url: string;
  alt?: string;
  startPage?: number;
  endPage?: number;
}
/**
 * A video, played from [startTime] to [endTime] seconds. A missing bound runs
 * to that end of the video.
 */
export interface DocVideo {
  t: "video";
  url: string;
  alt?: string;
  startTime?: number;
  endTime?: number;
}
/**
 * An audio recording, played from [startTime] to [endTime] seconds. A missing
 * bound runs to that end of the recording.
 */
export interface DocAudio {
  t: "audio";
  url: string;
  alt?: string;
  startTime?: number;
  endTime?: number;
}
export interface DocPageBreak {
  t: "page";
  source: string;
  pdfPage?: number;
  page?: string;
}
export interface DocTimestamp {
  t: "timestamp";
  source: string;
  time: number;
}
export interface DocRef {
  t: "ref";
  path: string;
  summary?: string;
}

export type DocBlock =
  | DocParagraph
  | DocHeading
  | DocQuote
  | DocList
  | DocCode
  | DocRule
  | DocTable
  | DocImage
  | DocPdf
  | DocVideo
  | DocAudio
  | DocPageBreak
  | DocTimestamp
  | DocRef;

export interface BlockTreeDocument {
  format: typeof BLOCK_TREE_DOCUMENT_FORMAT;
  v: typeof BLOCK_TREE_DOCUMENT_VERSION;
  blocks: DocBlock[];
}

/** A gg-doc that cannot be read as a version-1 Block-Tree document. */
export class BlockTreeDocumentError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "BlockTreeDocumentError";
  }
}

/** A gg-doc written by a newer format version than this reader knows. */
export class UnsupportedBlockTreeDocumentVersionError extends BlockTreeDocumentError {
  readonly version: number;
  constructor(version: number) {
    super(
      `Block-Tree document version ${version} is newer than the supported ` +
        `version ${BLOCK_TREE_DOCUMENT_VERSION}`,
    );
    this.name = "UnsupportedBlockTreeDocumentVersionError";
    this.version = version;
  }
}

/** A gg-doc whose structure breaks the version-1 schema at {@link path}. */
export class InvalidBlockTreeDocumentError extends BlockTreeDocumentError {
  /** JSON pointer to the first invalid value, `""` for the envelope. */
  readonly path: string;
  readonly reason: string;
  constructor(path: string, reason: string) {
    super(`Invalid Block-Tree document at "${path}": ${reason}`);
    this.name = "InvalidBlockTreeDocumentError";
    this.path = path;
    this.reason = reason;
  }
}

type JsonObject = Record<string, unknown>;

const isObject = (value: unknown): value is JsonObject =>
  typeof value === "object" && value !== null && !Array.isArray(value);

/**
 * Whether [object] has its own [key]. A key whose value is `undefined` (only
 * possible for an in-memory document, never decoded JSON) counts as absent.
 */
const has = (object: JsonObject, key: string): boolean =>
  Object.prototype.hasOwnProperty.call(object, key) && object[key] !== undefined;

const invalid = (path: string, reason: string): never => {
  throw new InvalidBlockTreeDocumentError(path, reason);
};

function expectObject(value: unknown, path: string): JsonObject {
  if (!isObject(value)) invalid(path, "expected an object");
  return value as JsonObject;
}

function expectArray(value: unknown, path: string): unknown[] {
  if (!Array.isArray(value)) invalid(path, "expected an array");
  return value as unknown[];
}

function expectKeys(object: JsonObject, allowed: readonly string[], path: string) {
  const extra = Object.keys(object).filter(
    (key) => has(object, key) && !allowed.includes(key),
  );
  if (extra.length > 0) {
    invalid(path, `unknown keys: ${extra.sort().join(", ")}`);
  }
}

function expectString(object: JsonObject, key: string, path: string): string {
  const value = has(object, key) ? object[key] : undefined;
  if (typeof value !== "string") invalid(`${path}/${key}`, "expected a string");
  return value as string;
}

function expectNonEmptyString(object: JsonObject, key: string, path: string): string {
  const value = expectString(object, key, path);
  if (value.length === 0) invalid(`${path}/${key}`, "expected a non-empty string");
  return value;
}

function optionalNonEmptyString(
  object: JsonObject,
  key: string,
  path: string,
): string | undefined {
  if (!has(object, key)) return undefined;
  return expectNonEmptyString(object, key, path);
}

/** A whole number in the IEEE-754 safe-integer range. */
const isSafeInteger = (value: unknown): value is number =>
  typeof value === "number" && Number.isSafeInteger(value);

function expectInteger(
  object: JsonObject,
  key: string,
  path: string,
  min: number,
  max = Number.MAX_SAFE_INTEGER,
): number {
  const value = has(object, key) ? object[key] : undefined;
  if (!isSafeInteger(value)) invalid(`${path}/${key}`, "expected an integer");
  const integer = value as number;
  if (integer < min || integer > max) {
    invalid(`${path}/${key}`, `expected an integer in [${min}, ${max}]`);
  }
  // Normalise -0 so encoding never depends on how a zero was written.
  return integer === 0 ? 0 : integer;
}

function expectBoolean(object: JsonObject, key: string, path: string): boolean {
  const value = has(object, key) ? object[key] : undefined;
  if (typeof value !== "boolean") invalid(`${path}/${key}`, "expected a boolean");
  return value as boolean;
}

function optionalTrue(object: JsonObject, key: string, path: string): true | undefined {
  if (!has(object, key)) return undefined;
  if (object[key] !== true) {
    invalid(`${path}/${key}`, "expected true; omit the key for false");
  }
  return true;
}

function expectSeconds(object: JsonObject, key: string, path: string): number {
  const value = has(object, key) ? object[key] : undefined;
  if (
    typeof value !== "number" ||
    !Number.isFinite(value) ||
    value < 0 ||
    value > Number.MAX_SAFE_INTEGER
  ) {
    invalid(`${path}/${key}`, "expected finite non-negative seconds");
  }
  return (value as number) === 0 ? 0 : (value as number);
}

const isHighSurrogate = (unit: number) => unit >= 0xd800 && unit <= 0xdbff;
const isLowSurrogate = (unit: number) => unit >= 0xdc00 && unit <= 0xdfff;

/** The offset of the first unpaired surrogate in [s], or -1. */
function unpairedSurrogate(s: string): number {
  for (let i = 0; i < s.length; i++) {
    const unit = s.charCodeAt(i);
    if (isHighSurrogate(unit)) {
      if (i + 1 < s.length && isLowSurrogate(s.charCodeAt(i + 1))) {
        i++;
        continue;
      }
      return i;
    }
    if (isLowSurrogate(unit)) return i;
  }
  return -1;
}

/** Whether [offset] falls between the two halves of a surrogate pair. */
const splitsSurrogatePair = (s: string, offset: number) =>
  offset > 0 &&
  offset < s.length &&
  isHighSurrogate(s.charCodeAt(offset - 1)) &&
  isLowSurrogate(s.charCodeAt(offset));

const GOAL_ID = "[^/?#\\s]+";
const GOAL_ID_PATTERN = new RegExp(`^${GOAL_ID}$`);
const REFERENCE_PATH_PATTERN = new RegExp(
  `^gg://${GOAL_ID}(?:/${GOAL_ID})*/(?:${DOC_REFERENCE_KINDS.join("|")})$`,
);
const ASSET_SOURCE_PREFIX = "gg://a/";

function expectReferencePath(object: JsonObject, key: string, path: string): string {
  const value = expectString(object, key, path);
  if (!REFERENCE_PATH_PATTERN.test(value)) {
    invalid(
      `${path}/${key}`,
      `expected gg://<goal>/…/<${DOC_REFERENCE_KINDS.join("|")}>`,
    );
  }
  return value;
}

function expectGoalId(object: JsonObject, key: string, path: string): string {
  const value = expectString(object, key, path);
  if (!GOAL_ID_PATTERN.test(value)) invalid(`${path}/${key}`, "expected a goal id");
  return value;
}

/**
 * The page fields shared by a page block and a page embed. An asset series
 * (`gg://a/…`) needs a positive `pdfPage` and may name a printed `page`; a
 * citation series needs a printed `page` and has no `pdfPage`.
 */
function readPageFields(
  object: JsonObject,
  path: string,
): {source: string; pdfPage?: number; page?: string} {
  const source = expectNonEmptyString(object, "source", path);
  if (source.startsWith(ASSET_SOURCE_PREFIX)) {
    if (source.length === ASSET_SOURCE_PREFIX.length) {
      invalid(`${path}/source`, "expected an asset id after gg://a/");
    }
    const pdfPage = expectInteger(object, "pdfPage", path, 1);
    const page = optionalNonEmptyString(object, "page", path);
    return {source, pdfPage, ...(page === undefined ? {} : {page})};
  }
  if (has(object, "pdfPage")) {
    invalid(`${path}/pdfPage`, "only an asset series (gg://a/…) has a pdfPage");
  }
  return {source, page: expectNonEmptyString(object, "page", path)};
}

function readTimestampSource(object: JsonObject, path: string): string {
  const source = expectString(object, "source", path);
  if (
    !source.startsWith(ASSET_SOURCE_PREFIX) ||
    source.length === ASSET_SOURCE_PREFIX.length
  ) {
    invalid(`${path}/source`, "expected a video asset source gg://a/<asset>");
  }
  return source;
}

const SIMPLE_MARKS = new Set(["bold", "italics", "strikethrough", "code", "underline"]);

function readMark(value: unknown, s: string, path: string): DocMark {
  const object = expectObject(value, path);
  const k = has(object, "k") ? object["k"] : undefined;
  if (typeof k !== "string" || !(SIMPLE_MARKS.has(k) || k === "link")) {
    invalid(`${path}/k`, "unknown mark kind");
  }
  expectKeys(object, k === "link" ? ["k", "a", "b", "href"] : ["k", "a", "b"], path);
  const a = expectInteger(object, "a", path, 0, s.length);
  const b = expectInteger(object, "b", path, 0, s.length);
  if (a >= b) invalid(`${path}/b`, "expected a < b");
  if (splitsSurrogatePair(s, a)) invalid(`${path}/a`, "splits a surrogate pair");
  if (splitsSurrogatePair(s, b)) invalid(`${path}/b`, "splits a surrogate pair");
  if (k === "link") {
    return {k, a, b, href: expectNonEmptyString(object, "href", path)};
  }
  return {k: k as Exclude<DocMarkKind, "link">, a, b};
}

function readEmbed(value: unknown, s: string, path: string): DocEmbed {
  const object = expectObject(value, path);
  const k = has(object, "k") ? object["k"] : undefined;
  const at = (keys: readonly string[]) => {
    expectKeys(object, keys, path);
    const offset = expectInteger(object, "at", path, 0, s.length);
    if (splitsSurrogatePair(s, offset)) invalid(`${path}/at`, "splits a surrogate pair");
    return offset;
  };
  switch (k) {
    case "ref": {
      const offset = at(["k", "at", "path", "summary"]);
      const refPath = expectReferencePath(object, "path", path);
      const summary = optionalNonEmptyString(object, "summary", path);
      return {k, at: offset, path: refPath, ...(summary === undefined ? {} : {summary})};
    }
    case "page": {
      const offset = at(["k", "at", "source", "pdfPage", "page", "inline"]);
      const fields = readPageFields(object, path);
      const inline = optionalTrue(object, "inline", path);
      return {k, at: offset, ...fields, ...(inline ? {inline} : {})};
    }
    case "timestamp": {
      const offset = at(["k", "at", "source", "time", "inline"]);
      const source = readTimestampSource(object, path);
      const time = expectSeconds(object, "time", path);
      const inline = optionalTrue(object, "inline", path);
      return {k, at: offset, source, time, ...(inline ? {inline} : {})};
    }
    case "hl-start":
    case "hl-end": {
      const offset = at(["k", "at", "id"]);
      return {k, at: offset, id: expectNonEmptyString(object, "id", path)};
    }
    case "note": {
      const offset = at(["k", "at", "goal"]);
      return {k, at: offset, goal: expectGoalId(object, "goal", path)};
    }
    case "note-start":
    case "note-end": {
      const offset = at(["k", "at", "id", "goal"]);
      const id = expectNonEmptyString(object, "id", path);
      return {k, at: offset, id, goal: expectGoalId(object, "goal", path)};
    }
    default:
      return invalid(`${path}/k`, "unknown embed kind");
  }
}

function readRichText(value: unknown, path: string): DocRichText {
  const object = expectObject(value, path);
  expectKeys(object, ["s", "marks", "embeds"], path);
  const s = expectString(object, "s", path);
  const unpaired = unpairedSurrogate(s);
  if (unpaired >= 0) invalid(`${path}/s`, `unpaired surrogate at ${unpaired}`);
  const marks =
    has(object, "marks")
      ? expectArray(object["marks"], `${path}/marks`).map((mark, i) =>
          readMark(mark, s, `${path}/marks/${i}`),
        )
      : [];
  const embeds =
    has(object, "embeds")
      ? expectArray(object["embeds"], `${path}/embeds`).map((embed, i) =>
          readEmbed(embed, s, `${path}/embeds/${i}`),
        )
      : [];
  for (let i = 1; i < embeds.length; i++) {
    if (embeds[i].at < embeds[i - 1].at) {
      invalid(`${path}/embeds/${i}/at`, "embeds must be ordered by offset");
    }
  }
  return {
    s,
    ...(marks.length > 0 ? {marks} : {}),
    ...(embeds.length > 0 ? {embeds} : {}),
  };
}

function readBlocks(value: unknown, path: string): DocBlock[] {
  return expectArray(value, path).map((block, i) => readBlock(block, `${path}/${i}`));
}

function readPageBreak(object: JsonObject, path: string): DocPageBreak {
  expectKeys(object, ["t", "source", "pdfPage", "page"], path);
  return {t: "page", ...readPageFields(object, path)};
}

function readTimestamp(object: JsonObject, path: string): DocTimestamp {
  expectKeys(object, ["t", "source", "time"], path);
  const source = readTimestampSource(object, path);
  return {t: "timestamp", source, time: expectSeconds(object, "time", path)};
}

/** The `url` and optional `alt` every media block starts with. */
function readMediaSource(object: JsonObject, path: string): {url: string; alt?: string} {
  const url = expectNonEmptyString(object, "url", path);
  const alt = optionalNonEmptyString(object, "alt", path);
  return {url, ...(alt === undefined ? {} : {alt})};
}

function readPdf(object: JsonObject, path: string): DocPdf {
  expectKeys(object, ["t", "url", "alt", "startPage", "endPage"], path);
  const source = readMediaSource(object, path);
  const startPage = has(object, "startPage")
    ? expectInteger(object, "startPage", path, 1)
    : undefined;
  const endPage = has(object, "endPage")
    ? expectInteger(object, "endPage", path, 1)
    : undefined;
  if (startPage !== undefined && endPage !== undefined && endPage < startPage) {
    invalid(`${path}/endPage`, "expected endPage >= startPage");
  }
  return {
    t: "pdf",
    ...source,
    ...(startPage === undefined ? {} : {startPage}),
    ...(endPage === undefined ? {} : {endPage}),
  };
}

function readClip<T extends "video" | "audio">(
  t: T,
  object: JsonObject,
  path: string,
): {t: T; url: string; alt?: string; startTime?: number; endTime?: number} {
  expectKeys(object, ["t", "url", "alt", "startTime", "endTime"], path);
  const source = readMediaSource(object, path);
  const startTime = has(object, "startTime")
    ? expectSeconds(object, "startTime", path)
    : undefined;
  const endTime = has(object, "endTime") ? expectSeconds(object, "endTime", path) : undefined;
  if (endTime !== undefined && endTime <= (startTime ?? 0)) {
    invalid(`${path}/endTime`, "expected endTime after startTime");
  }
  return {
    t,
    ...source,
    ...(startTime === undefined ? {} : {startTime}),
    ...(endTime === undefined ? {} : {endTime}),
  };
}

function readListChild(value: unknown, path: string): DocListChild {
  const object = expectObject(value, path);
  if (!(has(object, "t"))) {
    expectKeys(object, ["blocks"], path);
    return {blocks: readBlocks(object["blocks"], `${path}/blocks`)};
  }
  switch (has(object, "t") ? object["t"] : undefined) {
    case "page":
      return readPageBreak(object, path);
    case "timestamp":
      return readTimestamp(object, path);
    default:
      return invalid(`${path}/t`, "a list child is an item, a page or a timestamp");
  }
}

function readBlock(value: unknown, path: string): DocBlock {
  const object = expectObject(value, path);
  switch (has(object, "t") ? object["t"] : undefined) {
    case "paragraph":
      expectKeys(object, ["t", "text"], path);
      return {t: "paragraph", text: readRichText(object["text"], `${path}/text`)};
    case "heading": {
      expectKeys(object, ["t", "level", "text"], path);
      const level = expectInteger(object, "level", path, 1, 6);
      return {t: "heading", level, text: readRichText(object["text"], `${path}/text`)};
    }
    case "quote":
      expectKeys(object, ["t", "blocks"], path);
      return {t: "quote", blocks: readBlocks(object["blocks"], `${path}/blocks`)};
    case "list": {
      expectKeys(object, ["t", "ordered", "start", "items"], path);
      const ordered = expectBoolean(object, "ordered", path);
      let start: number | undefined;
      if (has(object, "start")) {
        if (!ordered) invalid(`${path}/start`, "only an ordered list has a start");
        start = expectInteger(object, "start", path, 1);
      }
      const items = expectArray(object["items"], `${path}/items`).map((item, i) =>
        readListChild(item, `${path}/items/${i}`),
      );
      return {t: "list", ordered, ...(start === undefined ? {} : {start}), items};
    }
    case "code": {
      expectKeys(object, ["t", "text", "lang"], path);
      const text = expectString(object, "text", path);
      const lang = optionalNonEmptyString(object, "lang", path);
      return {t: "code", text, ...(lang === undefined ? {} : {lang})};
    }
    case "hr":
      expectKeys(object, ["t"], path);
      return {t: "hr"};
    case "table": {
      expectKeys(object, ["t", "header", "rows"], path);
      const header = expectArray(object["header"], `${path}/header`).map((cell, i) =>
        readRichText(cell, `${path}/header/${i}`),
      );
      if (header.length === 0) invalid(`${path}/header`, "expected at least one column");
      const rows = expectArray(object["rows"], `${path}/rows`).map((row, r) => {
        const cells = expectArray(row, `${path}/rows/${r}`);
        if (cells.length !== header.length) {
          invalid(`${path}/rows/${r}`, `expected ${header.length} cells`);
        }
        return cells.map((cell, c) => readRichText(cell, `${path}/rows/${r}/${c}`));
      });
      return {t: "table", header, rows};
    }
    case "image": {
      expectKeys(object, ["t", "url", "alt"], path);
      const url = expectNonEmptyString(object, "url", path);
      const alt = optionalNonEmptyString(object, "alt", path);
      return {t: "image", url, ...(alt === undefined ? {} : {alt})};
    }
    case "pdf":
      return readPdf(object, path);
    case "video":
      return readClip("video", object, path);
    case "audio":
      return readClip("audio", object, path);
    case "page":
      return readPageBreak(object, path);
    case "timestamp":
      return readTimestamp(object, path);
    case "ref": {
      expectKeys(object, ["t", "path", "summary"], path);
      const refPath = expectReferencePath(object, "path", path);
      const summary = optionalNonEmptyString(object, "summary", path);
      return {t: "ref", path: refPath, ...(summary === undefined ? {} : {summary})};
    }
    default:
      return invalid(`${path}/t`, "unknown block type");
  }
}

/**
 * Validates a decoded JSON value as a version-1 Block-Tree document and
 * returns its canonical form.
 *
 * Throws {@link UnsupportedBlockTreeDocumentVersionError} for a gg-doc with
 * an integer `v` above 1, and {@link InvalidBlockTreeDocumentError} for
 * anything else that is not a valid version-1 gg-doc (including a value with
 * no `"format": "gg-doc"`).
 */
export function parseBlockTreeDocument(value: unknown): BlockTreeDocument {
  if (!isObject(value)) return invalid("", "expected an object");
  if (!has(value, "format") || value["format"] !== BLOCK_TREE_DOCUMENT_FORMAT) {
    return invalid("/format", `expected "${BLOCK_TREE_DOCUMENT_FORMAT}"`);
  }
  const v = has(value, "v") ? value["v"] : undefined;
  if (isSafeInteger(v) && v > BLOCK_TREE_DOCUMENT_VERSION) {
    throw new UnsupportedBlockTreeDocumentVersionError(v);
  }
  if (v !== BLOCK_TREE_DOCUMENT_VERSION) {
    invalid("/v", `expected ${BLOCK_TREE_DOCUMENT_VERSION}`);
  }
  expectKeys(value, ["format", "v", "blocks"], "");
  return {
    format: BLOCK_TREE_DOCUMENT_FORMAT,
    v: BLOCK_TREE_DOCUMENT_VERSION,
    blocks: readBlocks(value["blocks"], "/blocks"),
  };
}

/** Whether [raw], after JSON whitespace, opens a JSON object. */
function opensJsonObject(raw: string): boolean {
  for (let i = 0; i < raw.length; i++) {
    const c = raw[i];
    if (c === " " || c === "\t" || c === "\n" || c === "\r") continue;
    return c === "{";
  }
  return false;
}

/**
 * Reads stored document contents as a Block-Tree document.
 *
 * Returns `null` when [raw] is not a gg-doc at all — not JSON, not a JSON
 * object, or an object without `"format": "gg-doc"` — so the caller reads it
 * as legacy Markdown. Throws {@link UnsupportedBlockTreeDocumentVersionError}
 * or {@link InvalidBlockTreeDocumentError} for a gg-doc this reader cannot
 * accept; such contents must not be shown or edited as Markdown text.
 */
export function tryDecodeBlockTreeDocument(raw: string): BlockTreeDocument | null {
  if (!opensJsonObject(raw)) return null;
  let value: unknown;
  try {
    value = JSON.parse(raw);
  } catch {
    return null;
  }
  if (
    !isObject(value) ||
    !has(value, "format") ||
    value["format"] !== BLOCK_TREE_DOCUMENT_FORMAT
  ) {
    return null;
  }
  return parseBlockTreeDocument(value);
}

/** Whether [raw] is a valid version-1 Block-Tree document. Never throws. */
export function isBlockTreeDocument(raw: string): boolean {
  try {
    return tryDecodeBlockTreeDocument(raw) !== null;
  } catch (error) {
    if (error instanceof BlockTreeDocumentError) return false;
    throw error;
  }
}

/**
 * The canonical JSON string of [document]: compact, keys in schema order,
 * optional fields omitted when absent, empty `marks`/`embeds` omitted.
 * Throws {@link InvalidBlockTreeDocumentError} when [document] breaks the
 * schema, so an invalid document is never stored.
 */
export function encodeBlockTreeDocument(document: BlockTreeDocument): string {
  // Validation rebuilds every object with keys in schema order.
  return JSON.stringify(parseBlockTreeDocument(document));
}

/** The canonical JSON string of a version-1 document holding [blocks]. */
export function encodeBlocks(blocks: DocBlock[]): string {
  return encodeBlockTreeDocument({
    format: BLOCK_TREE_DOCUMENT_FORMAT,
    v: BLOCK_TREE_DOCUMENT_VERSION,
    blocks,
  });
}
