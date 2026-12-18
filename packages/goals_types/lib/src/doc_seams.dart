/// Where page and time chips go in a Block-Tree document.
///
/// Chips are never stored. Each character carries its source as a src mark
/// ([DocSource]); a renderer draws a chip where the source of the text
/// changes. The editor, MCP and exports all call this one pure helper — the
/// TypeScript twin is `packages/goals-types/src/doc-seams.ts` — and the
/// shared golden fixtures in
/// `test/fixtures/block_tree_document_v1/seams.json` pin that they agree.
library;

import 'package:equatable/equatable.dart' show Equatable;

import 'block_tree_document.dart';

/// A seam inside a rich text: [source] starts at UTF-16 offset [at]. Seam
/// sources never carry a [DocSource.box]: a chip marks a change of source,
/// page or time, and a change of block on one page draws none.
final class DocSeam extends Equatable {
  final int at;
  final DocSource source;
  const DocSeam(this.at, this.source);

  Map<String, Object?> toJson() => {'at': at, ...source.toJson()};

  @override
  List<Object?> get props => [at, source];
}

/// The seams of one rich text, found by its JSON pointer [path].
final class DocTextSeams extends Equatable {
  /// JSON pointer to the rich text, such as `/blocks/0/text`.
  final String path;

  /// The sources starting at the text's first character, in shown-sources
  /// order. Several shown sources can start together because src marks of
  /// different sources may overlap.
  final List<DocSource> lead;

  /// Sources starting later in the text, ordered by offset and then by
  /// shown-sources order.
  final List<DocSeam> inline;
  const DocTextSeams(this.path,
      {this.lead = const [], this.inline = const []});

  Map<String, Object?> toJson() => {
        'path': path,
        if (lead.isNotEmpty) 'lead': [for (final s in lead) s.toJson()],
        if (inline.isNotEmpty) 'inline': [for (final s in inline) s.toJson()],
      };

  @override
  List<Object?> get props => [path, lead, inline];
}

/// Every rich text of [document] that needs a chip, in reading order, given
/// the sources the goal shows ([shownSources]; empty shows none). Repeated
/// shown sources count once, at their first position: that order breaks ties
/// between seams at one offset.
///
/// Reading order walks paragraph and heading text, the blocks of quotes and
/// list items, then table header cells and rows row-major; other blocks hold
/// no rich text. Src marks of different sources may overlap, so each shown
/// source keeps its own current attribution, carried across blocks.
///
/// Each text is cut at every boundary of its shown src marks. A piece covered
/// by no shown source (unsourced text, or text whose sources are not shown)
/// neither starts nor resets a run. Otherwise a shown source that does not
/// cover the piece stops being current, and each covering source whose
/// attribution differs (in source, pdfPage, page or time; never `box`) from
/// its current one starts a seam:
/// part of the text's lead when the piece starts at offset 0, otherwise an
/// inline seam at its offset. Texts with no seam are omitted.
List<DocTextSeams> deriveDocSeams(
    BlockTreeDocument document, Iterable<String> shownSources) {
  final shownOrder = shownSources.toSet().toList();
  final result = <DocTextSeams>[];
  if (shownOrder.isEmpty) return result;
  final shown = shownOrder.toSet();
  final active = <String, DocSource>{};

  void visitText(DocRichText text, String path) {
    final runs = [
      for (final mark in text.marks)
        if (mark.kind == DocMarkKind.src && shown.contains(mark.source!.source))
          mark,
    ];
    if (runs.isEmpty) return;
    final cuts = {for (final run in runs) ...[run.a, run.b]}.toList()..sort();
    final lead = <DocSource>[];
    final inline = <DocSeam>[];
    for (var i = 0; i + 1 < cuts.length; i++) {
      final start = cuts[i];
      final end = cuts[i + 1];
      final covering = <String, DocSource>{
        for (final run in runs)
          if (run.a <= start && end <= run.b)
            run.source!.source: run.source!.withoutBox,
      };
      if (covering.isEmpty) continue;
      active.removeWhere((key, _) => !covering.containsKey(key));
      for (final key in shownOrder) {
        final source = covering[key];
        if (source == null || active[key] == source) continue;
        if (start == 0) {
          lead.add(source);
        } else {
          inline.add(DocSeam(start, source));
        }
        active[key] = source;
      }
    }
    if (lead.isEmpty && inline.isEmpty) return;
    result.add(DocTextSeams(path, lead: lead, inline: inline));
  }

  void visitBlocks(List<DocBlock> blocks, String path) {
    for (var i = 0; i < blocks.length; i++) {
      final at = '$path/$i';
      switch (blocks[i]) {
        case DocParagraph(:final text) || DocHeading(:final text):
          visitText(text, '$at/text');
        case DocQuote(blocks: final quoted):
          visitBlocks(quoted, '$at/blocks');
        case DocList(:final items):
          for (var j = 0; j < items.length; j++) {
            visitBlocks(items[j].blocks, '$at/items/$j/blocks');
          }
        case DocTable(:final header, :final rows):
          for (var c = 0; c < header.length; c++) {
            visitText(header[c], '$at/header/$c');
          }
          for (var r = 0; r < rows.length; r++) {
            for (var c = 0; c < rows[r].length; c++) {
              visitText(rows[r][c], '$at/rows/$r/$c');
            }
          }
        default:
          break;
      }
    }
  }

  visitBlocks(document.blocks, '/blocks');
  return result;
}
