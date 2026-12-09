import 'dart:convert';
import 'dart:io';

import 'package:goals_core/goal_merge.dart';
import 'package:goals_core/model.dart';
import 'package:goals_types/goals_types.dart';
import 'package:test/test.dart';

/// Merge-combine fixtures shared with
/// packages/goals-core/src/goal-merge-document.test.ts.
const _fixturePath =
    '../goals_types/test/fixtures/block_tree_document_v1/merge.json';

/// Builds a converter's output block from fixture JSON without validating it,
/// so the merge's own validation of converter output is what gets tested.
DocBlock _unvalidatedBlock(Map<String, Object?> json) {
  if (json['t'] == 'heading') {
    return DocHeading(
      level: json['level']! as int,
      text: DocRichText((json['text']! as Map<String, Object?>)['s']! as String),
    );
  }
  return parseBlockTreeDocument({
    'format': 'gg-doc',
    'v': 1,
    'blocks': [json],
  }).blocks.single;
}

void main() {
  final fixture = jsonDecode(File(_fixturePath).readAsStringSync())
      as Map<String, Object?>;
  final cases = (fixture['cases'] as List<Object?>).cast<Map<String, Object?>>();

  group('combine document contents', () {
    for (final testCase in cases) {
      test(testCase['name'] as String, () {
        final docs = (testCase['docs'] as List<Object?>).cast<String?>();
        final goals = [
          for (var i = 0; i < docs.length; i++)
            Goal(
              id: 'g$i',
              text: 'Goal $i',
              creationTime: DateTime.fromMillisecondsSinceEpoch(10 * (i + 1)),
            ),
        ];
        final legacyBlocks = testCase['legacyBlocks'] as Map<String, Object?>?;
        final documentContents = {
          for (var i = 0; i < docs.length; i++)
            if (docs[i] != null) 'g$i': docs[i]!,
        };
        GoalMergePlan plan() => planGoalMerge(
              goals: goals.reversed.toList(),
              documentContents: documentContents,
              now: DateTime.fromMillisecondsSinceEpoch(100),
              newId: () => 'generated',
              legacyToBlocks: legacyBlocks == null
                  ? null
                  : (markdown) => [
                        for (final block
                            in legacyBlocks[markdown]! as List<Object?>)
                          _unvalidatedBlock(block! as Map<String, Object?>),
                      ],
            );

        switch (testCase['error']) {
          case null:
            break;
          case 'invalid':
            expect(plan, throwsA(isA<InvalidBlockTreeDocumentException>()));
            return;
          case 'unsupportedVersion':
            expect(plan,
                throwsA(isA<UnsupportedBlockTreeDocumentVersionException>()));
            return;
          default:
            fail('Unknown fixture error ${testCase['error']}');
        }

        final documentDeltas = plan()
            .deltas
            .map((delta) => delta.logEntry)
            .whereType<DocumentContentsEntry>()
            .toList();
        expect(documentDeltas, hasLength(testCase['delta'] == false ? 0 : 1));
        final merged = documentDeltas.isEmpty
            ? documentContents['g0'] ?? ''
            : documentDeltas.single.text;
        expect(merged, testCase['expected']);
      });
    }
  });

  test('the plain-paragraph fallback keeps every character', () {
    expect(legacyDocumentToPlainParagraphs('**a**\n- b\n \t\n\n  c'), [
      const DocParagraph(DocRichText('**a**\n- b')),
      const DocParagraph(DocRichText('  c')),
    ]);
  });
}
