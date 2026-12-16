import 'dart:async';
import 'dart:convert' show jsonEncode, jsonDecode;

import 'package:collection/collection.dart';
import 'package:goals_core/model.dart' show Goal, GoalInstance;
import 'package:goals_core/src/sync/local_store.dart'
    show
        LocalStore,
        MemoryLocalStore,
        CachingLocalStore,
        QuarantinedOp,
        StorageFailedException;
import 'package:goals_core/src/sync/sync_logger.dart' show SyncEventLogger;
import 'package:goals_core/src/util/iterable_utils.dart';
import 'package:goals_core/src/util/string_utils.dart';
import 'package:goals_core/util.dart' show Cupid;
import 'package:goals_types/goals_types.dart'
    show
        AddParentLogEntry,
        ClearStatusLogEntry,
        CreateInstanceLogEntry,
        DeltaOp,
        DisableOp,
        EnableOp,
        GoalDelta,
        GoalLogEntry,
        GoalStatus,
        Op,
        RemoveParentLogEntry,
        SetParentLogEntry,
        StatusLogEntry,
        TextGoalLogEntry,
        getAffectedGoalIdsFromDeltaOp;
import 'package:hlc/hlc.dart';
import 'package:rxdart/rxdart.dart' show BehaviorSubject, ValueStream;
import 'package:queue/queue.dart' show Queue;

import 'goal_subject_registry.dart' show GoalSubjectRegistry;
import 'op_history.dart' show OpHistoryEntry, OpHistorySyncState;
import 'persistence_service.dart'
    show
        LoadOpsResp,
        OpDecodeException,
        PersistenceService,
        QuarantineAwarePersistenceService;

enum _GoalLoadState {
  loading,
  fullyLoaded,
}

/// When true, [SyncClient] prints per-phase timings for the modify path
/// (and a few related operations) to the console. Intended for ad-hoc
/// investigation — leave off in production.
bool syncPerfLogEnabled = false;

void _perfLog(String message) {
  if (syncPerfLogEnabled) {
    // ignore: avoid_print
    print('[sync-perf] $message');
  }
}

String _ms(Stopwatch sw) =>
    '${(sw.elapsedMicroseconds / 1000).toStringAsFixed(2)}ms';

class SyncClient {
  final BehaviorSubject<Map<String, Goal>> stateSubject =
      BehaviorSubject.seeded({});
  late HLC hlc;

  final PersistenceService? persistenceService;
  final LocalStore localStore;

  Future<void> syncFuture = Future.value();
  BehaviorSubject<String?> syncSubject = BehaviorSubject.seeded(null);

  Map<String, Goal> _baseState = {};
  String? _baseStateCursor;

  int? _lastEmittedStateOpCount;

  /// Goals whose [_baseState] entry [loadGoal] has set since the last
  /// [stateSubject] emission, so [_emitState] can tell a newly loaded or
  /// reloaded goal from one merely re-cloned for working ops or recomputed
  /// by a pull.
  final Set<String> _loadedSinceEmit = {};

  final Set<String> _emittedBaseStateOpIds = {};

  final Set<String> _emittedWorkingStateOpIds = {};

  /// Ops received from the server since the base state was computed.
  final Map<String, Op> _workingOps = {};

  /// Ids of unsynced ops with a push in flight, so concurrent pushes don't
  /// send them twice.
  final Set<String> _pushingOpIds = {};

  final Map<String, _GoalLoadState> _goalLoadState = {};

  /// Goal-id → number of outstanding pins (refs/watches) holding it resident.
  /// A goal with `_pinCount[id] > 0` is never evicted. See devlog
  /// 2026-05-25-goal-eviction-and-subscriptions.
  final Map<String, int> _pinCount = {};

  /// Goal-id → number of [loadGoal] calls in flight for it. Their base
  /// entries must not be evicted before the goal is marked fully loaded.
  final Map<String, int> _loadingCount = {};

  /// Goal-id → last time the goal was loaded, mutated, or otherwise touched.
  /// Used as the LRU sort key when eviction runs.
  final Map<String, DateTime> _lastAccessed = {};

  /// Per-goal subject registry; populated lazily by `watchGoals`.
  final GoalSubjectRegistry _goalSubjects = GoalSubjectRegistry();

  final baseStateQueue = Queue();

  final SyncEventLogger? _logger;

  /// Soft upper bound on the number of unpinned resident goals. When
  /// `_baseState.length` exceeds this after a mutation batch, the LRU-oldest
  /// unpinned goals are evicted until the count drops back to the cap. Pinned
  /// goals are never evicted, so the actual resident count can transiently
  /// exceed the cap by the number of pinned ids — hence "soft".
  ///
  /// Defaults are deliberately generous for production; tests and debug
  /// builds typically pass a smaller value to exercise the eviction path.
  final int residentSoftCap;

  /// How much recent history stays in [_workingOps] on top of the base. A
  /// fold moves the base forward to this long ago and drops the ops it
  /// covers from memory. Null, the default, turns folding off: the base then
  /// stays where startup left it and the working ops grow for the whole
  /// session.
  ///
  /// Folding is opt-in because it runs on timers that start with the first
  /// op. A long-running app passes a window; a widget test that never
  /// disposes its client would otherwise end with a timer still pending.
  final Duration? baseFoldWindow;

  /// A fold runs once no op has arrived for this long...
  final Duration baseFoldDebounce;

  /// ...or this long after the first op since the last fold, whichever
  /// comes first.
  final Duration baseFoldMaxDelay;

  final DateTime Function() _clock;

  Timer? _foldDebounceTimer;
  Timer? _foldMaxDelayTimer;
  bool _folding = false;
  bool _foldDeferred = false;
  bool _disposed = false;

  /// Remote batches received but not yet handed to the local store. A fold
  /// waits for these: an op it drops from memory must be readable from the
  /// store.
  int _remoteBatchesInFlight = 0;

  /// Counts [LocalStore.storeSyncedOps] calls, so a fold can tell whether
  /// more ops were queued for storage while it waited for the store.
  int _storeSeq = 0;

  /// Bumped whenever the base cursor moves or a stored op lands behind it.
  /// A goal load that read its ops from the store before the bump reads
  /// them again.
  int _baseEpoch = 0;

  /// Ops folded into the base so far. Keeps the op count [_emitState]
  /// compares from going backwards when a fold forgets their ids.
  int _foldedOpCount = 0;

  int _baseFoldCount = 0;
  int _behindBaseRecomputeCount = 0;

  /// Set by [debugPinBase]. While set, the base stays where it was put and
  /// no automatic fold runs.
  String? _pinnedBaseCursor;

  /// How many clean re-fetches run on their own after the local store fails
  /// to store a batch. After that the client halts until [retrySync] or
  /// [sync] (glass_goals#496).
  static const maxAutomaticRefetches = 2;

  /// The storage failure the client halted on, or null. See [syncErrorStream].
  final BehaviorSubject<Object?> _syncErrorSubject =
      BehaviorSubject<Object?>.seeded(null);

  /// The running recovery after a storage failure; resolves to whether it
  /// stored everything from the store cursor on. Every failure reported
  /// while it runs joins it.
  Future<bool>? _recovery;

  /// Live batches received while [_recovery] runs. Handled once it succeeds;
  /// dropped when it fails, since the next pull from the cursor brings them
  /// again.
  List<Iterable<Op>>? _heldBatches;

  /// Set once the automatic re-fetches failed. Live batches are dropped and
  /// nothing is read until [retrySync] or [sync].
  bool _halted = false;

  /// Bumped by [logOut], so a recovery started before it stops.
  int _sessionEpoch = 0;

  /// Clean re-fetches run since the client was made. For tests.
  int _refetchCount = 0;

  /// The ops the user quarantined with [quarantineFailingOpAndResume],
  /// oldest first. They are kept out of the store and out of the goal state.
  final BehaviorSubject<List<QuarantinedOp>> _quarantinedOpsSubject =
      BehaviorSubject<List<QuarantinedOp>>.seeded(const []);
  Set<String> _quarantinedOpIds = const {};

  SyncClient({
    this.persistenceService,
    LocalStore? localStore,
    logger,
    this.residentSoftCap = 2000,
    this.baseFoldWindow,
    this.baseFoldDebounce = const Duration(seconds: 10),
    this.baseFoldMaxDelay = const Duration(seconds: 60),
    DateTime Function()? clock,
  })  : localStore = localStore ?? MemoryLocalStore(),
        _logger = logger,
        _clock = clock ?? DateTime.now;

  int _nowMs() => _clock().millisecondsSinceEpoch;

  /// Stamps a new local op. Unlike a bare `hlc.increment()` this picks up
  /// the wall clock, so an op made after an idle stretch is not stamped
  /// with the time of the last one and folded as if it were that old.
  String _nextHlc() {
    hlc = hlc.receive(hlc, now: _nowMs());
    return hlc.pack();
  }

  // in memory mapping from "action" ids, to the set of hlc timestamps that that action contained
  final modificationMap = <String, Set<String>>{};

  StreamSubscription? persistenceSubscription;

  List<String> undoStack = [];
  List<String> redoStack = [];

  final Map<String, bool Function(Goal goal)> _indexers = {};

  // In-memory index mapping goal names to goal IDs for efficient searching
  Map<String, String> _goalNamesIndex = {};

  /// Echoes of this client's ops whose batch the store is storing. They stay
  /// unsynced and acked until it has; see [_storeReceivedOps].
  final _echoesBeingStored = <String>{};

  Future<void> init() async {
    print('[SYNC-DIAG] SyncClient.init: start');
    await localStore.init();
    // The service learns what to skip before the first pull.
    _publishQuarantine();
    hlc = HLC(timestamp: _nowMs(), count: 0, node: localStore.clientId);
    if (localStore.cursor != null) {
      hlc = hlc.receive(HLC.unpack(localStore.cursor!), now: _nowMs());
    }

    _indexers["rootGoals"] = _isRootGoal;
    _indexers["statusGoals"] = _isStatusGoal;

    // Load the goal names index from storage
    await _loadGoalNamesIndex();

    _baseStateCursor = localStore.cursor;
    print(
        '[SYNC-DIAG] SyncClient.init: after localStore.init cursor=$_baseStateCursor unsyncedCount=${localStore.getUnsyncedOps().length}');

    // we call sync even if we don't have a persistence service to
    // emit the initial state
    try {
      await sync();
      print('[SYNC-DIAG] SyncClient.init: sync() completed');
    } catch (e, stackTrace) {
      print('[SYNC-DIAG] SyncClient.init: sync() THREW error=$e');
      print('[SYNC-DIAG] SyncClient.init: stack=$stackTrace');
      // A storage halt is reported on syncErrorStream; the client still
      // starts, so a retry can resume it.
      if (!(_halted && e is StorageFailedException)) rethrow;
    }

    // it's possible the base was updated during sync, so we set it again
    _baseStateCursor = localStore.cursor;

    final futures = <Future<void>>[];
    for (final goalId in getRootGoalIds()) {
      futures.add(loadGoal(goalId));
    }
    await Future.wait(futures);

    if (persistenceService != null) {
      persistenceSubscription = persistenceService!
          .stream(localStore.cursor)
          .listen((opsEvent) {
        final (ops, _) = opsEvent;
        unawaited(_onStreamBatch(ops));
      }, onError: (Object error, StackTrace stackTrace) {
        // An op the stream cannot decode halts like one a pull cannot.
        if (error is OpDecodeException) {
          _onDecodeFailure(error);
        } else {
          Zone.current.handleUncaughtError(error, stackTrace);
        }
      });
    }
  }

  Future<void> _onStreamBatch(Iterable<Op> ops) async {
    if (_disposed) return;
    final heldBatches = _heldBatches;
    if (_recovery != null && heldBatches != null) {
      // The recovery reads from the store cursor; storing this batch now
      // could move the cursor past what it has yet to store.
      heldBatches.add(ops);
      return;
    }
    if (_halted) return;
    await _receiveRemoteOps(ops);
  }

