import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:goals_types/goals_types.dart'
    show
        CourseMetadataLogEntry,
        ReadingAssignmentLogEntry,

        DeltaOp,
        DisableOp,
        EnableOp,
        GoalDelta,
        GoalStatus,
        Op,
        StatusLogEntry;
import 'package:json_schema_builder/json_schema_builder.dart';

void main() {
  // op_schema.json stays Draft-07 for json2ts (`gen-ts-types`). Its
  // `$schema` is dropped because `validateSync` would have to fetch the
  // Draft-07 meta-schema it names; the keywords it uses read the same under
  // json_schema_builder's Draft 2020-12 rules.
  late Map<String, Object?> opSchema;

  setUpAll(() async {
    final schemaText = await File('lib/src/op_schema.json').readAsString();
    opSchema = (jsonDecode(schemaText) as Map<String, Object?>)
      ..remove(r'$schema');
  });

  Future<void> expectValidOpJson(dynamic jsonObj, {String? ref}) async {
    var schema = Schema.fromMap(opSchema);
    if (ref != null) {
      final definitions = opSchema['definitions'] as Map<String, Object?>;
      if (!definitions.containsKey(ref)) {
        throw Exception('Schema for $ref not found in op_schema.json');
      }
      schema = Schema.fromMap({...opSchema, r'$ref': '#/definitions/$ref'});
    }
    final errors = schema.validateSync(jsonObj);
    expect(errors, isEmpty,
        reason: 'JSON does not match ${ref ?? 'op_schema.json'}: '
            '${errors.map((e) => e.toErrorString()).join('; ')}');
  }

  test('op to json works', () async {
    final op = DeltaOp(
      hlcTimestamp: '0',
      id: '0',
      delta: GoalDelta(
          id: '1',
          text: 'foo',
          logEntry: StatusLogEntry(
              id: '2',
              creationTime: DateTime.utc(2023),
              status: GoalStatus.active)),
    );

    final jsonStr = op.toJson();
    final jsonObj = jsonDecode(jsonStr);
    await expectValidOpJson(jsonObj, ref: 'WireDeltaOp');

    expect(
        jsonStr,
        equals(
            '{"h":"0","i":"0","v":6,"t":"d","d":{"i":"1","t":"foo","lE":{"i":"2","cT":1672531200000,"t":"s","s":"a"}}}'));

    final op2 = Op.fromJson(jsonStr);
    expect(op2, equals(op));
  });

  test('op json round trip works, deltaOp', () {
    final op = DeltaOp(
      hlcTimestamp: '0',
      id: '0',
      delta: GoalDelta(
          id: '1',
          text: 'foo',
          logEntry: StatusLogEntry(
              id: '2',
              creationTime: DateTime.utc(2023),
              status: GoalStatus.active)),
    );
    final jsonStr = op.toJson();
    final jsonObj = jsonDecode(jsonStr);
    expectValidOpJson(jsonObj, ref: 'WireDeltaOp');
    final op2 = Op.fromJson(jsonStr);
    expect(op2, equals(op));
  });

  test('op json round trip works, enableOp', () {
    final op = EnableOp(
      hlcTimestamp: '0',
      id: '0',
      opId: '1',
    );
    final jsonStr = op.toJson();
    final jsonObj = jsonDecode(jsonStr);
    expectValidOpJson(jsonObj, ref: 'WireEnableOp');
    final op2 = Op.fromJson(jsonStr);
    expect(op2, equals(op));
  });

  test('op json round trip works, disableOp', () {
    final op = DisableOp(
      hlcTimestamp: '0',
      id: '0',
      opId: '1',
    );
    final jsonStr = op.toJson();
    final jsonObj = jsonDecode(jsonStr);
    expectValidOpJson(jsonObj, ref: 'WireDisableOp');
    final op2 = Op.fromJson(jsonStr);
    expect(op2, equals(op));
  });

  test('WireCourseMetadataLogEntry validation', () async {
    final entry = CourseMetadataLogEntry(
      id: '1',
      creationTime: DateTime.utc(2023),
      textbookGoalIds: ['textbook1'],
    );
    final jsonObj = jsonDecode(jsonEncode(entry.toJsonMap()));
    await expectValidOpJson(jsonObj, ref: 'WireCourseMetadataLogEntry');
  });

  test('WireReadingAssignmentLogEntry validation', () async {
    final entry = ReadingAssignmentLogEntry(
      id: '2',
      creationTime: DateTime.utc(2023),
      textbookGoalId: 'textbook1',
      startPage: 1,
      endPage: 10,
    );
    final jsonObj = jsonDecode(jsonEncode(entry.toJsonMap()));
    await expectValidOpJson(jsonObj, ref: 'WireReadingAssignmentLogEntry');
  });

  test('WireClassMapping validation', () async {
    final jsonObj = {
      'cN': 1,
      'gI': 'goal1',
      'tp': 'Topic 1'
    };
    await expectValidOpJson(jsonObj, ref: 'WireClassMapping');
  });

  test('WireSyllabusParseResultLogEntry validation', () async {
    final jsonObj = {
      'i': '3',
      'cT': 12345,
      't': 'sPR',
      'cfGI': 'folder1',
      'tGI': 'textbook1',
      'cM': [
        {
          'cN': 1,
          'gI': 'goal1',
          'tp': 'Topic 1'
        }
      ],
      'aF': 'file.pdf'
    };
    await expectValidOpJson(jsonObj, ref: 'WireSyllabusParseResultLogEntry');
  });

  test('WireCaseGoalLogEntry validation', () async {
    final jsonObj = {
      'i': 'case-1',
      'cT': 12345,
      't': 'case',
      'n': 'Authors Guild v. Google, Inc.',
      'c': '2d Cir.',
      'y': 2015,
      'dD': 'October 16, 2015',
    };
    await expectValidOpJson(jsonObj, ref: 'WireCaseGoalLogEntry');
  });

  test('WireReporterGoalLogEntry validation', () async {
    final jsonObj = {
      'i': 'rep-1',
      'cT': 12345,
      't': 'rep',
      'r': '804 F.3d',
      'sP': 202,
      'rI': 0,
      'cGI': 'case-1',
    };
    await expectValidOpJson(jsonObj, ref: 'WireReporterGoalLogEntry');
  });

  test('WireCitationShortNameLogEntry validation (#447)', () async {
    await expectValidOpJson({
      'i': 'short-name-1',
      'cT': 12345,
      't': 'cSN',
      'sN': 'Google Books',
    }, ref: 'WireCitationShortNameLogEntry');
    // Cleared: no name, or an explicit null.
    await expectValidOpJson({
      'i': 'short-name-2',
      'cT': 12345,
      't': 'cSN',
    }, ref: 'WireCitationShortNameLogEntry');
    await expectValidOpJson({
      'i': 'short-name-3',
      'cT': 12345,
      't': 'cSN',
      'sN': null,
    }, ref: 'WireCitationShortNameLogEntry');
  });

  test('WireDocShownSourcesLogEntry validation', () async {
    await expectValidOpJson({
      'i': 'shown-1',
      'cT': 12345,
      't': 'dSS',
      'src': ['gg://a/opinion.pdf', 'Marbury v. Madison, 5 U.S. 137'],
    }, ref: 'WireDocShownSourcesLogEntry');
    // The default: no sources draw page chips.
    await expectValidOpJson({
      'i': 'shown-2',
      'cT': 12345,
      't': 'dSS',
      'src': <String>[],
    }, ref: 'WireDocShownSourcesLogEntry');
  });

  test('WireDocNoteLogEntry validation', () async {
    final jsonObj = {
      'i': 'note-1',
      'cT': 12345,
      't': 'docNote',
      'k': 'footnote',
      'dV': '#',
    };
    await expectValidOpJson(jsonObj, ref: 'WireDocNoteLogEntry');
  });

  test('WireDocNoteLogEntry validation for all kinds and display values', () async {
    for (final kind in ['footnote', 'endnote', 'omittedFromExport', 'omit']) {
      for (final dV in ['', '#', 'custom label', '[1]']) {
        final jsonObj = {
          'i': 'note-1',
          'cT': 12345,
          't': 'docNote',
          'k': kind,
          'dV': dV,
        };
        await expectValidOpJson(jsonObj, ref: 'WireDocNoteLogEntry');
      }
    }
  });

  test('ops.ts has no digit-suffixed exports', () async {
    final file = File('../goals-types/src/ops.ts');
    final contents = await file.readAsString();
    final exportMatches = RegExp(r'export (?:interface|type) ([A-Za-z0-9_]+)').allMatches(contents);
    for (final match in exportMatches) {
      final name = match.group(1)!;
      expect(RegExp(r'\d$').hasMatch(name), isFalse, reason: 'Export $name ends in a digit');
    }
  });
}
