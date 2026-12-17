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
 * check structure against one schema (Zod here, its generated JSON Schema in
 * Dart) and then run the same checks JSON Schema cannot express. For a
 * document with one problem both report the same JSON-pointer `path`; the
 * shared fixtures in
 * `packages/goals_types/test/fixtures/block_tree_document_v1/` pin that parity.
 *
 * Offsets are UTF-16 code units, matching both a JS `string` and a Dart
 * `String`.
 */

import {z} from "zod";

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
  | "link"
  | "src";

/**
 * Where text came from: a place in a source document. The `source` string is
 * the one today's page and timestamp markers carry — `gg://a/<asset>` for an
 * asset (a PDF or a video), or the citation series of a cited work.
 *
 * - An asset PDF page has a 1-based `pdfPage` and may name its printed `page`
 *   and the `box` of the block on that page the text came from.
 * - An asset video moment has a `time` in seconds and no page.
 * - A citation series has a printed `page` only.
 */
export interface DocSource {
  source: string;
  pdfPage?: number;
  page?: string;
  time?: number;
  box?: DocBox;
}

/**
 * The block of a PDF page that text came from: `[left, top, right, bottom]`
 * as fractions of the page from its top left, each from 0 to 1, with
 * left < right and top < bottom. Page and time chips ignore it.
 */
export type DocBox = [left: number, top: number, right: number, bottom: number];

/**
 * A styled range `[a, b)` of a {@link DocRichText}. A `src` mark gives the
 * source of the characters it covers. Src marks of the same `source` never
 * overlap, so each character has at most one attribution per source; marks of
 * different sources may overlap (a casebook PDF page and a reporter's star
 * page on the same text). Page and time chips are not stored: renderers
 * derive them where a source's attribution changes ({@link deriveDocSeams}).
 */
export type DocMark =
  | {k: Exclude<DocMarkKind, "link" | "src">; a: number; b: number}
  | {k: "link"; a: number; b: number; href: string}
  | ({k: "src"; a: number; b: number} & DocSource);