  /// Takes in a batch from the server, as received live or by a clean
  /// re-fetch. A storage failure starts a recovery instead of escaping.
  Future<void> _receiveRemoteOps(Iterable<Op> receivedOps) async {
    // Quarantined ops stay out of memory; the store skips them too.
    final ops = _withoutQuarantined(receivedOps);
    _pokeOpActivity();
    _remoteBatchesInFlight++;
    try {
      // An op at or before the base cursor cannot join the working ops:
      // they are applied after the base, and this one belongs inside
      // it. The goals it touches are recomputed from the store below.
      final baseStateCursor = _baseStateCursor;
      final ownEchoIds =
          localStore.getUnsyncedOps().map((op) => op.id).toSet();
      final lateOps = <Op>[];

      // The local store moves the cursor past these ops once it has
      // stored and indexed them, so a stop before then pulls them again
      // on restart (#42).
      for (final op in ops) {
        if (baseStateCursor != null &&
            op.hlcTimestamp.comesBeforeOrEquals(baseStateCursor)) {
          lateOps.add(op);
          continue;
        }
        _logger?.log(
            'Received op from remote, updating entry in _workingOps',
            opId: op.id);
        _workingOps[op.id] = op;
      }
      if (lateOps.isNotEmpty) {
        // A redelivered op that is already stored is already in the
        // base of every loaded goal it touches.
        final storedHlcs = {
          for (final op in await localStore
              .loadOpsById(lateOps.map((op) => op.id)))
            if (op != null) op.id: op.hlcTimestamp,
        };
        lateOps.removeWhere(
            (op) => storedHlcs[op.id] == op.hlcTimestamp);
      }
      await _persistOps(receivedOps);
      final affectedIds = await _computeAffectedGoalIds(ops);

      final behindBase = <Op, String>{
        for (final op in lateOps) op: 'op at or before the base',
        ...await _toggleOpsBehindBase(ops.where((op) =>
            !lateOps.contains(op) && !ownEchoIds.contains(op.id))),
      };
      if (behindBase.isNotEmpty) {
        // The recompute reads the store, so these ops must be in it.
        await localStore.settled();
        await _recomputeGoalsBehindBase(behindBase, source: 'remote');
      }

      if (_disposed) return;
      _computeAndEmitUnsyncedState(
        "remote ops received",
        affectedGoalIds: affectedIds,
      );
    } on Object catch (error) {
      if (error is! StorageFailedException &&
          localStore.storageError == null) {
        rethrow;
      }
      _onStorageFailure(error);
    } finally {
      _remoteBatchesInFlight--;
      if (_remoteBatchesInFlight == 0 && _foldDeferred) {
        _foldDeferred = false;
        unawaited(_advanceBase('deferred'));
      }
    }
  }

  /// The storage failure the client halted on, or null while it syncs. Set
  /// once [maxAutomaticRefetches] clean re-fetches failed; cleared when a
  /// later [retrySync] or [sync] stores everything from the cursor on.
  ValueStream<Object?> get syncErrorStream => _syncErrorSubject.stream;

  /// The current value of [syncErrorStream].
  Object? get syncError => _syncErrorSubject.value;

  /// Whether the client stopped syncing after a storage failure. See
  /// [syncErrorStream].
  bool get isSyncHalted => _halted;

  /// Whether a clean re-fetch after a storage failure is running.
  bool get isRecoveringSync => _recovery != null;

  /// Clean re-fetches run so far. For tests.
  int get debugRefetchCount => _refetchCount;

  /// The local store failed to store a batch, or rejected one because an
  /// earlier batch failed. Starts the recovery unless one runs already, the
  /// client halted, or nothing is latched (a batch from before the last
  /// re-fetch was dropped; that re-fetch covers it).
  void _onStorageFailure(Object error) {
    if (_disposed || _halted || _recovery != null) return;
    final storageError = localStore.storageError;
    if (storageError == null) return;
    // ignore: avoid_print
    print('[SYNC-DIAG] storage failed, re-fetching from '
        'cursor=${localStore.cursor}: $storageError');
    _recovery = _recover(storageError, attempts: maxAutomaticRefetches);
  }

  /// Pulls everything after the store cursor again, once. Use it after
  /// [syncErrorStream] reports a halt. Resolves to whether it stored
  /// everything; on success the error clears and the live stream resumes.
  /// Joins a recovery that is already running.
  Future<bool> retrySync() {
    final recovery = _recovery;
    if (recovery != null) return recovery;
    if (_disposed) return Future.value(false);
    final recoveryFuture = _recover(
        _syncErrorSubject.value ?? localStore.storageError,
        attempts: 1);
    _recovery = recoveryFuture;
    return recoveryFuture;
  }

  /// The ops the user quarantined, oldest first. See
  /// [quarantineFailingOpAndResume].
  ValueStream<List<QuarantinedOp>> get quarantinedOpsStream =>
      _quarantinedOpsSubject.stream;

  /// The current value of [quarantinedOpsStream].
  List<QuarantinedOp> get quarantinedOps => _quarantinedOpsSubject.value;

  /// The user's way past an op sync keeps halting on (glass_goals#496).
  /// While halted, pulls from the store cursor again, taking the ops in one
  /// at a time; the first op that cannot be stored, or that the service
  /// cannot decode, is quarantined: recorded with the store, skipped, and
  /// the cursor moves past it. The ops after it are taken in as usual. At
  /// most one op is quarantined per call: if another fails, the client
  /// halts again with that error.
  ///
  /// Resolves to the op it quarantined, or null when it quarantined nothing
  /// (the client was not halted, or the pull failed before any op did).
  Future<QuarantinedOp?> quarantineFailingOpAndResume() async {
    while (_recovery != null) {
      await _recovery;
    }
    if (_disposed || !_halted) return null;
    QuarantinedOp? added;
    final recovery = _recover(
      _syncErrorSubject.value ?? localStore.storageError,
      attempts: 1,
      refetch: (epoch) =>
          _isolatingRefetch(epoch, (record) => added = record),
    );
    _recovery = recovery;
    await recovery;
    return added;
  }

  /// Empties the quarantine list. The store cursor moves back to where the
  /// first quarantined op was, so the next sync pulls those ops again.
  Future<void> clearQuarantinedOps() async {
    await localStore.clearQuarantinedOps();
    _publishQuarantine();
  }

  /// Reads the quarantine list from the store into [quarantinedOpsStream]
  /// and passes the ids to the service.
  void _publishQuarantine() {
    final records = localStore.getQuarantinedOps();
    _quarantinedOpIds = {for (final record in records) record.opId};
    if (!_quarantinedOpsSubject.isClosed) {
      _quarantinedOpsSubject.add(List.unmodifiable(records));
    }
    if (persistenceService case final QuarantineAwarePersistenceService aware) {
      aware.setQuarantinedOpIds(Set.of(_quarantinedOpIds));
    }
  }

  Iterable<Op> _withoutQuarantined(Iterable<Op> ops) {
    final quarantined = _quarantinedOpIds;
    return quarantined.isEmpty
        ? ops
        : ops.where((op) => !quarantined.contains(op.id)).toList();
  }

  QuarantinedOp _quarantineRecord(
      String opId, String hlcTimestamp, Object? error, Object? rawOp) {
    return QuarantinedOp(
      opId: opId,
      hlcTimestamp: hlcTimestamp,
      error: '$error',
      quarantinedAt: _clock().toUtc(),
      resumeCursor: localStore.cursor,
      rawOp: rawOp,
    );
  }

  /// Records [record] with the store and drops the op from memory: the goals
  /// it touched are rebuilt from the store and emitted without it.
  /// The service could not read an op. Like a storage failure: re-fetch
  /// from the cursor, then halt until the user acts. Returns the recovery,
  /// or null when one already runs, the client halted or it is disposed.
  Future<bool>? _onDecodeFailure(OpDecodeException error) {
    if (_disposed || _halted || _recovery != null) return null;
    // ignore: avoid_print
    print('[SYNC-DIAG] could not decode op ${error.opId}, re-fetching '
        'from cursor=${localStore.cursor}: $error');
    final recovery = _recover(error, attempts: maxAutomaticRefetches);
    _recovery = recovery;
    return recovery;
  }

  Future<void> _quarantine(QuarantinedOp record, Op? op) async {
    // ignore: avoid_print
    print('[SYNC-DIAG] quarantining op ${record.opId} at '
        '${record.hlcTimestamp}: ${record.error}');
    await localStore.quarantineOp(record);
    _publishQuarantine();
    final inMemory = _workingOps.remove(record.opId) ?? op;
    if (inMemory == null || _disposed) return;
    final affectedIds = await _computeAffectedGoalIds([inMemory]);
    await _recomputeGoalsBehindBase({inMemory: 'quarantined'},
        source: 'quarantine');
    _loadedSinceEmit.addAll(affectedIds);
    // The goal indexes drop what the op gave them too. A goal that is not
    // resident is only dropped when the store holds nothing for it.
    final indexedIds = <String>{};
    for (final goalId in affectedIds) {
      if (_goalLoadState[goalId] == _GoalLoadState.fullyLoaded ||
          _baseState.containsKey(goalId) ||
          (await localStore.loadOpsForGoal(goalId)).isEmpty) {
        indexedIds.add(goalId);
      }
    }
    if (_disposed) return;
    _updateGoalIndexes(indexedIds, _computeStateFromBase(_workingOps.values));
    _computeAndEmitUnsyncedState('quarantine', affectedGoalIds: affectedIds);
  }

  /// Like [_cleanRefetch], but takes the pulled ops in one at a time until
  /// one fails, quarantines it, and takes the rest in as usual. An op the
  /// service cannot decode is quarantined and the page loaded again without
  /// it. At most one op is quarantined; any later failure throws.
  Future<void> _isolatingRefetch(
      int epoch, void Function(QuarantinedOp record) onQuarantined) async {
    _refetchCount++;
    localStore.clearStorageError();
    bool aborted() => _disposed || epoch != _sessionEpoch;
    var quarantined = false;
    QuarantinedOp? decodeFailed;
    final persistenceService = this.persistenceService;
    if (persistenceService != null) {
      const batchSize = 4000;
      String? cursor = _pullStartCursor();
      while (true) {
        final LoadOpsResp result;
        try {
          result =
              await persistenceService.load(cursor: cursor, limit: batchSize);
        } on OpDecodeException catch (error) {
          if (quarantined) rethrow;
          if (aborted()) throw _RefetchAborted();
          final record = _quarantineRecord(
              error.opId, error.hlcTimestamp, error, error.rawOp);
          await _quarantine(record, null);
          quarantined = true;
          decodeFailed = record;
          onQuarantined(record);
          if (aborted()) throw _RefetchAborted();
          // Load the same page again; the service now leaves the op out.
          continue;
        }
        if (aborted()) throw _RefetchAborted();
        for (final op in result.ops) {
          hlc = hlc.receive(HLC.unpack(op.hlcTimestamp), now: _nowMs());
        }
        var rest = result.ops;
        if (!quarantined) {
          rest = const [];
          for (var i = 0; i < result.ops.length; i++) {
            final op = result.ops[i];
            Object? failure;
            try {
              await _receiveRemoteOps([op]);
              await localStore.settled();
            } on Object catch (error) {
              failure = error;
            }
            if (aborted()) throw _RefetchAborted();
            if (failure == null) continue;
            final cause = failure is StorageFailedException
                ? (failure.cause ?? failure)
                : failure;
            final record = _quarantineRecord(
                op.id, op.hlcTimestamp, cause, op.toJsonMap());
            await _quarantine(record, op);
            quarantined = true;
            onQuarantined(record);
            if (aborted()) throw _RefetchAborted();
            // Skips the op and moves the cursor past it.
            localStore.clearStorageError();
            await localStore.storeSyncedOps([op]);
            rest = result.ops.sublist(i + 1);
            break;
          }
        }
        if (rest.isNotEmpty) {
          await _receiveRemoteOps(rest);
          if (aborted()) throw _RefetchAborted();
          final storageError = localStore.storageError;
          if (storageError != null) throw StorageFailedException(storageError);
        }
        if (result.cursor != null &&
            (cursor == null || result.cursor!.compareTo(cursor) > 0)) {
          cursor = result.cursor;
        }
        if (result.ops.length < batchSize) break;
      }
    }
    await localStore.settled();
    // The store never saw an op the service could not decode, so nothing
    // moved the cursor past it when it was the last one. Do it here, so the
    // next pull starts after it; clearQuarantinedOps still rewinds to its
    // resume cursor.
    if (decodeFailed != null && !aborted()) {
      final cursor = localStore.cursor;
      if (cursor == null || decodeFailed.hlcTimestamp.compareTo(cursor) > 0) {
        localStore.cursor = decodeFailed.hlcTimestamp;
      }
    }
  }

  /// Runs up to [attempts] re-fetches, clean ones unless [refetch] says
  /// otherwise. Never throws.
  Future<bool> _recover(
    Object? error, {
    required int attempts,
    Future<void> Function(int epoch)? refetch,
  }) async {
    final epoch = _sessionEpoch;
    _heldBatches = [];
    var succeeded = false;
    Object? lastError = error;
    // A sync running now may still be pulling; wait for it, so nothing else
    // stores ops while the re-fetch runs.
    final previousSync = syncFuture;
    final completer = Completer<void>();
    syncFuture = completer.future;
    try {
      try {
        await previousSync;
      } catch (_) {
        // That sync's caller sees its error.
      }
      for (var attempt = 1; attempt <= attempts; attempt++) {
        if (_disposed || epoch != _sessionEpoch) return false;
        try {
          await (refetch ?? _cleanRefetch)(epoch);
          if (_disposed || epoch != _sessionEpoch) return false;
          succeeded = true;
          _halted = false;
          _syncErrorSubject.add(null);
          // ignore: avoid_print
          print('[SYNC-DIAG] re-fetch $attempt/$attempts stored everything, '
              'cursor=${localStore.cursor}');
          return true;
        } on _RefetchAborted {
          return false;
        } on Object catch (e) {
          lastError = e is StorageFailedException ? (e.cause ?? e) : e;
          // ignore: avoid_print
          print('[SYNC-DIAG] re-fetch $attempt/$attempts failed: $e');
        }
      }
      if (_disposed || epoch != _sessionEpoch) return false;
      // Stay put: nothing moves the cursor until a manual retry.
      _halted = true;
      _syncErrorSubject.add(lastError ?? StorageFailedException(null));
      // ignore: avoid_print
      print('[SYNC-DIAG] sync halted at cursor=${localStore.cursor}: '
          '$lastError');
      return false;
    } finally {
      completer.complete();
      _recovery = null;
      final heldBatches = _heldBatches;
      _heldBatches = null;
      if (succeeded && heldBatches != null) {
        for (final ops in heldBatches) {
          unawaited(_onStreamBatch(ops));
        }
      }
    }
  }

