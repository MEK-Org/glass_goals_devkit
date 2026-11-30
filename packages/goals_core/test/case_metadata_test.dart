import 'dart:convert';

import 'package:goals_core/model.dart';
import 'package:goals_types/goals_types.dart';
import 'package:goals_types/src/version.dart';
import 'package:test/test.dart';

void main() {
  setUpAll(() {
    GoalLogEntry.registerModule(CaseLogEntryModule());
  });

  test('CaseGoalLogEntry round-trips through the case module', () {
    final entry = CaseGoalLogEntry(
      id: 'case-entry',
      creationTime: DateTime.fromMillisecondsSinceEpoch(1000),
      name: 'Authors Guild v. Google, Inc.',
      court: '2d Cir.',
      year: 2015,
      decisionDate: 'October 16, 2015',
    );

    final json = entry.toJsonMap();
    expect(json[GoalLogEntry.TYPE_JSON_KEY], CASE_ENTRY_TYPE);
    expect(json[CaseGoalLogEntry.NAME_JSON_KEY], 'Authors Guild v. Google, Inc.');
    expect(json[CaseGoalLogEntry.COURT_JSON_KEY], '2d Cir.');
    expect(json[CaseGoalLogEntry.YEAR_JSON_KEY], 2015);
    expect(json[CaseGoalLogEntry.DECISION_DATE_JSON_KEY], 'October 16, 2015');

    final parsed = GoalLogEntry.fromJsonMap(json, TYPES_VERSION);
    expect(parsed, isA<CaseGoalLogEntry>());
    expect(parsed, entry);
  });

  test('ReporterGoalLogEntry round-trips through the case module', () {
    final entry = ReporterGoalLogEntry(
      id: 'reporter-entry',
      creationTime: DateTime.fromMillisecondsSinceEpoch(1000),
      reporter: '804 F.3d',
      startPage: 202,
      reporterIndex: 0,
      caseGoalId: 'case-goal-id',
    );

    final json = entry.toJsonMap();
    expect(json[GoalLogEntry.TYPE_JSON_KEY], REPORTER_ENTRY_TYPE);
    expect(json[ReporterGoalLogEntry.REPORTER_JSON_KEY], '804 F.3d');
    expect(json[ReporterGoalLogEntry.START_PAGE_JSON_KEY], 202);
    expect(json[ReporterGoalLogEntry.REPORTER_INDEX_JSON_KEY], 0);
    expect(json[ReporterGoalLogEntry.CASE_GOAL_ID_JSON_KEY], 'case-goal-id');

    final parsed = GoalLogEntry.fromJsonMap(json, TYPES_VERSION);
    expect(parsed, isA<ReporterGoalLogEntry>());
    expect(parsed, entry);
  });

  test('getCaseEntry and getReporterEntries query goal log', () {
    final goal = Goal(
      id: 'case-goal',
      creationTime: DateTime.fromMillisecondsSinceEpoch(1000),
    );
    final caseEntry = CaseGoalLogEntry(
      id: 'case-entry',
      creationTime: DateTime.fromMillisecondsSinceEpoch(1000),
      name: 'Authors Guild v. Google, Inc.',
      court: '2d Cir.',
      year: 2015,
    );
    final rep0 = ReporterGoalLogEntry(
      id: 'rep-0',
      creationTime: DateTime.fromMillisecondsSinceEpoch(1000),
      reporter: '804 F.3d',
      startPage: 202,
      reporterIndex: 0,
    );
    final rep1 = ReporterGoalLogEntry(
      id: 'rep-1',
      creationTime: DateTime.fromMillisecondsSinceEpoch(1000),
      reporter: '2015 U.S. App. LEXIS 17988',
      startPage: 1,
      reporterIndex: 1,
    );

    goal.prependEntry(rep1);
    goal.prependEntry(caseEntry);
    goal.prependEntry(rep0);

    expect(getCaseEntry(goal), caseEntry);
    final reporters = getReporterEntries(goal);
    expect(reporters.length, 2);
    expect(reporters[0].reporterIndex, 0);
    expect(reporters[0].reporter, '804 F.3d');
    expect(reporters[1].reporterIndex, 1);
    expect(reporters[1].reporter, '2015 U.S. App. LEXIS 17988');
  });

  group('CitationShortNameLogEntry (#447)', () {
    test('round-trips a set name through the case module', () {
      final entry = CitationShortNameLogEntry(
        id: 'short-name-entry',
        creationTime: DateTime.fromMillisecondsSinceEpoch(1000),
        shortName: 'Google Books',
      );

      final json = entry.toJsonMap();
      expect(json[GoalLogEntry.TYPE_JSON_KEY], CITATION_SHORT_NAME_ENTRY_TYPE);
      expect(json[GoalLogEntry.TYPE_JSON_KEY], 'cSN');
      expect(json[CitationShortNameLogEntry.SHORT_NAME_JSON_KEY], 'Google Books');
      expect(json[CitationShortNameLogEntry.SHORT_NAME_JSON_KEY], isNotNull);

      final parsed = GoalLogEntry.fromJsonMap(json, TYPES_VERSION);
      expect(parsed, isA<CitationShortNameLogEntry>());
      expect(parsed, entry);
      expect(GoalLogEntry.fromJsonMap(jsonDecode(jsonEncode(json)), TYPES_VERSION),
          entry);
    });

    test('a cleared entry writes no name and reads back cleared', () {
      final entry = CitationShortNameLogEntry(
        id: 'clear-entry',
        creationTime: DateTime.fromMillisecondsSinceEpoch(2000),
        shortName: null,
        path: const ['parent', 'case-goal'],
      );

      final json = entry.toJsonMap();
      expect(json.containsKey(CitationShortNameLogEntry.SHORT_NAME_JSON_KEY),
          isFalse);
      final parsed = GoalLogEntry.fromJsonMap(json, TYPES_VERSION);
      expect(parsed, entry);
      expect((parsed as CitationShortNameLogEntry).shortName, isNull);
      expect(parsed.path, ['parent', 'case-goal']);
    });

    test('getCitationShortName reads the newest entry; clearing restores none',
        () {
      final goal = Goal(
        id: 'case-goal',
        creationTime: DateTime.fromMillisecondsSinceEpoch(1000),
      );
      expect(getCitationShortName(goal), isNull);

      goal.prependEntry(CaseGoalLogEntry(
        id: 'case-entry',
        creationTime: DateTime.fromMillisecondsSinceEpoch(1000),
        name: 'Andy Warhol Found. for the Visual Arts, Inc. v. Goldsmith',
      ));
      expect(getCitationShortName(goal), isNull);

      goal.prependEntry(CitationShortNameLogEntry(
        id: 'set',
        creationTime: DateTime.fromMillisecondsSinceEpoch(2000),
        shortName: 'Warhol Found.',
      ));
      expect(getCitationShortName(goal), 'Warhol Found.');

      goal.prependEntry(CitationShortNameLogEntry(
        id: 'edit',
        creationTime: DateTime.fromMillisecondsSinceEpoch(3000),
        shortName: '  Warhol  ',
      ));
      expect(getCitationShortName(goal), 'Warhol');

      goal.prependEntry(CitationShortNameLogEntry(
        id: 'clear',
        creationTime: DateTime.fromMillisecondsSinceEpoch(4000),
        shortName: null,
      ));
      expect(getCitationShortName(goal), isNull);

      goal.prependEntry(CitationShortNameLogEntry(
        id: 'blank',
        creationTime: DateTime.fromMillisecondsSinceEpoch(5000),
        shortName: '   ',
      ));
      expect(getCitationShortName(goal), isNull);

      // The case's own metadata is untouched by the override.
      expect(getCaseEntry(goal)?.name,
          'Andy Warhol Found. for the Visual Arts, Inc. v. Goldsmith');
    });

    test('a short-name entry rides in a delta op through Op JSON', () {
      final op = DeltaOp(
        id: 'op-1',
        hlcTimestamp: '0000000000001:00000:client',
        delta: GoalDelta(
          id: 'case-goal',
          logEntry: CitationShortNameLogEntry(
            id: 'set',
            creationTime: DateTime.fromMillisecondsSinceEpoch(2000),
            shortName: 'Google Books',
          ),
        ),
      );
      final parsed = Op.fromJson(op.toJson()) as DeltaOp;
      expect(parsed.delta.logEntry, isA<CitationShortNameLogEntry>());
      expect(
          (parsed.delta.logEntry as CitationShortNameLogEntry).shortName,
          'Google Books');
    });
  });
}
