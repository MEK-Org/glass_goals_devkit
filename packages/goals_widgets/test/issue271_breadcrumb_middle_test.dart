import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goals_core/model.dart' show GoalPath, WorldContext;
import 'package:goals_core/sync.dart'
    show
        AddParentLogEntry,
        GoalDelta,
        MemoryLocalStore,
        MemoryPersistenceService,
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
        textFocusProvider,
        worldContextProvider;
import 'package:goals_widgets/goals_widgets.dart'
    show FlattenedGoalTree, ParentBreadcrumb, PathBreadcrumb;

void main() {
  late SyncClient client;

  setUp(() async {
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    expandedGoalsProvider.add([]);
    hasMouseProvider.add(true);
    hoverEventStream.add(null);
    dragEventProvider.add(DragEventType.none);
    worldContextProvider.add(WorldContext(time: DateTime(2026, 11, 3)));

    client = SyncClient(
      localStore: MemoryLocalStore(),
      persistenceService: MemoryPersistenceService(),
    );
    await client.init();

    for (final (id, text) in [
      ('container', 'Container Folder'),
      ('root', 'Root'),
      ('mid', 'Sub Milestone'),
      ('leaf', 'Focused Goal'),
      ('parent_a', 'Ancestor Goal With Very Long Title Over Two Hundred Pixels'),
      ('parent_b', 'Second Parent Goal With Another Substantial Title'),
      ('parent_c', 'Third Parent Goal Requiring More Space'),
      ('child', 'Child Focus Goal'),
    ]) {
      await client.modifyGoal(GoalDelta(id: id, text: text));
    }

    final time = DateTime(2026, 11, 3);
    for (final (childId, parentId) in [
      ('parent_b', 'parent_a'),
      ('parent_c', 'parent_b'),
      ('child', 'parent_c'),
      ('mid', 'root'),
      ('leaf', 'mid'),
    ]) {
      await client.modifyGoal(GoalDelta(
        id: childId,
        logEntry: AddParentLogEntry(
          id: '$childId-$parentId',
          parentId: parentId,
          creationTime: time,
        ),
      ));
    }

    // Embed leaf in container with displayedChildPath ['root', 'mid', 'leaf']
    await client.modifyGoal(GoalDelta(
      id: 'leaf',
      logEntry: AddParentLogEntry(
        id: 'leaf-container',
        parentId: 'container',
        creationTime: time,
        displayedChildPath: ['root', 'mid', 'leaf'],
      ),
    ));
  });

  tearDown(() {
    client.dispose();
  });

  testWidgets(
      '(a) ParentBreadcrumb still caps at 560px and omits from the start',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          child: GoalActionsContext.empty(
            child: Align(
              alignment: Alignment.centerLeft,
              child: ParentBreadcrumb(path: const GoalPath(['child'])),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final pathBreadcrumbFinder = find.byType(PathBreadcrumb);
    expect(pathBreadcrumbFinder, findsOneWidget);
    final size = tester.getSize(pathBreadcrumbFinder);
    expect(size.width, lessThanOrEqualTo(560.0));
    expect(find.text('…'), findsOneWidget);
    expect(find.text('Ancestor Goal With Very Long Title Over Two Hundred Pixels'),
        findsNothing);
  });

  testWidgets(
      '(b) displayed paths in FlattenedGoalTree expand beyond 560px when row width allows',
      (tester) async {
    tester.view.physicalSize = const Size(2000, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // Expand container so leaf's row is visible in FlattenedGoalTree
    await client.modifyGoal(GoalDelta(
      id: 'sub_wide',
      text: 'Intermediate Milestone',
    ));
    await client.modifyGoal(GoalDelta(
      id: 'leaf_wide',
      text: 'Focused Destination Goal',
      logEntry: AddParentLogEntry(
        id: 'leaf-wide-container',
        parentId: 'container',
        creationTime: DateTime(2026, 11, 3),
        displayedChildPath: ['root', 'mid', 'sub_wide', 'leaf_wide'],
      ),
    ));
    expandedGoalsProvider.add([const GoalPath(['container'])]);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          child: GoalActionsContext.empty(
            child: SizedBox(
              width: 1500,
              child: FlattenedGoalTree(
                rootGoalPaths: [const GoalPath(['container'])],
                showAddGoal: false,
                hoverActionsBuilder: (_) => const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final wideBreadcrumbFinder = find.byWidgetPredicate(
      (w) =>
          w is PathBreadcrumb &&
          w.renderedPath ==
              const GoalPath(['root', 'mid', 'sub_wide', 'leaf_wide']),
    );
    expect(wideBreadcrumbFinder, findsOneWidget);
    final size = tester.getSize(wideBreadcrumbFinder);

    expect(find.text('Root'), findsNWidgets(2));
    expect(find.text('Sub Milestone'), findsNWidgets(2));
    expect(find.text('Intermediate Milestone'), findsOneWidget);
    expect(find.text('Focused Destination Goal'), findsOneWidget);
    expect(find.text('…'), findsNothing);
    expect(size.width, greaterThan(560.0));
    expect(tester.widget<PathBreadcrumb>(wideBreadcrumbFinder).maxWidth, isNull);
  });

  testWidgets(
      '(c) when constrained, displayed paths in FlattenedGoalTree omit from the start without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(600, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // Expand container so leaf's row is visible in FlattenedGoalTree
    expandedGoalsProvider.add([const GoalPath(['container'])]);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          child: GoalActionsContext.empty(
            child: SizedBox(
              width: 320,
              child: FlattenedGoalTree(
                rootGoalPaths: [const GoalPath(['container'])],
                showAddGoal: false,
                hoverActionsBuilder: (_) => const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    // glass_goals#530: `… > Focused Goal`, the root folds into `…`.
    expect(find.text('Root'), findsNothing);
    expect(find.text('…'), findsOneWidget);
    expect(find.text('Focused Goal'), findsOneWidget);
    expect(find.text('Sub Milestone'), findsNothing);

    final dotsX = tester.getTopLeft(find.text('…')).dx;
    final leafX = tester.getTopLeft(find.text('Focused Goal')).dx;
    expect(dotsX, lessThan(leafX));
  });

  testWidgets(
      '(d) tapping the visible crumb and an omitted crumb under … emits the full prefix GoalPath',
      (tester) async {
    tester.view.physicalSize = const Size(600, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final focused = <GoalPath>[];

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          child: GoalActionsContext.empty(
            child: Builder(
              builder: (context) => GoalActionsContext.overrideWith(
                context,
                onFocused: (p, {inPlace}) => focused.add(p),
                child: SizedBox(
                  width: 320,
                  child: PathBreadcrumb(
                    renderedPath: const GoalPath(['root', 'mid', 'leaf']),
                    maxWidth: null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Root'), findsNothing);
    await tester.tap(find.text('Focused Goal'));
    expect(focused, isNotEmpty);
    expect(focused.last, equals(const GoalPath(['root', 'mid', 'leaf'])));

    // Root sits behind `…` (glass_goals#530); it opens from the popover.
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await tester.pump();
    await gesture.moveTo(tester.getCenter(find.text('…')));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Root'));
    expect(focused.last, equals(const GoalPath(['root'])));
  });

  testWidgets(
      '(e) overflowing 2-crumb path folds the root into … and truncates the leaf',
      (tester) async {
    tester.view.physicalSize = const Size(600, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          child: GoalActionsContext.empty(
            child: SizedBox(
              width: 240,
              child: PathBreadcrumb(
                renderedPath: const GoalPath(['root', 'parent_a']),
                maxWidth: null,
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    // glass_goals#530: the root folds into `…` and the leaf truncates.
    expect(find.text('Root'), findsNothing);
    expect(
      find.text('Ancestor Goal With Very Long Title Over Two Hundred Pixels'),
      findsOneWidget,
    );
    expect(find.text('…'), findsOneWidget);
  });
}