  /// Clears the store's failure and pulls from the store cursor, as a live
  /// batch would be taken in, until every pulled op is stored. Throws when
  /// any step fails.
  Future<void> _cleanRefetch(int epoch) async {
    _refetchCount++;
    localStore.clearStorageError();
    final persistenceService = this.persistenceService;
    if (persistenceService != null) {
      const batchSize = 4000;
      String? cursor = _pullStartCursor();
      LoadOpsResp result;
      do {
        result = await persistenceService.load(cursor: cursor, limit: batchSize);
        if (_disposed || epoch != _sessionEpoch) throw _RefetchAborted();
        for (final op in result.ops) {
          hlc = hlc.receive(HLC.unpack(op.hlcTimestamp), now: _nowMs());
        }
        await _receiveRemoteOps(result.ops);
        if (_disposed || epoch != _sessionEpoch) throw _RefetchAborted();
        final storageError = localStore.storageError;
        if (storageError != null) throw StorageFailedException(storageError);
        if (result.cursor != null &&
            (cursor == null || result.cursor!.compareTo(cursor) > 0)) {
          cursor = result.cursor;
        }
      } while (result.ops.length >= batchSize);
    }
    await localStore.settled();
  }

  void dispose() {
    _disposed = true;
    _heldBatches = null;
    _syncErrorSubject.close();
    _quarantinedOpsSubject.close();
    _cancelFoldTimers();
    stateSubject.close();
    syncSubject.close();
    _goalSubjects.closeAll();
    persistenceSubscription?.cancel();
    persistenceSubscription = null;
  }

  Future<void> modifyGoal(GoalDelta delta) async {
    await _modifyGoals([delta]);
  }

  Future<void> modifyGoals(List<GoalDelta> deltas) async {
    await _modifyGoals(deltas);
  }

  /// This is only exposed for debugging purposes.
  Future<void> debugAddUnsyncedOps(List<String> ops) async {
    final allOps = await localStore.getAllOps();

    final knownOps = <String>{};
    for (final op in allOps) {
      knownOps.add(op.id);
    }

    final opMap = <String, Op>{};
    for (final op in ops) {
      final parsedOp = Op.fromJson(op);
      if (knownOps.contains(parsedOp.id)) {
        continue;
      }
      opMap[parsedOp.hlcTimestamp] = parsedOp;
    }

    final unsyncedOps = [...localStore.getUnsyncedOps(), ...opMap.values];

    localStore.setUnsyncedOps(unsyncedOps);
    _push();
  }

  int get numUnsyncedOps => localStore.getUnsyncedOps().length;

  /// Number of goals currently resident in `_baseState`. Exposed for
  /// eviction tests and debug overlays; production UI should not depend on
  /// this number (it shrinks under memory pressure as goals fall out of the
  /// LRU window).
  int get numResidentGoals => _baseState.length;

  /// Number of goal ids currently held by at least one pin.
  int get numPinnedGoals => _pinCount.length;

  /// Number of synced ops held in memory on top of the base.
  int get numWorkingOps => _workingOps.length;

  /// Everything at or before this HLC is in the base state.
  String? get baseStateCursor => _baseStateCursor;

  /// Number of times the base has moved forward this session.
  int get baseFoldCount => _baseFoldCount;

  /// Number of goals recomputed from the store because an op landed at or
  /// before the base, or disabled or enabled an op that had.
  int get behindBaseRecomputeCount => _behindBaseRecomputeCount;

  void _cancelFoldTimers() {
    _foldDebounceTimer?.cancel();
    _foldDebounceTimer = null;
    _foldMaxDelayTimer?.cancel();
    _foldMaxDelayTimer = null;
  }

  /// Called for every op, local or remote. The first op after a fold starts
  /// both timers, each later op restarts the short one, and whichever fires
  /// first folds and cancels the other. Nothing is scheduled again until
  /// the next op.
  void _pokeOpActivity() {
    if (baseFoldWindow == null || _disposed) return;
    if (_pinnedBaseCursor != null) return;
    _foldMaxDelayTimer ??=
        Timer(baseFoldMaxDelay, () => _onFoldTimer('max delay'));
    _foldDebounceTimer?.cancel();
    _foldDebounceTimer =
        Timer(baseFoldDebounce, () => _onFoldTimer('quiet period'));
  }

  void _onFoldTimer(String trigger) {
    _cancelFoldTimers();
    unawaited(_advanceBase(trigger));
  }

  /// Runs a fold now instead of waiting for the timers. Returns whether the
  /// base moved. For tests and debugging.
  Future<bool> debugAdvanceBase() => _advanceBase('debug');

  /// Moves the base forward to [baseFoldWindow] ago. See [_foldSettledOps].
  Future<bool> _advanceBase(String trigger) async {
    if (baseFoldWindow == null || _disposed) return false;
    if (_pinnedBaseCursor != null) return false;
    if (_folding) return false;
    _folding = true;
    try {
      for (var attempt = 0; attempt < 3; attempt++) {
        if (_remoteBatchesInFlight > 0) break;
        final storeSeq = _storeSeq;
        // Every op the fold drops from memory must be stored and indexed
        // first: from here on the store is the only place it can be read.
        // While storage is stopped nothing is folded.
        try {
          await localStore.settled();
        } on Object catch (error) {
          _onStorageFailure(error);
          return false;
        }
        if (_disposed) return false;
        if (_remoteBatchesInFlight > 0 || storeSeq != _storeSeq) continue;
        if (_pinnedBaseCursor != null) return false;
        return _foldSettledOps(trigger);
      }
      // A remote batch is still being stored. Its listener runs the fold
      // when it finishes.
      _foldDeferred = true;
      return false;
    } finally {
      _folding = false;
    }
  }

  /// Applies the working ops older than the window to the base, drops them
  /// from memory and moves the base cursor. Synchronous, so nothing can be
  /// received or loaded halfway through. The visible state is the same
  /// before and after: the same ops are applied in the same order, only
  /// the line between base and working ops moves.
  ///
  /// [to] replaces the window as the place the base moves to; the base then
  /// moves there even when no op in memory is that old.
  bool _foldSettledOps(String trigger, {String? to}) {
    final sw = Stopwatch()..start();
    final unsyncedOps = localStore.getUnsyncedOps().toList();

    var cutoff = to ??
        HLC(
                timestamp: _nowMs() - baseFoldWindow!.inMilliseconds,
                count: 0,
                node: '')
            .pack();
    // Unsynced ops are applied in HLC order with the working ops. The base
    // may not pass one, or a folded op would be applied before an unsynced
    // op that is older than it.
    final oldestUnsynced = unsyncedOps.map((op) => op.hlcTimestamp).minOrNull;
    if (oldestUnsynced != null && oldestUnsynced.comesBeforeOrEquals(cutoff)) {
      cutoff = HLC(
              timestamp: HLC.unpack(oldestUnsynced).timestamp - 1,
              count: 0,
              node: '')
          .pack();
    }
    final previousCursor = _baseStateCursor;
    if (previousCursor != null && cutoff.comesBeforeOrEquals(previousCursor)) {
      return false;
    }

    final foldedOps = _workingOps.values
        .where((op) => op.hlcTimestamp.comesBeforeOrEquals(cutoff))
        .toList();
    if (foldedOps.isEmpty) {
      if (to == null) return false;
      _baseStateCursor = cutoff;
      _baseEpoch++;
      return true;
    }

    // Pair disables and enables over everything in memory, not just the ops
    // being folded: an op undone inside the window must stay out of the
    // base even when the op itself is older than the window.
    final effectiveOpIds =
        _applyEnableAndDisableOps([..._workingOps.values, ...unsyncedOps])
            .map((op) => op.id)
            .toSet();
    final opsToApply = foldedOps
        .whereType<DeltaOp>()
        .where((op) => effectiveOpIds.contains(op.id))
        .sorted((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));

    final foldedState = Map<String, Goal>.from(_baseState);
    for (final op in opsToApply) {
      _applyDeltaOp(foldedState, op);
    }

    final newBaseState = Map<String, Goal>.from(_baseState);
    for (final MapEntry(key: goalId, value: goal) in foldedState.entries) {
      if (identical(_baseState[goalId], goal)) continue;
      // Applying ops also creates partial entries for goals that are not
      // loaded. Those are not safe to keep: a later load builds them from
      // their full history in the store.
      if (_baseState.containsKey(goalId) ||
          _goalLoadState[goalId] == _GoalLoadState.fullyLoaded) {
        newBaseState[goalId] = goal;
      }
    }

    for (final op in foldedOps) {
      _workingOps.remove(op.id);
      if (_emittedWorkingStateOpIds.remove(op.id)) {
        _foldedOpCount++;
      }
    }
    _baseState = newBaseState;
    _baseStateCursor = cutoff;
    _baseEpoch++;
    _baseFoldCount++;
    if (localStore is CachingLocalStore) {
      (localStore as CachingLocalStore).evictCachedOps(before: cutoff);
    }

    // ignore: avoid_print
    print('[SYNC-BASE] fold ($trigger): folded=${foldedOps.length} '
        'applied=${opsToApply.length} working=${_workingOps.length} '
        'cursor=$previousCursor -> $cutoff in ${_ms(sw)}');
    return true;
  }

  /// The HLC the base is pinned at, or null when it moves on its own.
  String? get pinnedBaseCursor => _pinnedBaseCursor;

  /// Puts the base at [cursor] and keeps it there: no automatic fold runs
  /// until [debugUnpinBase]. [cursor] may be before or after the current
  /// base. The visible state does not change, only how many ops are applied
  /// on top of the base for every edit. For measuring what that costs.
  ///
  /// Returns where the base ended up. That is earlier than [cursor] when an
  /// unsynced op is older than it, since the base cannot pass one. The pin
  /// lasts for this client only; a reload starts from the stored cursor.
  Future<String?> debugPinBase(String cursor) async {
    if (_disposed) return _baseStateCursor;
    // Set first, so no fold starts while this waits.
    _pinnedBaseCursor = cursor;
    _cancelFoldTimers();
    _foldDeferred = false;
    while (_folding) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      if (_disposed) return _baseStateCursor;
    }
    _folding = true;
    try {
      // As for a fold: every op must be in the store before the line
      // between base and working ops is drawn somewhere else.
      while (true) {
        final storeSeq = _storeSeq;
        try {
          await localStore.settled();
        } on Object catch (error) {
          // Storage stopped: the ops are not all readable from the store.
          _onStorageFailure(error);
          return _baseStateCursor;
        }
        if (_disposed || _pinnedBaseCursor != cursor) return _baseStateCursor;
        if (_remoteBatchesInFlight == 0 && storeSeq == _storeSeq) break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      final previousCursor = _baseStateCursor;
      if (previousCursor == null || previousCursor.comesBefore(cursor)) {
        _foldSettledOps('pin', to: cursor);
      } else if (cursor.comesBefore(previousCursor)) {
        final sw = Stopwatch()..start();
        _baseStateCursor = cursor;
        _baseEpoch++;
        final recomputed = await _recomputeBaseOf({
          ..._baseState.keys,
          for (final MapEntry(key: goalId, value: state)
              in _goalLoadState.entries)
            if (state == _GoalLoadState.fullyLoaded) goalId,
        });
        // ignore: avoid_print
        print('[SYNC-BASE] pin: moved the base back, recomputed '
            '${recomputed.length} goal(s) from the store '
            'working=${_workingOps.length} '
            'cursor=$previousCursor -> $cursor in ${_ms(sw)}');
      }
      if (_disposed) return _baseStateCursor;
      _computeAndEmitUnsyncedState('debugPinBase');
      return _baseStateCursor;
    } finally {
      _folding = false;
    }
  }

  /// Lets the base move on its own again, starting the fold timers as an
  /// op would.
  void debugUnpinBase() {
    if (_pinnedBaseCursor == null) return;
    _pinnedBaseCursor = null;
    _pokeOpActivity();
  }

