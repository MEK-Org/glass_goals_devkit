// glass_goals#520: dropping on the separator after the last child of an
// expanded parent, and the separator's drop indicator.
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goals_core/model.dart'
    show GoalPath, computeDropGoalEffects, getGoalPriority;
import 'package:goals_core/sync.dart'
    show
        AddParentLogEntry,
        GoalDelta,
        MemoryLocalStore,
        MemoryPersistenceService,
        PriorityLogEntry,
        SyncClient;
import 'package:goals_ui_core/core.dart'
    show
        DragEventType,
        GoalActionsContext,
        GoalWidgetsContext,
        dragEventProvider,
        expandedGoalsProvider,
        hasMouseProvider,
        hoverEventStream,
        selectedGoalsProvider,
        textFocusProvider;
import 'package:goals_widgets/goals_widgets.dart'
    show FlattenedGoalTree, GoalSeparator;

typedef DropHandler = void Function(
  GoalPath source, {
  GoalPath? dropPath,
  GoalPath? prevDropPath,
  GoalPath? nextDropPath,
  bool isAdditive,
});

void main() {
  late SyncClient client;
  final t0 = DateTime(2026, 1, 1, 10, 0);

  setUp(() async {
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    expandedGoalsProvider.add([]);
    hoverEventStream.add(null);
    hasMouseProvider.add(true);
    dragEventProvider.add(DragEventType.none);

    client = SyncClient(
      localStore: MemoryLocalStore(),
      persistenceService: MemoryPersistenceService(),
    );
    await client.init();
  });

  tearDown(() async {
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    expandedGoalsProvider.add([]);
    hoverEventStream.add(null);
    dragEventProvider.add(DragEventType.none);
    client.dispose();
  });

  Future<void> addGoal(String id, double priority, {String? parent}) async {
    await client.modifyGoal(GoalDelta(
      id: id,
      text: id.toUpperCase(),
      logEntry: parent == null
          ? null
          : AddParentLogEntry(
              id: 'edge-$parent-$id', parentId: parent, creationTime: t0),
    ));
    await client.modifyGoal(GoalDelta(
      id: id,
      logEntry:
          PriorityLogEntry(id: 'p-$id', creationTime: t0, priority: priority),
    ));
  }

  /// The drop handler the app uses: compute the effects and apply them.
  void productionDrop(
    GoalPath source, {
    GoalPath? dropPath,
    GoalPath? prevDropPath,
    GoalPath? nextDropPath,
    bool isAdditive = false,
  }) {
    final deltas = computeDropGoalEffects(
      client.stateSubject.value,
      source,
      dropPath: dropPath,
      prevDropPath: prevDropPath,
      nextDropPath: nextDropPath,
      isAdditive: isAdditive,
    );
    if (deltas.isNotEmpty) {
      client.modifyGoals(deltas);
    }
  }

  Future<void> pumpTree(
    WidgetTester tester,
    List<String> roots, {
    bool showAddGoal = true,
    DropHandler? onDrop,
  }) async {
    final handler = onDrop ?? productionDrop;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          child: GoalActionsContext.empty(
            child: Builder(
              builder: (context) => GoalActionsContext.overrideWith(
                context,
                onDropGoal: (source,
                        {dropPath,
                        prevDropPath,
                        nextDropPath,
                        bool isAdditive = false}) =>
                    handler(source,
                        dropPath: dropPath,
                        prevDropPath: prevDropPath,
                        nextDropPath: nextDropPath,
                        isAdditive: isAdditive),
                child: FlattenedGoalTree(
                  showAddGoal: showAddGoal,
                  rootGoalPaths: [for (final id in roots) GoalPath([id])],
                  hoverActionsBuilder: (_) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Finder separator(List<String> nextPath) =>
      find.byKey(ValueKey('separator:${GoalPath(nextPath)}'));

  const lastSeparator = ValueKey('separator:last');

  Finder indicatorIn(Finder sep) => find.descendant(
        of: sep,
        matching: find.byWidgetPredicate((w) =>
            w is Container &&
            w.constraints == const BoxConstraints.tightFor(height: 2)),
      );

  bool indicatorShown(WidgetTester tester, Finder sep) =>
      tester.widget<Container>(indicatorIn(sep)).color != Colors.transparent;

  double indicatorIndent(WidgetTester tester, Finder sep) =>
      tester.getTopLeft(indicatorIn(sep)).dx - tester.getTopLeft(sep).dx;

  // Default theme: uiUnit is 4, so a separator is 8 high, its upper drop
  // region is y 0-4 and its lower one y 4-8, and one indent level is 16.
  Offset upperHalf(WidgetTester tester, Finder sep, {double? dx}) =>
      tester.getTopLeft(sep) +
      Offset(dx ?? tester.getSize(sep).width / 2, 1);

  Offset lowerHalf(WidgetTester tester, Finder sep, {double? dx}) =>
      tester.getTopLeft(sep) +
      Offset(dx ?? tester.getSize(sep).width / 2, 7);

  Future<TestGesture> startDrag(WidgetTester tester, String text) async {
    final gesture = await tester.startGesture(tester.getCenter(find.text(text)));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    return gesture;
  }

  Future<void> finishDrop(WidgetTester tester, TestGesture gesture) async {
    await gesture.up();
    await tester.pump();
    await tester.pumpAndSettle();
  }

  double priorityOf(String id) =>
      getGoalPriority(client.stateSubject.value, GoalPath([id]))!;

  Set<String> parentsOf(String id) =>
      client.stateSubject.value[id]!.superGoalRelationships.keys.toSet();

  void expectNoIndicatorShown(WidgetTester tester) {
    for (final element in find.byType(GoalSeparator).evaluate()) {
      final sep = find.byWidget(element.widget);
      expect(indicatorShown(tester, sep), isFalse,
          reason: 'drop indicator still shown on ${element.widget.key}');
    }
  }

  // r1 (10) expanded: c1 (100), c2 (200); r2 (20); r3 (30) expanded: d (5).
  Future<void> seedTree() async {
    await addGoal('r1', 10);
    await addGoal('c1', 100, parent: 'r1');
    await addGoal('c2', 200, parent: 'r1');
    await addGoal('r2', 20);
    await addGoal('r3', 30);
    await addGoal('d', 5, parent: 'r3');
    expandedGoalsProvider.add([
      GoalPath(const ['r1']),
      GoalPath(const ['r3']),
    ]);
  }

  group('upper half after the last child of an expanded parent', () {
    testWidgets('moves the goal to the end of that parent and clears the indicator',
        (tester) async {
      await seedTree();
      await pumpTree(tester, ['r1', 'r2', 'r3']);

      final gesture = await startDrag(tester, 'D');
      await gesture.moveTo(upperHalf(tester, separator(['r2'])));
      await tester.pump();
      expect(indicatorShown(tester, separator(['r2'])), isTrue);
      await finishDrop(tester, gesture);

      expect(tester.takeException(), isNull);
      expect(parentsOf('d'), {'r1'});
      expect(priorityOf('d'), greaterThan(200.0),
          reason: 'D must sort after C2, the last child of R1');
      expectNoIndicatorShown(tester);
    });

    testWidgets('with Alt adds the parent and keeps the old one',
        (tester) async {
      await seedTree();
      await pumpTree(tester, ['r1', 'r2', 'r3']);

      final gesture = await startDrag(tester, 'D');
      await gesture.moveTo(upperHalf(tester, separator(['r2'])));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();
      await finishDrop(tester, gesture);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(parentsOf('d'), {'r1', 'r3'});
      expect(priorityOf('d'), greaterThan(200.0));
      expectNoIndicatorShown(tester);
    });

    testWidgets('after a nested last child appends under that child\'s parent',
        (tester) async {
      await seedTree();
      await addGoal('g', 300, parent: 'c2');
      expandedGoalsProvider.add([
        GoalPath(const ['r1']),
        GoalPath(const ['r1', 'c2']),
        GoalPath(const ['r3']),
      ]);
      await pumpTree(tester, ['r1', 'r2', 'r3']);

      final gesture = await startDrag(tester, 'D');
      await gesture.moveTo(upperHalf(tester, separator(['r2'])));
      await tester.pump();
      expect(indicatorIndent(tester, separator(['r2'])), 3 * 16.0,
          reason: 'the indicator lines up with G, three levels deep');
      await finishDrop(tester, gesture);

      expect(tester.takeException(), isNull);
      expect(parentsOf('d'), {'c2'});
      expect(priorityOf('d'), greaterThan(300.0));
    });

    testWidgets('keeps the hit target under a pointer left of the indent',
        (tester) async {
      await seedTree();
      await pumpTree(tester, ['r1', 'r2', 'r3']);

      final gesture = await startDrag(tester, 'D');
      // The indicator indents 32 (two levels); the pointer stays near x 8.
      for (final dx in [8.0, 9.0, 8.0, 10.0]) {
        await gesture.moveTo(upperHalf(tester, separator(['r2']), dx: dx));
        await tester.pump();
        expect(indicatorShown(tester, separator(['r2'])), isTrue,
            reason: 'indicator must stay on with the pointer at x $dx');
        expect(indicatorIndent(tester, separator(['r2'])), 2 * 16.0);
      }
      await finishDrop(tester, gesture);

      expect(parentsOf('d'), {'r1'});
    });
  });

  group('lower half after an expanded parent', () {
    testWidgets('drops between that parent and its next sibling even when the child sorts later',
        (tester) async {
      await seedTree();
      // C2 sorts after R2 by value, 300 > 20.
      await client.modifyGoal(GoalDelta(
        id: 'c2',
        logEntry: PriorityLogEntry(
            id: 'p-c2-late',
            creationTime: t0.add(const Duration(minutes: 1)),
            priority: 300),
      ));
      await pumpTree(tester, ['r1', 'r2', 'r3']);

      final gesture = await startDrag(tester, 'D');
      await gesture.moveTo(lowerHalf(tester, separator(['r2'])));
      await tester.pump();
      expect(indicatorIndent(tester, separator(['r2'])), 16.0);
      await finishDrop(tester, gesture);

      expect(tester.takeException(), isNull);
      expect(parentsOf('d'), isEmpty);
      expect(priorityOf('d'), greaterThan(10.0), reason: 'after R1');
      expect(priorityOf('d'), lessThan(20.0), reason: 'before R2');
      expectNoIndicatorShown(tester);
    });
  });

  group('drop indicator', () {
    testWidgets('clears when the drop callback throws', (tester) async {
      await seedTree();
      await pumpTree(tester, ['r1', 'r2', 'r3'],
          onDrop: (source,
                  {dropPath,
                  prevDropPath,
                  nextDropPath,
                  bool isAdditive = false}) =>
              throw StateError('drop failed'));

      final gesture = await startDrag(tester, 'D');
      await gesture.moveTo(upperHalf(tester, separator(['r1', 'c2'])));
      await tester.pump();
      expect(indicatorShown(tester, separator(['r1', 'c2'])), isTrue);
      await gesture.up();
      await tester.pump();

      expect(tester.takeException(), isA<StateError>());
      await tester.pumpAndSettle();
      expectNoIndicatorShown(tester);
    });

    testWidgets('follows the pointer straight between the upper and lower halves',
        (tester) async {
      await seedTree();
      await pumpTree(tester, ['r1', 'r2', 'r3']);
      final sep = separator(['r2']);

      final gesture = await startDrag(tester, 'D');
      await gesture.moveTo(upperHalf(tester, sep));
      await tester.pump();
      expect(indicatorIndent(tester, sep), 2 * 16.0,
          reason: 'upper half: inside R1, after C2');

      await gesture.moveTo(lowerHalf(tester, sep));
      await tester.pump();
      expect(indicatorShown(tester, sep), isTrue);
      expect(indicatorIndent(tester, sep), 16.0,
          reason: 'lower half: a root sibling before R2');

      await gesture.moveTo(upperHalf(tester, sep));
      await tester.pump();
      expect(indicatorIndent(tester, sep), 2 * 16.0);

      await gesture.moveTo(const Offset(400, 590));
      await tester.pump();
      await finishDrop(tester, gesture);
      expectNoIndicatorShown(tester);
    });
  });

  group('trailing separator with showAddGoal: false', () {
    // r0 (5) expanded: d (5); r1 (10) expanded: c1 (100), c2 (200).
    Future<void> seedTrailing() async {
      await addGoal('r0', 5);
      await addGoal('d', 5, parent: 'r0');
      await addGoal('r1', 10);
      await addGoal('c1', 100, parent: 'r1');
      await addGoal('c2', 200, parent: 'r1');
      expandedGoalsProvider.add([
        GoalPath(const ['r0']),
        GoalPath(const ['r1']),
      ]);
    }

    testWidgets('upper half appends after the last child of the expanded last parent',
        (tester) async {
      await seedTrailing();
      await pumpTree(tester, ['r0', 'r1'], showAddGoal: false);

      final gesture = await startDrag(tester, 'D');
      await gesture.moveTo(upperHalf(tester, find.byKey(lastSeparator)));
      await tester.pump();
      expect(indicatorShown(tester, find.byKey(lastSeparator)), isTrue);
      await finishDrop(tester, gesture);

      expect(tester.takeException(), isNull);
      expect(parentsOf('d'), {'r1'});
      expect(priorityOf('d'), greaterThan(200.0));
      expectNoIndicatorShown(tester);
    });

    testWidgets('lower half appends at the end of the list',
        (tester) async {
      await seedTrailing();
      await pumpTree(tester, ['r0', 'r1'], showAddGoal: false);

      final gesture = await startDrag(tester, 'D');
      await gesture.moveTo(lowerHalf(tester, find.byKey(lastSeparator)));
      await tester.pump();
      await finishDrop(tester, gesture);

      expect(tester.takeException(), isNull);
      expect(parentsOf('d'), isEmpty);
      expect(priorityOf('d'), greaterThan(10.0),
          reason: 'D must sort after R1, the last root goal');
      expectNoIndicatorShown(tester);
    });
  });
}
