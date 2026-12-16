import 'dart:async' show Completer, Timer;
import 'dart:convert' show jsonDecode, jsonEncode;

import 'package:collection/collection.dart';
import 'package:goals_core/src/sync/sync_repository.dart'
    show SyncRepository, MemorySyncRepository;
import 'package:goals_core/src/util/random_utils.dart'
    show generateRandomString;
import 'package:goals_core/src/util/string_utils.dart';
import 'package:goals_core/sync.dart'
    show DisableOp, EnableOp, Op, getAffectedGoalIdsFromDeltaOp;
import 'package:goals_types/goals_types.dart'
    show
        AddParentLogEntry,
        DeltaOp,
        RemoveParentLogEntry,
        SetParentLogEntry,
        TextGoalLogEntry;
import 'package:goals_core/src/util/lru_cache.dart' show LruCache;
import 'package:logging/logging.dart' show Logger;
import 'package:queue/queue.dart';

abstract class LocalStore {
  String? cursor;

  Future<void> init();

  /// The number of times we've had to do a full sync because we were missing ops; should be 0 in normal operation
  int get fullSyncCount;

  void incrementFullSyncCount();

  abstract DateTime? lastSyncTime;

  String get clientId;

  Future<void> setUnsyncedOps(Iterable<Op> ops);

  /// Returns the unsynced ops, which are ops that have not yet been synced to the server.
  /// These ops are guaranteed to be deduped and sorted by their HLC timestamp.
  Iterable<Op> getUnsyncedOps();

  /// Ids of unsynced ops whose push the server accepted. They remain unsynced
  /// until the server sends them back, and are not pushed again.
  Set<String> getAckedOpIds();
  Future<void> setAckedOpIds(Iterable<String> opIds);

  Future<void> storeSyncedOps(Iterable<Op> ops);

  /// Populates in-memory op and string caches without writing to the repository.
  void cacheOps(Iterable<Op> ops);

  /// Resolves once every op batch queued by [storeSyncedOps] so far has been
  /// written to the repository, including batches queued while waiting. The
  /// store cursor covers those ops from then on.
  ///
  /// Throws a [StorageFailedException] instead while [storageError] is set:
  /// some batch was not stored, so the queued ops are not all durable.
  Future<void> settled();

  /// The error that stopped op storage, or null while storage is healthy.
  ///
  /// Once a batch fails to be stored or indexed, storage fails closed: every
  /// batch already queued behind it and every later [storeSyncedOps] call is
  /// rejected without writing anything or moving [cursor], so no later batch
  /// can move the cursor past the failed one (glass_goals#496). The ops after
  /// [cursor] are then pulled again from the server, after
  /// [clearStorageError].
  Object? get storageError;

  /// Lets storage resume after a failure. Call it right before pulling again
  /// from [cursor]. Batches queued before the call are still rejected.
  void clearStorageError();

  Set<String> getIndexGoalIds(String key);
  void setIndexGoalIds(String key, Set<String> goalIds);

  Future<String?> loadSearchIndex(String indexKey);
  Future<void> setSearchIndex(String indexKey, String indexData);

  /// The quarantined ops, oldest first. Persisted with the store.
  List<QuarantinedOp> getQuarantinedOps();

  /// Adds [record] to the quarantine list. From then on [storeSyncedOps]
  /// skips the op but still moves the cursor past it.
  Future<void> quarantineOp(QuarantinedOp record);

  /// Empties the quarantine list and moves the cursor back to the earliest
  /// record's [QuarantinedOp.resumeCursor], so the next sync pulls those ops
  /// again.
  Future<void> clearQuarantinedOps();

  Future<Iterable<Op>> getAllOps();

  Iterable<Op> getOpsById(Iterable<String> opIds);
  Future<Iterable<Op?>> loadOpsById(Iterable<String> opIds);

  Future<String?> loadString(String key);
  Future<void> setString(String key, String value);

  Future<void> clear();

  Future<Iterable<Op>> loadOpsForGoal(String goalId);
}

class CacheMissException implements Exception {
  final String message;
  CacheMissException(this.message);
  @override
  String toString() => 'CacheMissException: $message';
}

/// The [SyncRepository] search index key the quarantine list is kept under.
const quarantinedOpsKey = 'quarantinedOps';

/// A remote op the user chose to skip after sync halted on it
/// (glass_goals#496). Quarantined ops are neither stored nor indexed, and
/// the cursor moves past them.
class QuarantinedOp {
  final String opId;
  final String hlcTimestamp;

