import {readFileSync} from "node:fs";
import {join} from "node:path";
import {describe, expect, it} from "vitest";
import {
  BlockTreeDocumentError,
  InvalidBlockTreeDocumentError,
  UnsupportedBlockTreeDocumentVersionError,
  blockTreeDocumentJsonSchema,
  encodeBlockTreeDocument,
  encodeBlocks,
  isBlockTreeDocument,
  parseBlockTreeDocument,
  tryDecodeBlockTreeDocument,
  type BlockTreeDocument,
} from "@thkp-eng/goals-types";

// Shared with packages/goals_types/test/block_tree_document_test.dart.
const fixtureDir = join(
  __dirname,
  "../../goals_types/test/fixtures/block_tree_document_v1",
);
const fixture = <T>(name: string): T =>
  JSON.parse(readFileSync(join(fixtureDir, name), "utf8")) as T;

interface ValidFixture {
  cases: {name: string; doc: unknown; canonical: string}[];
  rawCases: {name: string; raw: string; canonical: string}[];
}
interface InvalidFixture {
  cases: {
    name: string;
    raw: string;
    error: "notGgDoc" | "unsupportedVersion" | "invalid";
    path?: string;
  }[];
}

const valid = fixture<ValidFixture>("valid.json");
const invalid = fixture<InvalidFixture>("invalid.json");

const thrown = (run: () => unknown): unknown => {
  try {
    run();
  } catch (error) {
    return error;
  }
  throw new Error("expected an error");
};

describe("Block-Tree Document v1 valid fixtures", () => {
  it.each(valid.cases.map((c) => [c.name, c] as const))("%s", (_, testCase) => {
    const document = parseBlockTreeDocument(testCase.doc);
    expect(encodeBlockTreeDocument(document)).toBe(testCase.canonical);
    expect(JSON.stringify(document)).toBe(testCase.canonical);
    expect(tryDecodeBlockTreeDocument(testCase.canonical)).toEqual(document);
    expect(isBlockTreeDocument(testCase.canonical)).toBe(true);
    expect(tryDecodeBlockTreeDocument(JSON.stringify(testCase.doc))).toEqual(document);
    expect(encodeBlocks(document.blocks)).toBe(testCase.canonical);
  });

  it.each(valid.rawCases.map((c) => [c.name, c] as const))("raw %s", (_, testCase) => {
    const document = tryDecodeBlockTreeDocument(testCase.raw);
    expect(document).not.toBeNull();
    expect(encodeBlockTreeDocument(document!)).toBe(testCase.canonical);
    expect(isBlockTreeDocument(testCase.raw)).toBe(true);
  });
});

describe("Block-Tree Document v1 invalid fixtures", () => {
  it.each(invalid.cases.map((c) => [c.name, c] as const))("%s", (_, testCase) => {
    expect(isBlockTreeDocument(testCase.raw)).toBe(false);
    switch (testCase.error) {
      case "notGgDoc":
        expect(tryDecodeBlockTreeDocument(testCase.raw)).toBeNull();
        break;
      case "unsupportedVersion": {
        const error = thrown(() => tryDecodeBlockTreeDocument(testCase.raw));
        expect(error).toBeInstanceOf(UnsupportedBlockTreeDocumentVersionError);
        expect(error).toBeInstanceOf(BlockTreeDocumentError);
        expect((error as UnsupportedBlockTreeDocumentVersionError).version).toBeGreaterThan(1);
        break;
      }
      case "invalid": {
        const error = thrown(() => tryDecodeBlockTreeDocument(testCase.raw));
        expect(error).toBeInstanceOf(InvalidBlockTreeDocumentError);
        expect(error).toBeInstanceOf(BlockTreeDocumentError);
        expect((error as InvalidBlockTreeDocumentError).path).toBe(testCase.path);
        break;
      }
      default:
        throw new Error(`Unknown fixture error ${String(testCase.error)}`);
    }
  });
});

