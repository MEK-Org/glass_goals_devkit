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

void main() {
  final fixture = jsonDecode(File(_fixturePath).readAsStringSync())
      as Map<String, Object?>;
  final cases = (fixture['cases'] as List<Object?>).cast<Map<String, Object?>>();

  group('combine document contents', () {
    for (final testCase in cases) {
      // Cases with a legacyToBlocks converter need the converter parameter.
      if (testCase.containsKey('legacyBlocks')) continue;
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
        final documentContents = {
          for (var i = 0; i < docs.length; i++)
            if (docs[i] != null) 'g$i': docs[i]!,
        };
        GoalMergePlan plan() => planGoalMerge(
              goals: goals.reversed.toList(),
              documentContents: documentContents,
              now: DateTime.fromMillisecondsSinceEpoch(100),
              newId: () => 'generated',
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
}
