// PROBE ONLY (glass_goals#447 / devkit#56): not for merge.
//
// Records how a SyncClient whose decoder does not know the `cSN` (Citation
// Short Name) log entry behaves when a Firestore batch carries one next to
// ordinary edits, and whether reloading onto a decoder that knows it recovers.
// The same file runs on two bases: f30a771f (deployed reader, no cSN) and
// 962b83e2 (devkit#56, reads cSN). It never names the cSN class, so it
// compiles on both; [_reader] reports which decoder is under test.
//
// [WireServer] is a SIMULATED wire adapter, not the Firestore emulator. It
// keeps rows as raw JSON maps and decodes them with the real Op.fromJsonMap
// inside load() and inside the snapshot map of stream(), in the same places
// and order as goals_web's FirestorePersistenceService (load: orderBy
// documentId, startAfter cursor with the 90 s window, decode per row before
// returning LoadOpsResp; stream: seenOps.add before decode, throw inside
// map). Firestore transport, rules and browser refresh are not exercised.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:goals_core/model.dart' show CaseLogEntryModule;
import 'package:goals_core/sync.dart'
    show
        DeltaOp,
        GoalDelta,
        GoalLogEntry,
        LoadOpsResp,
        MemoryLocalStore,
        Op,
        PersistenceService,
        SyncClient;
import 'package:goals_types/src/version.dart' show TYPES_VERSION;
import 'package:hlc/hlc.dart';
import 'package:test/test.dart';

typedef Row = Map<String, dynamic>;

Row _wire(Row row) => jsonDecode(jsonEncode(row)) as Row;

class WireServer implements PersistenceService {
  /// v001_ops: document id (the op's HLC) -> raw row.
  final rows = SplayTreeMap<String, Row>();
  final strings = <String, String>{};
  int failSaves = 0;
  DateTime Function() now = DateTime.now;
  final _listeners = <StreamController<List<MapEntry<String, Row>>>>[];

  void put(Row row) => rows[row[Op.HLC_JSON_KEY] as String] = _wire(row);

  String? _startAfter(String? cursor) {
    if (cursor == null) return null;
    final hlc = HLC.unpack(cursor);
    final ninetySecondsAgo =
        now().subtract(const Duration(seconds: 90)).millisecondsSinceEpoch;
    return hlc.timestamp < ninetySecondsAgo ? cursor : '00$ninetySecondsAgo';
  }

  @override
  Future<LoadOpsResp> load({String? cursor, int? limit}) async {
    await Future<void>.delayed(Duration.zero);
    final startAfter = _startAfter(cursor);
    Iterable<MapEntry<String, Row>> query = rows.entries
        .where((e) => startAfter == null || e.key.compareTo(startAfter) > 0);
    if (limit != null) query = query.take(limit);
    final newOps = <Op>[];
    var latestCursor = cursor;
    for (final row in query.toList()) {
      newOps.add(Op.fromJsonMap(_wire(row.value)));
      if (latestCursor == null || row.key.compareTo(latestCursor) > 0) {
        latestCursor = row.key;
      }
    }
    return LoadOpsResp(ops: newOps, cursor: latestCursor);
  }

  @override
  Stream<(Iterable<Op>, String)> stream(String? cursor) {
    final startAfter = _startAfter(cursor);
    final seenOps = <String>{};
    late final StreamController<List<MapEntry<String, Row>>> snapshots;
    snapshots = StreamController<List<MapEntry<String, Row>>>(onListen: () {
      // Like snapshots(): the first event holds every row already matching.
      snapshots.add(rows.entries
          .where((e) => startAfter == null || e.key.compareTo(startAfter) > 0)
          .toList());
    });
    _listeners.add(snapshots);
    return snapshots.stream
        .map<(Iterable<Op>, String)?>((docChanges) {
          final newOps = <Op>[];
          String? maxHlc;
          for (final change in docChanges) {
            if (seenOps.contains(change.key)) continue;
            seenOps.add(change.key);
            if (maxHlc == null || change.key.compareTo(maxHlc) > 0) {
              maxHlc = change.key;
            }
            newOps.add(Op.fromJsonMap(_wire(change.value)));
          }
          if (newOps.isEmpty || maxHlc == null) return null;
          return (newOps.cast<Op>(), maxHlc);
        })
        .where((x) => x != null)
        .cast<(Iterable<Op>, String)>();
  }

  /// Another device commits [batch]; listeners get it as one snapshot unless
  /// [toListeners] is false (the row is only readable by queries).
  Future<void> commit(List<Row> batch, {bool toListeners = true}) async {
    for (final row in batch) {
      put(row);
    }
    if (toListeners) {
      final entries = [
        for (final row in batch)
          MapEntry(row[Op.HLC_JSON_KEY] as String, _wire(row))
      ];
      for (final l in _listeners) {
        if (!l.isClosed && l.hasListener) l.add(entries);
      }
    }
    await _drain();
  }

