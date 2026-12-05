import 'model.dart' show GoalPath;

/// Whether the goal at [path] is in [selection].
///
/// A selection holds paths, but it selects goals: the same goal can be shown
/// (and selected) through rows under different paths, such as in another
/// pane or nested elsewhere. Everything that reads the selection compares by
/// goal id through this check or [goalsActedOn], so what is highlighted is
/// what an operation acts on (glass_goals#508).
bool isGoalSelected(Iterable<GoalPath> selection, GoalPath path) =>
    selection.any((selected) => selected.goalId == path.goalId);

/// The goals an operation started from the row at [path] acts on, each once.
///
/// When that row's goal is selected, this is the whole selection, in order,
/// with [path] standing for its own goal (the row the user acted from).
/// Otherwise it is just [path].
List<GoalPath> goalsActedOn(Iterable<GoalPath> selection, GoalPath path) {
  if (!isGoalSelected(selection, path)) return [path];
  final seen = <String>{};
  return [
    for (final selected in selection)
      if (seen.add(selected.goalId))
        selected.goalId == path.goalId ? path : selected,
  ];
}