/** A zero-width point at offset `at` of a {@link DocRichText}. */
export type DocEmbed =
  | {k: "ref"; at: number; path: string; summary?: string}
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
  indent?: number;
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
export interface DocList {
  t: "list";
  ordered: boolean;
  start?: number;
  items: DocListItem[];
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

/** Whether [object] has its own [key] with a defined value. */
const has = (object: JsonObject, key: string): boolean =>
  Object.prototype.hasOwnProperty.call(object, key) && object[key] !== undefined;

// ---------------------------------------------------------------------------
// Structure: the Zod schema.
//
// Zod checks every key, type, range and pattern. The schema is also exported
// as Draft 2020-12 JSON Schema ({@link blockTreeDocumentJsonSchema}); the Dart
// reader validates against that generated file with json_schema_builder, so
// both languages share one definition of the structure.
//
// What JSON Schema cannot say lives in the `superRefine` checks below: offsets
// measured against the text, surrogate pairs, embed order, src marks of one
// source that never overlap, the source-field rules of a src mark, a list `start` only on an ordered list, table row widths and media
// ranges. The Dart twin runs the same checks after schema validation.
// ---------------------------------------------------------------------------

/** Normalises -0 so encoding and equality never depend on how a zero was written. */
const unsignedZero = (n: number) => (n === 0 ? 0 : n);

const nonEmptyString = z.string().min(1);
const integer = (min: number, max?: number) =>
  (max === undefined ? z.int().min(min) : z.int().min(min).max(max)).transform(
    unsignedZero,
  );
/** Finite, non-negative seconds within the IEEE-754 safe-integer range. */
const seconds = z.number().min(0).max(Number.MAX_SAFE_INTEGER).transform(unsignedZero);
const offset = integer(0);
/** A fraction of a page, 0 to 1. */
const fraction = z.number().min(0).max(1).transform(unsignedZero);

const GOAL_ID = "[^/?#\\s]+";
const GOAL_ID_PATTERN = new RegExp(`^${GOAL_ID}$`);
const REFERENCE_PATH_PATTERN = new RegExp(
  `^gg://${GOAL_ID}(?:/${GOAL_ID})*/(?:${DOC_REFERENCE_KINDS.join("|")})$`,
);
const ASSET_SOURCE_PREFIX = "gg://a/";

const referencePath = z.string().regex(REFERENCE_PATH_PATTERN);
const goalId = z.string().regex(GOAL_ID_PATTERN);

type Ctx = z.RefinementCtx;
const issue = (ctx: Ctx, path: (string | number)[], message: string) =>
  ctx.addIssue({code: "custom", path, message});

/**
 * The source-field rules of a src mark, reporting the first problem only.
 * An asset (`gg://a/<id>`) has exactly one of a positive `pdfPage` (with an
 * optional printed `page`) or a `time` (with no page); any other source is a
 * citation series with a printed `page` and neither `pdfPage` nor `time`.
 * Only a `pdfPage` source may have a `box`, with left < right and
 * top < bottom.
 */
function checkSourceFields(value: Omit<DocSource, "box"> & {box?: number[]}, ctx: Ctx) {
  const {source, pdfPage, page, time, box} = value;
  if (source.startsWith(ASSET_SOURCE_PREFIX)) {
    if (source.length === ASSET_SOURCE_PREFIX.length) {
      return issue(ctx, ["source"], "expected an asset id after gg://a/");
    } else if (pdfPage === undefined && time === undefined) {
      return issue(ctx, ["pdfPage"], "an asset source (gg://a/…) needs a pdfPage or a time");
    } else if (pdfPage !== undefined && time !== undefined) {
      return issue(ctx, ["time"], "a source has a pdfPage or a time, not both");
    } else if (time !== undefined && page !== undefined) {
      return issue(ctx, ["page"], "a time source has no printed page");
    }
  } else if (pdfPage !== undefined) {
    return issue(ctx, ["pdfPage"], "only an asset source (gg://a/…) has a pdfPage");
  } else if (time !== undefined) {
    return issue(ctx, ["time"], "only an asset source (gg://a/…) has a time");
  } else if (page === undefined) {
    return issue(ctx, ["page"], "a citation source needs a printed page");
  }
  if (box === undefined) return;
  if (pdfPage === undefined) {
    issue(ctx, ["box"], "only a PDF page source (pdfPage) has a box");
  } else if (!(box[0] < box[2] && box[1] < box[3])) {
    issue(ctx, ["box"], "expected left < right and top < bottom");
  }
}

const markRange = {a: offset, b: offset};
const mark = z.discriminatedUnion("k", [
  z.strictObject({
    k: z.enum(["bold", "italics", "strikethrough", "code", "underline"]),
    ...markRange,
  }),
  z.strictObject({k: z.literal("link"), ...markRange, href: nonEmptyString}),
  z
    .strictObject({
      k: z.literal("src"),
      ...markRange,
      source: nonEmptyString,
      pdfPage: integer(1).optional(),
      page: nonEmptyString.optional(),
      time: seconds.optional(),
      box: z.array(fraction).length(4).optional(),
    })
    .superRefine(checkSourceFields),
]);

const embed = z.discriminatedUnion("k", [
  z.strictObject({
    k: z.literal("ref"),
    at: offset,
    path: referencePath,
    summary: nonEmptyString.optional(),
  }),
  z.strictObject({k: z.enum(["hl-start", "hl-end"]), at: offset, id: nonEmptyString}),
  z.strictObject({k: z.literal("note"), at: offset, goal: goalId}),
  z.strictObject({
    k: z.enum(["note-start", "note-end"]),
    at: offset,
    id: nonEmptyString,
    goal: goalId,
  }),
]);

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

/**
 * Offsets against the text: in range, `a < b`, never inside a surrogate pair,
 * and no src mark overlapping an earlier src mark of the same `source`.
 */
function checkRichText(
  text: {
    s: string;
    marks?: {k: string; a: number; b: number; source?: string}[];
    embeds?: {at: number}[];
  },
  ctx: Ctx,
) {
  const {s} = text;
  const unpaired = unpairedSurrogate(s);
  if (unpaired >= 0) return issue(ctx, ["s"], `unpaired surrogate at ${unpaired}`);
  const marks = text.marks ?? [];
  for (const [i, {k, a, b, source}] of marks.entries()) {
    const at = (key: string, message: string) => issue(ctx, ["marks", i, key], message);
    if (a > s.length) return at("a", `expected an offset in [0, ${s.length}]`);
    if (b > s.length) return at("b", `expected an offset in [0, ${s.length}]`);
    if (a >= b) return at("b", "expected a < b");
    if (splitsSurrogatePair(s, a)) return at("a", "splits a surrogate pair");
    if (splitsSurrogatePair(s, b)) return at("b", "splits a surrogate pair");
    if (k === "src") {
      for (let j = 0; j < i; j++) {
        const other = marks[j];
        if (other.k === "src" && other.source === source && a < other.b && other.a < b) {
          return at("a", `overlaps the src mark at marks/${j}`);
        }
      }
    }
  }
  const embeds = text.embeds ?? [];
  for (const [i, {at}] of embeds.entries()) {
    const path = ["embeds", i, "at"];
    if (at > s.length) return issue(ctx, path, `expected an offset in [0, ${s.length}]`);
    if (splitsSurrogatePair(s, at)) return issue(ctx, path, "splits a surrogate pair");
    if (i > 0 && at < embeds[i - 1].at) {
      return issue(ctx, path, "embeds must be ordered by offset");
    }
  }
}

const richText = z
  .strictObject({
    s: z.string(),
    marks: z.array(mark).optional(),
    embeds: z.array(embed).optional(),
  })
  .superRefine(checkRichText)
  // Empty `marks`/`embeds` are not canonical.
  .transform(({s, marks, embeds}) => ({
    s,
    ...(marks?.length ? {marks} : {}),
    ...(embeds?.length ? {embeds} : {}),
  }));

const blockList: z.ZodType<DocBlock[]> = z.lazy(() => z.array(block)) as never;

const media = {url: nonEmptyString, alt: nonEmptyString.optional()};
const clipFields = {...media, startTime: seconds.optional(), endTime: seconds.optional()};
function checkClip(clip: {startTime?: number; endTime?: number}, ctx: Ctx) {
  if (clip.endTime !== undefined && clip.endTime <= (clip.startTime ?? 0)) {
    issue(ctx, ["endTime"], "expected endTime after startTime");
  }
}

const block = z.discriminatedUnion("t", [
  z.strictObject({
    t: z.literal("paragraph"),
    text: richText,
    indent: integer(1).optional(),
  }),
  z.strictObject({t: z.literal("heading"), level: integer(1, 6), text: richText}),
  z.strictObject({t: z.literal("quote"), blocks: blockList}),
  z
    .strictObject({
      t: z.literal("list"),
      ordered: z.boolean(),
      start: integer(1).optional(),
      items: z.array(z.strictObject({blocks: blockList})),
    })
    .superRefine((list, ctx) => {
      if (list.start !== undefined && !list.ordered) {
        issue(ctx, ["start"], "only an ordered list has a start");
      }
    }),
  z.strictObject({t: z.literal("code"), text: z.string(), lang: nonEmptyString.optional()}),
  z.strictObject({t: z.literal("hr")}),
  z
    .strictObject({
      t: z.literal("table"),
      header: z.array(richText).min(1),
      rows: z.array(z.array(richText)),
    })
    .superRefine((table, ctx) => {
      for (const [r, row] of table.rows.entries()) {
        if (row.length !== table.header.length) {
          return issue(ctx, ["rows", r], `expected ${table.header.length} cells`);
        }
      }
    }),
  z.strictObject({t: z.literal("image"), ...media}),
  z
    .strictObject({
      t: z.literal("pdf"),
      ...media,
      startPage: integer(1).optional(),
      endPage: integer(1).optional(),
    })
    .superRefine((pdf, ctx) => {
      if (
        pdf.startPage !== undefined &&
        pdf.endPage !== undefined &&
        pdf.endPage < pdf.startPage
      ) {
        issue(ctx, ["endPage"], "expected endPage >= startPage");
      }
    }),
  z.strictObject({t: z.literal("video"), ...clipFields}).superRefine(checkClip),
  z.strictObject({t: z.literal("audio"), ...clipFields}).superRefine(checkClip),
  z.strictObject({t: z.literal("ref"), path: referencePath, summary: nonEmptyString.optional()}),
]);

const blockTreeDocumentSchema = z.strictObject({
  format: z.literal(BLOCK_TREE_DOCUMENT_FORMAT),
  v: z.literal(BLOCK_TREE_DOCUMENT_VERSION),
  blocks: blockList,
});

// Shared subschemas that become named `$defs` in the generated JSON Schema.
const jsonSchemaDefs = z.registry<{id: string}>();
jsonSchemaDefs.add(blockList, {id: "blocks"});
jsonSchemaDefs.add(block, {id: "block"});
jsonSchemaDefs.add(richText, {id: "richText"});

/**
 * The structure of a version-1 document as Draft 2020-12 JSON Schema,
 * generated from the Zod schema. It is written to
 * `packages/goals_types/lib/src/block_tree_document_schema.json` for the Dart
 * reader, and a test fails when that file drifts.
 *
 * A discriminated union becomes an `if`/`then` per variant under an `enum` of
 * the discriminator rather than a `oneOf`, so a validator reports a problem
 * inside a block at that block's field instead of "matched no variant".
 */
export function blockTreeDocumentJsonSchema(): Record<string, unknown> {
  return z.toJSONSchema(blockTreeDocumentSchema, {
    target: "draft-2020-12",
    io: "input",
    unrepresentable: "any",
    metadata: jsonSchemaDefs,
    override: ({zodSchema, jsonSchema}) => {
      const def = zodSchema._zod.def as unknown as {
        type: string;
        discriminator?: string;
        options?: z.ZodType[];
      };
      if (def.type !== "union" || def.discriminator === undefined) return;
      const key = def.discriminator;
      const variants = (jsonSchema.oneOf ?? jsonSchema.anyOf) as object[];
      delete jsonSchema.oneOf;
      delete jsonSchema.anyOf;
      const values: unknown[] = [];
      const branches: object[] = [];
      def.options!.forEach((option, i) => {
        const tags = [...(option._zod.propValues?.[key] ?? [])];
        values.push(...tags);
        branches.push({
          if: {properties: {[key]: {enum: tags}}, required: [key]},
          then: variants[i],
        });
      });
      Object.assign(jsonSchema, {
        type: "object",
        properties: {[key]: {enum: values}},
        required: [key],
        allOf: branches,
      });
    },
  }) as Record<string, unknown>;
}

const invalid = (path: string, reason: string): never => {
  throw new InvalidBlockTreeDocumentError(path, reason);
};

/** A Zod issue path as a JSON pointer, `""` for the envelope. */
const pointer = (path: PropertyKey[]) =>
  path.map((segment) => `/${String(segment)}`).join("");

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
  if (
    typeof v === "number" &&
    Number.isSafeInteger(v) &&
    v > BLOCK_TREE_DOCUMENT_VERSION
  ) {
    throw new UnsupportedBlockTreeDocumentVersionError(v);
  }
  const result = blockTreeDocumentSchema.safeParse(value);
  if (!result.success) {
    const [first] = result.error.issues;
    return invalid(pointer(first.path), first.message);
  }
  return result.data as BlockTreeDocument;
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
