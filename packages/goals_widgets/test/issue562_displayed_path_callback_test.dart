// glass_goals#562: `>` displayed-path search works on parentless goal items
// (e.g. embedded document references) and hover headers when `onSelectPath` /
// `onSelectDisplayedPath` is supplied.
import 'package:flutter/material.dart';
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
        GoalWidgetsContext,
        dragEventProvider,
        expandedGoalsProvider,
        hasMouseProvider,
        hoverEventStream,
        selectedGoalsProvider,
        textFocusProvider,
        worldContextProvider;
import 'package:goals_widgets/goals_widgets.dart'
    show DisplayedPathSearch, GoalItemWidget, GoalNameField;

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

  test('DisplayedPathSearch is exported from goals_widgets', () {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final search = DisplayedPathSearch(
      fieldFocusNode: focus,
      setDraft: (_) {},
      goalName: () => 'Leaf Goal',
      onPicked: () {},
      isMounted: () => true,
    );
    search.dispose();
  });
}
