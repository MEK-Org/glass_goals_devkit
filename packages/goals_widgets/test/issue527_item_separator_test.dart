// glass_goals#527: a resting 1px "Whisper" hairline between goal rows, inset
// 16 on the right and 16 + 16 * sepDepth on the left, where active hover,
// drag and shift-select indicators still take its place.
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goals_core/model.dart' show GoalPath;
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

const whisper = Color(0xFFECE7DA);

// Default theme: uiUnit is 4, so a separator is 8 high and one inset step is
// 16.
const unit = 4.0;
const step = 4 * unit;

typedef DropCall = ({
  GoalPath source,
  GoalPath? prevDropPath,
  GoalPath? nextDropPath,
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

  // Rows, with depth:
  //   R1 0, C1 1, G1 2, G2 2, C2 1, R2 0, [Add goal] 0 (when shown).
  Future<void> seedTree() async {
    await addGoal('r1', 10);
    await addGoal('c1', 100, parent: 'r1');
    await addGoal('g1', 1, parent: 'c1');
    await addGoal('g2', 2, parent: 'c1');
    await addGoal('c2', 200, parent: 'r1');
    await addGoal('r2', 20);
    expandedGoalsProvider.add([
      GoalPath(const ['r1']),
      GoalPath(const ['r1', 'c1']),
    ]);
  }

  final drops = <DropCall>[];

  Future<void> pumpTree(WidgetTester tester,
      {bool showAddGoal = true, bool settle = true}) async {
    drops.clear();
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
                    drops.add((
                  source: source,
                  prevDropPath: prevDropPath,
                  nextDropPath: nextDropPath,
                )),
                child: FlattenedGoalTree(
                  showAddGoal: showAddGoal,
                  rootGoalPaths: [GoalPath(const ['r1']), GoalPath(const ['r2'])],
                  hoverActionsBuilder: (_) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      // A focused add-goal row blinks its caret, so the tree never settles;
      // pump fixed frames instead.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
  }

  Finder separator(List<String> nextPath) =>
      find.byKey(ValueKey('separator:${GoalPath(nextPath)}'));

  final addGoalSeparator = separator(const ['childIndex:-1']);
  final lastSeparator = find.byKey(const ValueKey('separator:last'));

  /// Global rects of the boxes painted in [color] inside [sep].
  List<Rect> paintedIn(WidgetTester tester, Finder sep, Color color) => [
        for (final element in find
            .descendant(of: sep, matching: find.byType(ColoredBox))
            .evaluate())
          if ((element.widget as ColoredBox).color == color)
            (element.renderObject! as RenderBox).localToGlobal(Offset.zero) &
                (element.renderObject! as RenderBox).size,
      ];

  Color dark(WidgetTester tester) =>
      Theme.of(tester.element(find.byType(FlattenedGoalTree)))
          .colorScheme
          .onSurface;

  /// The separator shows exactly one resting hairline: 1px, Whisper, its top
  /// on the whole pixel 4 into the 8px slot, inset 16 on the right and
  /// 16 + 16 * [depth] on the left.
  void expectResting(WidgetTester tester, Finder sep, int depth,
      {String? reason}) {
    final slot = tester.getRect(sep);
    expect(slot.height, 2 * unit, reason: 'slot height must stay 8');
    final lines = paintedIn(tester, sep, whisper);
    expect(lines, hasLength(1),
        reason: '${reason ?? sep.describeMatch(Plurality.one)}: '
            'one resting Whisper hairline');
    final line = lines.single;
    expect(line.height, 1.0, reason: 'hairline is 1px tall');
    // Centred, the line's top would sit at 3.5 and blur across two device
    // rows at DPR 1. Anchored at a whole pixel it paints one crisp row.
    expect(line.top - slot.top, unit,
        reason: 'hairline top sits on the whole pixel 4 into the slot');
    expect(line.left - slot.left, step * (1 + depth),
        reason: '${reason ?? ''} left inset for sepDepth $depth');
    expect(slot.right - line.right, step, reason: 'right inset is 16');
    expect(paintedIn(tester, sep, dark(tester)), isEmpty,
        reason: 'no active indicator at rest');
  }

  /// The separator paints nothing at rest.
  void expectBlank(WidgetTester tester, Finder sep, {required String reason}) {
    expect(tester.getRect(sep).height, 2 * unit);
    expect(paintedIn(tester, sep, whisper), isEmpty, reason: reason);
    expect(paintedIn(tester, sep, dark(tester)), isEmpty, reason: reason);
  }

  /// The separator shows the 2px active indicator, indented by [indent] and
  /// running to the right edge, and no resting hairline.
  void expectActive(WidgetTester tester, Finder sep, {double indent = 0}) {
    final slot = tester.getRect(sep);
    expect(slot.height, 2 * unit, reason: 'no vertical shift');
    final bars = paintedIn(tester, sep, dark(tester));
    expect(bars, hasLength(1), reason: 'one active indicator');
    final bar = bars.single;
    expect(bar.height, 2.0);
    expect(bar.center.dy, slot.center.dy);
    expect(bar.left - slot.left, indent);
    expect(bar.right, slot.right);
    expect(paintedIn(tester, sep, whisper), isEmpty,
        reason: 'the active indicator replaces the resting hairline');
  }

  /// Every separator of the seeded tree at rest, with [showAddGoal].
  void expectAllResting(WidgetTester tester, {bool showAddGoal = true}) {
    expectBlank(tester, separator(const ['r1']),
        reason: 'no hairline above the first item');
    expectResting(tester, separator(const ['r1', 'c1']), 1,
        reason: 'R1 -> C1 steps into depth 1');
    expectResting(tester, separator(const ['r1', 'c1', 'g1']), 1,
        reason: 'C1 -> G1 is min(2, max(1, 1))');
    expectResting(tester, separator(const ['r1', 'c1', 'g2']), 2,
        reason: 'G1 -> G2 siblings at depth 2');
    expectResting(tester, separator(const ['r1', 'c2']), 1,
        reason: 'G2 -> C2 returns to depth 1');
    expectResting(tester, separator(const ['r2']), 0,
        reason: 'C2 -> R2 returns to the outer inset');
    if (showAddGoal) {
      expectResting(tester, addGoalSeparator, 0,
          reason: 'R2 -> [Add goal] uses the outer inset');
      expect(lastSeparator, findsNothing);
    } else {
      expect(addGoalSeparator, findsNothing);
      expectBlank(tester, lastSeparator,
          reason: 'no hairline below the last item');
    }
  }

  group('resting hairline', () {
    testWidgets('insets step with the tree and reset at top level',
        (tester) async {
      await seedTree();
      await pumpTree(tester);
      expectAllResting(tester);
    });

    testWidgets('no trailing hairline when [Add goal] is hidden',
        (tester) async {
      await seedTree();
      await pumpTree(tester, showAddGoal: false);
      expectAllResting(tester, showAddGoal: false);
    });

    testWidgets('top-level siblings all use the outer inset', (tester) async {
      await addGoal('a', 1);
      await addGoal('b', 2);
      await addGoal('c', 3);
      drops.clear();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: GoalWidgetsContext(
            syncClient: client,
            child: GoalActionsContext.empty(
              child: FlattenedGoalTree(
                rootGoalPaths: [
                  for (final id in ['a', 'b', 'c']) GoalPath([id])
                ],
                hoverActionsBuilder: (_) => const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();

      expectBlank(tester, separator(const ['a']),
          reason: 'no hairline above the first item');
      expectResting(tester, separator(const ['b']), 0);
      expectResting(tester, separator(const ['c']), 0);
      expectResting(tester, addGoalSeparator, 0);
    });
  });

  // An open add-goal row's hairline follows the row's own indent, whether it
  // is an inline sibling (Enter on a goal) or a parent's final child.
  group('open add-goal rows', () {
    Future<void> pumpWithAddRow(WidgetTester tester, List<String> focus,
        {List<List<String>> expanded = const []}) async {
      expandedGoalsProvider.add([for (final p in expanded) GoalPath(p)]);
      textFocusProvider.add(GoalPath(focus));
      await pumpTree(tester, settle: false);
      expect(find.byKey(ValueKey(GoalPath(focus))), findsOneWidget,
          reason: 'the add-goal row at $focus is in the tree');
    }

    Future<void> unmount(WidgetTester tester) async {
      textFocusProvider.add(null);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }

    testWidgets('inline sibling after a top-level goal uses the outer inset',
        (tester) async {
      await seedTree();
      // Rows: R1 0, [add] 0, R2 0, [Add goal] 0.
      await pumpWithAddRow(tester, const ['childIndex:1']);
      expectResting(tester, separator(const ['childIndex:1']), 0,
          reason: 'R1 -> inline [add] sibling is top level');
      expectResting(tester, separator(const ['r2']), 0,
          reason: 'inline [add] -> R2 stays top level');
      await unmount(tester);
    });

    testWidgets(
        'inline sibling after an expanded depth-1 goal stays at depth 1',
        (tester) async {
      await seedTree();
      // Rows: R1 0, C1 1, G1 2, G2 2, [add] 1, C2 1, R2 0, [Add goal] 0.
      await pumpWithAddRow(tester, const ['r1', 'childIndex:1'], expanded: [
        const ['r1'],
        const ['r1', 'c1'],
      ]);
      expectResting(tester, separator(const ['r1', 'childIndex:1']), 1,
          reason: 'G2 -> inline [add] sibling of C1 is at depth 1');
      expectResting(tester, separator(const ['r1', 'c2']), 1,
          reason: 'inline [add] -> C2 stays at depth 1');
      await unmount(tester);
    });

    testWidgets('final child of an expanded top-level goal is at depth 1',
        (tester) async {
      await seedTree();
      // Rows: R1 0, C1 1, G1 2, G2 2, C2 1, [add] 1, R2 0, [Add goal] 0.
      await pumpWithAddRow(tester, const ['r1', 'childIndex:-1'], expanded: [
        const ['r1'],
        const ['r1', 'c1'],
      ]);
      expectResting(tester, separator(const ['r1', 'childIndex:-1']), 1,
          reason: 'C2 -> final-child [add] is at depth 1');
      expectResting(tester, separator(const ['r2']), 0,
          reason: 'final-child [add] -> R2 returns to the outer inset');
      await unmount(tester);
    });
  });

  group('active indicators take the hairline\'s place', () {
    testWidgets('hover', (tester) async {
      await seedTree();
      await pumpTree(tester);

      hoverEventStream.add(GoalPath(const ['r1', 'c1']));
      await tester.pumpAndSettle();

      // Both separators next to C1 show the full-width indicator.
      expectActive(tester, separator(const ['r1', 'c1']));
      expectActive(tester, separator(const ['r1', 'c1', 'g1']));
      // The rest keep their hairline.
      expectResting(tester, separator(const ['r1', 'c1', 'g2']), 2);
      expectResting(tester, separator(const ['r2']), 0);

      hoverEventStream.add(null);
      await tester.pumpAndSettle();
      expectAllResting(tester);
    });

    testWidgets('hover on the first and last rows', (tester) async {
      await seedTree();
      await pumpTree(tester, showAddGoal: false);

      hoverEventStream.add(GoalPath(const ['r1']));
      await tester.pumpAndSettle();
      expectActive(tester, separator(const ['r1']));
      expectActive(tester, separator(const ['r1', 'c1']));

      hoverEventStream.add(GoalPath(const ['r2']));
      await tester.pumpAndSettle();
      expectActive(tester, separator(const ['r2']));
      expectActive(tester, lastSeparator);
      expectBlank(tester, separator(const ['r1']),
          reason: 'first separator is blank again once hover moves on');

      hoverEventStream.add(null);
      await tester.pumpAndSettle();
      expectAllResting(tester, showAddGoal: false);
    });

    testWidgets('drag keeps its indent and hit targets', (tester) async {
      await seedTree();
      await pumpTree(tester);

      final gesture =
          await tester.startGesture(tester.getCenter(find.text('G1')));
      await tester.pumpAndSettle();
      await gesture.moveBy(const Offset(0, 20));
      await tester.pumpAndSettle();

      // Upper half after G2, three levels deep: the indicator indents 48.
      final c2Sep = separator(const ['r1', 'c2']);
      await gesture.moveTo(tester.getTopLeft(c2Sep) +
          Offset(tester.getSize(c2Sep).width / 2, 1));
      await tester.pumpAndSettle();
      expectActive(tester, c2Sep, indent: 3 * step);
      expectResting(tester, separator(const ['r2']), 0);

      // Lower half before R2: the indicator indents to R2's depth, 16.
      final r2Sep = separator(const ['r2']);
      await gesture.moveTo(tester.getTopLeft(r2Sep) +
          Offset(tester.getSize(r2Sep).width / 2, 7));
      await tester.pumpAndSettle();
      expectActive(tester, r2Sep, indent: step);
      expectResting(tester, c2Sep, 1);

      await gesture.up();
      await tester.pumpAndSettle();

      expect(drops, hasLength(1), reason: 'the drop still lands');
      expect(drops.single.source, GoalPath(const ['r1', 'c1', 'g1']));
      expect(drops.single.prevDropPath, GoalPath(const ['r1', 'c2']));
      expect(drops.single.nextDropPath, GoalPath(const ['r2']));
      hoverEventStream.add(null);
      await tester.pumpAndSettle();
      expectAllResting(tester);
    });

    testWidgets('shift-select', (tester) async {
      await seedTree();
      await pumpTree(tester);

      selectedGoalsProvider.add([GoalPath(const ['r1'])]);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      hoverEventStream.add(GoalPath(const ['r1', 'c2']));
      await tester.pumpAndSettle();

      // The range R1..C2 is bracketed by the separator above R1 and the one
      // below C2; the separators inside it keep their hairline.
      expectActive(tester, separator(const ['r1']));
      expectActive(tester, separator(const ['r2']));
      expectResting(tester, separator(const ['r1', 'c1']), 1);
      expectResting(tester, separator(const ['r1', 'c1', 'g1']), 1);
      expectResting(tester, separator(const ['r1', 'c1', 'g2']), 2);
      expectResting(tester, separator(const ['r1', 'c2']), 1);
      expectResting(tester, addGoalSeparator, 0);

      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      hoverEventStream.add(null);
      await tester.pumpAndSettle();
      expectAllResting(tester);
    });
  });

  testWidgets('every separator in the tree is a GoalSeparator', (tester) async {
    await seedTree();
    await pumpTree(tester);
    // R1, C1, G1, G2, C2, R2 and [Add goal].
    expect(find.byType(GoalSeparator), findsNWidgets(7));
  });
}
