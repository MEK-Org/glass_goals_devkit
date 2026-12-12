/**
 * Where page and time chips go in a Block-Tree document.
 *
 * Chips are never stored. Each character carries its source as a `src` mark
 * ({@link DocSource}); a renderer draws a chip where the source of the text
 * changes. The editor, MCP and exports all call this one pure helper — the
 * Dart twin is `package:goals_types/src/doc_seams.dart` — and the shared
 * golden fixtures in
 * `packages/goals_types/test/fixtures/block_tree_document_v1/seams.json` pin
 * that they agree.
 */

import type {
  BlockTreeDocument,
  DocBlock,
  DocMark,
  DocRichText,
  DocSource,
} from "./block-tree-document.js";

/** A seam inside a rich text: the source starting at UTF-16 offset `at`. */
export type DocSeam = {at: number} & DocSource;

/** The seams of one rich text, found by its JSON pointer. */
export interface DocTextSeams {
  /** JSON pointer to the rich text, such as `/blocks/0/text`. */
  path: string;
  /** The source starting at the text's first character. */
  lead?: DocSource;
  /** Sources starting later in the text, in offset order. */
  inline?: DocSeam[];
}

const sourceOf = ({source, pdfPage, page, time}: DocSource): DocSource => ({
  source,
  ...(pdfPage === undefined ? {} : {pdfPage}),
  ...(page === undefined ? {} : {page}),
  ...(time === undefined ? {} : {time}),
});

const sameSource = (x: DocSource, y: DocSource) =>
  x.source === y.source && x.pdfPage === y.pdfPage && x.page === y.page && x.time === y.time;

/**
 * Every rich text of [document] that needs a chip, in reading order, given
 * the sources the goal shows ([shownSources]; empty shows none).
 *
 * Reading order walks paragraph and heading text, the blocks of quotes and
 * list items, then table header cells and rows row-major; other blocks hold
 * no rich text. The current source carries across blocks. Text that is
 * unsourced, or whose source is not shown, neither starts nor resets a run.
 * A source that differs (in any field) from the current one starts a seam:
 * the text's lead when it starts at offset 0, otherwise an inline seam at
 * its offset. Texts with no seam are omitted.
 */
export function deriveDocSeams(
  document: BlockTreeDocument,
  shownSources: Iterable<string>,
): DocTextSeams[] {
  const shown = new Set(shownSources);
  const result: DocTextSeams[] = [];
  if (shown.size === 0) return result;
  let previous: DocSource | undefined;

  const visitText = (text: DocRichText, path: string) => {
    const runs = (text.marks ?? [])
      .filter((mark): mark is Extract<DocMark, {k: "src"}> => mark.k === "src")
      .filter((mark) => shown.has(mark.source))
      .sort((x, y) => x.a - y.a);
    let lead: DocSource | undefined;
    const inline: DocSeam[] = [];
    for (const run of runs) {
      if (previous !== undefined && sameSource(previous, run)) continue;
      const source = sourceOf(run);
      if (run.a === 0) {
        lead = source;
      } else {
        inline.push({at: run.a, ...source});
      }
      previous = source;
    }
    if (lead === undefined && inline.length === 0) return;
    result.push({
      path,
      ...(lead === undefined ? {} : {lead}),
      ...(inline.length === 0 ? {} : {inline}),
    });
  };

  const visitBlocks = (blocks: DocBlock[], path: string) => {
    blocks.forEach((block, i) => {
      const at = `${path}/${i}`;
      switch (block.t) {
        case "paragraph":
        case "heading":
          return visitText(block.text, `${at}/text`);
        case "quote":
          return visitBlocks(block.blocks, `${at}/blocks`);
        case "list":
          return block.items.forEach((item, j) =>
            visitBlocks(item.blocks, `${at}/items/${j}/blocks`),
          );
        case "table":
          block.header.forEach((cell, c) => visitText(cell, `${at}/header/${c}`));
          return block.rows.forEach((row, r) =>
            row.forEach((cell, c) => visitText(cell, `${at}/rows/${r}/${c}`)),
          );
        default:
          return;
      }
    });
  };

  visitBlocks(document.blocks, "/blocks");
  return result;
}
