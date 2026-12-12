import {readFileSync} from "node:fs";
import {join} from "node:path";
import {describe, expect, it} from "vitest";
import {
  deriveDocSeams,
  parseBlockTreeDocument,
  type DocTextSeams,
} from "@thkp-eng/goals-types";

// Shared with packages/goals_types/test/doc_seams_test.dart.
const seams = JSON.parse(
  readFileSync(
    join(__dirname, "../../goals_types/test/fixtures/block_tree_document_v1/seams.json"),
    "utf8",
  ),
) as {cases: {name: string; doc: unknown; shown: string[]; seams: DocTextSeams[]}[]};

describe("deriveDocSeams fixtures", () => {
  it.each(seams.cases.map((c) => [c.name, c] as const))("%s", (_, testCase) => {
    const document = parseBlockTreeDocument(testCase.doc);
    const derived = deriveDocSeams(document, new Set(testCase.shown));
    // Byte-for-byte, so optional fields are absent rather than undefined.
    expect(JSON.stringify(derived)).toBe(JSON.stringify(testCase.seams));
    expect(deriveDocSeams(document, testCase.shown)).toEqual(derived);
  });

  it("leaves the document untouched", () => {
    const testCase = seams.cases.find((c) => c.name === "reading-order")!;
    const document = parseBlockTreeDocument(testCase.doc);
    const before = JSON.stringify(document);
    deriveDocSeams(document, testCase.shown);
    expect(JSON.stringify(document)).toBe(before);
  });
});
