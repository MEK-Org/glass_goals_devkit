// Regression tests for MEK-Org/glass_goals#508: ctrl/cmd-click multi-selection
// not always highlighted.
import 'package:flutter/gestures.dart' show kPrimaryMouseButton, PointerDeviceKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:goals_core/model.dart' show GoalPath;
import 'package:goals_core/sync.dart'
    show GoalDelta, MemoryLocalStore, MemoryPersistenceService, SyncClient;
import 'package:goals_ui_core/core.dart'
    show
        GoalActionsContext,
        GoalWidgetsContext,
        GoalsTheme,
        hasMouseProvider,
        selectedGoalsProvider,
        textFocusProvider;
import 'package:goals_widgets/src/goal_item.dart';
import 'package:goals_widgets/src/goal_name_field.dart';

void main() {
  late SyncClient client;

  ThemeData selectionTheme() {
    return ThemeData(
      textTheme: const TextTheme(
        bodyLarge: TextStyle(fontWeight: FontWeight.normal),
      ),
      extensions: [
        GoalsTheme(
          uiUnit: 4,
          primaryColor: Colors.black,
          focusedFontStyle: const TextStyle(fontWeight: FontWeight.bold),
          activeGoalBg: Colors.white,
          activeGoalFg: Colors.black,
          doneGoalBg: Colors.white,
          doneGoalFg: Colors.black,
          archivedGoalBg: Colors.white,
          archivedGoalFg: Colors.black,
          pendingGoalBg: Colors.white,
          pendingGoalFg: Colors.black,
          toDoGoalBg: Colors.white,
          toDoGoalFg: Colors.black,
        ),
      ],
    );
  }

  setUp(() async {
    textFocusProvider.add(null);
    hasMouseProvider.add(true);
    selectedGoalsProvider.add([]);
    client = SyncClient(
      localStore: MemoryLocalStore(),
      persistenceService: MemoryPersistenceService(),
    );
    await client.init();
    await client.modifyGoal(GoalDelta(id: 'g1', text: 'Goal One'));
  });

  tearDown(() {
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    client.dispose();
  });

  Widget harness({
    required GoalPath path,
    void Function(GoalPath path)? onFocused,
  }) {
    return MaterialApp(
      theme: selectionTheme(),
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          child: GoalActionsContext.empty(
            child: Builder(
              builder: (context) => GoalActionsContext.overrideWith(
                context,
                onFocused: (path, {bool? inPlace}) => onFocused?.call(path),
                child: GoalItemWidget(
                  path: path,
                  hasRenderableChildren: false,
                  hoverActionsBuilder: (_) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> heldClick(WidgetTester tester, Finder finder) async {
    final gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kPrimaryMouseButton,
    );
    await gesture.addPointer(location: tester.getCenter(finder));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.down(tester.getCenter(finder));
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await gesture.removePointer();
    await tester.pump();
    await tester.pump(Duration.zero);
    await tester.pump();
  }

  for (final modifier in [
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.metaLeft,
  ]) {
    final label = modifier == LogicalKeyboardKey.metaLeft ? 'cmd' : 'ctrl';

    testWidgets(
        '$label-click on the goal name selects the row instead of editing it',
        (tester) async {
      final path = GoalPath(const ['root', 'g1']);
      final focused = <GoalPath>[];
      await tester.pumpWidget(harness(path: path, onFocused: focused.add));
      await tester.pump();

      await tester.sendKeyDownEvent(modifier);
      await heldClick(tester, find.text('Goal One'));
      await tester.sendKeyUpEvent(modifier);
      await tester.pump();

      expect(find.byType(GoalNameField), findsNothing,
          reason: 'A modified click is a selection gesture, not an edit.');
      expect(focused, [path],
          reason: 'The name must route the click like the rest of the row.');
    });
  }

  testWidgets('a plain click on the goal name still starts editing',
      (tester) async {
    final path = GoalPath(const ['root', 'g1']);
    final focused = <GoalPath>[];
    await tester.pumpWidget(harness(path: path, onFocused: focused.add));
    await tester.pump();

    await heldClick(tester, find.text('Goal One'));

    expect(find.byType(GoalNameField), findsOneWidget);
    expect(focused, isEmpty);
  });

  testWidgets(
      'a goal selected through another row is highlighted on this row too',
      (tester) async {
    // The same goal rendered under a different parent (another pane, or a
    // nested occurrence) must show the selection, because multi-goal
    // operations act on the selected goal ids.
    selectedGoalsProvider.add([
      GoalPath(const ['other-pane', 'parent', 'g1'])
    ]);
    await tester.pumpWidget(harness(path: GoalPath(const ['root', 'g1'])));
    await tester.pump();
    await tester.pump();

    expect(tester.widget<Text>(find.text('Goal One')).style!.fontWeight,
        FontWeight.bold);

    selectedGoalsProvider.add([
      GoalPath(const ['other-pane', 'parent', 'g2'])
    ]);
    await tester.pump();
    await tester.pump();

    expect(tester.widget<Text>(find.text('Goal One')).style!.fontWeight,
        FontWeight.normal);
  });
}