  /// The error the op failed with.
  final String error;

  /// When it was quarantined.
  final DateTime quarantinedAt;

  /// The store cursor when the op was quarantined.
  /// [LocalStore.clearQuarantinedOps] moves the cursor back here so the next
  /// sync pulls the op again. Null when nothing had been stored yet.
  final String? resumeCursor;

  /// The op as it was received (its JSON map), when the client had it.
  final Object? rawOp;

  const QuarantinedOp({
    required this.opId,
    required this.hlcTimestamp,
    required this.error,
    required this.quarantinedAt,
    this.resumeCursor,
    this.rawOp,
  });

  Map<String, dynamic> toJson() => {
        'opId': opId,
        'hlcTimestamp': hlcTimestamp,
        'error': error,
        'quarantinedAt': quarantinedAt.toUtc().toIso8601String(),
        'resumeCursor': resumeCursor,
        if (rawOp != null) 'rawOp': rawOp,
      };

  /// Null when [json] is not a quarantine record.
  static QuarantinedOp? fromJson(Object? json) {
    if (json is! Map) return null;
    final opId = json['opId'];
    final hlcTimestamp = json['hlcTimestamp'];
    if (opId is! String || hlcTimestamp is! String) return null;
    final error = json['error'];
    final quarantinedAt = json['quarantinedAt'];
    final resumeCursor = json['resumeCursor'];
    return QuarantinedOp(
      opId: opId,
      hlcTimestamp: hlcTimestamp,
      error: error is String ? error : '',
      quarantinedAt: (quarantinedAt is String
              ? DateTime.tryParse(quarantinedAt)
              : null) ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      resumeCursor: resumeCursor is String ? resumeCursor : null,
      rawOp: json['rawOp'],
    );
  }

  @override
  String toString() => 'QuarantinedOp($opId at $hlcTimestamp: $error)';
}

/// Thrown by [LocalStore.settled], and by [LocalStore.storeSyncedOps] for a
/// batch it rejected, while op storage is stopped after a failed batch. See
/// [LocalStore.storageError].
class StorageFailedException implements Exception {
  /// The error the failed batch threw.
  final Object? cause;
  StorageFailedException(this.cause);
  @override
  String toString() =>
      'StorageFailedException: op storage stopped after a failed batch: $cause';
}

class MemoryLocalStore extends CachingLocalStore {
  MemoryLocalStore() : super(repo: MemorySyncRepository());

  Map<String, Op> get opCache => _opCache;
  Map<String, Map<String, dynamic>> get goalIndex => _goalOpsIndexCache;

  Map<String, String> get goalNameIndex =>
      (jsonDecode(repo.loadSearchIndex("goalNamesIndex") ?? "{}")
              as Map<String, dynamic>)
          .cast<String, String>();
}

class CachingLocalStore implements LocalStore {
  final Map<String, Map<String, dynamic>> _goalOpsIndexCache = {};
  Future<void> _goalIndexWriteChain = Future<void>.value();

  final SyncRepository repo;

  final _stringCache = LruCache<String, String>(
    cullingThreshold: 1000,
    maxAge: const Duration(minutes: 10),
  );

  final _opCache = <String, Op>{};

  final _opStorageQueue = Queue();

  /// See [storageError].
  Object? _storageError;

  /// Bumped by [clearStorageError] and [clear]. A batch queued under an
  /// earlier generation is rejected when it reaches the front of the queue.
  int _storageGeneration = 0;

  final _opReadQueue = Queue();

  final _opLoadRequests = <String, (Completer<Op?>, DateTime)>{};

  Timer? _batchTimer;
  DateTime? _batchStartTime;

  final _goalIndexReadQueue = Queue();

  final _goalIndexLoadRequests = <String, Completer<Map<String, dynamic>?>>{};

  CachingLocalStore({
    required this.repo,
  });

  void clearCaches() {
    _stringCache.clear();
    _opCache.clear();
    _goalOpsIndexCache.clear();
  }

  void evictCachedOps({String? before}) {
    if (before == null) {
      _opCache.clear();
    } else {
      _opCache
          .removeWhere((key, value) => value.hlcTimestamp.comesBefore(before));
    }
  }

  @override
  String get clientId {
    var clientId = repo.clientId;
    if (clientId == null) {
      clientId = generateRandomString(4);
      repo.clientId = clientId;
    }
    return clientId;
  }

  @override
  String? get cursor => repo.cursor;

  @override
  set cursor(String? value) {
    if (value != repo.cursor) {
      repo.cursor = value;
    }
  }