  /// Of [ops], the disables and enables whose target is already in the
  /// base, each with the reason. Their target is no longer in memory, so
  /// applying them takes a recompute of the goals it touches.
  Future<Map<Op, String>> _toggleOpsBehindBase(Iterable<Op> ops) async {
    final result = <Op, String>{};
    final baseStateCursor = _baseStateCursor;
    if (baseStateCursor == null) return result;
    for (final op in ops) {
      final String targetId;
      final String kind;
      switch (op) {
        case DisableOp(opId: final opId):
          targetId = opId;
          kind = 'disable';
        case EnableOp(opId: final opId):
          targetId = opId;
          kind = 'enable';
        default:
          continue;
      }
      if (_lookupOpInMemory(targetId) != null) continue;
      final target = (await localStore.loadOpsById([targetId])).firstOrNull;
      if (target == null ||
          !target.hlcTimestamp.comesBeforeOrEquals(baseStateCursor)) {
        continue;
      }
      result[op] = '$kind of an op at or before the base';
    }
    return result;
  }

  /// Recomputes the base entry of each loaded goal touched by [ops] from
  /// its stored ops, in place. This is the slow path for an op the working
  /// ops cannot express; it is per goal, never a rebuild of everything.
  Future<void> _recomputeGoalsBehindBase(
    Map<Op, String> ops, {
    required String source,
  }) async {
    final sw = Stopwatch()..start();
    // Goal loads in flight read the store before these ops were in it.
    _baseEpoch++;
    final recomputed =
        await _recomputeBaseOf(await _computeAffectedGoalIds(ops.keys));
    if (_disposed) return;
    _behindBaseRecomputeCount += recomputed.length;
    // ignore: avoid_print
    print('[SYNC-BASE] recomputed ${recomputed.length} goal(s) from the '
        'store ($source): ${ops.entries.map((e) => '${e.key.id}: ${e.value}').join('; ')} '
        'goals=${recomputed.join(',')} base=$_baseStateCursor in ${_ms(sw)}');
  }

  /// Rebuilds the base entry of each of [goalIds] that is loaded from its
  /// stored ops, split at the current base cursor. Returns the goals it
  /// rebuilt.
  Future<List<String>> _recomputeBaseOf(Iterable<String> goalIds) async {
    final recomputed = <String>[];
    for (final goalId in goalIds.toList()) {
      bool resident() =>
          _goalLoadState[goalId] == _GoalLoadState.fullyLoaded ||
          _baseState.containsKey(goalId);
      if (!resident()) continue;

      final goalOps = await _loadOpsForGoalAtCurrentBase(goalId);
      if (_disposed) return recomputed;
      if (!resident()) continue;

      final baseStateCursor = _baseStateCursor;
      final (baseOps, workingOps) = goalOps.partition((op) =>
          baseStateCursor != null &&
          op.hlcTimestamp.comesBeforeOrEquals(baseStateCursor));
      final goal =
          baseOps.isEmpty ? null : _computeBaseGoal(goalId, baseOps, goalOps);
      if (goal != null) {
        _baseState[goalId] = goal;
      } else {
        _baseState.remove(goalId);
      }
      _loadedSinceEmit.add(goalId);
      _emittedBaseStateOpIds.addAll(baseOps.map((op) => op.id));
      for (final op in workingOps) {
        _workingOps.putIfAbsent(op.id, () => op);
      }
      recomputed.add(goalId);
    }
    return recomputed;
  }

  /// Reads a goal's ops from the store, again if the base moved or a stored
  /// op landed behind it while the read was pending. The caller must use
  /// the result without yielding.
  Future<Iterable<Op>> _loadOpsForGoalAtCurrentBase(String goalId) async {
    while (true) {
      final epoch = _baseEpoch;
      final ops = await localStore.loadOpsForGoal(goalId);
      if (epoch == _baseEpoch) return ops;
    }
  }

