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

/**
 * Where a chip points: a {@link DocSource} without its `box`. A chip marks a
 * change of source, page or time; a change of block on one page draws none.
 */
export type DocSeamSource = Omit<DocSource, "box">;

/** A seam inside a rich text: the source starting at UTF-16 offset `at`. */
export type DocSeam = {at: number} & DocSeamSource;

/** The seams of one rich text, found by its JSON pointer. */
export interface DocTextSeams {
  /** JSON pointer to the rich text, such as `/blocks/0/text`. */
  path: string;
  /**
   * The sources starting at the text's first character, in shown-sources
   * order; absent when none. Several shown sources can start together because
   * src marks of different sources may overlap.
   */
  lead?: DocSeamSource[];
  /** Sources starting later in the text, ordered by offset, then shown-sources order. */
  inline?: DocSeam[];
}

// Seams ignore `box`: neither copies nor compares it.
const sourceOf = ({source, pdfPage, page, time}: DocSource): DocSeamSource => ({
  source,
  ...(pdfPage === undefined ? {} : {pdfPage}),
  ...(page === undefined ? {} : {page}),
  ...(time === undefined ? {} : {time}),
});

const sameSource = (x: DocSeamSource, y: DocSeamSource) =>
  x.source === y.source && x.pdfPage === y.pdfPage && x.page === y.page && x.time === y.time;

/**
 * Every rich text of [document] that needs a chip, in reading order, given
 * the sources the goal shows ([shownSources]; empty shows none). Repeated
 * shown sources count once, at their first position: that order breaks ties
 * between seams at one offset.
 *
 * Reading order walks paragraph and heading text, the blocks of quotes and
 * list items, then table header cells and rows row-major; other blocks hold
 * no rich text. Src marks of different sources may overlap, so each shown
 * source keeps its own current attribution, carried across blocks.
 *
 * Each text is cut at every boundary of its shown src marks. A piece covered
 * by no shown source (unsourced text, or text whose sources are not shown)
 * neither starts nor resets a run. Otherwise a shown source that does not
 * cover the piece stops being current, and each covering source whose
 * attribution differs (in source, pdfPage, page or time; never `box`) from its
 * current one starts a seam:
 * part of the text's lead when the piece starts at offset 0, otherwise an
 * inline seam at its offset. Texts with no seam are omitted.
 */
export function deriveDocSeams(
  document: BlockTreeDocument,
  shownSources: Iterable<string>,
): DocTextSeams[] {
  const shownOrder = [...new Set(shownSources)];
  const result: DocTextSeams[] = [];
  if (shownOrder.length === 0) return result;
  const shown = new Set(shownOrder);
  const active = new Map<string, DocSeamSource>();

  const visitText = (text: DocRichText, path: string) => {
    const runs = (text.marks ?? [])
      .filter((mark): mark is Extract<DocMark, {k: "src"}> => mark.k === "src")
      .filter((mark) => shown.has(mark.source));
    if (runs.length === 0) return;
    const cuts = [...new Set(runs.flatMap((run) => [run.a, run.b]))].sort((x, y) => x - y);
    const lead: DocSeamSource[] = [];
    const inline: DocSeam[] = [];
    for (let i = 0; i + 1 < cuts.length; i++) {
      const start = cuts[i];
      const end = cuts[i + 1];
      const covering = new Map<string, DocSeamSource>();
      for (const run of runs) {
        if (run.a <= start && end <= run.b) covering.set(run.source, sourceOf(run));
      }
      if (covering.size === 0) continue;
      for (const key of [...active.keys()]) {
        if (!covering.has(key)) active.delete(key);
      }
      for (const key of shownOrder) {
        const source = covering.get(key);
        if (source === undefined) continue;
        const current = active.get(key);
        if (current !== undefined && sameSource(current, source)) continue;
        if (start === 0) {
          lead.push(source);
        } else {
          inline.push({at: start, ...source});
        }
        active.set(key, source);
      }
    }
    if (lead.length === 0 && inline.length === 0) return;
    result.push({
      path,
      ...(lead.length === 0 ? {} : {lead}),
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
