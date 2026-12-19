// glass_goals#562: a goal row given no hover actions, such as a reference
// card's title row (its card holds the actions), keeps its whole width while
// hovered. Before, such a host passed an empty builder, the row still added
// its trailing actions slot on hover, and a path that fitted at rest folded
// to `… > leaf` exactly when the pointer reached it to drag or edit.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goals_core/model.dart' show GoalPath, WorldContext;
import 'package:goals_core/sync.dart'
    show GoalDelta, MemoryLocalStore, MemoryPersistenceService, SyncClient;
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
    show CurrentStatusChip, GoalItemWidget;

const _omissionKey = ValueKey('omitted-breadcrumbs-ellipsis');
const _rowKey = ValueKey('row');

void main() {
  late SyncClient client;

  setUp(() async {
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    expandedGoalsProvider.add([]);
    hasMouseProvider.add(true);
    hoverEventStream.add(null);
    dragEventProvider.add(DragEventType.none);
    worldContextProvider.add(WorldContext(time: DateTime(2026, 12, 11)));
    client = SyncClient(
      localStore: MemoryLocalStore(),
      persistenceService: MemoryPersistenceService(),
    );
    await client.init();
    await client.modifyGoal(GoalDelta(id: 'parent', text: 'Parent'));
    await client.modifyGoal(GoalDelta(id: 'child', text: 'Child'));
  });

  tearDown(() {
    hoverEventStream.add(null);
    textFocusProvider.add(null);
    client.dispose();
  });

  Future<void> pumpRow(WidgetTester tester, double width) async {
    tester.view.physicalSize = const Size(1000, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          child: GoalActionsContext.empty(
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: const GoalItemWidget(
                  key: _rowKey,
                  path: GoalPath(['parent', 'child']),
                  renderedPath: GoalPath(['parent', 'child']),
                  hasRenderableChildren: false,
                  showExpansionArrow: false,
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Finder inRow(Finder finder) =>
      find.descendant(of: find.byKey(_rowKey), matching: finder);

  testWidgets('a row without hover actions folds none of its path on hover',
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      (tester) async {
    // At a roomy width, find how wide the whole path and its chip draw.
    await pumpRow(tester, 900);
    expect(inRow(find.byKey(_omissionKey)), findsNothing);
    final rowLeft = tester.getRect(find.byKey(_rowKey)).left;
    final needed =
        tester.getRect(inRow(find.byType(CurrentStatusChip))).right - rowLeft;

    // Just wide enough for that at rest, with less to spare than the actions
    // slot's trailing padding.
    await pumpRow(tester, needed + 8);
    expect(inRow(find.byKey(_omissionKey)), findsNothing,
        reason: 'the whole path fits at rest');
    final crumbsAtRest = inRow(find.text('Parent')).evaluate().length;

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(999, 599));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(inRow(find.text('Child'))));
    await tester.pumpAndSettle();

    expect(inRow(find.byKey(_omissionKey)), findsNothing,
        reason: 'hovering a row with no actions takes none of its width');
    expect(inRow(find.text('Parent')).evaluate().length, crumbsAtRest);
  });
}