  @override
  Future<void> save(Iterable<Op> ops) async {
    await Future<void>.delayed(Duration.zero);
    if (failSaves > 0) {
      failSaves--;
      throw StateError('simulated save failure (keeps the edit pending)');
    }
    final batch = <Row>[];
    for (final op in ops) {
      final row = op.toJsonMap();
      final text = Op.extractEntryTextField(row);
      if (text != null) strings[text.$1] = text.$2;
      batch.add(row);
    }
    unawaited(commit(batch));
  }

  @override
  Future<String?> loadString(String entryId) async => strings[entryId];

  @override
  Future<int> count({String? cursor}) async => rows.length;
}

Future<void> _drain() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

// Synthetic, fixed-past HLCs (2026-11-01T00:00Z), older than the 90 s window.
const _t0 = 1793491200000;
String _h(int offsetMs) =>
    HLC(timestamp: _t0 + offsetMs, count: 0, node: 'srvA').pack();

Row _text(String opId, int at, String goalId, String text) => DeltaOp(
        id: opId,
        hlcTimestamp: _h(at),
        delta: GoalDelta(id: goalId, text: text))
    .toJsonMap();

final _csnEntry = <String, dynamic>{
  GoalLogEntry.TYPE_JSON_KEY: 'cSN',
  GoalLogEntry.ID_JSON_KEY: 'csn-entry-1',
  GoalLogEntry.CREATION_TIME_JSON_KEY: _t0 + 2000,
  'sN': 'Google Books',
};

/// The cSN row as devkit#56 writes it: an ordinary delta op whose log entry
/// is the literal entry map above.
Row _csnRow() {
  final row = DeltaOp(
          id: 'op-b1-csn',
          hlcTimestamp: _h(2000),
          delta: const GoalDelta(id: 'case-goal'))
      .toJsonMap();
  (row[DeltaOp.DELTA_JSON_KEY] as Map)[GoalDelta.LOG_ENTRY_FIELD_NAME] =
      _csnEntry;
  return row;
}

final _b0 = [
  _text('op-b0-case', 0, 'case-goal', 'Authors Guild v. Google'),
  _text('op-b0-trip', 1, 'trip-goal', 'Plan trip'),
];

/// The batch under test: an ordinary rename, the cSN entry, an ordinary new
/// goal, committed together by another device.
List<Row> _b1() => [
      _text('op-b1-rename', 1000, 'trip-goal', 'Plan trip to Rome'),
      _csnRow(),
      _text('op-b1-flights', 3000, 'flights-goal', 'Book flights'),
    ];

/// A later ordinary edit from another device, in its own snapshot.
List<Row> _b2() => [_text('op-b2-later', 4000, 'later-goal', 'Pack bags')];

String get _reader {
  try {
    GoalLogEntry.fromJsonMap(_wire(_csnEntry), TYPES_VERSION);
    return 'new';
  } catch (_) {
    return 'old';
  }
}

class Probe {
  final server = WireServer();
  final store = MemoryLocalStore();
  final uncaught = <String>[];
  late SyncClient client;

  /// Runs [body] in a zone that records uncaught async errors (the stream
  /// listener in SyncClient.init has no onError).
  Future<T> zoned<T>(Future<T> Function() body) {
    final done = Completer<T>();
    runZonedGuarded(() async {
      try {
        done.complete(await body());
      } catch (e, s) {
        if (!done.isCompleted) done.completeError(e, s);
      }
    }, (e, _) => uncaught.add('$e'));
    return done.future;
  }

  /// Returns the error text init threw, or null.
  Future<String?> open() async {
    client = SyncClient(persistenceService: server, localStore: store);
    try {
      await zoned(() => client.init());
      await _drain();
      return null;
    } catch (e) {
      return '$e';
    }
  }

  /// B0 synced, then a local edit made while saves fail, so it stays pending.
  Future<void> preBatch() async {
    for (final row in _b0) {
      server.put(row);
    }
    expect(await open(), isNull, reason: 'B0 has no cSN');
    server.failSaves = 1000;
    await zoned(() => client
        .modifyGoal(const GoalDelta(id: 'local-goal', text: 'Local edit')));
    await _drain();
    server.failSaves = 0;
  }

