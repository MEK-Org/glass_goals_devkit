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

/// A seam inside a rich text: [source] starts at UTF-16 offset [at].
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

  /// The source starting at the text's first character.
  final DocSource? lead;

  /// Sources starting later in the text, in offset order.
  final List<DocSeam> inline;
  const DocTextSeams(this.path, {this.lead, this.inline = const []});

  Map<String, Object?> toJson() => {
        'path': path,
        if (lead != null) 'lead': lead!.toJson(),
        if (inline.isNotEmpty) 'inline': [for (final s in inline) s.toJson()],
      };

  @override
  List<Object?> get props => [path, lead, inline];
}

/// Every rich text of [document] that needs a chip, in reading order, given
/// the sources the goal shows ([shownSources]; empty shows none).
///
/// Reading order walks paragraph and heading text, the blocks of quotes and
/// list items, then table header cells and rows row-major; other blocks hold
/// no rich text. The current source carries across blocks. Text that is
/// unsourced, or whose source is not shown, neither starts nor resets a run.
/// A source that differs (in any field) from the current one starts a seam:
/// the text's lead when it starts at offset 0, otherwise an inline seam at
/// its offset. Texts with no seam are omitted.
List<DocTextSeams> deriveDocSeams(
    BlockTreeDocument document, Iterable<String> shownSources) {
  final shown = shownSources.toSet();
  final result = <DocTextSeams>[];
  if (shown.isEmpty) return result;
  DocSource? previous;

  void visitText(DocRichText text, String path) {
    final runs = [
      for (final mark in text.marks)
        if (mark.kind == DocMarkKind.src && shown.contains(mark.source!.source))
          mark,
    ]..sort((x, y) => x.a.compareTo(y.a));
    DocSource? lead;
    final inline = <DocSeam>[];
    for (final run in runs) {
      final source = run.source!;
      if (source == previous) continue;
      if (run.a == 0) {
        lead = source;
      } else {
        inline.add(DocSeam(run.a, source));
      }
      previous = source;
    }
    if (lead == null && inline.isEmpty) return;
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
