import 'package:goals_core/model.dart'
    show GoalPath, goalsActedOn, isGoalSelected;
import 'package:test/test.dart';

/// glass_goals#508: a selection holds paths but selects goals.
void main() {
  final list = GoalPath(const ['ui:stack-0', 'p', 'c']);
  final pane = GoalPath(const ['ui:stack-1', 'p', 'c']);
  final other = GoalPath(const ['ui:stack-1', 'p', 'd']);

  test('a goal is selected through any of its rows', () {
    expect(isGoalSelected([pane], list), isTrue);
    expect(isGoalSelected([other], list), isFalse);
    expect(isGoalSelected(const [], list), isFalse);
  });

  test('acting from a selected goal\'s row acts on the selection, from it',
      () {
    expect(goalsActedOn([pane, other], list), [list, other]);
  });

  test('acting from an unselected row acts on that row alone', () {
    expect(goalsActedOn([other], list), [list]);
  });

  test('each goal once, even if the selection names it twice', () {
    expect(goalsActedOn([pane, other, list], other), [pane, other]);
  });
}