  Future<Map<String, dynamic>> state(String phase) async {
    final stored = (await store.getAllOps()).map((op) => op.id).toList()
      ..sort();
    String? text(String id) => client.stateSubject.value[id]?.text;
    final caseLog = client.stateSubject.value['case-goal']?.log
            .map((e) => e.toJsonMap()[GoalLogEntry.TYPE_JSON_KEY])
            .toList() ??
        [];
    final serverHasLocal = server.rows.values.any((row) =>
        ((row[DeltaOp.DELTA_JSON_KEY] as Map?)?[GoalDelta.ID_FIELD_NAME]) ==
        'local-goal');
    final s = <String, dynamic>{
      'reader': _reader,
      'phase': phase,
      'cursor': store.cursor,
      'storedRemoteOps': stored.where((id) => id.startsWith('op-')).toList(),
      'unsyncedGoalIds': store
          .getUnsyncedOps()
          .map((op) => op is DeltaOp ? op.delta.id : op.runtimeType.toString())
          .toList(),
      'trip-goal': text('trip-goal'),
      'flights-goal': text('flights-goal'),
      'later-goal': text('later-goal'),
      'local-goal': text('local-goal'),
      'caseGoalHasCsn': caseLog.contains('cSN'),
      'serverHasLocalEdit': serverHasLocal,
      'uncaught': [...uncaught],
    };
    // ignore: avoid_print
    print('PROBE447 ${jsonEncode(s)}');
    return s;
  }
}

