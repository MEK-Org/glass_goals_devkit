import 'dart:convert';

import 'package:goals_core/model.dart';
import 'package:goals_types/goals_types.dart';
import 'package:goals_types/src/version.dart';
import 'package:test/test.dart';

void main() {
  setUpAll(() {
    GoalLogEntry.registerModule(DocNoteLogEntryModule());
  });

  group('DocShownSourcesLogEntry', () {
    test('round-trips through the doc note module', () {
      final entry = DocShownSourcesLogEntry(
        id: 'shown-entry',
        creationTime: DateTime.fromMillisecondsSinceEpoch(1000),
        sources: const ['gg://a/opinion.pdf', 'Marbury v. Madison, 5 U.S. 137'],
      );

      final json = entry.toJsonMap();
      expect(json[GoalLogEntry.TYPE_JSON_KEY], DOC_SHOWN_SOURCES_ENTRY_TYPE);
      expect(json[GoalLogEntry.TYPE_JSON_KEY], 'dSS');
      expect(json[DocShownSourcesLogEntry.SOURCES_JSON_KEY],
          ['gg://a/opinion.pdf', 'Marbury v. Madison, 5 U.S. 137']);

      final parsed = GoalLogEntry.fromJsonMap(json, TYPES_VERSION);
      expect(parsed, isA<DocShownSourcesLogEntry>());
      expect(parsed, entry);
      expect(
          GoalLogEntry.fromJsonMap(jsonDecode(jsonEncode(json)), TYPES_VERSION),
          entry);
    });

    test('an entry showing nothing writes an empty list', () {
      final entry = DocShownSourcesLogEntry(
        id: 'none',
        creationTime: DateTime.fromMillisecondsSinceEpoch(2000),
        sources: const [],
        path: const ['parent', 'doc-goal'],
      );
      final json = entry.toJsonMap();
      expect(json[DocShownSourcesLogEntry.SOURCES_JSON_KEY], isEmpty);
      final parsed = GoalLogEntry.fromJsonMap(json, TYPES_VERSION)
          as DocShownSourcesLogEntry;
      expect(parsed, entry);
      expect(parsed.path, ['parent', 'doc-goal']);
    });

    test('a malformed list reads as showing nothing it cannot use', () {
      final missing = GoalLogEntry.fromJsonMap(
          {'i': 'x', 'cT': 0, 't': 'dSS'}, TYPES_VERSION);
      expect((missing as DocShownSourcesLogEntry).sources, isEmpty);
      final mixed = GoalLogEntry.fromJsonMap({
        'i': 'x',
        'cT': 0,
        't': 'dSS',
        'src': ['ok', 7, ''],
      }, TYPES_VERSION);
      expect((mixed as DocShownSourcesLogEntry).sources, ['ok']);
    });

    test('getDocShownSources reads the newest entry; default shows none', () {
      final goal = Goal(
        id: 'doc-goal',
        creationTime: DateTime.fromMillisecondsSinceEpoch(1000),
      );
      expect(getDocShownSources(goal), isEmpty);

      goal.prependEntry(DocShownSourcesLogEntry(
        id: 'first',
        creationTime: DateTime.fromMillisecondsSinceEpoch(2000),
        sources: const ['gg://a/opinion.pdf'],
      ));
      expect(getDocShownSources(goal), {'gg://a/opinion.pdf'});

      goal.prependEntry(DocShownSourcesLogEntry(
        id: 'both',
        creationTime: DateTime.fromMillisecondsSinceEpoch(3000),
        sources: const ['gg://a/opinion.pdf', 'gg://a/brief.pdf'],
      ));
      expect(getDocShownSources(goal),
          {'gg://a/opinion.pdf', 'gg://a/brief.pdf'});

      goal.prependEntry(DocShownSourcesLogEntry(
        id: 'none',
        creationTime: DateTime.fromMillisecondsSinceEpoch(4000),
        sources: const [],
      ));
      expect(getDocShownSources(goal), isEmpty);
    });

    test('rides in a delta op through Op JSON', () {
      final op = DeltaOp(
        id: 'op-1',
        hlcTimestamp: '0000000000001:00000:client',
        delta: GoalDelta(
          id: 'doc-goal',
          logEntry: DocShownSourcesLogEntry(
            id: 'set',
            creationTime: DateTime.fromMillisecondsSinceEpoch(2000),
            sources: const ['gg://a/opinion.pdf'],
          ),
        ),
      );
      final parsed = Op.fromJson(op.toJson()) as DeltaOp;
      expect(parsed.delta.logEntry, isA<DocShownSourcesLogEntry>());
      expect((parsed.delta.logEntry as DocShownSourcesLogEntry).sources,
          ['gg://a/opinion.pdf']);
    });
  });
}
