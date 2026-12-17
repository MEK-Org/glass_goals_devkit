import 'dart:convert';
import 'dart:io';

import 'package:goals_types/goals_types.dart';
import 'package:test/test.dart';

/// Shared with the TypeScript tests in packages/goals-core/src/doc-seams.test.ts.
const _seamsFixture = 'test/fixtures/block_tree_document_v1/seams.json';

void main() {
  final cases = ((jsonDecode(File(_seamsFixture).readAsStringSync())
          as Map<String, Object?>)['cases'] as List<Object?>)
      .cast<Map<String, Object?>>();

  group('deriveDocSeams fixtures', () {
    for (final testCase in cases) {
      test(testCase['name'] as String, () {
        final document = parseBlockTreeDocument(testCase['doc']);
        final shown = (testCase['shown'] as List<Object?>).cast<String>();
        final seams = deriveDocSeams(document, shown.toSet());
        // Byte-for-byte with the TypeScript helper.
        expect(jsonEncode([for (final s in seams) s.toJson()]),
            jsonEncode(testCase['seams']));
        expect(deriveDocSeams(document, shown), seams);
      });
    }
  });

  test('seam sources never carry a box', () {
    final document = parseBlockTreeDocument(cases
        .firstWhere((c) => c['name'] == 'box-page-change')['doc']);
    final seams = deriveDocSeams(document, const {'gg://a/opinion.pdf'});
    expect(seams, [
      const DocTextSeams(
        '/blocks/0/text',
        lead: [DocSource('gg://a/opinion.pdf', pdfPage: 2, page: '144')],
        inline: [
          DocSeam(11, DocSource('gg://a/opinion.pdf', pdfPage: 3, page: '145')),
        ],
      ),
    ]);
    expect(seams.single.lead.single.box, isNull);
  });

  test('exposes lead and inline seams as values', () {
    final document = parseBlockTreeDocument(cases
        .firstWhere((c) => c['name'] == 'inline-page-change')['doc']);
    final seams = deriveDocSeams(document, const {'gg://a/opinion.pdf'});
    expect(seams, [
      const DocTextSeams(
        '/blocks/0/text',
        lead: [DocSource('gg://a/opinion.pdf', pdfPage: 1, page: '154')],
        inline: [
          DocSeam(9, DocSource('gg://a/opinion.pdf', pdfPage: 2, page: '155')),
        ],
      ),
    ]);
  });
}
