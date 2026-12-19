// glass_goals#562: `>` displayed-path search works on parentless goal items
// (e.g. embedded document references) and hover headers when `onSelectPath` /
// `onSelectDisplayedPath` is supplied.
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
        DisplayedPathSearchRequest,
        DragEventType,
        GoalActionsContext,
        GoalDragDetails,
        GoalWidgetsContext,
        dragEventProvider,
        expandedGoalsProvider,
        hasMouseProvider,
        hoverEventStream,
        selectedGoalsProvider,
        textFocusProvider,
        worldContextProvider;
import 'package:goals_widgets/goals_widgets.dart'
    show
        DisplayedPathSearch,
        FlattenedGoalTree,
        GoalItemDragHandle,
        GoalItemWidget,
        GoalNameField,
        PathBreadcrumb;

import 'support/goal_name_field.dart';

void main() {
  late SyncClient client;
  DisplayedPathSearchRequest? request;

  setUp(() async {
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    expandedGoalsProvider.add([]);
    hasMouseProvider.add(true);
    hoverEventStream.add(null);
    dragEventProvider.add(DragEventType.none);
    worldContextProvider.add(WorldContext(time: DateTime(2026, 12, 11)));
    request = null;

    client = SyncClient(
      localStore: MemoryLocalStore(),
      persistenceService: MemoryPersistenceService(),
    );
    await client.init();
    for (final (id, text) in [
      ('root', 'Root Goal'),
      ('leaf', 'Leaf Goal'),
    ]) {
      await client.modifyGoal(GoalDelta(id: id, text: text));
    }
    await client.modifyGoal(GoalDelta(
      id: 'leaf',
      logEntry: AddParentLogEntry(
        id: 'leaf-root',
        parentId: 'root',
        creationTime: DateTime(2026, 12, 11),
      ),
    ));
  });

  tearDown(() {
    textFocusProvider.add(null);
    client.dispose();
  });

  Widget buildHarness({
    required GoalPath path,
    GoalPath? renderedPath,
    required ValueChanged<GoalPath?> onSelectDisplayedPath,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: GoalActionsContext.empty(
          child: GoalWidgetsContext(
            syncClient: client,
            displayedPathSearchBuilder: (context, r) {
              request = r;
              return TextButton(
                key: const ValueKey('pick-chain'),
                onPressed: () {
                  r.onSelectPath?.call(const GoalPath(['root', 'leaf']));
                  r.onPicked();
                },
                child: const Text('Root > Leaf'),
              );
            },
            child: Align(
              alignment: Alignment.topLeft,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 600,
                    child: GoalItemWidget(
                      path: path,
                      renderedPath: renderedPath,
                      hasRenderableChildren: false,
                      showExpansionArrow: false,
                      hoverActionsBuilder: (_) => const SizedBox.shrink(),
                      onSelectDisplayedPath: onSelectDisplayedPath,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets(
      'parentless GoalItemWidget opens > search when onSelectDisplayedPath is set',
      (tester) async {
    GoalPath? picked;
    await tester.pumpWidget(buildHarness(
      path: const GoalPath(['leaf']),
      onSelectDisplayedPath: (p) => picked = p,
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Leaf Goal'));
    await tester.pumpAndSettle();
    expect(find.byType(GoalNameField), findsOneWidget);

    await tester.enterName(find.byType(GoalNameField), '>Leaf Goal');
    await tester.pumpAndSettle();
    expect(request, isNotNull);
    expect(request!.rowPath, const GoalPath(['leaf']));
    expect(request!.onSelectPath, isNotNull);

    await tester.tap(find.byKey(const ValueKey('pick-chain')));
    await tester.pumpAndSettle();

    expect(picked, const GoalPath(['root', 'leaf']));
    expect(client.stateSubject.value['leaf']?.text, 'Leaf Goal');
  });

  testWidgets(
      'multi-segment GoalItemWidget passes onSelectDisplayedPath to PathBreadcrumb',
      (tester) async {
    GoalPath? picked;
    await tester.pumpWidget(buildHarness(
      path: const GoalPath(['root', 'leaf']),
      renderedPath: const GoalPath(['root', 'leaf']),
      onSelectDisplayedPath: (p) => picked = p,
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Leaf Goal'));
    await tester.pumpAndSettle();
    expect(find.byType(GoalNameField), findsOneWidget);

    await tester.enterName(find.byType(GoalNameField), '>Leaf Goal');
    await tester.pumpAndSettle();
    expect(request, isNotNull);
    expect(request!.rowPath, const GoalPath(['root', 'leaf']));
    expect(request!.onSelectPath, isNotNull);

    await tester.tap(find.byKey(const ValueKey('pick-chain')));
    await tester.pumpAndSettle();

    expect(picked, const GoalPath(['root', 'leaf']));
  });

  test('DisplayedPathSearch is exported and reports onActiveChanged', () {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final activeEvents = <bool>[];
    final search = DisplayedPathSearch(
      fieldFocusNode: focus,
      setDraft: (_) {},
      goalName: () => 'Leaf Goal',
      onPicked: () {},
      isMounted: () => true,
      onActiveChanged: activeEvents.add,
    );
    search.configure(
      builder: (_, __) => const SizedBox.shrink(),
      rowPath: const GoalPath(['leaf']),
      onSelectPath: (_) {},
    );
    search.onDraftChanged('Leaf Goal', '>Leaf Goal');
    expect(search.active, isTrue);
    expect(activeEvents, [true]);

    search.cancel();
    expect(search.active, isFalse);
    expect(activeEvents, [true, false]);
    search.dispose();
  });

  testWidgets(
      'FlattenedGoalTree multi-segment rootGoalPaths renders PathBreadcrumb at depth 0 and routes > to onSelectRootDisplayedPath',
      (tester) async {
    GoalPath? callbackRoot;
    GoalPath? callbackNewPath;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalActionsContext.empty(
          child: GoalWidgetsContext(
            syncClient: client,
            displayedPathSearchBuilder: (context, r) {
              request = r;
              return TextButton(
                key: const ValueKey('pick-tree-root'),
                onPressed: () {
                  r.onSelectPath?.call(null);
                  r.onPicked();
                },
                child: const Text('Name only'),
              );
            },
            child: SizedBox(
              width: 600,
              height: 400,
              child: FlattenedGoalTree(
                rootGoalPaths: [const GoalPath(['root', 'leaf'])],
                hoverActionsBuilder: (_) => const SizedBox.shrink(),
                onSelectRootDisplayedPath: (rootPath, newPath) {
                  callbackRoot = rootPath;
                  callbackNewPath = newPath;
                },
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byType(PathBreadcrumb), findsOneWidget);
    expect(find.text('Root Goal'), findsOneWidget);
    expect(find.text('Leaf Goal'), findsOneWidget);

    await tester.tap(find.text('Leaf Goal'));
    await tester.pumpAndSettle();
    expect(find.byType(GoalNameField), findsOneWidget);

    await tester.enterName(find.byType(GoalNameField), '>Leaf Goal');
    await tester.pumpAndSettle();
    expect(request, isNotNull);
    expect(request!.onSelectPath, isNotNull);

    await tester.tap(find.byKey(const ValueKey('pick-tree-root')));
    await tester.pumpAndSettle();

    expect(callbackRoot, const GoalPath(['root', 'leaf']));
    expect(callbackNewPath, isNull);
  });

  testWidgets('GoalDragDetails.referencePath reflects GoalItemWidget.renderedPath',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalActionsContext.empty(
          child: GoalWidgetsContext(
            syncClient: client,
            child: Column(
              children: [
                SizedBox(
                  width: 600,
                  child: GoalItemWidget(
                    key: const ValueKey('with-rendered'),
                    path: const GoalPath(['root', 'leaf']),
                    renderedPath: const GoalPath(['root', 'leaf']),
                    dragHandle: GoalItemDragHandle.item,
                    hasRenderableChildren: false,
                    showExpansionArrow: false,
                    hoverActionsBuilder: (_) => const SizedBox.shrink(),
                  ),
                ),
                SizedBox(
                  width: 600,
                  child: GoalItemWidget(
                    key: const ValueKey('without-rendered'),
                    path: const GoalPath(['ui:stack-0', 'root', 'leaf']),
                    dragHandle: GoalItemDragHandle.item,
                    hasRenderableChildren: false,
                    showExpansionArrow: false,
                    hoverActionsBuilder: (_) => const SizedBox.shrink(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final withRendered = tester.widget<Draggable<GoalDragDetails>>(
      find.descendant(
        of: find.byKey(const ValueKey('with-rendered')),
        matching: find.byType(Draggable<GoalDragDetails>),
      ),
    );
    expect(withRendered.data?.referencePath, const GoalPath(['root', 'leaf']));

    final withoutRendered = tester.widget<Draggable<GoalDragDetails>>(
      find.descendant(
        of: find.byKey(const ValueKey('without-rendered')),
        matching: find.byType(Draggable<GoalDragDetails>),
      ),
    );
    expect(withoutRendered.data?.referencePath, isNull);
  });

  // A host that shows a goal's row in a pop-up (the reference hover card)
  // keeps the pop-up open while the row is being edited or dragged, so the
  // row reports both (glass_goals#562).
  Widget buildReportingHarness({
    required GoalPath path,
    GoalPath? renderedPath,
    required ValueChanged<bool> onEditingChanged,
    required ValueChanged<bool> onDraggingChanged,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: GoalActionsContext.empty(
          child: GoalWidgetsContext(
            syncClient: client,
            displayedPathSearchBuilder: (context, r) => TextButton(
              key: const ValueKey('pick-chain'),
              onPressed: () {
                r.onSelectPath?.call(const GoalPath(['root', 'leaf']));
                r.onPicked();
              },
              child: const Text('Root > Leaf'),
            ),
            child: Align(
              alignment: Alignment.topLeft,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 600,
                    child: GoalItemWidget(
                      path: path,
                      renderedPath: renderedPath,
                      dragHandle: GoalItemDragHandle.item,
                      hasRenderableChildren: false,
                      showExpansionArrow: false,
                      hoverActionsBuilder: (_) => const SizedBox.shrink(),
                      onSelectDisplayedPath: (_) {},
                      onEditingChanged: onEditingChanged,
                      onDraggingChanged: onDraggingChanged,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets(
      'GoalItemWidget reports name editing and > search to onEditingChanged',
      (tester) async {
    final editing = <bool>[];
    await tester.pumpWidget(buildReportingHarness(
      path: const GoalPath(['leaf']),
      onEditingChanged: editing.add,
      onDraggingChanged: (_) {},
    ));
    await tester.pumpAndSettle();
    expect(editing, isEmpty);

    await tester.tap(find.text('Leaf Goal'));
    await tester.pumpAndSettle();
    expect(editing, [true]);

    // `>` keeps the row editing; picking a path ends it.
    await tester.enterName(find.byType(GoalNameField), '>Leaf Goal');
    await tester.pumpAndSettle();
    expect(editing, [true]);
    await tester.tap(find.byKey(const ValueKey('pick-chain')));
    await tester.pumpAndSettle();
    expect(editing, [true, false]);

    // Saving a rename ends it too.
    await tester.tap(find.text('Leaf Goal'));
    await tester.pumpAndSettle();
    await tester.enterName(find.byType(GoalNameField), 'Renamed Leaf');
    tester.submitName(find.byType(GoalNameField));
    await tester.pumpAndSettle();
    expect(client.stateSubject.value['leaf']?.text, 'Renamed Leaf');
    expect(editing, [true, false, true, false]);
  });

  testWidgets('GoalItemWidget reports crumb editing to onEditingChanged',
      (tester) async {
    final editing = <bool>[];
    await tester.pumpWidget(buildReportingHarness(
      path: const GoalPath(['root', 'leaf']),
      renderedPath: const GoalPath(['root', 'leaf']),
      onEditingChanged: editing.add,
      onDraggingChanged: (_) {},
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Root Goal'));
    await tester.pumpAndSettle();
    expect(find.byType(GoalNameField), findsOneWidget);
    expect(editing, [true]);

    tester.submitName(find.byType(GoalNameField));
    await tester.pumpAndSettle();
    expect(editing, [true, false]);
  });

  testWidgets('GoalItemWidget reports a drag to onDraggingChanged',
      (tester) async {
    final dragging = <bool>[];
    await tester.pumpWidget(buildReportingHarness(
      path: const GoalPath(['root', 'leaf']),
      renderedPath: const GoalPath(['root', 'leaf']),
      onEditingChanged: (_) {},
      onDraggingChanged: dragging.add,
    ));
    await tester.pumpAndSettle();

    final gesture =
        await tester.startGesture(tester.getCenter(find.text('Leaf Goal')));
    await gesture.moveBy(const Offset(0, 40));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 40));
    await tester.pump();
    expect(dragging, [true]);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(dragging, [true, false]);
  });
}
