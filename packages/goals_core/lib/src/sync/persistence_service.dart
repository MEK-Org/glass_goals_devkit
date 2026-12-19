import 'dart:async';

import 'package:collection/collection.dart';
import 'package:goals_core/src/util/string_utils.dart';
import 'package:goals_types/goals_types.dart' show Op;

class LoadOpsResp {
  final List<Op> ops;

  /// The last document HLC for a nonempty page.
  final String? cursor;

  LoadOpsResp({required this.ops, this.cursor});
}

/// A server confirmation also lets the client retry queued uploads.
/// Ordinary document changes only trigger a pull.
enum PersistenceChange { documents, serverConfirmed }

abstract class PersistenceService {
  Future<void> save(Iterable<Op> ops);

  /// Return confirmed documents in increasing HLC order, strictly after cursor.
  Future<LoadOpsResp> load({String? cursor, int? limit});

  Future<String?> loadString(String entryId);

  // returns the total number of ops that the user has access to until cursor
  Future<int> count({String? cursor});

  /// Signal that a pull is needed. Only [load] establishes coverage.
  Stream<PersistenceChange> changes(String? after);
}

class MemoryPersistenceService implements PersistenceService {
  List<Op> _ops = [];
  List<Op> get ops => _ops;
  set ops(List<Op> value) {
    _ops = value.sorted((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
  }

  Map<String, String> strings = {};
  final _changes = StreamController<PersistenceChange>.broadcast();

  String? get maxHlc => ops.lastOrNull?.hlcTimestamp;

  MemoryPersistenceService({List<Map<String, dynamic>> ops = const []}) {
    _merge(ops.map(Op.fromJsonMap));
  }

  void _merge(Iterable<Op> batch) {
    final documents = {for (final op in ops) op.hlcTimestamp: op};
    for (final op in batch) {
      documents[op.hlcTimestamp] = op;
    }
    ops = documents.values.toList();
  }

  final _publishFutures = <Future<void>>[];

  Future<void> get settled async {
    await Future.wait(_publishFutures);
    _publishFutures.clear();
  }

  @override
  Future<LoadOpsResp> load({String? cursor, int? limit}) async {
    if (ops.isEmpty) {
      return LoadOpsResp(ops: []);
    }
    Iterable<Op> result = [];
    final startIndex = ops.indexWhere(
        (op) => cursor == null || op.hlcTimestamp.comesAfter(cursor));
    if (startIndex != -1) {
      result = ops.skip(startIndex);
    }
    if (limit != null) {
      result = result.take(limit);
    }
    final resultCursor = result.isNotEmpty ? result.last.hlcTimestamp : cursor;
    return LoadOpsResp(
      ops: result.toList(),
      cursor: resultCursor,
    );
  }

  @override
  Future<void> save(Iterable<Op> ops) async {
    final batch = ops.toList();
    _merge(batch);
    for (final op in batch) {
      final result = Op.extractEntryTextField(op.toJsonMap());
      if (result != null) {
        final (entryId, text) = result;
        strings[entryId] = text;
      }
    }

    // Notify listeners across an async event loop
    _publishFutures.add(Future.delayed(Duration.zero, () {
      _changes.add(PersistenceChange.documents);
    }));
  }

  @override
  Future<int> count({String? cursor}) async {
    return ops
        .where((op) => cursor == null || op.hlcTimestamp.compareTo(cursor) <= 0)
        .length;
  }

  Future<List<String>> listOpIds({String? cursor, int? limit}) async {
    if (ops.isEmpty) {
      return [];
    }
    Iterable<Op> result = ops;
    if (cursor != null) {
      final startIndex =
          ops.indexWhere((op) => op.hlcTimestamp.comesAfter(cursor));
      if (startIndex != -1) {
        result = ops.skip(startIndex);
      } else {
        result = [];
      }
    }
    if (limit != null) {
      result = result.take(limit);
    }
    return result.map((op) => op.hlcTimestamp).toList();
  }

  @override
  Future<String?> loadString(String entryId) {
    return Future.value(strings[entryId]);
  }

  @override
  Stream<PersistenceChange> changes(String? after) => _changes.stream;
}