void main() {
  setUpAll(() async {
    GoalLogEntry.registerModule(CaseLogEntryModule());
    // ignore: avoid_print
    print('PROBE447 reader=$_reader');
    // Provenance: the commit actually checked out (CI may test a merge ref)
    // and the decoder source goals_core resolves (path: ../goals_types).
    Future<String> git(List<String> args) async {
      final r = await Process.run('git', args);
      return '${(r.stdout as String).trim()}${(r.stderr as String).trim()}';
    }

    // ignore: avoid_print
    print('PROBE447 checkout HEAD=${await git(['rev-parse', 'HEAD'])} '
        'parents=${await git(['log', '-1', '--format=%P'])} '
        'subject=${await git(['log', '-1', '--format=%s'])}');
    final pkgConfig = File('.dart_tool/package_config.json');
    if (pkgConfig.existsSync()) {
      final pkgs = (jsonDecode(pkgConfig.readAsStringSync())['packages']
          as List);
      final types = pkgs.firstWhere((p) => p['name'] == 'goals_types',
          orElse: () => null);
      // ignore: avoid_print
      print('PROBE447 goals_types rootUri=${types?['rootUri']}');
    }
    final caseSrc = File('lib/src/case_metadata.dart').readAsStringSync();
    // ignore: avoid_print
    print('PROBE447 case_metadata.dart knows cSN: '
        '${caseSrc.contains("'cSN'")}');
  });

  final b0Cursor = _h(1);
  final b1Ops = ['op-b1-csn', 'op-b1-flights', 'op-b1-rename'];

  test('pull: an open tab syncs over the batch', () async {
    final p = Probe();
    await p.preBatch();
    final pre = await p.state('pull-tab:pre-batch');
    expect(pre['cursor'], b0Cursor);
    expect(pre['unsyncedGoalIds'], ['local-goal']);
    expect(pre['serverHasLocalEdit'], isFalse);

    await p.server.commit(_b1(), toListeners: false);
    String? syncError;
    try {
      await p.zoned(() => p.client.sync());
    } catch (e) {
      syncError = '$e';
    }
    await _drain();
    // ignore: avoid_print
    print('PROBE447 pull-tab syncError=$syncError');
    final s = await p.state('pull-tab:after-sync');
    if (_reader == 'old') {
      expect(syncError, contains('unknown type: cSN'));
      expect(s['cursor'], b0Cursor, reason: 'cursor stays before the batch');
      expect(s['storedRemoteOps'], isNot(contains('op-b1-rename')));
      expect(s['trip-goal'], 'Plan trip');
      expect(s['unsyncedGoalIds'], ['local-goal'], reason: 'edit kept locally');
      expect(s['serverHasLocalEdit'], isFalse, reason: 'push skipped');
    } else {
      expect(syncError, isNull);
      expect((s['cursor'] as String).compareTo(_h(3000)) >= 0, isTrue,
          reason: 'cursor at or past the batch');
      expect(s['storedRemoteOps'], containsAll(b1Ops));
      expect(s['trip-goal'], 'Plan trip to Rome');
      expect(s['flights-goal'], 'Book flights');
      expect(s['caseGoalHasCsn'], isTrue);
      expect(s['serverHasLocalEdit'], isTrue);
    }
    p.client.dispose();
  });

  test('pull: reload from the pre-batch store', () async {
    final p = Probe();
    await p.preBatch();
    await p.server.commit(_b1(), toListeners: false);
    p.client.dispose();
    await p.state('pull-reload:pre-batch');

    final initError = await p.open();
    // ignore: avoid_print
    print('PROBE447 pull-reload initError=$initError');
    final s = await p.state('pull-reload:after-init');
    if (_reader == 'old') {
      expect(initError, contains('unknown type: cSN'));
      expect(s['cursor'], b0Cursor);
      expect(s['unsyncedGoalIds'], ['local-goal']);
      expect(s['serverHasLocalEdit'], isFalse);
    } else {
      expect(initError, isNull);
      expect((s['cursor'] as String).compareTo(_h(3000)) >= 0, isTrue,
          reason: 'cursor at or past the batch');
      expect(s['storedRemoteOps'], containsAll(b1Ops));
      expect(s['trip-goal'], 'Plan trip to Rome');
      expect(s['flights-goal'], 'Book flights');
      expect(s['caseGoalHasCsn'], isTrue);
      expect(s['serverHasLocalEdit'], isTrue);
    }
    p.client.dispose();
  });

  test('watch: the batch arrives on an open tab, then a later edit, then reload',
      () async {
    final p = Probe();
    await p.preBatch();
    await p.server.commit(_b1());
    final afterBatch = await p.state('watch:after-batch-snapshot');
    await p.server.commit(_b2());
    final afterLater = await p.state('watch:after-later-snapshot');

    p.client.dispose();
    final initError = await p.open();
    // ignore: avoid_print
    print('PROBE447 watch-reload initError=$initError');
    final s = await p.state('watch:after-reload');

    expect(afterLater['later-goal'], 'Pack bags');
    expect(afterLater['cursor'], _h(4000));
    expect(initError, isNull);
    if (_reader == 'old') {
      expect(afterBatch['uncaught'], [contains('unknown type: cSN')]);
      expect(afterBatch['cursor'], b0Cursor);
      expect(afterBatch['trip-goal'], 'Plan trip');
      // The later snapshot moves the cursor past the dropped batch, so the
      // reload's pull starts after it and the batch is never fetched again.
      expect(s['storedRemoteOps'], isNot(contains('op-b1-rename')));
      expect(s['trip-goal'], 'Plan trip');
      expect(s['flights-goal'], isNull);
    } else {
      expect(afterBatch['uncaught'], isEmpty);
      expect(afterBatch['trip-goal'], 'Plan trip to Rome');
      expect(s['trip-goal'], 'Plan trip to Rome');
      expect(s['flights-goal'], 'Book flights');
      expect(s['caseGoalHasCsn'], isTrue);
    }
    expect(s['serverHasLocalEdit'], isTrue);
    p.client.dispose();
  });

  test(
      'watch, reconstructed: reload onto this reader after an old tab dropped '
      'the batch and took a later edit', () async {
    // Builds the store the old tab leaves in the watch test (batch dropped,
    // later edit taken) without the old decoder: the batch's rows are stored
    // on the server but withheld from the listener. On the old base this
    // matches the watch test; on the new base it is "refresh onto #56".
    final p = Probe();
    await p.preBatch();
    await p.server.commit(_b1(), toListeners: false);
    await p.server.commit(_b2());
    final pre = await p.state('watch-reconstructed:old-tab-end');
    expect(pre['cursor'], _h(4000));
    expect(pre['trip-goal'], 'Plan trip');

    p.client.dispose();
    final initError = await p.open();
    // ignore: avoid_print
    print('PROBE447 watch-reconstructed initError=$initError');
    final s = await p.state('watch-reconstructed:after-reload');
    expect(initError, isNull);
    expect(s['storedRemoteOps'], isNot(contains('op-b1-rename')));
    expect(s['trip-goal'], 'Plan trip');
    expect(s['flights-goal'], isNull);
    p.client.dispose();
  });

  test('fresh store (cleared cache or new device) reads the whole graph',
      () async {
    final p = Probe();
    for (final row in [..._b0, ..._b1(), ..._b2()]) {
      p.server.put(row);
    }
    final initError = await p.open();
    // ignore: avoid_print
    print('PROBE447 fresh initError=$initError');
    final s = await p.state('fresh:after-init');
    if (_reader == 'old') {
      expect(initError, contains('unknown type: cSN'));
      expect(s['cursor'], isNull);
    } else {
      expect(initError, isNull);
      expect(s['trip-goal'], 'Plan trip to Rome');
      expect(s['flights-goal'], 'Book flights');
      expect(s['later-goal'], 'Pack bags');
      expect(s['caseGoalHasCsn'], isTrue);
    }
    p.client.dispose();
  });
}
