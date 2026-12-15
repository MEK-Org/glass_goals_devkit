import 'package:goals_types/goals_types.dart'
    show DeltaOp, DisableOp, EnableOp, Op;

/// Where an op in a goal's op history currently lives on this client.
enum OpHistorySyncState {
  /// In the local store, indexed against the goal.
  stored,

  /// Made on this client and not yet stored as synced: still in the
  /// unsynced-ops list, waiting for its push or its echo.
  unsynced,

  /// Received from the server and held in memory as a working op, but not
  /// yet in the local store's index for the goal.
  working,
}

/// One op in [SyncClient.loadOpHistoryForGoal]: a debug view of every op the
/// client knows touches a goal, including undone edits and the
/// [DisableOp]/[EnableOp] ops that undo and redo them.
class OpHistoryEntry {
  final Op op;

  /// The goal the op's delta (or, for a disable or enable, its target's
  /// delta) is about. It can differ from the goal whose history this is: a
  /// child's parent ops are indexed against the parent too. Null when the
  /// target of a disable or enable could not be found.
  final String? subjectGoalId;

  /// For a [DeltaOp], whether it currently takes effect (false once a
  /// [DisableOp] undoes it and no later [EnableOp] redoes it). Null for
  /// disable and enable ops.
  final bool? inEffect;

  /// For a [DeltaOp] with a text log entry, the entry's text. Stored ops
  /// keep it in the strings store, so it is loaded from there.
  final String? entryText;

  final OpHistorySyncState syncState;

  const OpHistoryEntry({
    required this.op,
    required this.subjectGoalId,
    required this.inEffect,
    required this.entryText,
    required this.syncState,
  });

  /// The id of the op a [DisableOp] or [EnableOp] targets; null for a
  /// [DeltaOp].
  String? get targetOpId => switch (op) {
        DisableOp(opId: final opId) || EnableOp(opId: final opId) => opId,
        _ => null,
      };

  @override
  String toString() {
    final parts = <String>[
      op.hlcTimestamp,
      op.id,
      switch (op) {
        DisableOp(opId: final opId) => 'undo of $opId',
        EnableOp(opId: final opId) => 'redo of $opId',
        _ => (inEffect ?? true) ? 'in effect' : 'disabled',
      },
      if (syncState != OpHistorySyncState.stored) syncState.name,
      if (subjectGoalId != null) 'goal $subjectGoalId',
    ];
    return parts.join('  ');
  }
}