describe("Block-Tree Document v1 encoder", () => {
  it("rebuilds keys in canonical order and omits empty marks", () => {
    const document = {
      blocks: [{text: {embeds: [], marks: [], s: "x"}, t: "paragraph"}],
      v: 1,
      format: "gg-doc",
    } as unknown as BlockTreeDocument;
    expect(encodeBlockTreeDocument(document)).toBe(
      '{"format":"gg-doc","v":1,"blocks":[{"t":"paragraph","text":{"s":"x"}}]}',
    );
  });

  it("treats undefined optional fields as absent", () => {
    expect(
      encodeBlocks([{t: "code", text: "x", lang: undefined}]),
    ).toBe('{"format":"gg-doc","v":1,"blocks":[{"t":"code","text":"x"}]}');
  });

  it("encodes a src box last and refuses one that breaks the rules", () => {
    const boxed = (
      box: [number, number, number, number],
      fields: {pdfPage?: number; time?: number} = {pdfPage: 2},
    ) =>
      encodeBlocks([
        {
          t: "paragraph",
          text: {s: "ab", marks: [{k: "src", a: 0, b: 2, source: "gg://a/o", ...fields, box}]},
        },
      ]);
    expect(boxed([0.12, -0, 1, 0.41])).toBe(
      '{"format":"gg-doc","v":1,"blocks":[{"t":"paragraph","text":{"s":"ab","marks":' +
        '[{"k":"src","a":0,"b":2,"source":"gg://a/o","pdfPage":2,"box":[0.12,0,1,0.41]}]}}]}',
    );
    for (const [box, fields, path] of [
      [[0, Number.NaN, 1, 1], {pdfPage: 2}, "/blocks/0/text/marks/0/box/1"],
      [[0, 0, 1, Number.POSITIVE_INFINITY], {pdfPage: 2}, "/blocks/0/text/marks/0/box/3"],
      [[0, 0.6, 1, 0.4], {pdfPage: 2}, "/blocks/0/text/marks/0/box"],
      [[0, 0, 1, 1], {time: 3}, "/blocks/0/text/marks/0/box"],
    ] as const) {
      const error = thrown(() => boxed([...box], fields));
      expect(error, path).toBeInstanceOf(InvalidBlockTreeDocumentError);
      expect((error as InvalidBlockTreeDocumentError).path, path).toBe(path);
    }
  });

  it("refuses to encode a document that breaks the schema", () => {
    const error = thrown(() =>
      encodeBlocks([
        {t: "paragraph", text: {s: "ab", marks: [{k: "bold", a: 1, b: 3}]}},
      ]),
    );
    expect(error).toBeInstanceOf(InvalidBlockTreeDocumentError);
    expect((error as InvalidBlockTreeDocumentError).path).toBe(
      "/blocks/0/text/marks/0/b",
    );
  });

  it("encodes pdf, video and audio blocks with their ranges", () => {
    expect(
      encodeBlocks([
        {t: "pdf", url: "gg://a/x.pdf", startPage: 2, endPage: undefined},
        {t: "video", url: "gg://a/v.mp4", alt: "Clip", startTime: 34.454, endTime: 69.42},
        {t: "audio", url: "gg://a/a.mp3", endTime: 5},
      ]),
    ).toBe(
      '{"format":"gg-doc","v":1,"blocks":[' +
        '{"t":"pdf","url":"gg://a/x.pdf","startPage":2},' +
        '{"t":"video","url":"gg://a/v.mp4","alt":"Clip","startTime":34.454,"endTime":69.42},' +
        '{"t":"audio","url":"gg://a/a.mp3","endTime":5}]}',
    );
  });

  it("refuses to encode an infinite clip bound", () => {
    const error = thrown(() =>
      encodeBlocks([{t: "video", url: "gg://a/v.mp4", startTime: 1, endTime: Infinity}]),
    );
    expect(error).toBeInstanceOf(InvalidBlockTreeDocumentError);
    expect((error as InvalidBlockTreeDocumentError).path).toBe("/blocks/0/endTime");
  });

  it("ignores inherited properties", () => {
    const inherited = Object.create({format: "gg-doc", v: 1, blocks: []});
    const error = thrown(() => parseBlockTreeDocument(inherited));
    expect((error as InvalidBlockTreeDocumentError).path).toBe("/format");
  });
});

describe("canonical JSON Schema", () => {
  // The Dart reader validates against these generated copies. Regenerate with
  // `pnpm --filter @thkp-eng/goals-types gen-block-tree-schema` after a build.
  const dartSrc = join(__dirname, "../../goals_types/lib/src");
  const read = (name: string) => readFileSync(join(dartSrc, name), "utf8");

  it("block_tree_document_schema.json matches the Zod schema", () => {
    expect(JSON.parse(read("block_tree_document_schema.json"))).toEqual(
      blockTreeDocumentJsonSchema(),
    );
  });

  it("block_tree_document_schema.g.dart embeds the same schema", () => {
    const embedded = /r'''\n([\s\S]*)\n''';/.exec(
      read("block_tree_document_schema.g.dart"),
    );
    expect(embedded).not.toBeNull();
    expect(JSON.parse(embedded![1])).toEqual(blockTreeDocumentJsonSchema());
  });
});