  /// Builds [goalId]'s base entry from [baseOps], its stored ops at or
  /// before the base cursor. Disables and enables are paired over all of
  /// [goalOps] and the ops in memory, so one that sits after the cursor
  /// still decides whether its target belongs in the base.
  Goal? _computeBaseGoal(
      String goalId, Iterable<Op> baseOps, Iterable<Op> goalOps) {
    final pairingOps = <String, Op>{
      for (final op in goalOps) op.id: op,
      ..._workingOps,
      for (final op in localStore.getUnsyncedOps()) op.id: op,
    };
    final effectiveOpIds = _applyEnableAndDisableOps(pairingOps.values)
        .map((op) => op.id)
        .toSet();
    final seenOpIds = <String>{};
    final opsToApply = baseOps
        .whereType<DeltaOp>()
        .where((op) => effectiveOpIds.contains(op.id) && seenOpIds.add(op.id))
        .sorted((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
    final state = Map<String, Goal>.from(_baseState)..remove(goalId);
    for (final op in opsToApply) {
      _applyDeltaOp(state, op);
    }
    return state[goalId];
  }

  /// Increments the pin count for [goalId] and refreshes its LRU timestamp.
  /// A goal with at least one pin is never evicted.
  void _pin(String goalId) {
    _pinCount[goalId] = (_pinCount[goalId] ?? 0) + 1;
    _touch(goalId);
  }

  /// Decrements the pin count for [goalId]. Removes the entry when it reaches
  /// zero so [numPinnedGoals] reflects unique pinned ids.
  void _unpin(String goalId) {
    final current = _pinCount[goalId];
    if (current == null) {
      return;
    }
    if (current <= 1) {
      _pinCount.remove(goalId);
    } else {
      _pinCount[goalId] = current - 1;
    }
  }

  /// Stamps `_lastAccessed[goalId]` to now. Called from every code path that
  /// reads or mutates a resident goal.
  void _touch(String goalId) {
    _lastAccessed[goalId] = DateTime.now();
  }

  /// Drops [goalId] from the resident set and its bookkeeping. Caller is
  /// responsible for ensuring the goal is unpinned (`_pinCount[id] ?? 0 == 0`).
  ///
  /// Per-goal subjects are intentionally left alone: a subject is created by
  /// `watchGoals._addId` and torn down by `_removeId` when the last watcher
  /// unpins. Since we only evict unpinned goals, no subject ever exists for an
  /// evicted id at the time of eviction. (If one is later re-created by a new
  /// `watchGoals` call, the cold-load path will re-populate `_baseState`.)
  ///
  /// `_emittedBaseStateOpIds` is NOT pruned here. Re-adding the same ids on
  /// reload is a no-op for the set; `_emitState` still re-broadcasts the
  /// reloaded goal in the full `stateSubject` payload because its new base
  /// instance differs from the last emitted one. The per-goal subject path
  /// is unaffected. See design doc 2026-05-25 §"Behavior of eviction".
  void _evict(String goalId) {
    _baseState.remove(goalId);
    _goalLoadState.remove(goalId);
    _lastAccessed.remove(goalId);
  }

  /// If `_baseState.length` exceeds [residentSoftCap], evicts LRU-oldest
  /// unpinned goals until the count is back at the cap (or no more unpinned
  /// candidates remain — pinned goals are never evicted).
  ///
  /// Called from the mutation batch boundaries (`_persistOps`,
  /// `_handleNewUnsyncedOps`, the persistence-stream callback) so eviction
  /// cost amortizes over a batch rather than firing per-goal.
  void _maybeEvict() {
    final overage = _baseState.length - residentSoftCap;
    if (overage <= 0) return;
    final evictable = _baseState.keys
        .where((id) =>
            (_pinCount[id] ?? 0) == 0 && !_loadingCount.containsKey(id))
        .toList()
      ..sort((a, b) {
        final aTime = _lastAccessed[a];
        final bTime = _lastAccessed[b];
        if (aTime == null && bTime == null) return 0;
        if (aTime == null) return -1;
        if (bTime == null) return 1;
        return aTime.compareTo(bTime);
      });
    final toEvict = evictable.take(overage).toList();
    if (toEvict.isEmpty) return;
    for (final id in toEvict) {
      _evict(id);
    }
    _perfLog(
        '[EVICT] dropped=${toEvict.length} resident=${_baseState.length} pinned=${_pinCount.length} cap=$residentSoftCap');
  }

  bool _isRootGoal(Goal goal) {
    return goal.superGoalIds.isEmpty;
  }

  bool _isStatusGoal(Goal goal) {
    for (final entry in goal.log) {
      if (entry is ClearStatusLogEntry) {
        return false;
      }
      if (entry is! StatusLogEntry) {
        continue;
      }
      final StatusLogEntry(
        startTime: startTime,
        endTime: endTime,
        status: status
      ) = entry;
      if (status == GoalStatus.archived) {
        continue;
      }
      if (endTime == null) {
        if (status == GoalStatus.active) {
          return true;
        }
        continue;
      }
      if (startTime == null) {
        if (endTime.isAfter(DateTime.now())) {
          return true;
        }
        continue;
      }
      if (startTime.isAfter(DateTime.now()) ||
          endTime.isAfter(DateTime.now())) {
        return true;
      }
    }
    return false;
  }

  Set<String> getRootGoalIds() {
    final clonedBase = <String, Goal>{};
    final rootGoalIds = {...localStore.getIndexGoalIds("rootGoals")};

    final workingState = _computeStateFromBase(_workingOps.values);

    for (final entry in workingState.entries) {
      clonedBase[entry.key] = entry.value.clone();
    }

    final modifiedGoalIds = <String>{};

    final sortedOps = localStore.getUnsyncedOps().toList()
      ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
    final disabledOps = _computeDisabledOps(sortedOps);
    for (final op in sortedOps.whereType<DeltaOp>()) {
      if (disabledOps.containsKey(op.id)) {
        // skip disabled ops
        continue;
      }
      modifiedGoalIds.addAll(_applyDeltaOp(clonedBase, op));
    }

    for (final goalId in modifiedGoalIds) {
      final goal = clonedBase[goalId];
      if (goal == null) {
        continue;
      }
      if (_isRootGoal(goal)) {
        rootGoalIds.add(goalId);
      } else {
        rootGoalIds.remove(goalId);
      }
    }

    return rootGoalIds;
  }

  List<String> getStatusGoalIds() {
    final clonedBase = <String, Goal>{};
    final statusGoalIds = {...localStore.getIndexGoalIds("statusGoals")};

    final workingState = _computeStateFromBase(_workingOps.values);

    for (final entry in workingState.entries) {
      clonedBase[entry.key] = entry.value.clone();
    }

    final modifiedGoalIds = <String>{};

    final sortedOps = localStore.getUnsyncedOps().toList()
      ..sort((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
    final disabledOps = _computeDisabledOps(sortedOps);
    for (final op in sortedOps.whereType<DeltaOp>()) {
      if (disabledOps.containsKey(op.id)) {
        // skip disabled ops
        continue;
      }
      modifiedGoalIds.addAll(_applyDeltaOp(clonedBase, op));
    }

    for (final goalId in modifiedGoalIds) {
      final goal = clonedBase[goalId];
      if (goal == null) {
        continue;
      }
      final isStatusGoal = _isStatusGoal(goal);
      if (isStatusGoal) {
        statusGoalIds.add(goalId);
      } else {
        statusGoalIds.remove(goalId);
      }
    }

    return statusGoalIds.toList();
  }

  String? get cursor => localStore.cursor;

  int get fullSyncCount => localStore.fullSyncCount;

  DateTime? get lastSyncTime => localStore.lastSyncTime;

  List<String> getUnsyncedOpStrings() {
    return (localStore.getUnsyncedOps()).map((op) => op.toJson()).toList();
  }

  /// Debug read path (glass_goals#573): every op this client knows touches
  /// [goalId], in HLC order, including [DeltaOp]s an app-level Undo disabled
  /// and the [DisableOp]/[EnableOp] ops Undo and Redo wrote. Stored ops come
  /// from the goal's index in the local store; unsynced and working ops that
  /// touch the goal are added from memory and marked as such.
  Future<List<OpHistoryEntry>> loadOpHistoryForGoal(String goalId) async {
    final unsyncedIds = {for (final op in localStore.getUnsyncedOps()) op.id};
    final opsById = <String, Op>{};
    final syncStates = <String, OpHistorySyncState>{};
    for (final op in await localStore.loadOpsForGoal(goalId)) {
      opsById[op.id] = op;
      syncStates[op.id] = OpHistorySyncState.stored;
    }
    final inMemory = <String, Op>{
      for (final op in _workingOps.values) op.id: op,
      for (final op in localStore.getUnsyncedOps()) op.id: op,
    };
    for (final op in inMemory.values) {
      if (opsById.containsKey(op.id)) continue;
      if (!(await _computeAffectedGoalIds([op])).contains(goalId)) continue;
      opsById[op.id] = op;
      syncStates[op.id] = unsyncedIds.contains(op.id)
          ? OpHistorySyncState.unsynced
          : OpHistorySyncState.working;
    }
    // An op still waiting for its echo is unsynced even if a stored copy
    // has already been indexed.
    for (final id in opsById.keys) {
      if (unsyncedIds.contains(id)) {
        syncStates[id] = OpHistorySyncState.unsynced;
      }
    }

    final effectiveIds =
        _applyEnableAndDisableOps(opsById.values).map((op) => op.id).toSet();
    final targets = <String, DeltaOp>{
      for (final op in opsById.values)
        if (op is DeltaOp) op.id: op,
    };
    Future<DeltaOp?> target(String opId) async {
      final known = targets[opId] ?? _lookupOpInMemory(opId);
      final op = known ?? (await localStore.loadOpsById([opId])).firstOrNull;
      return op is DeltaOp ? op : null;
    }

    final ops = opsById.values.sorted((a, b) {
      final byHlc = a.hlcTimestamp.compareTo(b.hlcTimestamp);
      return byHlc != 0 ? byHlc : a.id.compareTo(b.id);
    });
    final history = <OpHistoryEntry>[];
    for (final op in ops) {
      switch (op) {
        case DeltaOp delta:
          final entry = delta.delta.logEntry;
          history.add(OpHistoryEntry(
            op: op,
            subjectGoalId: delta.delta.id,
            inEffect: effectiveIds.contains(delta.id),
            entryText: entry is TextGoalLogEntry
                ? entry.text ?? await loadString(entry.id)
                : null,
            syncState: syncStates[op.id]!,
          ));
        case DisableOp(opId: final opId) || EnableOp(opId: final opId):
          history.add(OpHistoryEntry(
            op: op,
            subjectGoalId: (await target(opId))?.delta.id,
            inEffect: null,
            entryText: null,
            syncState: syncStates[op.id]!,
          ));
      }
    }
    return history;
  }

  Future<String?> loadString(String key) async {
    final localString = await localStore.loadString(key);

    if (localString != null) {
      return localString;
    }

    if (persistenceService == null) {
      return null;
    }

    final remoteString = await persistenceService!.loadString(key);
    if (remoteString == null) {
      return null;
    }
    localStore.setString(key, remoteString);
    return remoteString;
  }

  Future<void> getAllOpStrings(
      Future<void> Function(List<String>) handleChunk) async {
    final ops = await localStore.getAllOps();

    final result = <String>[];
    var chunkSize = 1000;
    for (final op in ops) {
      if (op is! DeltaOp) {
        result.add(op.toJson());
        continue;
      }

      final entry = op.delta.logEntry;
      if (entry is! TextGoalLogEntry) {
        result.add(op.toJson());
        continue;
      }
      final textLogEntryOp = op.toJsonMap();

      textLogEntryOp[DeltaOp.DELTA_JSON_KEY][GoalDelta.LOG_ENTRY_FIELD_NAME]
          [TextGoalLogEntry.TEXT_JSON_KEY] =
          entry.text ?? await loadString(entry.id);
      result.add(jsonEncode(textLogEntryOp));
      if (result.length >= chunkSize) {
        await handleChunk(result);
        result.clear();
      }
    }
    if (result.isNotEmpty) {
      await handleChunk(result);
    }
  }

  Iterable<DeltaOp> _processDeltas(Iterable<GoalDelta> deltas) {
    _logger?.log('_processDeltas');
    if (deltas.isEmpty) {
      _logger?.log('Deltas Empty. Returning empty list.');
      return [];
    }

    final actionOpIds = <String>{};
    final deltaOps = <DeltaOp>[];
    for (final delta in deltas) {
      final op = DeltaOp(
          id: Cupid.random().encode(), hlcTimestamp: _nextHlc(), delta: delta);
      deltaOps.add(op);
      _logger?.log('Op Created: $delta', opId: op.id);
      actionOpIds.add(op.id);
    }
    final actionId = Cupid.random().encode();
    modificationMap[actionId] = actionOpIds;
    undoStack.add(actionId);
    redoStack.clear();

    return deltaOps;
  }

  Future<void> _handleNewUnsyncedOps(Iterable<Op> newOps) async {
    _logger?.log("_handleNewUnsyncedOps");
    final totalSw = Stopwatch()..start();

    final phaseSw = Stopwatch()..start();

    // update unsynced ops
    final unsyncedOps = localStore.getUnsyncedOps();

    _logger?.log("Setting unsynced ops: ${newOps.map((e) => e.id)}");

    localStore.setUnsyncedOps([...unsyncedOps, ...newOps]);
    _pokeOpActivity();
    _perfLog(
        'setUnsyncedOps ${_ms(phaseSw)} (existing=${unsyncedOps.length}, new=${newOps.length})');

    // Emission is async: there is a single emit below, after the affected
    // goals are loaded. Callers that need to render the result in the same
    // turn (e.g. the add-goal flow advancing focus) `await` this future —
    // when it resolves the new state has been emitted and any watch on an
    // affected parent has adopted newly-added children. We deliberately no
    // longer do a synchronous pre-push emit.
    phaseSw
      ..reset()
      ..start();
    await _push();
    _perfLog('push ${_ms(phaseSw)}');

    phaseSw
      ..reset()
      ..start();
    final affectedGoalIds = await _computeAffectedGoalIds(newOps);
    _perfLog(
        'computeAffectedGoalIds ${_ms(phaseSw)} (affected=${affectedGoalIds.length})');

    phaseSw
      ..reset()
      ..start();
    var loadedCount = 0;
    for (final goalId in affectedGoalIds) {
      if (_goalLoadState[goalId] == _GoalLoadState.fullyLoaded) {
        // if the goal is already fully loaded, we don't need to load it again
        continue;
      }

      await loadGoal(goalId);
      loadedCount++;
    }
    _perfLog('loadGoal_loop ${_ms(phaseSw)} (loaded=$loadedCount)');

    // An undo or redo of an op that has been folded into the base cannot be
    // applied on top of it; recompute the goals it touches.
    final behindBase = await _toggleOpsBehindBase(newOps);
    if (behindBase.isNotEmpty) {
      await _recomputeGoalsBehindBase(behindBase, source: 'local');
    }

    phaseSw
      ..reset()
      ..start();
    _computeAndEmitUnsyncedState(
      "new unsynced ops, after goal loads",
      affectedGoalIds: affectedGoalIds,
    );
    _perfLog('emit (post-load) ${_ms(phaseSw)}');

    // Yield once so the live per-goal subjects fan out to their watchers
    // before this future resolves. This is what makes "await modifyGoals;
    // then render" correct: by the time the caller resumes, a watch on an
    // affected parent has received the update and adopted any newly-added
    // child into its `currentValue`. A microtask drain (not a timer) keeps
    // this off the event queue so widget tests don't need an extra pump.
    await Future<void>.microtask(() {});

    _maybeEvict();

    _perfLog('TOTAL handleNewUnsyncedOps ${_ms(totalSw)}');
  }

  Future<Set<String>> _computeAffectedGoalIds(Iterable<Op> ops) async {
    final result = <String>{};
    void addDelta(DeltaOp op, {bool restoring = false}) {
      result.addAll(getAffectedGoalIdsFromDeltaOp(op));
      if (op.delta.logEntry is SetParentLogEntry) {
        // SetParent detaches every prior parent, even when its replacement
        // is rejected. Include those parents in per-goal watch invalidation.
        final goal = stateSubject.value[op.delta.id];
        result.addAll(goal?.superGoalIds ?? []);
        if (restoring && goal != null) {
          // Undo can restore a parent that is absent from the current graph.
          // Its relationship entry remains in the goal's history.
          for (final entry in goal.log) {
            if (entry is AddParentLogEntry) result.add(entry.parentId);
            if (entry is SetParentLogEntry && entry.parentId != null) {
              result.add(entry.parentId!);
            }
          }
        }
      }
    }

    for (final op in ops) {
      switch (op) {
        case DeltaOp deltaOp:
          addDelta(deltaOp);
          break;
        case EnableOp(opId: final affectedOpId) ||
              DisableOp(opId: final affectedOpId):
          // Resolve the referenced op to find which goal it touches. Check
          // in-memory state first (`_workingOps` + the unsynced-ops list):
          // undo/redo reference recently-local ops that are reliably still in
          // memory but may not be retrievable from the local store within the
          // same session. Fall back to disk for older targets.
          var affectedOp = _lookupOpInMemory(affectedOpId);
          affectedOp ??=
              (await localStore.loadOpsById([affectedOpId])).firstOrNull;
          if (affectedOp == null) {
            _logger?.log('No affected op found for $affectedOpId', opId: op.id);
            continue;
          }
          if (affectedOp is! DeltaOp) {
            _logger?.log('Affected op is not a DeltaOp: $affectedOpId',
                opId: op.id);
            continue;
          }
          addDelta(affectedOp, restoring: true);
          break;
      }
    }
    return result;
  }

  /// Looks up an op by id in in-memory state only: first `_workingOps`,
  /// then the unsynced-ops list. Returns `null` if the op is on disk only.
  Op? _lookupOpInMemory(String opId) {
    final working = _workingOps[opId];
    if (working != null) return working;
    for (final op in localStore.getUnsyncedOps()) {
      if (op.id == opId) return op;
    }
    return null;
  }

  Map<String, Goal> _computeAndEmitUnsyncedState(
    String trigger, {
    Set<String>? affectedGoalIds,
  }) {
    _logger?.log('_computeAndEmitUnsyncedState: $trigger');

    final opsToApply = [..._workingOps.values, ...localStore.getUnsyncedOps()];
    final clonedBase = _computeStateFromBase(opsToApply);

    for (final op in opsToApply) {
      _emittedWorkingStateOpIds.add(op.id);
    }

    _emitState(clonedBase, affectedGoalIds: affectedGoalIds);

    return clonedBase;
  }

  /// Returns a [Goal] from [goalMap] that is safe to mutate without affecting
  /// [_baseState]. If the current entry is the same instance as [_baseState]'s
  /// entry for [goalId], clones it and replaces the entry. Otherwise returns
  /// the existing entry (already a clone or a goal created during this
  /// projection). Returns null when [goalMap] has no entry for [goalId].
  Goal? _ensureMutable(Map<String, Goal> goalMap, String goalId) {
    final existing = goalMap[goalId];
    if (existing == null) return null;
    if (identical(_baseState[goalId], existing)) {
      final cloned = existing.clone();
      goalMap[goalId] = cloned;
      return cloned;
    }
    return existing;
  }

  Map<String, Goal> _computeStateFromBase(Iterable<Op> ops) {
    final totalSw = Stopwatch()..start();

    // Shallow copy: values still point at _baseState's Goal instances.
    // Any goal we mutate gets cloned in-place via _ensureMutable on first
    // touch — so unchanged goals stay shared with _baseState.
    final copySw = Stopwatch()..start();
    final workingState = Map<String, Goal>.from(_baseState);
    _perfLog(
        '  computeStateFromBase.shallowCopy ${_ms(copySw)} (loaded=${_baseState.length})');

    final enableDisableSw = Stopwatch()..start();
    final effectiveOps = _applyEnableAndDisableOps(ops);
    _perfLog(
        '  computeStateFromBase.applyEnableDisable ${_ms(enableDisableSw)}');

    final sortSw = Stopwatch()..start();
    final sortedOps = effectiveOps
        .whereType<DeltaOp>()
        .sorted((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp));
    _perfLog(
        '  computeStateFromBase.sortDeltaOps ${_ms(sortSw)} (count=${sortedOps.length})');

    final applySw = Stopwatch()..start();
    final handledOpIds = <String>{};
    var appliedCount = 0;
    for (final op in sortedOps) {
      if (handledOpIds.contains(op.id)) {
        // skip already handled ops
        continue;
      }
      handledOpIds.add(op.id);

      _logger?.log('Synchronously applying op', opId: op.id);
      _applyDeltaOp(workingState, op);
      appliedCount++;
    }
    _perfLog(
        '  computeStateFromBase.applyDeltaOps ${_ms(applySw)} (applied=$appliedCount)');

    _perfLog('computeStateFromBase TOTAL ${_ms(totalSw)}');
    return workingState;
  }

  void _emitState(
    Map<String, Goal> newState, {
    Set<String>? affectedGoalIds,
  }) {
    final emittedStateOpCount = _emittedBaseStateOpIds.length +
        _emittedWorkingStateOpIds.length +
        _foldedOpCount;
    final opsAdvanced = _lastEmittedStateOpCount != emittedStateOpCount;
    // Loading a goal can add no new op ids (a parent's load already applied
    // its child's AddParent op) yet still change the resident set. Emit when
    // an affected goal was loaded since the last emission, so loadGoal cache
    // hits and GoalRef.goal read the same goal the per-goal subjects receive
    // below. Other base instance changes don't count: working-op clones and
    // a pull's recompute of _baseState make fresh instances with no new ops.
    final stateAdvanced = opsAdvanced ||
        (affectedGoalIds ?? newState.keys).any(_loadedSinceEmit.contains);

    if (stateAdvanced) {
      _lastEmittedStateOpCount = emittedStateOpCount;
      _loadedSinceEmit.clear();
      stateSubject.add(newState);
    }

    // Always fan out to per-goal subjects in `affectedGoalIds`. The op-count
    // guard above skips redundant stateSubject emissions when concurrent
    // loadGoal calls each reach _emitState after the cumulative working-op
    // set has already grown — but the per-goal subjects for goals touched by
    // those calls still need pushes (a subject that was just created with a
    // null seed will otherwise never see its loaded goal). The identity check
    // below dedups when the goal instance hasn't changed.
    final fanOutIds = affectedGoalIds ?? _goalSubjects.subjectIds.toSet();
    for (final id in fanOutIds) {
      final subject = _goalSubjects.get(id);
      if (subject == null) continue;
      final newValue = newState[id];
      if (identical(subject.valueOrNull, newValue)) continue;
      subject.add(newValue);
    }

    if (!stateAdvanced) return;

    // If the state cursor hasn't changed, don't emit a new sync event.
    final stateCursor =
        "$_baseStateCursor:${(_emittedWorkingStateOpIds.length).toString().padLeft(5, '0')}";
    if (syncSubject.value == stateCursor) {
      return;
    }
    syncSubject.add(stateCursor);
  }

  Future<void> _modifyGoals(Iterable<GoalDelta> deltas) async {
    if (deltas.isEmpty) {
      return;
    }
    final newOps = _processDeltas(deltas);
    await _handleNewUnsyncedOps(newOps);
  }

  Future<void> undo() async {
    if (undoStack.isEmpty) {
      return;
    }
    final actionToUndo = undoStack.removeLast();
    await _undoAction(actionToUndo);
    redoStack.add(actionToUndo);
  }

  Future<void> redo() async {
    if (redoStack.isEmpty) {
      return;
    }
    final actionToRedo = redoStack.removeLast();
    await _redoAction(actionToRedo);
    undoStack.add(actionToRedo);
  }

  Future<void> _undoAction(String actionId) async {
    final actionOpIds = modificationMap[actionId];
    if (actionOpIds == null) {
      print('Action not found: $actionId');
      throw Exception('Action not found: $actionId');
    }
    final newOps = <Op>[];
    for (final opId in actionOpIds) {
      final op = DisableOp(
        id: Cupid.random().encode(),
        hlcTimestamp: _nextHlc(),
        opId: opId,
      );
      _logger?.log('Disable Op Created. Disabling ${op.opId}', opId: op.id);
      _logger?.log('Disable Op Created. Being Disabled By ${op.id}',
          opId: op.opId);
      newOps.add(op);
    }
    _logger
        ?.log('Undoing action: $actionId with ops: ${newOps.map((e) => e.id)}');
    await _handleNewUnsyncedOps(newOps);
  }

  Future<void> _redoAction(String actionId) async {
    final actionOpIds = modificationMap[actionId];
    if (actionOpIds == null) {
      print('Action not found: $actionId');
      throw Exception('Action not found: $actionId');
    }
    final newOps = <Op>[];
    for (final opId in actionOpIds) {
      final op = EnableOp(
          id: Cupid.random().encode(), hlcTimestamp: _nextHlc(), opId: opId);
      _logger?.log('Enable Op Created. Enabling ${op.opId}', opId: op.id);
      _logger?.log('Enable Op Created. Being Re-Enabled By ${op.id}',
          opId: op.opId);
      newOps.add(op);
    }

    await _handleNewUnsyncedOps(newOps);
  }

  bool _checkCycles(Map<String, Goal> goalMap, String goalId,
      Set<String> frontierIds, Set<String> seenIds) {
    if (frontierIds.isEmpty) {
      return false;
    }

    if (frontierIds.contains(goalId)) {
      return true;
    }

    Set<String> newFrontierIds = {};
    for (final parentId in frontierIds) {
      final parent = goalMap[parentId];
      if (parent == null) {
        // if we don't have the parent, just allow this parent relationship and wait for it to be handled by the async process
        return false;
      }
      for (final superGoalId in parent.superGoalIds) {
        if (superGoalId == goalId) {
          return true;
        }
        if (!seenIds.contains(superGoalId)) {
          newFrontierIds.add(superGoalId);
          seenIds.add(superGoalId);
        }
      }
    }

    return _checkCycles(goalMap, goalId, newFrontierIds, seenIds);
  }

  Set<String> _evaluateSuperGoals(
      Map<String, Goal> goalMap, Goal goal, GoalLogEntry? entry) {
    final Set<String> modifiedGoalIds = {};
    if (entry is SetParentLogEntry) {
      // Snapshot superGoalIds before clearing — clear() would invalidate iteration.
      final priorSuperGoalIds = goal.superGoalIds.toList(growable: false);
      for (final superGoalId in priorSuperGoalIds) {
        // We'll detach the sub goal from each existing super goal if it
        // exists. It may not — in a partial-state world the super goal may
        // not be loaded yet.
        final superGoal = _ensureMutable(goalMap, superGoalId);
        if (superGoal != null) {
          superGoal.removeSubGoal(goal.id);
        }
        modifiedGoalIds.add(superGoalId);
      }

      goal.superGoalRelationships.clear();
      modifiedGoalIds.add(goal.id);

      final newParentId = entry.parentId;
      if (newParentId == null) {
        return modifiedGoalIds;
      }

      final newSuperGoal = _ensureMutable(goalMap, newParentId);
      if (newSuperGoal != null) {
        // TODO: how does this work in an async world?
        if (_checkCycles(
            goalMap, goal.id, {newSuperGoal.id}, {newSuperGoal.id})) {
          // Keep the existing detach-first SetParent semantics, but skip
          // both sides of the replacement and notify the detached parents.
          return modifiedGoalIds;
        }
      }

      goal.addSuperGoal(newParentId, entry);
      newSuperGoal?.addSubGoal(goal.id, entry);
      modifiedGoalIds.add(newParentId);
    } else if (entry is AddParentLogEntry) {
      final childId = entry.isSlice ? entry.id : goal.id;
      // We'll add the sub goal to the new super goal if it exists
      // This is not an error because in a partial-state
      // world, the super goal may not be loaded yet.
      final newSuperGoal = _ensureMutable(goalMap, entry.parentId);
      if (newSuperGoal != null) {
        if (_checkCycles(
            goalMap, childId, {newSuperGoal.id}, {newSuperGoal.id})) {
          // Reject both sides of a cycle-closing relationship.
          return modifiedGoalIds;
        }
      }
      goal.addSuperGoal(entry.parentId, entry);
      newSuperGoal?.addSubGoal(goal.id, entry);
      modifiedGoalIds.add(goal.id);
      modifiedGoalIds.add(entry.parentId);
    } else if (entry is RemoveParentLogEntry) {
      goal.removeSuperGoal(entry.parentId);
      modifiedGoalIds.add(goal.id);

      // Don't worry if the previous super goal is null
      final prevSuperGoal = _ensureMutable(goalMap, entry.parentId);
      if (prevSuperGoal != null) {
        prevSuperGoal.removeSubGoal(goal.id);
      }
      modifiedGoalIds.add(entry.parentId);
    }
    return modifiedGoalIds;
  }

  Set<String> _applyDeltaOp(Map<String, Goal> goalMap, DeltaOp op) {
    _logger?.log('_applyDeltaOp', opId: op.id);
    final modifiedGoalIds = <String>{};

    final opHlc = HLC.unpack(op.hlcTimestamp);
    hlc = hlc.receive(opHlc, now: _nowMs());
    _touch(op.delta.id);
    Goal? goal = goalMap[op.delta.id];

    if (goal == null) {
      goal = Goal(
          id: op.delta.id,
          text: op.delta.text,
          // TODO: make an explicit goal creation log entry.
          creationTime: DateTime.fromMillisecondsSinceEpoch(opHlc.timestamp));
      modifiedGoalIds.add(op.delta.id);
      _logger?.log('Creating new goal', goalId: goal.id);

      goalMap[op.delta.id] = goal;
    } else {
      // Clone-on-write: if this goal is still the _baseState instance, swap
      // in a clone before any subsequent mutation.
      goal = _ensureMutable(goalMap, op.delta.id)!;
    }

    if (op.delta.text != null && goal.text != op.delta.text) {
      goal.text = op.delta.text!;
      modifiedGoalIds.add(op.delta.id);
    }

    final entry = op.delta.logEntry;
    if (entry != null) {
      // TODO: should we be requiring entry id's be absolutely unique?
      if (goal.log.firstWhereOrNull(
              (e) => e.id == entry.id && e.runtimeType == entry.runtimeType) ==
          null) {
        goal.prependEntry(entry);
        modifiedGoalIds.add(op.delta.id);

        if (entry is CreateInstanceLogEntry) {
          goalMap[entry.id] = GoalInstance(
            goal: goal,
            id: entry.id,
            creationTime: entry.creationTime,
          );
          modifiedGoalIds.add(entry.id);
        }
      }

      // We evaluate super goals even if the entry is already in the log
      // because it's possible that we need to update the super goal.
      modifiedGoalIds.addAll(_evaluateSuperGoals(goalMap, goal, entry));
    }

    return modifiedGoalIds;
  }

  Map<String, String> _computeDisabledOps([Iterable<Op> ops = const []]) {
    _logger?.log('_computeDisabledOps with ops: ${ops.map((e) => e.id)}');
    final disabledOps = <String, String>{};

    for (final op in [
      ...ops,
      ..._workingOps.values,
      ...localStore.getUnsyncedOps(),
    ].cast<Op>().sorted((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp))) {
      // TODO: what happens if we disable a disable op?
      // perhaps we should iterate backwards and check if the op is disabled?
      if (op is DisableOp) {
        _logger?.log("Applying disable op.", opId: op.id);
        _logger?.log("Op is being disabled.", opId: op.opId);
        disabledOps[op.opId] = op.id;
      } else if (op is EnableOp) {
        _logger?.log("Applying enable op.", opId: op.id);
        _logger?.log("Op is being enabled.", opId: op.opId);
        disabledOps.remove(op.opId);
      }
    }

    return disabledOps;
  }

  Future<void> _persistOps(
    Iterable<Op> receivedOps, {
    bool loadAffectedGoals = true,
    bool asBase = false,
  }) async {
    // The store gets every op, so its cursor moves past quarantined ones;
    // memory gets only the rest.
    final newSyncedOps = _withoutQuarantined(receivedOps);
    if (newSyncedOps.isEmpty) {
      if (asBase) {
        _baseState = _computeStateFromBase(_workingOps.values);
      }
      if (receivedOps.isNotEmpty) _storeReceivedOps(receivedOps);
      return;
    }

    // Prime the in-memory op and string caches before loading affected goals so
    // an incoming op already listed in goalOpsIndex resolves without a miss.
    localStore.cacheOps(newSyncedOps);

    final affectedGoalIds = await _computeAffectedGoalIds(newSyncedOps);

    for (final goalId in affectedGoalIds) {
      _touch(goalId);
    }

    if (loadAffectedGoals) {
      final futures = <Future<void>>[];
      for (final goalId in affectedGoalIds) {
        if (_goalLoadState[goalId] == _GoalLoadState.fullyLoaded) {
          // if the goal is already fully loaded, we don't need to load it again
          continue;
        }

        _goalLoadState[goalId] = _GoalLoadState.loading;
        _logger?.log('Loading goal $goalId due to new synced ops');
        futures.add(loadGoal(goalId));
      }
      await Future.wait(futures);
    } else {
      for (final goalId in affectedGoalIds) {
        if (_goalLoadState[goalId] != _GoalLoadState.fullyLoaded) {
          _goalLoadState[goalId] = _GoalLoadState.fullyLoaded;
        }
      }
    }

    final state = _computeStateFromBase(
      _workingOps.isEmpty
          ? newSyncedOps
          : [..._workingOps.values, ...newSyncedOps],
    );
    if (asBase) {
      _baseState = state;
      for (final op in newSyncedOps) {
        if (!_emittedWorkingStateOpIds.contains(op.id)) {
          _emittedBaseStateOpIds.add(op.id);
        }
      }
    }
    _updateGoalIndexes(affectedGoalIds, state);

    // Synchronously updates the caches and queues storage to hive, so we
    // don't need to wait.
    _storeReceivedOps(receivedOps);

    _maybeEvict();
  }

  /// Stores [receivedOps]. Echoes of this client's ops stay unsynced and
  /// acked until the batch is stored, so a batch that fails to store is
  /// pulled again from before them (glass_goals#496). A failure stops
  /// storage in the store and starts a clean re-fetch from its cursor.
  void _storeReceivedOps(Iterable<Op> receivedOps) {
    final epoch = _sessionEpoch;
    // Each echo is acknowledged by the first batch that stores it.
    final unsyncedIds = localStore.getUnsyncedOps().map((op) => op.id).toSet();
    final echoIds = {
      for (final op in receivedOps)
        if (unsyncedIds.contains(op.id) && !_echoesBeingStored.contains(op.id))
          op.id
    };
    _echoesBeingStored.addAll(echoIds);
    unawaited(localStore.storeSyncedOps(receivedOps).then((_) {
      if (epoch != _sessionEpoch) return;
      _echoesBeingStored.removeAll(echoIds);
      if (!_disposed) _acknowledgeReceivedOps(receivedOps, echoIds);
    }, onError: (Object error) {
      if (epoch == _sessionEpoch) _echoesBeingStored.removeAll(echoIds);
      _onStorageFailure(error);
    }));
    _storeSeq++;
  }

  /// Brings the goal indexes and the goal names index up to date for
  /// [affectedGoalIds] from [state]. A goal missing from [state] leaves them.
  void _updateGoalIndexes(
      Set<String> affectedGoalIds, Map<String, Goal> state) {
    final newIndexValues = <String, Set<String>>{};

    for (final index in _indexers.entries) {
      newIndexValues[index.key] = localStore.getIndexGoalIds(index.key);
    }

    for (final goalId in affectedGoalIds) {
      for (final MapEntry(key: indexKey, value: indexer) in _indexers.entries) {
        final goal = state[goalId];
        // This means that the goal has been removed, likely
        // as a result of an undo.
        if (goal == null) {
          newIndexValues[indexKey]!.remove(goalId);
          continue;
        }

        if (indexer(goal)) {
          newIndexValues[indexKey]!.add(goal.id);
        } else {
          newIndexValues[indexKey]!.remove(goal.id);
        }
      }
    }

    for (final index in newIndexValues.entries) {
      localStore.setIndexGoalIds(index.key, index.value);
    }

    // Update goal names index for affected goals
    for (final goalId in affectedGoalIds) {
      final goal = state[goalId];
      if (goal == null) {
        // Goal has been removed, remove from names index
        _goalNamesIndex.removeWhere((name, id) => id == goalId);
      } else {
        // Goal exists, ensure it's in the names index
        final normalizedText = goal.text.toLowerCase();
        if (normalizedText.isNotEmpty) {
          // Remove any old entries for this goal ID first
          _goalNamesIndex.removeWhere((name, id) => id == goalId);
          // Add current mapping
          _goalNamesIndex[normalizedText] = goalId;
        }
      }
    }
    // Save the updated names index
    if (affectedGoalIds.isNotEmpty) {
      _saveGoalNamesIndex();
    }
  }

  Future<Goal?> loadGoal(String goalId) async {
    _logger?.log('loadGoal', goalId: goalId);
    final totalSw = Stopwatch()..start();

    if (_goalLoadState[goalId] == _GoalLoadState.fullyLoaded) {
      _touch(goalId);
      _perfLog('loadGoal($goalId) TOTAL ${_ms(totalSw)} (cache hit)');
      return stateSubject.value[goalId];
    }

    // Another load's eviction must not drop this goal's base entry between
    // installing it and marking the goal fully loaded.
    _loadingCount[goalId] = (_loadingCount[goalId] ?? 0) + 1;
    var loading = true;
    void unprotect() {
      if (!loading) return;
      loading = false;
      final count = _loadingCount[goalId]!;
      if (count <= 1) {
        _loadingCount.remove(goalId);
      } else {
        _loadingCount[goalId] = count - 1;
      }
    }

    try {
      return await _loadUnloadedGoal(goalId, totalSw, unprotect);
    } finally {
      unprotect();
    }
  }

  Future<Goal?> _loadUnloadedGoal(
      String goalId, Stopwatch totalSw, void Function() unprotect) async {
    final loadOpsSw = Stopwatch()..start();
    var opsToApply = await _loadOpsForGoalAtCurrentBase(goalId);
    // Read after the load: a fold may have moved the base meanwhile.
    final baseStateCursor = _baseStateCursor;
    _perfLog(
        'loadGoal.loadOpsForGoal($goalId) ${_ms(loadOpsSw)} (ops=${opsToApply.length})');

    if (opsToApply.isEmpty) {
      _goalLoadState[goalId] = _GoalLoadState.fullyLoaded;
      _touch(goalId);
      _perfLog('loadGoal($goalId) TOTAL ${_ms(totalSw)} (empty)');
      return null;
    }

    // Ops up through the baseStateCursor are applied to the base state.
    // The rest are working ops that are used to compute the unsynced state.
    // TODO: is it possible for a loadGoal call to have ops that are after the baseStateCursor?
    final (baseOps, workingOps) = opsToApply.partition((op) =>
        baseStateCursor != null &&
        op.hlcTimestamp.comesBeforeOrEquals(baseStateCursor));

    if (baseOps.isNotEmpty) {
      // the goal that we loaded the ops for is the only one that is safe to
      // transfer to the base state.
      final loadedGoal = _computeBaseGoal(goalId, baseOps, opsToApply);
      if (loadedGoal != null) {
        _baseState[goalId] = loadedGoal;
        _loadedSinceEmit.add(goalId);
        _emittedBaseStateOpIds.addAll(baseOps.map((op) => op.id));
      }
    }

    _workingOps.addAll({for (var op in workingOps) op.id: op});

    if (localStore is CachingLocalStore && baseStateCursor != null) {
      (localStore as CachingLocalStore).evictCachedOps(before: baseStateCursor);
    }

    // Loading a goal touches the goal itself plus any parent referenced by
    // its ops (via AddParentLogEntry / SetParentLogEntry / RemoveParentLogEntry
    // in `_evaluateSuperGoals`). Fan out to all of those.
    final affectedIds = await _computeAffectedGoalIds(opsToApply)
      ..add(goalId);
    final newState = _computeAndEmitUnsyncedState(
      'loadGoal',
      affectedGoalIds: affectedIds,
    );
    _goalLoadState[goalId] = _GoalLoadState.fullyLoaded;
    _touch(goalId);
    unprotect();

    _maybeEvict();

    _perfLog('loadGoal($goalId) TOTAL ${_ms(totalSw)}');

    return newState[goalId];
  }

  /// Loads the goal identified by [goalId] (idempotent) and returns a
  /// [GoalRef] that pins it in the resident set until disposed. Use this
  /// for short-lived imperative work that needs a goal to stay loaded for
  /// the duration of a handler (drop targets, keybinding actions, document
  /// computations).
  Future<GoalRef> loadGoalRef(String goalId) async {
    await loadGoal(goalId);
    _pin(goalId);
    return GoalRef._(this, goalId);
  }

  /// Returns a [WatchedGoalSet] that holds one pin per id in [goalIds] and
  /// emits a `Map<String, Goal>` whenever any watched goal changes. Use this
  /// for reactive views (tree, detail panel, search results) that need to
  /// rebuild on per-goal updates without subscribing to the whole resident
  /// set via `stateSubject`.
  WatchedGoalSet watchGoals(Iterable<String> goalIds) {
    return WatchedGoalSet._(this, goalIds);
  }

  Iterable<Op> _reHlcOps(Iterable<Op> ops) {
    List<Op> result = [];
    for (Op op in ops) {
      // Increment first: the current HLC already stamps the newest local op,
      // and a pushed copy must not share an HLC with an op still unsynced.
      final newHlc = _nextHlc();
      result.add(switch (op) {
        DeltaOp() => DeltaOp(
            id: op.id,
            hlcTimestamp: newHlc,
            delta: op.delta,
          ),
        DisableOp() => DisableOp(
            id: op.id,
            hlcTimestamp: newHlc,
            opId: op.opId,
          ),
        EnableOp() => EnableOp(
            id: op.id,
            hlcTimestamp: newHlc,
            opId: op.opId,
          ),
        // Add a default case to handle any other Op types, though ideally this shouldn't be hit.
        _ => throw Exception(
            'Unknown op type encountered in _reHlcOps: \${op.runtimeType}'),
      });
    }

    return result;
  }

  Iterable<Op> _applyEnableAndDisableOps(Iterable<Op> ops) {
    final opMap = <String, Op>{};
    final disabledOpMap = <String, Op>{};
    for (final op
        in ops.sorted((a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp))) {
      opMap[op.id] = op;
      if (op is DisableOp) {
        final opToDisable = opMap[op.opId];
        // if the op that we're disabling is in the list of ops
        // we remove it from the list of ops and add it to the disabledOpMap
        if (opToDisable != null) {
          disabledOpMap[op.opId] = opToDisable;
          opMap.remove(op.opId);
        }
      } else if (op is EnableOp) {
        final opToEnable = disabledOpMap[op.opId];

        if (opToEnable != null) {
          // if the op that we're enabling is in the disabledOpMap, we remove it
          // from the disabledOpMap and add it back to the opMap
          // Key it by its own id, so a later disable finds it and enable ops
          // that share an HLC each keep their own target.
          disabledOpMap.remove(op.opId);
          opMap[opToEnable.id] = opToEnable;
        }
      }
    }
    return opMap.values;
  }

  Future<void> _pull() async {
    if (persistenceService == null) {
      print('[SYNC-DIAG] _pull: skipped (no persistenceService)');
      return;
    }

    LoadOpsResp result;
    String? latestCursor = _pullStartCursor();
    const int batchSize = 4000;
    print('[SYNC-DIAG] _pull: start cursor=$latestCursor');

    try {
      do {
        result = await persistenceService!
            .load(cursor: latestCursor, limit: batchSize);
        print(
            '[SYNC-DIAG] _pull: loaded ${result.ops.length} ops, newCursor=${result.cursor}');

        for (Op op in result.ops) {
          HLC.unpack(op.hlcTimestamp);
          hlc = hlc.receive(HLC.unpack(op.hlcTimestamp), now: _nowMs());
        }

        await _persistOps(result.ops, asBase: true);
        if (result.ops.length >= batchSize) {
          await localStore.settled();
        }
        // Storage stopped: pulling further cannot store anything.
        final storageError = localStore.storageError;
        if (storageError != null) {
          throw StorageFailedException(storageError);
        }

        if (result.cursor != null &&
            (latestCursor == null ||
                result.cursor!.compareTo(latestCursor) > 0)) {
          latestCursor = result.cursor;
        }
      } while (result.ops.length >= batchSize);

      localStore.lastSyncTime = DateTime.now();
      print('[SYNC-DIAG] _pull: end cursor=${localStore.cursor}');
    } catch (e, stackTrace) {
      print('[SYNC-DIAG] _pull: FAILED error=$e');
      print('[SYNC-DIAG] _pull: stack=$stackTrace');
      rethrow;
    }
  }

  /// Where to resume pulling. Starts before the oldest acked op so
  /// a pull after a restart or a missed echo still receives it.
  String? _pullStartCursor() {
    final cursor = localStore.cursor;
    final ackedOpIds = localStore.getAckedOpIds();
    if (cursor == null || ackedOpIds.isEmpty) {
      return cursor;
    }
    final oldest = localStore
        .getUnsyncedOps()
        .where((op) => ackedOpIds.contains(op.id))
        .map((op) => op.hlcTimestamp)
        .minOrNull;
    if (oldest == null || oldest.compareTo(cursor) > 0) {
      return cursor;
    }
    final oldestHlc = HLC.unpack(oldest);
    return HLC(
            timestamp: oldestHlc.timestamp - 1, count: 0, node: oldestHlc.node)
        .pack();
  }

  /// An op is synced once the server sends it back and the store has stored
  /// it, not when a push succeeds. Called by [_storeReceivedOps] once the
  /// store has stored [ops]; [echoIds] are the echoes this batch was first
  /// to store. The store already took stored ops out of the unsynced and
  /// acked ops; this clears any it missed.
  void _acknowledgeReceivedOps(Iterable<Op> ops, Set<String> echoIds) {
    for (final opId in echoIds) {
      _logger?.log('Op received from remote, acknowledged', opId: opId);
    }
    final receivedIds = ops.map((op) => op.id).toSet();
    final unsyncedOps = localStore.getUnsyncedOps().toList();
    if (unsyncedOps.any((op) => receivedIds.contains(op.id))) {
      localStore.setUnsyncedOps(
          unsyncedOps.where((op) => !receivedIds.contains(op.id)));
    }
    final ackedOpIds = localStore.getAckedOpIds();
    if (ackedOpIds.any(receivedIds.contains)) {
      localStore.setAckedOpIds(
          ackedOpIds.difference(receivedIds));
    }
  }

  Future<void> _push() async {
    _logger?.log('_push');
    if (persistenceService == null) {
      print('[SYNC-DIAG] _push: skipped (no persistenceService)');
      return;
    }

    // Ops the server accepted stay unsynced until they are received, but are
    // not pushed again.
    final ackedOpIds = localStore.getAckedOpIds();
    Iterable<Op> sortedUnsyncedOps = localStore
        .getUnsyncedOps()
        .where((op) =>
            !ackedOpIds.contains(op.id) && !_pushingOpIds.contains(op.id))
        .sorted(
          (a, b) => a.hlcTimestamp.compareTo(b.hlcTimestamp),
        );

    print(
        '[SYNC-DIAG] _push: start unsyncedCount=${sortedUnsyncedOps.length} ackedOpIds=${ackedOpIds.length}');

    if (sortedUnsyncedOps.isNotEmpty) {
      final unsyncedOpsBatches = <List<Op>>[];
      for (int i = 0; i < sortedUnsyncedOps.length; i += 1000) {
        unsyncedOpsBatches.add(sortedUnsyncedOps.skip(i).take(1000).toList());
      }
      final pushingOpIds = sortedUnsyncedOps.map((op) => op.id).toSet();
      _pushingOpIds.addAll(pushingOpIds);
      try {
        for (final batch in unsyncedOpsBatches) {
          final mappedOps = _reHlcOps(batch);
          for (final op in mappedOps) {
            _logger?.log('Pushing op to remote', opId: op.id);
          }
          print(
              '[SYNC-DIAG] _push: calling persistenceService.save batchSize=${mappedOps.length}');
          await persistenceService!.save(mappedOps);
          print(
              '[SYNC-DIAG] _push: save resolved successfully for ${mappedOps.length} ops');
          // Keep each op pending, as pushed, until it is received. An op the
          // listener already received is no longer unsynced.
          final pushedOps = {for (final op in mappedOps) op.id: op};
          final unsyncedOps = localStore.getUnsyncedOps().toList();
          final unsyncedIds = unsyncedOps.map((op) => op.id).toSet();
          final ackedIds = pushedOps.keys.where(unsyncedIds.contains);
          for (final opId in ackedIds) {
            _logger?.log('Op pushed to remote, acked', opId: opId);
          }
          // Both writes start from this snapshot before yielding, so no op
          // added or received meanwhile is clobbered. Mark first: if we stop
          // before replacing the ops, the marked originals are still not
          // resent, and the pushed copies sort after them for the pull.
          await Future.wait([
            localStore.setAckedOpIds({
              ...localStore
                  .getAckedOpIds()
                  .where(unsyncedIds.contains),
              ...ackedIds,
            }),
            localStore.setUnsyncedOps(
                unsyncedOps.map((op) => pushedOps[op.id] ?? op)),
          ]);
        }
      } catch (e, stackTrace) {
        print('[SYNC-DIAG] _push: SAVE FAILED error=$e');
        print('[SYNC-DIAG] _push: stack=$stackTrace');
        print('[_push] Save failed: $e');
      } finally {
        _pushingOpIds.removeAll(pushingOpIds);
      }
    }
    print(
        '[SYNC-DIAG] _push: end unsyncedCount=${localStore.getUnsyncedOps().length}');
  }

  /// Pulls, pushes and waits until every pulled op is stored.
  ///
  /// After a storage failure the client re-fetches from the store cursor on
  /// its own; a sync waits for that. While halted (see [syncErrorStream]) a
  /// sync runs one clean re-fetch first, like [retrySync]. Throws a
  /// [StorageFailedException] when that does not store everything.
  Future<void> sync() async {
    if (!_halted) {
      // A failure the client has not heard of yet starts the recovery now.
      final storageError = localStore.storageError;
      if (storageError != null) _onStorageFailure(storageError);
    }
    final recovery = _recovery;
    if (recovery != null) {
      if (!await recovery) {
        throw StorageFailedException(
            _syncErrorSubject.value ?? localStore.storageError);
      }
    } else if (_halted) {
      if (!await retrySync()) {
        throw StorageFailedException(
            _syncErrorSubject.value ?? localStore.storageError);
      }
    }
    for (var round = 0;; round++) {
      try {
        await _syncOnce();
        return;
      } on Object catch (error) {
        var recovery = _recovery;
        if (recovery == null && error is OpDecodeException) {
          recovery = _onDecodeFailure(error);
        }
        if (recovery == null) rethrow;
        // A storage failure during this sync started a recovery.
        if (!await recovery) {
          throw StorageFailedException(
              _syncErrorSubject.value ?? localStore.storageError);
        }
        // Recovered. Run the sync once more so the push happens too.
        if (round >= 1) return;
      }
    }
  }

  Future<void> _syncOnce() async {
    final currentSyncFuture = syncFuture;
    final syncCompleter = Completer<void>();
    syncFuture = syncCompleter.future;
    try {
      await currentSyncFuture;

      if (persistenceService != null) {
        await _pull();

        await _push();

        // sync() is the durability barrier: a restart on this store must start
        // from fully stored local state, so the store cursor may only cover
        // the ops above once they are actually stored and indexed (#42).
        await localStore.settled();
      }

      _computeAndEmitUnsyncedState("sync");
    } finally {
      syncCompleter.complete();
    }
  }

  Future<void> logOut() async {
    // Stops a running recovery; the cleared store starts over.
    _sessionEpoch++;
    _echoesBeingStored.clear();
    _halted = false;
    _heldBatches = null;
    try {
      await localStore.clear();
    } catch (e) {
      print('Failed to clear local store: $e');
    }
    // The cleared store has no quarantine list either.
    _publishQuarantine();
    undoStack.clear();
    redoStack.clear();
    _baseState = {};
    _loadedSinceEmit.clear();
    _pinCount.clear();
    _lastAccessed.clear();
    _goalSubjects.closeAll();
    _goalNamesIndex.clear();
    hlc = HLC(timestamp: _nowMs(), count: 0, node: localStore.clientId);
    _cancelFoldTimers();
    stateSubject.add({});
    syncSubject.add(null);
    if (!_disposed) _syncErrorSubject.add(null);
    syncFuture = Future.value();
  }

  // Goal Names Index Management
  static const String _goalNamesIndexKey = "goalNamesIndex";

  /// Load the goal names index from storage into memory
  Future<void> _loadGoalNamesIndex() async {
    final indexData = await localStore.loadSearchIndex(_goalNamesIndexKey);
    if (indexData != null) {
      try {
        final Map<String, dynamic> parsed = jsonDecode(indexData);
        _goalNamesIndex = parsed.cast<String, String>();
      } catch (e) {
        print('Failed to parse goal names index: $e');
        _goalNamesIndex = {};
      }
    } else {
      _goalNamesIndex = {};
    }
  }

  /// Save the goal names index to storage
  Future<void> _saveGoalNamesIndex() async {
    final indexData = jsonEncode(_goalNamesIndex);

    await localStore.setSearchIndex(_goalNamesIndexKey, indexData);
  }

  /// Search for goals by name using the in-memory index
  List<String> searchGoalsByName(String searchText) {
    if (searchText.isEmpty) {
      return [];
    }

    final normalizedSearch = searchText.toLowerCase();
    final matchingGoalIds = <String>[];

    // Find goals whose names contain the search text
    for (final MapEntry(key: goalName, value: goalId)
        in _goalNamesIndex.entries) {
      if (goalName.contains(normalizedSearch)) {
        matchingGoalIds.add(goalId);
      }
    }

    return matchingGoalIds;
  }
}

/// A reference handle for a single loaded goal. Holding a [GoalRef] pins the
/// goal in [SyncClient]'s resident set; once disposed, the pin is released
/// and the goal becomes a candidate for LRU eviction (Phase D).
///
/// Created by [SyncClient.loadGoalRef]. Disposal is idempotent.
class GoalRef {
  final SyncClient _client;
  final String goalId;
  bool _disposed = false;

  GoalRef._(this._client, this.goalId);

  /// The current value of the goal in the working state, or `null` if the
  /// goal does not (yet) exist. Read-only — does not refresh LRU on access
  /// since the pin itself is the access signal.
  Goal? get goal => _client.stateSubject.value[goalId];

  /// Releases the pin. Safe to call more than once.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _client._unpin(goalId);
  }
}

/// A reactive view over a dynamic set of goal ids. Holds one pin per id in
/// its current set and emits a `Map<String, Goal>` whenever a watched goal
/// changes.
///
/// Created by [SyncClient.watchGoals]. Update the watched ids via [setIds]
/// (bulk replace), [add] (single id), or [remove] (single id). Always
/// [dispose] when done — otherwise the pins leak.
class WatchedGoalSet {
  final SyncClient _client;
  final Set<String> _ids = {};
  final Map<String, StreamSubscription<Goal?>> _subs = {};
  final Map<String, Goal> _current = {};
  final BehaviorSubject<Map<String, Goal>> _output =
      BehaviorSubject.seeded(const {});
  bool _disposed = false;

  WatchedGoalSet._(this._client, Iterable<String> initialIds) {
    setIds(initialIds);
  }

  /// A `Map<String, Goal>` containing only the currently-watched goals.
  /// Goals not yet loaded (or that have no value) are omitted from the map.
  Stream<Map<String, Goal>> get stream => _output.stream;

  /// The live, synchronous snapshot of the currently-watched goals. Unlike a
  /// value cached off [stream] (which lags by a microtask plus any throttle
  /// window), this reflects every mutation that has already been applied to
  /// the watch set — including children adopted during the current
  /// emit. Consumers that render in the same turn as a mutation (e.g. right
  /// after awaiting `modifyGoals`) should read this rather than a stream copy,
  /// and use [stream] only as a rebuild trigger.
  Map<String, Goal> get currentValue => Map<String, Goal>.unmodifiable(_current);

  /// Snapshot of the goal ids this set currently watches.
  Set<String> get watchedIds => Set<String>.unmodifiable(_ids);

  /// Replaces the watched-id set with [newIds]. Pins newly-added ids and
  /// unpins removed ids in a single pass. Calling with the existing set is
  /// a no-op.
  void setIds(Iterable<String> newIds) {
    if (_disposed) return;
    final newSet = newIds.toSet();
    final currentIds = Set<String>.from(_ids);
    final toAdd = newSet.difference(currentIds);
    final toRemove = currentIds.difference(newSet);
    for (final id in toAdd) {
      _addId(id);
    }
    for (final id in toRemove) {
      _removeId(id);
    }
  }

  /// Adds [id] to the watched set. No-op if [id] is already watched.
  void add(String id) {
    if (_disposed || _ids.contains(id)) return;
    _addId(id);
  }

  /// Removes [id] from the watched set. No-op if [id] is not watched.
  void remove(String id) {
    if (_disposed || !_ids.contains(id)) return;
    _removeId(id);
  }

  void _addId(String id) {
    _ids.add(id);
    _client._pin(id);
    final subject = _client._goalSubjects.getOrCreate(
      id,
      () => _client.stateSubject.value[id],
    );
    // Seed `_current` synchronously from the subject's current value so a
    // freshly-added id (in particular, a child adopted mid-emit) is reflected
    // in [currentValue] in the same turn, rather than one microtask later when
    // the subscription below first fires.
    final seed = subject.valueOrNull;
    if (seed != null) {
      _current[id] = seed;
    }
    _subs[id] = subject.listen((goal) {
      if (_disposed) return;
      final previous = _current[id];
      if (goal != null) {
        _current[id] = goal;
      } else {
        _current.remove(id);
      }
      // Reactive adoption: when an already-watched parent gains a child, pull
      // that child into the watch set immediately so consumers render it in
      // the same turn the parent update arrives — no re-traversal / setIds
      // round-trip, no one-frame flash. Scoped to children that newly appear
      // on an update (`previous != null`): we deliberately do NOT adopt the
      // pre-existing children of a goal on its initial load, so watching a
      // collapsed node doesn't drag in its whole child level. The adoption is
      // a transient bridge — the consumer's next setIds reconciles it (and
      // unpins anything it no longer wants).
      if (goal != null && previous != null) {
        final previousChildren = previous.subGoalIds;
        for (final childId in goal.subGoalIds) {
          if (!previousChildren.contains(childId) && !_ids.contains(childId)) {
            _addId(childId);
          }
        }
      }
      _emit();
    });
    // Kick off load if needed; loadGoal is idempotent on fullyLoaded.
    // Fire-and-forget — when the load completes, _emitState fans out to
    // the subject we just registered.
    _client.loadGoal(id);
  }

  void _removeId(String id) {
    _ids.remove(id);
    _subs.remove(id)?.cancel();
    _current.remove(id);
    _client._unpin(id);
    // Close the per-goal subject only if no other watcher (or loadGoalRef)
    // holds a pin on this id.
    if ((_client._pinCount[id] ?? 0) == 0) {
      _client._goalSubjects.close(id);
    }
    if (!_disposed) {
      _emit();
    }
  }

  void _emit() {
    if (_output.isClosed) return;
    _output.add(Map<String, Goal>.from(_current));
  }

  /// Releases every pin held by this set and closes the output stream.
  /// Idempotent.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final ids = List<String>.from(_ids);
    for (final id in ids) {
      _removeId(id);
    }
    await _output.close();
  }
}

/// A clean re-fetch stopped because the client was disposed or logged out.
class _RefetchAborted implements Exception {}
