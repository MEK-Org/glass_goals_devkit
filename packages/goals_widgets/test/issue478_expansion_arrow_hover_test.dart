// glass_goals#478: the hover actions must never cover a goal row's
// expand/collapse arrow. The arrow stays anchored to the right edge of the
// goal name (Matt, gchat spaces/AAQA29JwOwg/messages/8T700_GSe-w.8zyMAU5HjTc)
// and keeps one fixed hit target across hover and both toggle directions.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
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
    show GoalItemWidget, PathBreadcrumb;

const _toolbarKey = ValueKey('hover-toolbar');

void main() {
  late SyncClient client;
  late List<GoalPath> expandCalls;
  late List<GoalPath> selectCalls;
  late List<String> actionTaps;

  setUp(() async {
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    expandedGoalsProvider.add([]);
    hasMouseProvider.add(true);
    hoverEventStream.add(null);
    dragEventProvider.add(DragEventType.none);
    worldContextProvider.add(WorldContext(time: DateTime(2026, 11, 30)));
    expandCalls = [];
    selectCalls = [];
    actionTaps = [];

    client = SyncClient(
      localStore: MemoryLocalStore(),
      persistenceService: MemoryPersistenceService(),
    );
    await client.init();
    for (final (id, text) in [
      ('long', 'A goal with a name long enough to fill a narrow pane'),
      // Ends just under where the hover actions sit in a 360px pane.
      // Long enough that the arrow, which follows the name directly, sits
      // where the actions open.
      ('medium', 'Medium name'),
      ('short', 'Short'),
      ('g0', 'Root'),
      ('mid', 'Mid'),
      ('hidden', 'Hidden Section'),
      ('long_suffix', 'Very Long Suffix'),
      ('leaf', 'Leaf'),
    ]) {
      await client.modifyGoal(GoalDelta(id: id, text: text));
    }
  });

  tearDown(() {
    hoverEventStream.add(null);
    textFocusProvider.add(null);
    client.dispose();
  });

  void setViewport(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  Widget toolbar(GoalPath? path) => Row(
        key: _toolbarKey,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final label in ['Archive', 'Done'])
            SizedBox(
              width: 72,
              height: 28,
              child: TextButton(
                style: TextButton.styleFrom(
                  minimumSize: Size.zero,
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => actionTaps.add(label),
                child: Text(label),
              ),
            ),
        ],
      );

  Future<void> pumpRow(
    WidgetTester tester, {
    required double paneWidth,
    required GoalPath path,
    GoalPath? renderedPath,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          child: Builder(builder: (context) {
            final empty = GoalActionsContext.empty(child: const SizedBox());
            return GoalActionsContext(
              onSelected: (p) => selectCalls.add(GoalPath(p)),
              onFocused: empty.onFocused,
              // Toggle like the app's tree does.
              onExpanded: (p, {bool? expanded}) {
                expandCalls.add(p);
                final current = expandedGoalsProvider.value;
                expandedGoalsProvider.add(current.contains(p)
                    ? current.where((e) => e != p).toList()
                    : [...current, p]);
              },
              onAddGoal: empty.onAddGoal,
              onUnarchive: empty.onUnarchive,
              onArchive: empty.onArchive,
              onDone: empty.onDone,
              onSnooze: empty.onSnooze,
              onActive: empty.onActive,
              onDropGoal: empty.onDropGoal,
              onMakeAnchor: empty.onMakeAnchor,
              onClearAnchor: empty.onClearAnchor,
              onAddSummary: empty.onAddSummary,
              onClearSummary: empty.onClearSummary,
              onAddDocumentContent: empty.onAddDocumentContent,
              onClearDocumentContent: empty.onClearDocumentContent,
              onClearStatus: empty.onClearStatus,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: paneWidth,
                  child: GoalItemWidget(
                    path: path,
                    renderedPath: renderedPath,
                    hasRenderableChildren: true,
                    hoverActionsBuilder: toolbar,
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<TestGesture> createMouse(WidgetTester tester) async {
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: const Offset(1, 299));
    addTearDown(gesture.removePointer);
    await tester.pump();
    return gesture;
  }

  Future<void> moveMouse(
      WidgetTester tester, TestGesture gesture, Offset to) async {
    await gesture.moveTo(to);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
  }

  Future<void> clickAt(
      WidgetTester tester, TestGesture gesture, Offset at) async {
    await gesture.moveTo(at);
    await gesture.down(at);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
  }

  Finder arrow() => find.descendant(
        of: find.byType(GoalItemWidget),
        matching: find.byType(IconButton),
      );

  /// The arrow sits right after the goal name (or its breadcrumb path); a
  /// status chip, if any, follows the arrow.
  void expectArrowAnchoredToName(WidgetTester tester) {
    final arrowRect = tester.getRect(arrow());
    final breadcrumb = find.descendant(
        of: find.byType(GoalItemWidget), matching: find.byType(PathBreadcrumb));
    final title = breadcrumb.evaluate().isNotEmpty
        ? breadcrumb
        : find
            .descendant(
                of: find.byType(GoalItemWidget), matching: find.byType(Text))
            .first;
    expect(arrowRect.left, moreOrLessEquals(tester.getRect(title).right),
        reason: 'The arrow stays anchored to the right edge of the name.');
  }

  /// The hover actions are fully inside the row and clear of the arrow.
  void expectActionsClearOfArrow(WidgetTester tester) {
    final arrowRect = tester.getRect(arrow());
    final toolbarRect = tester.getRect(find.byKey(_toolbarKey));
    final rowRect = tester.getRect(find.byType(GoalItemWidget));
    expect(toolbarRect.overlaps(arrowRect), isFalse,
        reason: 'The hover actions must not overlap the arrow.');
    expect(toolbarRect.left, greaterThanOrEqualTo(rowRect.left));
    expect(toolbarRect.right, lessThanOrEqualTo(rowRect.right));
  }

  /// The arrow is the topmost hit target at [point], so nothing covers it.
  void expectArrowOnTop(WidgetTester tester, Offset point) {
    final arrowBox = tester.renderObject(arrow());
    final result = tester.hitTestOnBinding(point);
    final hit = result.path.map((entry) => entry.target).toList();
    final arrowIndex = hit.indexOf(arrowBox);
    expect(arrowIndex, isNot(-1),
        reason: 'The arrow must be hittable at its resting position.');
    final toolbarBox = tester.renderObject(find.byKey(_toolbarKey));
    expect(hit, isNot(contains(toolbarBox)),
        reason: 'The hover actions must not cover the arrow.');
  }

  /// Rests the mouse on the arrow's pre-hover position, then clicks it twice:
  /// once to expand and once to collapse, with the hover actions showing.
  Future<TestGesture> toggleFromRestingArrow(
    WidgetTester tester,
    GoalPath path, {
    required bool expectActions,
  }) async {
    expect(find.byKey(_toolbarKey), findsNothing);
    expect(find.byIcon(Icons.arrow_right), findsOneWidget);
    expectArrowAnchoredToName(tester);
    final resting = tester.getCenter(arrow());
    final gesture = await createMouse(tester);

    await moveMouse(tester, gesture, resting);
    expect(
        find.byKey(_toolbarKey), expectActions ? findsOneWidget : findsNothing);
    expect(tester.getCenter(arrow()), resting,
        reason: 'Hover must not move the arrow.');
    expectArrowAnchoredToName(tester);
    if (expectActions) {
      expectArrowOnTop(tester, resting);
      expectActionsClearOfArrow(tester);
    }

    await clickAt(tester, gesture, resting);
    expect(expandCalls, [path], reason: 'Click on the arrow expands.');
    expect(selectCalls, isEmpty, reason: 'The arrow click is not a row tap.');
    expect(find.byIcon(Icons.arrow_drop_down), findsOneWidget);
    expect(
        find.byKey(_toolbarKey), expectActions ? findsOneWidget : findsNothing);
    expect(tester.getCenter(arrow()), resting);

    await clickAt(tester, gesture, resting);
    expect(expandCalls, [path, path], reason: 'Same button collapses.');
    expect(find.byIcon(Icons.arrow_right), findsOneWidget);
    expect(tester.getCenter(arrow()), resting);
    expectArrowAnchoredToName(tester);
    return gesture;
  }

  Future<void> clickActions(WidgetTester tester, TestGesture gesture) async {
    await clickAt(tester, gesture, tester.getCenter(find.text('Archive')));
    await clickAt(tester, gesture, tester.getCenter(find.text('Done')));
    expect(actionTaps, ['Archive', 'Done']);
    expect(expandCalls.length, 2, reason: 'Action clicks do not toggle.');
  }

  testWidgets('narrow pane in a desktop viewport keeps the arrow clickable',
      (tester) async {
    setViewport(tester, const Size(1000, 300));
    const path = GoalPath(['long']);
    await pumpRow(tester, paneWidth: 280, path: path);

    final gesture =
        await toggleFromRestingArrow(tester, path, expectActions: true);
    await clickActions(tester, gesture);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'medium name whose arrow sits where the actions open keeps both usable',
      (tester) async {
    setViewport(tester, const Size(1000, 300));
    const path = GoalPath(['medium']);
    await pumpRow(tester, paneWidth: 360, path: path);
    // Without hover the arrow sits inside the strip the actions cover.
    final rowRight = tester.getRect(find.byType(GoalItemWidget)).right;
    // The actions strip is two 72px buttons plus 8px + 16px padding.
    expect(tester.getRect(arrow()).left, greaterThan(rowRight - 168));
    expect(tester.getRect(arrow()).right, lessThan(rowRight - 32));

    final gesture =
        await toggleFromRestingArrow(tester, path, expectActions: true);
    await clickActions(tester, gesture);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'narrow pane with omitted crumbs keeps breadcrumb geometry and the arrow',
      (tester) async {
    setViewport(tester, const Size(1000, 300));
    const path = GoalPath(['leaf']);
    await pumpRow(
      tester,
      paneWidth: 360,
      path: path,
      renderedPath:
          const GoalPath(['g0', 'mid', 'hidden', 'long_suffix', 'leaf']),
    );
    expect(find.text('…'), findsOneWidget);
    final breadcrumbRect = tester.getRect(find.byType(PathBreadcrumb));
    final ellipsis = tester.getTopLeft(find.text('…'));

    final gesture =
        await toggleFromRestingArrow(tester, path, expectActions: true);
    expect(tester.getRect(find.byType(PathBreadcrumb)), breadcrumbRect,
        reason: 'Hover must not reflow the breadcrumb.');
    expect(tester.getTopLeft(find.text('…')), ellipsis);
    await clickActions(tester, gesture);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow viewport with a mouse keeps the arrow clickable',
      (tester) async {
    setViewport(tester, const Size(420, 300));
    const path = GoalPath(['long']);
    await pumpRow(tester, paneWidth: 420, path: path);

    // Narrow viewports show no hover actions; the arrow still toggles.
    await toggleFromRestingArrow(tester, path, expectActions: false);
    expect(tester.takeException(), isNull);
  });

  testWidgets('wide pane control keeps the arrow and actions clickable',
      (tester) async {
    setViewport(tester, const Size(1200, 300));
    const path = GoalPath(['short']);
    await pumpRow(tester, paneWidth: 900, path: path);

    final gesture =
        await toggleFromRestingArrow(tester, path, expectActions: true);
    await clickActions(tester, gesture);
    expect(tester.takeException(), isNull);
  });

  testWidgets('touch taps on the arrow toggle in both directions',
      (tester) async {
    setViewport(tester, const Size(1000, 300));
    hasMouseProvider.add(false);
    const path = GoalPath(['long']);
    await pumpRow(tester, paneWidth: 280, path: path);

    await tester.tap(arrow());
    await tester.pumpAndSettle();
    expect(expandCalls, [path]);
    expect(find.byIcon(Icons.arrow_drop_down), findsOneWidget);
    await tester.tap(arrow());
    await tester.pumpAndSettle();
    expect(expandCalls, [path, path]);
    expect(find.byIcon(Icons.arrow_right), findsOneWidget);
    expect(find.byKey(_toolbarKey), findsNothing);
  });
}
