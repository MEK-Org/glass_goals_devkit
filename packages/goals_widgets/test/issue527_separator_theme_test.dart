// glass_goals#527: GoalsTheme.itemSeparatorColor, defaulting to Whisper
// #ECE7DA, colors the resting hairline between goal rows.
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goals_core/model.dart' show GoalPath;
import 'package:goals_core/sync.dart'
    show
        GoalDelta,
        MemoryLocalStore,
        MemoryPersistenceService,
        PriorityLogEntry,
        SyncClient;
import 'package:goals_ui_core/core.dart'
    show
        GoalActionsContext,
        GoalWidgetsContext,
        GoalsTheme,
        expandedGoalsProvider,
        hoverEventStream,
        selectedGoalsProvider,
        textFocusProvider;
import 'package:goals_widgets/goals_widgets.dart' show FlattenedGoalTree;

GoalsTheme theme({Color? itemSeparatorColor}) {
  const c = Color(0xFF000000);
  return itemSeparatorColor == null
      ? GoalsTheme(
          uiUnit: 4,
          primaryColor: const Color(0xFF0C1C60),
          focusedFontStyle: const TextStyle(),
          activeGoalBg: c,
          activeGoalFg: c,
          doneGoalBg: c,
          doneGoalFg: c,
          archivedGoalBg: c,
          archivedGoalFg: c,
          pendingGoalBg: c,
          pendingGoalFg: c,
          toDoGoalBg: c,
          toDoGoalFg: c,
        )
      : GoalsTheme(
          uiUnit: 4,
          primaryColor: const Color(0xFF0C1C60),
          focusedFontStyle: const TextStyle(),
          activeGoalBg: c,
          activeGoalFg: c,
          doneGoalBg: c,
          doneGoalFg: c,
          archivedGoalBg: c,
          archivedGoalFg: c,
          pendingGoalBg: c,
          pendingGoalFg: c,
          toDoGoalBg: c,
          toDoGoalFg: c,
          itemSeparatorColor: itemSeparatorColor,
        );
}

void main() {
  late SyncClient client;
  final t0 = DateTime(2026, 1, 1, 10, 0);

  setUp(() async {
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    expandedGoalsProvider.add([]);
    hoverEventStream.add(null);
    client = SyncClient(
      localStore: MemoryLocalStore(),
      persistenceService: MemoryPersistenceService(),
    );
    await client.init();
    for (final (id, p) in [('a', 1.0), ('b', 2.0)]) {
      await client.modifyGoal(GoalDelta(id: id, text: id.toUpperCase()));
      await client.modifyGoal(GoalDelta(
          id: id,
          logEntry:
              PriorityLogEntry(id: 'p-$id', creationTime: t0, priority: p)));
    }
  });

  tearDown(() => client.dispose());

  Future<List<Color>> separatorColors(
      WidgetTester tester, GoalsTheme goalsTheme) async {
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(extensions: [goalsTheme]),
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          child: GoalActionsContext.empty(
            child: FlattenedGoalTree(
              rootGoalPaths: [GoalPath(const ['a']), GoalPath(const ['b'])],
              hoverActionsBuilder: (_) => const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final sep = find.byKey(ValueKey('separator:${GoalPath(const ['b'])}'));
    return [
      for (final e in find
          .descendant(of: sep, matching: find.byType(ColoredBox))
          .evaluate())
        if ((e.renderObject! as RenderBox).size.height == 1)
          (e.widget as ColoredBox).color,
    ];
  }

  test('defaults to Whisper and survives copyWith and lerp', () {
    final base = theme();
    expect(base.itemSeparatorColor, const Color(0xFFECE7DA));
    final copied = base.copyWith() as GoalsTheme;
    expect(copied.itemSeparatorColor, const Color(0xFFECE7DA));
    final changed = base.copyWith(itemSeparatorColor: const Color(0xFF112233))
        as GoalsTheme;
    expect(changed.itemSeparatorColor, const Color(0xFF112233));
    final lerped = base.lerp(changed, 1) as GoalsTheme;
    expect(lerped.itemSeparatorColor, const Color(0xFF112233));
  });

  testWidgets('the hairline uses the theme default', (tester) async {
    expect(await separatorColors(tester, theme()), [const Color(0xFFECE7DA)]);
  });

  testWidgets('the hairline uses a custom itemSeparatorColor', (tester) async {
    expect(
        await separatorColors(
            tester, theme(itemSeparatorColor: const Color(0xFF112233))),
        [const Color(0xFF112233)]);
  });
}