  @override
  int get fullSyncCount => repo.fullSyncCount;

  @override
  get lastSyncTime => repo.lastSyncTime;

  @override
  set lastSyncTime(DateTime? value) {
    repo.lastSyncTime = value;
  }

  @override
  Iterable<Op> getUnsyncedOps() {
    return repo.getUnsyncedOps();
  }

  @override
  Set<String> getAckedOpIds() => repo.getAckedOpIds();

  @override
  Future<void> setAckedOpIds(Iterable<String> opIds) =>
      repo.setAckedOpIds(opIds);

  @override
  Future<void> init() async {
    await repo.init();
  }

  @override
  Future<void> setUnsyncedOps(Iterable<Op> ops) async {
    final opMap = <String, Op>{};
    for (final op in ops) {
      opMap[op.id] = op;
      // Eagerly store the text in the string box
      if (op is DeltaOp) {
        final entry = op.delta.logEntry;

        if (entry is TextGoalLogEntry && entry.text != null) {
          _stringCache[entry.id] = entry.text!;
          repo.storeString(entry.id, entry.text!);
        }
      }
    }
    await repo.setUnsyncedOps(opMap.values
        .sorted((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp)));
  }

  Future<void> _getGoalIndexBatch() async {
    if (_goalIndexLoadRequests.isEmpty) {
      return;
    }

    // Check if any of the requested indices have been added to the cache
    // between the time the request was made and now. Iterate a copy: the
    // loop removes answered requests (matches the TS store).
    for (final goalId in _goalIndexLoadRequests.keys.toList()) {
      if (_goalOpsIndexCache.containsKey(goalId)) {
        final completer = _goalIndexLoadRequests.remove(goalId);
        completer?.complete(_goalOpsIndexCache[goalId]);
      }
    }

    final goalIdsToLoad = _goalIndexLoadRequests.keys.toList();
    if (goalIdsToLoad.isEmpty) {
      return;
    }

    final entries = await repo.loadGoalIndexEntries(goalIdsToLoad);

    for (final goalId in goalIdsToLoad) {
      final entry = entries[goalId];
      // Prefer an entry indexed while the read was pending; the repository
      // copy may predate it (matches the TypeScript store).
      final current = _goalOpsIndexCache[goalId];
      if (current != null) {
        final completer = _goalIndexLoadRequests.remove(goalId);
        completer?.complete(current);
        continue;
      }
      if (entry != null) {
        _goalOpsIndexCache[goalId] = entry;
      }
      final completer = _goalIndexLoadRequests.remove(goalId);
      completer?.complete(entry);
    }
  }

  Future<Map<String, dynamic>?> _queuedGoalIndexGet(String goalId) {
    final existingRequest = _goalIndexLoadRequests[goalId];
    if (existingRequest != null) {
      return existingRequest.future;
    }
    final completer = Completer<Map<String, dynamic>?>();
    _goalIndexLoadRequests[goalId] = completer;

    _goalIndexReadQueue.add(() async {
      await _getGoalIndexBatch();
    });
    return completer.future;
  }

  Future<Map<String, dynamic>?> _getGoalIndexEntry(String goalId) async {
    var entry = _goalOpsIndexCache[goalId];
    if (entry != null) {
      return entry;
    }

    entry = await _queuedGoalIndexGet(goalId);
    // Another store may have indexed this goal while the read was pending;
    // prefer the fresher cached entry over the repository snapshot.
    final current = _goalOpsIndexCache[goalId];
    if (current != null) {
      return current;
    }
    if (entry != null) {
      _goalOpsIndexCache[goalId] = entry;
    }
    return entry;
  }

