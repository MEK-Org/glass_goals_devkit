import {readFileSync} from "node:fs";
import {join} from "node:path";
import {describe, expect, it} from "vitest";
import {
  InvalidBlockTreeDocumentError,
  UnsupportedBlockTreeDocumentVersionError,
  type DocBlock,
} from "@thkp-eng/goals-types";
import {Goal} from "./model";
import {planGoalMerge} from "./goal-merge";

// Merge-combine fixtures shared with
// packages/goals_core/test/goal_merge_document_test.dart.
interface MergeCase {
  name: string;
  docs: (string | null)[];
  expected?: string;
  delta?: false;
  legacyBlocks?: Record<string, DocBlock[]>;
  error?: "invalid" | "unsupportedVersion";
}

const {cases} = JSON.parse(
  readFileSync(
    join(__dirname, "../../goals_types/test/fixtures/block_tree_document_v1/merge.json"),
    "utf8",
  ),
) as {cases: MergeCase[]};

// Cases with a legacyToBlocks converter need the converter input.
const plainCases = cases.filter((testCase) => testCase.legacyBlocks === undefined);

describe("planGoalMerge combines document contents", () => {
  it.each(plainCases.map((c) => [c.name, c] as const))("%s", (_, testCase) => {
    const goals = testCase.docs.map(
      (_, i) => new Goal(`g${i}`, `Goal ${i}`, new Date(10 * (i + 1))),
    );
    const documentContents = new Map<string, string>();
    testCase.docs.forEach((doc, i) => {
      if (doc !== null) documentContents.set(`g${i}`, doc);
    });
    const plan = () =>
      planGoalMerge({
        goals: [...goals].reverse(),
        documentContents,
        now: 100,
        newId: () => "generated",
      });

    if (testCase.error !== undefined) {
      expect(plan).toThrow(
        testCase.error === "invalid"
          ? InvalidBlockTreeDocumentError
          : UnsupportedBlockTreeDocumentVersionError,
      );
      return;
    }

    const documentTexts = plan()
      .deltas.map((delta) => delta.logEntry)
      .filter((entry) => entry?.type === "documentContents")
      .map((entry) => (entry as {text?: string}).text);
    expect(documentTexts).toHaveLength(testCase.delta === false ? 0 : 1);
    const merged =
      documentTexts.length === 0 ? documentContents.get("g0") ?? "" : documentTexts[0];
    expect(merged).toBe(testCase.expected);
  });
});
