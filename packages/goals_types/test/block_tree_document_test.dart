import 'dart:convert';
import 'dart:io';

import 'package:goals_types/goals_types.dart';
import 'package:test/test.dart';

/// Shared with the TypeScript tests in
/// packages/goals-core/src/block-tree-document.test.ts.
const _fixtureDir = 'test/fixtures/block_tree_document_v1';

Map<String, Object?> _fixture(String name) =>
    jsonDecode(File('$_fixtureDir/$name').readAsStringSync())
        as Map<String, Object?>;

List<Map<String, Object?>> _cases(Map<String, Object?> fixture, String key) =>
    (fixture[key] as List<Object?>).cast<Map<String, Object?>>();

void main() {
  final valid = _fixture('valid.json');
  final invalid = _fixture('invalid.json');

  group('valid fixtures', () {
    for (final testCase in _cases(valid, 'cases')) {
      final name = testCase['name'] as String;
      final canonical = testCase['canonical'] as String;
      test(name, () {
        final document = parseBlockTreeDocument(testCase['doc']);
        expect(encodeBlockTreeDocument(document), canonical);
        expect(document.encode(), canonical);
        expect(jsonEncode(document.toJson()), canonical);

        final decoded = tryDecodeBlockTreeDocument(canonical);
        expect(decoded, document);
        expect(isBlockTreeDocument(canonical), isTrue);
        expect(tryDecodeBlockTreeDocument(jsonEncode(testCase['doc'])),
            document);
        expect(encodeBlocks(document.blocks), canonical);
      });
    }
  });

  group('valid raw fixtures', () {
    for (final testCase in _cases(valid, 'rawCases')) {
      test(testCase['name'] as String, () {
        final raw = testCase['raw'] as String;
        final document = tryDecodeBlockTreeDocument(raw);
        expect(document, isNotNull);
        expect(encodeBlockTreeDocument(document!), testCase['canonical']);
        expect(isBlockTreeDocument(raw), isTrue);
      });
    }
  });

  group('invalid fixtures', () {
    for (final testCase in _cases(invalid, 'cases')) {
      final raw = testCase['raw'] as String;
      final error = testCase['error'] as String;
      test('${testCase['name']} is $error', () {
        expect(isBlockTreeDocument(raw), isFalse);
        switch (error) {
          case 'notGgDoc':
            expect(tryDecodeBlockTreeDocument(raw), isNull);
          case 'unsupportedVersion':
            expect(
              () => tryDecodeBlockTreeDocument(raw),
              throwsA(isA<UnsupportedBlockTreeDocumentVersionException>()
                  .having((e) => e.version, 'version', greaterThan(1))),
            );
          case 'invalid':
            expect(
              () => tryDecodeBlockTreeDocument(raw),
              throwsA(isA<InvalidBlockTreeDocumentException>()
                  .having((e) => e.path, 'path', testCase['path'])),
            );
          default:
            fail('Unknown fixture error "$error"');
        }
      });
    }
  });

  group('model', () {
    test('encodes a document built from Dart values canonically', () {
      const document = BlockTreeDocument([
        DocHeading(level: 2, text: DocRichText('Title')),
        DocParagraph(DocRichText(
          ' bold ',
          marks: [
            DocMark(DocMarkKind.bold, 0, 6),
            DocMark(DocMarkKind.link, 1, 5, href: 'https://example.com'),
            DocMark.src(0, 3,
                DocSource('gg://a/opinion.pdf', pdfPage: 4, page: '154')),
            DocMark.src(3, 6, DocSource('gg://a/video', time: 12)),
          ],
          embeds: [DocNotePoint(6, 'g1')],
        )),
        DocList(ordered: true, start: 3, items: [
          DocListItem([DocParagraph(DocRichText('three'))]),
          DocListItem([
            DocParagraph(DocRichText('four', marks: [
              DocMark.src(0, 4, DocSource('Marbury v. Madison', page: '177')),
            ])),
          ]),
        ]),
      ]);
      const expected = '{"format":"gg-doc","v":1,"blocks":['
          '{"t":"heading","level":2,"text":{"s":"Title"}},'
          '{"t":"paragraph","text":{"s":" bold ","marks":['
          '{"k":"bold","a":0,"b":6},'
          '{"k":"link","a":1,"b":5,"href":"https://example.com"},'
          '{"k":"src","a":0,"b":3,"source":"gg://a/opinion.pdf",'
          '"pdfPage":4,"page":"154"},'
          '{"k":"src","a":3,"b":6,"source":"gg://a/video","time":12}],'
          '"embeds":[{"k":"note","at":6,"goal":"g1"}]}},'
          '{"t":"list","ordered":true,"start":3,"items":['
          '{"blocks":[{"t":"paragraph","text":{"s":"three"}}]},'
          '{"blocks":[{"t":"paragraph","text":{"s":"four","marks":['
          '{"k":"src","a":0,"b":4,"source":"Marbury v. Madison",'
          '"page":"177"}]}}]}]}]}';
      expect(document.encode(), expected);
      expect(tryDecodeBlockTreeDocument(expected), document);
      final src = (document.blocks[1] as DocParagraph).text.marks[2];
      expect(src.kind, DocMarkKind.src);
      expect(src.source,
          const DocSource('gg://a/opinion.pdf', pdfPage: 4, page: '154'));
      expect(src.href, isNull);
    });

    test('encodes a src box last, with whole edges as integers', () {
      const boxed = DocSource('gg://a/te_ch3.pdf',
          pdfPage: 2, page: '144', box: DocBox(0.12, 0, 1, 0.41));
      final encoded = encodeBlocks(const [
        DocParagraph(DocRichText('ab', marks: [DocMark.src(0, 2, boxed)]))
      ]);
      expect(
          encoded,
          '{"format":"gg-doc","v":1,"blocks":[{"t":"paragraph","text":{"s":"ab",'
          '"marks":[{"k":"src","a":0,"b":2,"source":"gg://a/te_ch3.pdf",'
          '"pdfPage":2,"page":"144","box":[0.12,0,1,0.41]}]}}]}');
      final decoded = tryDecodeBlockTreeDocument(encoded)!;
      final source =
          (decoded.blocks.single as DocParagraph).text.marks.single.source!;
      expect(source, boxed);
      expect(source.box, const DocBox(0.12, 0, 1, 0.41));
      expect(source.withoutBox,
          const DocSource('gg://a/te_ch3.pdf', pdfPage: 2, page: '144'));
      expect(source == source.withoutBox, isFalse,
          reason: 'a box is part of a mark\'s identity');
    });

    test('refuses to encode a src mark that breaks the rules', () {
      for (final (marks, path) in [
        (
          const [DocMark.src(0, 2, DocSource('gg://a/opinion.pdf'))],
          '/blocks/0/text/marks/0/pdfPage'
        ),
        (
          const [DocMark.src(0, 2, DocSource('gg://cite', pdfPage: 2))],
          '/blocks/0/text/marks/0/pdfPage'
        ),
        (
          const [
            DocMark.src(0, 2, DocSource('gg://cite', page: '1')),
            DocMark.src(1, 2, DocSource('gg://cite', page: '2')),
          ],
          '/blocks/0/text/marks/1/a'
        ),
        (
          const [
            DocMark.src(0, 2, DocSource('gg://a/v', time: double.infinity))
          ],
          '/blocks/0/text/marks/0/time'
        ),
        // A box belongs to a PDF page, inside the page, with its edges in
        // order; NaN fails the order check.
        (
          const [
            DocMark.src(0, 2,
                DocSource('gg://a/v', time: 3, box: DocBox(0, 0, 1, 1)))
          ],
          '/blocks/0/text/marks/0/box'
        ),
        (
          const [
            DocMark.src(0, 2,
                DocSource('gg://a/o', pdfPage: 1, box: DocBox(0, 0, 1.5, 1)))
          ],
          '/blocks/0/text/marks/0/box/2'
        ),
        (
          const [
            DocMark.src(0, 2,
                DocSource('gg://a/o', pdfPage: 1, box: DocBox(0, 0.6, 1, 0.4)))
          ],
          '/blocks/0/text/marks/0/box'
        ),
        (
          const [
            DocMark.src(
                0,
                2,
                DocSource('gg://a/o',
                    pdfPage: 1, box: DocBox(0, double.nan, 1, 1)))
          ],
          '/blocks/0/text/marks/0/box'
        ),
        // A src kind needs its source; other kinds never carry one.
        (const [DocMark(DocMarkKind.src, 0, 2)], '/blocks/0/text/marks/0/source'),
        (
          const [
            DocMark(DocMarkKind.bold, 0, 2,
                source: DocSource('gg://cite', page: '1'))
          ],
          '/blocks/0/text/marks/0'
        ),
      ]) {
        expect(
          () => encodeBlocks([DocParagraph(DocRichText('ab', marks: marks))]),
          throwsA(isA<InvalidBlockTreeDocumentException>()
              .having((e) => e.path, 'path', path)),
          reason: path,
        );
      }
    });

    test('refuses to encode a document that breaks the schema', () {
      expect(
        () => encodeBlocks(const [
          DocParagraph(
              DocRichText('ab', marks: [DocMark(DocMarkKind.bold, 1, 3)])),
        ]),
        throwsA(isA<InvalidBlockTreeDocumentException>()
            .having((e) => e.path, 'path', '/blocks/0/text/marks/0/b')),
      );
      expect(
        () => encodeBlocks(const [DocList(ordered: false, start: 2, items: [])]),
        throwsA(isA<InvalidBlockTreeDocumentException>()
            .having((e) => e.path, 'path', '/blocks/0/start')),
      );
    });

    test('encodes pdf, video and audio blocks with their ranges', () {
      const document = BlockTreeDocument([
        DocPdf('gg://a/x.pdf', startPage: 2),
        DocVideo('gg://a/v.mp4',
            alt: 'Clip', startTime: 34.454, endTime: 69.42),
        DocAudio('gg://a/a.mp3', startTime: 0, endTime: 5),
      ]);
      const expected = '{"format":"gg-doc","v":1,"blocks":['
          '{"t":"pdf","url":"gg://a/x.pdf","startPage":2},'
          '{"t":"video","url":"gg://a/v.mp4","alt":"Clip",'
          '"startTime":34.454,"endTime":69.42},'
          '{"t":"audio","url":"gg://a/a.mp3","startTime":0,"endTime":5}]}';
      expect(document.encode(), expected);
      expect(tryDecodeBlockTreeDocument(expected), document);
    });

    test('refuses to encode infinite or out-of-range seconds', () {
      for (final (blocks, path) in [
        (
          const [
            DocVideo('gg://a/v.mp4', startTime: 1, endTime: double.infinity)
          ],
          '/blocks/0/endTime'
        ),
        (const [DocAudio('gg://a/a.mp3', startTime: 1e300)], '/blocks/0/startTime'),
        (const [DocVideo('gg://a/v.mp4', startTime: 3, endTime: 2)], '/blocks/0/endTime'),
        (const [DocPdf('gg://a/x.pdf', startPage: 3, endPage: 2)], '/blocks/0/endPage'),
      ]) {
        expect(
          () => encodeBlocks(blocks),
          throwsA(isA<InvalidBlockTreeDocumentException>()
              .having((e) => e.path, 'path', path)),
          reason: path,
        );
      }
    });

    test('parse rejects values that are not gg-docs', () {
      expect(
        () => parseBlockTreeDocument(const {'blocks': []}),
        throwsA(isA<InvalidBlockTreeDocumentException>()
            .having((e) => e.path, 'path', '/format')),
      );
      expect(
        () => parseBlockTreeDocument('text'),
        throwsA(isA<InvalidBlockTreeDocumentException>()
            .having((e) => e.path, 'path', '')),
      );
    });
  });
}