  /// Serializes read-modify-writes of goal index entries (the missing-op
  /// prune in [loadOpsForGoal] and the merged batch write in [_doOpStorage])
  /// so a repair can never overwrite references that were indexed after the
  /// snapshot its read started from (#375).
  Future<void> _synchronizedGoalIndexWrite(Future<void> Function() action) {
    final run = _goalIndexWriteChain.then((_) => action());
    // The chain itself must stay error-free; callers observe the outcome
    // through [run].
    _goalIndexWriteChain = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  Future<Map<String, dynamic>?> _computeNewGoalIndexEntry(
      String goalId, Op op) async {
    final currEntry = await _getGoalIndexEntry(goalId);

    final currOpIds =
        (currEntry?["opIds"] as List<dynamic>?)?.cast<String>() ?? [];

    final indexedOpIds = <String>{...currOpIds};

    if (indexedOpIds.contains(op.id)) {
      // If there is no op and no goal snapshot, we don't need to index anything
      Logger(goalId)
          .fine("No op or goal snapshot, skipping indexing for $goalId");
      return null;
    }

    Logger(op.id).fine("Indexing Op");
    indexedOpIds.add(op.id);

    final newEntry = {
      "opIds": [...indexedOpIds],
    };

    return newEntry;
  }

  /// When a parent relationship is introduced out of order or late (e.g. AddParent
  /// arrives after a subsequent SetParent was already stored), ensure any later
  /// SetParent operations (and their EnableOp/DisableOp) targeting this child are
  /// also indexed for [parentId] so cold reload of [parentId] observes the detach.
  Future<void> _indexLaterSetParentsForParent({
    required String parentId,
    required String childId,
    required String afterHlc,
    required Map<String, Set<String>> addedOpIds,
  }) async {
    final childOps = await loadOpsForGoal(childId);
    final laterSetParentOps = <DeltaOp>[];
    for (final childOp in childOps) {
      if (childOp is DeltaOp &&
          childOp.delta.logEntry is SetParentLogEntry &&
          childOp.hlcTimestamp.comesAfter(afterHlc)) {
        laterSetParentOps.add(childOp);
      }
    }
    if (laterSetParentOps.isEmpty) {
      return;
    }

    final laterSetParentOpIds = laterSetParentOps.map((o) => o.id).toSet();
    final opsToIndex = <Op>[...laterSetParentOps];

    for (final childOp in childOps) {
      if (childOp is EnableOp && laterSetParentOpIds.contains(childOp.opId)) {
        opsToIndex.add(childOp);
      } else if (childOp is DisableOp &&
          laterSetParentOpIds.contains(childOp.opId)) {
        opsToIndex.add(childOp);
      }
    }

    for (final opToIndex in opsToIndex) {
      final newEntry = await _computeNewGoalIndexEntry(parentId, opToIndex);
      if (newEntry != null) {
        _goalOpsIndexCache[parentId] = newEntry;
        (addedOpIds[parentId] ??= <String>{}).add(opToIndex.id);
      }
    }
  }

  /// Returns every goal whose cold load needs [op]. A SetParent records the
  /// replacement parent but detaches all earlier parents. Keep it indexed for
  /// each historical parent of its child so loading one of those old parents
  /// can replay the detach instead of resurrecting a stale child row.
  Future<Set<String>> _indexGoalIdsForSetParent(DeltaOp op) async {
    final goalIds = {...getAffectedGoalIdsFromDeltaOp(op)};
    final childOps = await loadOpsForGoal(op.delta.id);
    for (final childOp in childOps.whereType<DeltaOp>()) {
      switch (childOp.delta.logEntry) {
        case AddParentLogEntry(parentId: final parentId) ||
              RemoveParentLogEntry(parentId: final parentId):
          goalIds.add(parentId);
        case SetParentLogEntry(parentId: final parentId):
          if (parentId != null) {
            goalIds.add(parentId);
          }
        default:
          break;
      }
    }
    return goalIds;
  }

  @override
  Future<Iterable<Op>> loadOpsForGoal(String goalId) async {
    final cachedEntry = await _getGoalIndexEntry(goalId);

    final indexedOpIds =
        (cachedEntry?["opIds"] as List<dynamic>?)?.cast<String>() ?? [];

    if (indexedOpIds.isEmpty) {
      return [];
    }

    final ops = <Future<Op?>>[];
    for (final opId in indexedOpIds) {
      ops.add(_getOp(opId));
    }

    final loadedOps = await Future.wait(ops);
    final result = <Op>[];
    final missingOpIds = <String>[];
    for (var i = 0; i < loadedOps.length; i++) {
      final op = loadedOps[i];
      if (op == null) {
        missingOpIds.add(indexedOpIds[i]);
      } else {
        result.add(op);
      }
    }
    if (missingOpIds.isEmpty) {
      return result;
    }

    // Only a post-cursor / incomplete-batch op can be missing from syncedOps
    // while still referenced in goalOpsIndex. The read above awaited
    // repository I/O, though: ops may have been stored and references indexed
    // while it was pending. Recheck under the index-write lock against the
    // freshest entry, and prune only references that are still missing, so a
    // repair can never drop concurrently indexed ops (#375).
    await _synchronizedGoalIndexWrite(() async {
      final stillMissing = <String>[];
      for (final opId in missingOpIds) {
        var op = _opCache[opId];
        op ??= (await repo.loadOps([opId])).firstOrNull;
        if (op == null) {
          stillMissing.add(opId);
        } else {
          _opCache[opId] = op;
          result.add(op);
        }
      }
      if (stillMissing.isEmpty) {
        return;
      }
      final currentEntry = _goalOpsIndexCache[goalId] ??
          await repo.loadGoalIndexEntry(goalId);
      if (currentEntry == null) {
        return;
      }
      final currentOpIds =
          (currentEntry["opIds"] as List<dynamic>?)?.cast<String>() ?? [];
      final stillMissingSet = stillMissing.toSet();
      final prunedOpIds =
          currentOpIds.where((opId) => !stillMissingSet.contains(opId)).toList();
      if (prunedOpIds.length == currentOpIds.length) {
        return;
      }
      final cleanedEntry = {...currentEntry, "opIds": prunedOpIds};
      _goalOpsIndexCache[goalId] = cleanedEntry;
      await repo.storeGoalIndexEntry(goalId, cleanedEntry);
    });
    return result;
  }

  Future<void> _getOpBatch() async {
    if (_opLoadRequests.isEmpty) {
      return;
    }

    // Check if any of the requested ops have been added to the cache
    // between the time the request was made and now.
    for (final opId in [..._opLoadRequests.keys]) {
      if (_opCache[opId] != null) {
        final request = _opLoadRequests.remove(opId);
        if (request != null) {
          final (completer, startTime) = request;
          // print(
          //     'Op $opId waited in queue for ${DateTime.now().difference(startTime).inMilliseconds}ms');
          completer.complete(_opCache[opId]);
        }
      }
    }

    final opsToLoad = _opLoadRequests.keys.toList();

    final ops = await repo.loadOps(opsToLoad);

    for (final (i, op) in ops.indexed) {
      final request = _opLoadRequests.remove(opsToLoad[i]);
      if (request != null) {
        final (completer, startTime) = request;
        // print(
        //     'Op ${opsToLoad[i]} waited in queue for ${DateTime.now().difference(startTime).inMilliseconds}ms');
        completer.complete(op);
      }
    }
  }

  void _executeBatch() {
    _batchTimer = null;
    _batchStartTime = null;
    _opReadQueue.add(() async {
      await _getOpBatch();
    });
  }

  void _scheduleBatch() {
    _batchStartTime ??= DateTime.now();
    _batchTimer?.cancel();
    final elapsed = DateTime.now().difference(_batchStartTime!);
    final delay = const Duration(milliseconds: 10);
    final maxDelay = const Duration(milliseconds: 30) - elapsed;
    final actualDelay = delay < maxDelay ? delay : maxDelay;
    _batchTimer = Timer(
        actualDelay.isNegative ? Duration.zero : actualDelay, _executeBatch);
  }

  Future<Op?> _queuedOpGet(String opId) {
    final existingRequest = _opLoadRequests[opId];
    if (existingRequest != null) {
      return existingRequest.$1.future;
    }
    final completer = Completer<Op?>();
    _opLoadRequests[opId] = (completer, DateTime.now());

    _scheduleBatch();
    return completer.future;
  }

  Future<Op?> _getOp(String opId) async {
    Op? op = _opCache[opId];
    if (op != null) {
      return op;
    }

    op = await _queuedOpGet(opId);
    if (op == null) {
      return null;
    }

    _opCache[opId] = op;
    return op;
  }

  @override
  void cacheOps(Iterable<Op> ops) {
    final quarantined = _loadQuarantine();
    for (final op in ops) {
      if (quarantined.containsKey(op.id)) continue;
      final opLogger = Logger(op.id);
      opLogger.fine("Putting Op Into Cache");
      _opCache[op.id] = op;
      if (op is DeltaOp && op.delta.logEntry is TextGoalLogEntry) {
        opLogger.fine("Op is DeltaOp with TextGoalLogEntry");
        final textLogEntry = op.delta.logEntry as TextGoalLogEntry;
        if (textLogEntry.text != null) {
          opLogger.fine("Text is not null, storing in string box");
          _stringCache[textLogEntry.id] = textLogEntry.text!;
        }
      }
    }
  }

  @override
  Object? get storageError => _storageError;

  @override
  void clearStorageError() {
    _storageError = null;
    _storageGeneration++;
  }

  @override
  Future<void> storeSyncedOps(Iterable<Op> ops) async {
    final storageError = _storageError;
    if (storageError != null) {
      _evictBatchOps(ops);
      throw StorageFailedException(storageError);
    }

    // Synchronously update the caches.
    cacheOps(ops);

    final generation = _storageGeneration;
    await _opStorageQueue.add(() async {
      // A batch queued behind one that failed must not be stored: it would
      // move the cursor past the failed batch's ops.
      final storageError = _storageError;
      if (storageError != null || generation != _storageGeneration) {
        _evictBatchOps(ops);
        throw StorageFailedException(storageError);
      }
      try {
        await _doOpStorage(ops);
      } catch (error) {
        _storageError ??= error;
        _evictBatchOps(ops);
        rethrow;
      }
    });
  }

  /// Drops [ops] from the op cache after their batch was not stored, so a
  /// read sees what the repository holds instead of ops that never reached
  /// it. An entry a later batch has cached since (a clean re-fetch of the
  /// same op) is left alone.
  void _evictBatchOps(Iterable<Op> ops) {
    for (final op in ops) {
      if (identical(_opCache[op.id], op)) {
        _opCache.remove(op.id);
      }
    }
  }

  /// The quarantine list, read from the repository on first use.
  Map<String, QuarantinedOp>? _quarantine;

  Map<String, QuarantinedOp> _loadQuarantine() {
    final loaded = _quarantine;
    if (loaded != null) return loaded;
    final quarantine = <String, QuarantinedOp>{};
    final json = repo.loadSearchIndex(quarantinedOpsKey);
    if (json != null && json.isNotEmpty) {
      try {
        final parsed = jsonDecode(json);
        for (final value in parsed is List ? parsed : const []) {
          final record = QuarantinedOp.fromJson(value);
          if (record != null) quarantine[record.opId] = record;
        }
      } catch (error) {
        Logger('LocalStore')
            .warning('ignoring an unreadable quarantine list: $error');
      }
    }
    _quarantine = quarantine;
    return quarantine;
  }

  @override
  List<QuarantinedOp> getQuarantinedOps() =>
      _loadQuarantine().values.toList();

  @override
  Future<void> quarantineOp(QuarantinedOp record) async {
    final next = {..._loadQuarantine(), record.opId: record};
    await repo.setSearchIndex(quarantinedOpsKey,
        jsonEncode([for (final r in next.values) r.toJson()]));
    _quarantine = next;
    _opCache.remove(record.opId);
  }

  @override
  Future<void> clearQuarantinedOps() async {
    final records = getQuarantinedOps();
    if (records.isEmpty) return;
    // A batch still queued could otherwise move the cursor past the rewind.
    await _drainStorageQueue();
    await repo.setSearchIndex(quarantinedOpsKey, '[]');
    _quarantine = {};
    // The earliest resume cursor; null (pull everything) wins.
    String? rewind = records.first.resumeCursor;
    for (final record in records) {
      final resume = record.resumeCursor;
      if (rewind == null || resume == null) {
        rewind = null;
        break;
      }
      if (resume.compareTo(rewind) < 0) rewind = resume;
    }
    final current = repo.cursor;
    if (current != null && (rewind == null || rewind.compareTo(current) < 0)) {
      repo.cursor = rewind;
    }
  }

  /// Waits for every queued batch, whether it was stored or not.
  Future<void> _drainStorageQueue() async {
    while (_opStorageQueue.remainingItemCount > 0) {
      try {
        await _opStorageQueue.onComplete;
      } catch (_) {
        // The batch's caller sees its error.
      }
    }
  }

  @override
  Future<void> settled() async {
    await _drainStorageQueue();
    final storageError = _storageError;
    if (storageError != null) {
      throw StorageFailedException(storageError);
    }
  }

  @override
  Future<Iterable<Op>> getAllOps() async {
    final opMap = <String, Op>{};
    final allOps = <Op>[
      ...await repo.loadAllSyncedOps(),
      ...repo.getUnsyncedOps(),
    ];
    for (final Op op in allOps) {
      opMap[op.hlcTimestamp] = op;
    }

    return opMap.values;
  }

  @override
  Future<String?> loadString(String key) async {
    return _stringCache.get(key) ?? await repo.loadString(key);
  }

  @override
  Future<void> setString(String key, String value) async {
    _stringCache.put(key, value);
    await repo.storeString(key, value);
  }

  @override
  void incrementFullSyncCount() {
    repo.fullSyncCount++;
  }

  Future<void> _doOpStorage(Iterable<Op> ops) async {
    final allOps = ops.toList()
      ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
    // Quarantined ops are skipped, but the cursor still moves past them so a
    // later pull does not stop on them again (glass_goals#496).
    final quarantined = _loadQuarantine();
    final sortedOps = quarantined.isEmpty
        ? allOps
        : allOps.where((op) => !quarantined.containsKey(op.id)).toList();
    final stringsToWrite = <String, String>{};
    final addedOpIds = <String, Set<String>>{};
    final opsToWrite = <Op>[];
    String? maxHlc;
    for (final op in allOps) {
      maxHlc = maxHlc == null
          ? op.hlcTimestamp
          : (op.hlcTimestamp.comesAfter(maxHlc) ? op.hlcTimestamp : maxHlc);
    }
    for (final op in sortedOps) {
      final opLogger = Logger(op.id);
      opLogger.fine("Storing Op");

      final opJsonMap = op.toJsonMap();

      opLogger.fine("extracting text entry field");
      final resp = Op.extractEntryTextField(opJsonMap);
      if (resp != null) {
        opLogger.fine("had text entry field, storing in string box");
        final (entryId, entryText) = resp;
        stringsToWrite[entryId] = entryText;
        opsToWrite.add(Op.fromJsonMap(opJsonMap));
      } else {
        opsToWrite.add(op);
      }
    }

    try {
      if (sortedOps.isNotEmpty) {
        await _storeAndIndexBatch(
            sortedOps, stringsToWrite, opsToWrite, addedOpIds);
      }
    } catch (_) {
      // The batch's entries in the index cache may hold op ids that never
      // reached the repository. Drop them; the next read loads the durable
      // entry.
      for (final goalId in addedOpIds.keys) {
        _goalOpsIndexCache.remove(goalId);
      }
      rethrow;
    }

    // Echoed ops leave unsyncedOps and ackedOpIds only once they are stored
    // and indexed, so a failed batch never loses one: the next pull starts
    // before an acked op that is still unsynced. Read and write in one step
    // so no other update to either is clobbered.
    final batchOpIds = allOps.map((op) => op.id).toSet();
    final unsyncedOps = repo.getUnsyncedOps();
    final ackedOpIds = repo.getAckedOpIds();
    await Future.wait([
      if (unsyncedOps.any((op) => batchOpIds.contains(op.id)))
        setUnsyncedOps(unsyncedOps.where((op) => !batchOpIds.contains(op.id))),
      if (ackedOpIds.any(batchOpIds.contains))
        setAckedOpIds(ackedOpIds.difference(batchOpIds)),
    ]);

    // Only now that the ops are stored and indexed does the cursor cover
    // them; a stop before this point pulls them again on restart (#42).
    // Keep the cursor monotonic so a late older-HLC batch never rewinds it.
    if (maxHlc != null &&
        (repo.cursor == null || maxHlc.comesAfter(repo.cursor!))) {
      repo.cursor = maxHlc;
    }
  }

  Future<void> _storeAndIndexBatch(
    List<Op> sortedOps,
    Map<String, String> stringsToWrite,
    List<Op> opsToWrite,
    Map<String, Set<String>> addedOpIds,
  ) async {
    await repo.storeStrings(stringsToWrite);
    await repo.storeSyncedOps(opsToWrite);

    // Index the ops for their goals
    for (final op in sortedOps) {
      final opLogger = Logger(op.id);
      opLogger.fine("indexing op for goal");
      switch (op) {
        case DeltaOp op:
          if (op.delta.logEntry is SetParentLogEntry) {
            final goalsWithSetParents =
                repo.getIndexGoalIds('goalsWithSetParents');
            if (!goalsWithSetParents.contains(op.delta.id)) {
              goalsWithSetParents.add(op.delta.id);
              await repo.setIndexGoalIds(
                  'goalsWithSetParents', goalsWithSetParents);
            }
          }

          final affectedGoalIds = op.delta.logEntry is SetParentLogEntry
              ? await _indexGoalIdsForSetParent(op)
              : getAffectedGoalIdsFromDeltaOp(op);
          for (final goalId in affectedGoalIds) {
            opLogger.fine("goalId: $goalId");
            final newEntry = await _computeNewGoalIndexEntry(goalId, op);

            if (newEntry != null) {
              _goalOpsIndexCache[goalId] = newEntry;
              (addedOpIds[goalId] ??= <String>{}).add(op.id);
            }
          }

          final logEntry = op.delta.logEntry;
          final introducedParentId = switch (logEntry) {
            AddParentLogEntry(parentId: final parentId) => parentId,
            SetParentLogEntry(parentId: final parentId) => parentId,
            _ => null,
          };
          if (introducedParentId != null &&
              repo
                  .getIndexGoalIds('goalsWithSetParents')
                  .contains(op.delta.id)) {
            await _indexLaterSetParentsForParent(
              parentId: introducedParentId,
              childId: op.delta.id,
              afterHlc: op.hlcTimestamp,
              addedOpIds: addedOpIds,
            );
          }
        case EnableOp(opId: final opId) || DisableOp(opId: final opId):
          final affectedOp = await _getOp(opId);
          // A toggle whose target is missing, or is not a DeltaOp, has no
          // goal to be indexed for. Throwing here would fail the whole batch
          // on every retry, since the same toggle is pulled again; skip it
          // and index the rest (glass_goals#496).
          if (affectedOp == null) {
            print(
                "Warning: Enable/Disable Op ${op.id} targets $opId, which is not stored; skipping indexing");
            continue;
          }
          if (affectedOp is! DeltaOp) {
            print(
                "Warning: Enable/Disable Op ${op.id} targets $opId, which is not a DeltaOp ($affectedOp); skipping indexing");
            continue;
          }
          final affectedGoalIds = affectedOp.delta.logEntry is SetParentLogEntry
              ? await _indexGoalIdsForSetParent(affectedOp)
              : getAffectedGoalIdsFromDeltaOp(affectedOp);
          for (final goalId in affectedGoalIds) {
            opLogger.fine("goalId: $goalId");
            final newEntry = await _computeNewGoalIndexEntry(goalId, op);

            if (newEntry != null) {
              _goalOpsIndexCache[goalId] = newEntry;
              (addedOpIds[goalId] ??= <String>{}).add(op.id);
            }
          }
          opLogger.fine("op is Enable/Disable Op, indexing");

          break;
      }
    }

    if (addedOpIds.isNotEmpty) {
      // Merge into the durable entries under the index-write lock: the
      // computed entries were read before any awaited repository call, and a
      // concurrent loadOpsForGoal prune may have repaired the stored entry
      // since. Re-reading the durable entry and adding only this batch's op
      // ids keeps the repair intact instead of overwriting it with a stale
      // snapshot (#375).
      await _synchronizedGoalIndexWrite(() async {
        final entriesToWrite = <String, Map<String, dynamic>>{};
        for (final addedEntry in addedOpIds.entries) {
          final goalId = addedEntry.key;
          final durableEntry = await repo.loadGoalIndexEntry(goalId);
          final durableOpIds =
              (durableEntry?["opIds"] as List<dynamic>?)?.cast<String>() ?? [];
          final mergedOpIds = [...durableOpIds];
          for (final opId in addedEntry.value) {
            if (!mergedOpIds.contains(opId)) {
              mergedOpIds.add(opId);
            }
          }
          final mergedEntry = {...?durableEntry, "opIds": mergedOpIds};
          _goalOpsIndexCache[goalId] = mergedEntry;
          if (mergedOpIds.length != durableOpIds.length) {
            entriesToWrite[goalId] = mergedEntry;
          }
        }
        if (entriesToWrite.isNotEmpty) {
          await repo.storeGoalIndexEntries(entriesToWrite);
        }
      });
    }
  }

  @override
  Future<void> clear() async {
    // Any batch still queued from before is stale: it is rejected when it
    // reaches the front of the queue instead of being written after the
    // repository is cleared.
    _storageGeneration++;
    await _drainStorageQueue();
    await repo.clear();
    clearCaches();
    _quarantine = null;
    // A cleared store starts over; a latched failure from the old data must
    // not block it.
    _storageError = null;
  }

  @override
  Future<Iterable<Op?>> loadOpsById(Iterable<String> opIds) async {
    return await Future.wait((opIds.map((opId) => _getOp(opId))));
  }

  @override
  Set<String> getIndexGoalIds(String key) {
    return repo.getIndexGoalIds(key);
  }

  @override
  void setIndexGoalIds(String key, Set<String> goalIds) {
    repo.setIndexGoalIds(key, goalIds);
  }

  @override
  Future<String?> loadSearchIndex(String indexKey) async {
    return repo.loadSearchIndex(indexKey);
  }

  @override
  Future<void> setSearchIndex(String indexKey, String indexData) async {
    await repo.setSearchIndex(indexKey, indexData);
  }

  @override
  Iterable<Op> getOpsById(Iterable<String> opIds) {
    return opIds.map((id) => _opCache[id]!);
  }
}
