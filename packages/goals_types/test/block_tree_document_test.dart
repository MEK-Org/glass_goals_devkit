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
          ],
          embeds: [
            DocTimestampEmbed(6, source: 'gg://a/video', time: 12, inline: true),
            DocNotePoint(6, 'g1'),
          ],
        )),
        DocList(ordered: true, start: 3, items: [
          DocListItem([DocParagraph(DocRichText('three'))]),
          DocPageBreak(source: 'gg://a/pdf', pdfPage: 4),
          DocListItem([DocParagraph(DocRichText('four'))]),
        ]),
        DocTimestamp(source: 'gg://a/video', time: 1.5),
      ]);
      const expected = '{"format":"gg-doc","v":1,"blocks":['
          '{"t":"heading","level":2,"text":{"s":"Title"}},'
          '{"t":"paragraph","text":{"s":" bold ","marks":['
          '{"k":"bold","a":0,"b":6},'
          '{"k":"link","a":1,"b":5,"href":"https://example.com"}],'
          '"embeds":['
          '{"k":"timestamp","at":6,"source":"gg://a/video","time":12,'
          '"inline":true},'
          '{"k":"note","at":6,"goal":"g1"}]}},'
          '{"t":"list","ordered":true,"start":3,"items":['
          '{"blocks":[{"t":"paragraph","text":{"s":"three"}}]},'
          '{"t":"page","source":"gg://a/pdf","pdfPage":4},'
          '{"blocks":[{"t":"paragraph","text":{"s":"four"}}]}]},'
          '{"t":"timestamp","source":"gg://a/video","time":1.5}]}';
      expect(document.encode(), expected);
      expect(tryDecodeBlockTreeDocument(expected), document);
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
          const [DocTimestamp(source: 'gg://a/v', time: double.infinity)],
          '/blocks/0/time'
        ),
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
