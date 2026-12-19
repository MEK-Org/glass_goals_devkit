import 'package:goals_types/goals_types.dart' show Op;
import 'package:hlc/hlc.dart';

import 'persistence_service.dart';

// Server rules allow 60 seconds for late writes, plus 30 for clock skew.
const lateArrivalWindow = Duration(seconds: 90);

/// Sorts before every real operation in the boundary millisecond.
String historyBoundary(DateTime start, Duration window) => HLC(
      timestamp: start.subtract(window).millisecondsSinceEpoch,
      count: 0,
      node: '',
    ).pack();

typedef HistoryPage = ({List<Op> ops, String checkpoint});

/// Only [checkpoint] may reach disk. The page position is exclusive and
/// exists only for this scan, even if fetching takes longer than the window.
Stream<HistoryPage> historyPages(
  PersistenceService service, {
  required DateTime start,
  String? after,
  int pageSize = 4000,
}) async* {
  if (pageSize <= 0) throw ArgumentError.value(pageSize, 'pageSize');
  final fence = historyBoundary(start, lateArrivalWindow);
  var position = after;
  if (position != null && position.compareTo(fence) > 0) {
    position = fence;
  }
  while (true) {
    final page = await service.load(cursor: position, limit: pageSize);
    if (page.ops.isEmpty) return;
    final next = page.cursor;
    var previous = position;
    for (final op in page.ops) {
      if (previous != null && op.hlcTimestamp.compareTo(previous) <= 0) {
        throw StateError('History did not advance past $previous');
      }
      previous = op.hlcTimestamp;
    }
    if (next == null || next != previous) {
      throw StateError('Page cursor must match last HLC');
    }
    yield (ops: page.ops, checkpoint: next.compareTo(fence) > 0 ? fence : next);
    if (page.ops.length < pageSize) return;
    position = next;
  }
}
