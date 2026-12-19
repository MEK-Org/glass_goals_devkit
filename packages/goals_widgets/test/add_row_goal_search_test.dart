import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goals_core/model.dart' show GoalPath;
import 'package:goals_core/sync.dart'
    show GoalDelta, MemoryLocalStore, MemoryPersistenceService, SyncClient;
import 'package:goals_ui_core/core.dart'
    show
        AddGoalSearchRequest,
        AddGoalSubmission,
        GoalActionsContext,
        GoalWidgetsContext,
        hasMouseProvider,
        textFocusProvider;
import 'package:goals_widgets/src/add_subgoal_item.dart';
import 'package:goals_widgets/src/flattened_goal_tree.dart'
    show getChildIndexPathPart;

/// `#` at the start of an add-goal row opens the app's existing-goal list
/// under the field (glass_goals#505).
void main() {
  late SyncClient client;
  final added = <String>[];
  final picks = <String>[];
  final queries = <String>[];
  AddGoalSearchRequest? request;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    added.clear();
    picks.clear();
    queries.clear();
    request = null;
    textFocusProvider.add(null);
    hasMouseProvider.add(true);
    client = SyncClient(
      localStore: MemoryLocalStore(),
      persistenceService: MemoryPersistenceService(),
    );
    await client.init();
    await client.modifyGoal(GoalDelta(id: 'parent', text: 'Parent'));
  });

  tearDown(() {
    textFocusProvider.add(null);
    client.dispose();
  });

  Widget search(BuildContext context, AddGoalSearchRequest r) {
    request = r;
    // What the app's list builds: a Focus parented to the field.
    return Focus(
      focusNode: r.popupFocusNode,
      parentNode: r.fieldFocusNode,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.enter) {
          picks.add(r.query.value);
          r.onPicked();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          r.onClose();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: StreamBuilder<String>(
        stream: r.query,
        builder: (context, snapshot) =>
            Text('results for "${snapshot.data ?? ''}"', key: const ValueKey('list')),
      ),
    );
  }

  Widget row(GoalPath path, {bool withSearch = true}) => MaterialApp(
        home: Scaffold(
          body: GoalWidgetsContext(
            syncClient: client,
            addGoalSearchBuilder: withSearch ? search : null,
            child: GoalActionsContext.empty(child: Builder(builder: (context) {
              return GoalActionsContext.overrideWith(
                context,
                onAddGoal: (parentPath, text, {slice, pathBefore, pathAfter}) {
                  added.add(text);
                  return AddGoalSubmission(
                      goalId: 'new-${added.length}',
                      completion: Future.value());
                },
                child: Column(children: [
                  AddSubgoalItemWidget(path: path),
                  const SizedBox(
                      key: ValueKey('elsewhere'), width: 300, height: 300),
                ]),
              );
            })),
          ),
        ),
      );

  Future<void> startEditing(WidgetTester tester, GoalPath path) async {
    textFocusProvider.add(path);
    await tester.pump();
    await tester.pump();
    await tester.pump(Duration.zero);
  }

  Future<void> type(WidgetTester tester, String text) async {
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      await tester.sendKeyEvent(
          char == '#'
              ? LogicalKeyboardKey.digit3
              : char == ' '
                  ? LogicalKeyboardKey.space
                  : LogicalKeyboardKey.keyA,
          character: char);
    }
    await tester.pump();
    await tester.pump();
  }

  final underParent = GoalPath(['parent', getChildIndexPathPart(-1)]);

  testWidgets('# opens the list, Enter picks and adds no goal named #…',
      (tester) async {
    await tester.pumpWidget(row(underParent));
    await startEditing(tester, underParent);
    expect(find.byKey(const ValueKey('list')), findsNothing);

    await type(tester, '#');
    expect(find.text('results for ""'), findsOneWidget);
    expect(request!.parentPath, GoalPath(const ['parent']));
    expect(request!.popupFocusNode.hasPrimaryFocus, isTrue);

    await type(tester, 'ab c');
    expect(find.text('results for "ab c"'), findsOneWidget,
        reason: 'typing reaches the field while the list has the keys');

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump();
    expect(picks, ['ab c']);
    expect(added, isEmpty);
    expect(find.byKey(const ValueKey('list')), findsNothing);
    // The row is ready for the next goal.
    expect(request!.fieldFocusNode.hasPrimaryFocus, isTrue);
    await type(tester, 'next');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(added, ['next']);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Escape closes the list and keeps the text; # later is a letter',
      (tester) async {
    await tester.pumpWidget(row(underParent));
    await startEditing(tester, underParent);
    await type(tester, '#ab');
    expect(find.byKey(const ValueKey('list')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('list')), findsNothing);
    await type(tester, 'c');
    expect(find.byKey(const ValueKey('list')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(added, ['#abc']);

    await type(tester, 'a#b');
    expect(find.byKey(const ValueKey('list')), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('clicking away from an open list adds nothing', (tester) async {
    await tester.pumpWidget(row(underParent));
    await startEditing(tester, underParent);
    await type(tester, '#ab');
    await tester.tap(find.byKey(const ValueKey('list')));
    await tester.pump();
    expect(find.byKey(const ValueKey('list')), findsOneWidget,
        reason: 'a press on the list is not a click away');
    await tester.tap(find.byKey(const ValueKey('elsewhere')),
        warnIfMissed: false);
    await tester.pump();
    await tester.pump();
    expect(added, isEmpty);
    expect(find.byKey(const ValueKey('list')), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('without a parent goal or a builder, # is an ordinary character',
      (tester) async {
    final topLevel = GoalPath([getChildIndexPathPart(-1)]);
    await tester.pumpWidget(row(topLevel));
    await startEditing(tester, topLevel);
    await type(tester, '#ab');
    expect(find.byKey(const ValueKey('list')), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(added, ['#ab']);

    await tester.pumpWidget(row(underParent, withSearch: false));
    await startEditing(tester, underParent);
    await type(tester, '#cd');
    expect(find.byKey(const ValueKey('list')), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });
}
