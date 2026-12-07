// glass_goals#478: the hover actions must never cover a goal row's
// expand/collapse arrow. The arrow stays anchored to the right edge of the
// goal name (Matt, gchat spaces/AAQA29JwOwg/messages/8T700_GSe-w.8zyMAU5HjTc).
// Since glass_goals#537 the actions are in the row: on hover the name gives
// up their width. The arrow stays where it rests (#537 product pass): the
// actions go after it when they fit, else right before it, and it keeps one
// hit target across both toggle directions.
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
    show CurrentStatusChip, GoalItemWidget, PathBreadcrumb;
import 'package:goals_widgets/src/goal_row_layout.dart'
    show GoalRowLayout, RenderGoalRowLayout;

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
      ('medium', 'Medium'),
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

  /// The right edge of what [of] draws: its laid-out text (icons included),
  /// leaving out the breadcrumb's trailing padding and any crumb the row
  /// collapsed to no width.
  double inkRight(Finder of) {
    var right = double.negativeInfinity;
    for (final element in find
        .descendant(of: of, matching: find.byType(RichText))
        .evaluate()) {
      final box = element.renderObject! as RenderBox;
      if (!box.hasSize || box.size.width <= 0.5) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.right > right) right = rect.right;
    }
    return right;
  }

  /// Master's order (glass_goals#487 review 6142015212): the name, its
  /// status chip, then the arrow right after the chip. When the row has no
  /// room for the chip beside the name it hides the chip, and the arrow sits
  /// right after the name. When the hover actions do not fit after the
  /// resting arrow they sit right before it (#537 product pass), and the
  /// name and chip end before them instead.
  void expectArrowAnchoredToName(WidgetTester tester) {
    final arrowRect = tester.getRect(arrow());
    final layout = find.byType(GoalRowLayout);
    final toolbar = find.byKey(_toolbarKey);
    final barRect =
        toolbar.evaluate().isEmpty ? null : tester.getRect(toolbar);
    final beforeArrow =
        barRect != null && barRect.right <= arrowRect.left + 0.01;
    final lead = find.descendant(of: layout, matching: find.byType(Row)).first;
    final statusShown =
        tester.renderObject<RenderGoalRowLayout>(layout).statusShown;
    final last = statusShown
        ? tester.getRect(find.byType(CurrentStatusChip))
        : tester.getRect(lead);
    if (statusShown) {
      expect(last.left, moreOrLessEquals(tester.getRect(lead).right),
          reason: 'The status chip follows the name.');
    }
    if (beforeArrow) {
      expect(statusShown ? last.right : inkRight(lead),
          lessThanOrEqualTo(barRect.left + 0.01),
          reason: 'The name and chip end before the actions, which sit '
              'before the arrow.');
      return;
    }
    expect(arrowRect.left, moreOrLessEquals(last.right),
        reason: statusShown
            ? 'The arrow stays anchored to the right edge of the name.'
            : 'With the chip hidden the arrow follows the name.');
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

  /// Moves the mouse onto the arrow's pre-hover position, then onto the
  /// arrow where it sits with the hover actions showing, and clicks it twice
  /// there: once to expand and once to collapse.
  Future<TestGesture> toggleFromHoveredArrow(
    WidgetTester tester,
    GoalPath path, {
    required bool expectActions,
  }) async {
    expect(find.byKey(_toolbarKey), findsNothing);
    expect(find.byIcon(Icons.arrow_right), findsOneWidget);
    expectArrowAnchoredToName(tester);
    final atRest = tester.getCenter(arrow());
    final gesture = await createMouse(tester);

    await moveMouse(tester, gesture, atRest);
    expect(
        find.byKey(_toolbarKey), expectActions ? findsOneWidget : findsNothing);
    final resting = tester.getCenter(arrow());
    expect(resting, atRest,
        reason: 'Hover leaves the arrow under the pointer (#537 product '
            'pass).');
    await moveMouse(tester, gesture, resting);
    expect(tester.getCenter(arrow()), resting);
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
        await toggleFromHoveredArrow(tester, path, expectActions: true);
    await clickActions(tester, gesture);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'medium name whose arrow sits where the actions open keeps both usable',
      (tester) async {
    setViewport(tester, const Size(1000, 300));
    const path = GoalPath(['medium']);
    await pumpRow(tester, paneWidth: 360, path: path);
    // Without hover the arrow sits where the actions open.
    final rowRight = tester.getRect(find.byType(GoalItemWidget)).right;
    // The actions are two 72px buttons plus 16px trailing padding.
    expect(tester.getRect(arrow()).left, greaterThan(rowRight - 160));
    expect(tester.getRect(arrow()).right, lessThan(rowRight - 32));

    final gesture =
        await toggleFromHoveredArrow(tester, path, expectActions: true);
    await clickActions(tester, gesture);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'narrow pane with omitted crumbs keeps breadcrumb geometry and the arrow',
      (tester) async {
    setViewport(tester, const Size(1000, 300));
    const path = GoalPath(['leaf']);
    for (final paneWidth in const [360.0, 420.0, 480.0]) {
      expandCalls.clear();
      actionTaps.clear();
      await pumpRow(
        tester,
        paneWidth: paneWidth,
        path: path,
        renderedPath:
            const GoalPath(['g0', 'mid', 'hidden', 'long_suffix', 'leaf']),
      );
      expect(find.text('…'), findsOneWidget);
      final breadcrumbLeft = tester.getRect(find.byType(PathBreadcrumb)).left;
      final ellipsis = tester.getTopLeft(find.text('…'));

      final gesture =
          await toggleFromHoveredArrow(tester, path, expectActions: true);
      // The path contracts from its start to make room for the actions, so
      // its start and the leading `…` stay put, in every pane (#80 review
      // 6226994344).
      expect(tester.getRect(find.byType(PathBreadcrumb)).left, breadcrumbLeft,
          reason: 'Hover keeps the path start in place at ${paneWidth}px.');
      expect(find.text('…'), findsOneWidget,
          reason: 'Hover keeps … at ${paneWidth}px.');
      expect(tester.getTopLeft(find.text('…')), ellipsis,
          reason: 'Hover keeps … in place at ${paneWidth}px.');
      await clickActions(tester, gesture);
      await gesture.removePointer();
      hoverEventStream.add(null);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets(
      'entering a narrow row straight over its … keeps it and opens the '
      'omitted path', (tester) async {
    setViewport(tester, const Size(1000, 300));
    const path = GoalPath(['leaf']);
    for (final paneWidth in const [360.0, 420.0, 480.0]) {
      await pumpRow(
        tester,
        paneWidth: paneWidth,
        path: path,
        renderedPath:
            const GoalPath(['g0', 'mid', 'hidden', 'long_suffix', 'leaf']),
      );
      expect(find.text('…'), findsOneWidget);
      expect(find.text('Root'), findsNothing);
      final ellipsis = tester.getRect(find.text('…'));
      final arrowAtRest = tester.getRect(arrow());

      // From outside the row straight onto the resting `…`, then hold.
      final gesture = await createMouse(tester);
      await moveMouse(tester, gesture, ellipsis.center);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.byKey(_toolbarKey), findsOneWidget,
          reason: 'The actions show at ${paneWidth}px.');
      expect(find.text('…'), findsOneWidget,
          reason: 'The … under the pointer stays at ${paneWidth}px.');
      expect(tester.getRect(find.text('…')), ellipsis,
          reason: 'The … keeps its place at ${paneWidth}px.');
      expect(tester.getRect(arrow()), arrowAtRest,
          reason: 'The arrow keeps its place at ${paneWidth}px.');
      for (final omitted in ['Root', 'Mid', 'Hidden Section', 'Very Long Suffix']) {
        expect(find.text(omitted), findsOneWidget,
            reason: 'Holding over … lists $omitted at ${paneWidth}px.');
      }
      final toolbar = tester.getRect(find.byKey(_toolbarKey));
      expect(toolbar.left, greaterThanOrEqualTo(ellipsis.right),
          reason: 'The actions stay clear of … at ${paneWidth}px.');
      await gesture.removePointer();
      hoverEventStream.add(null);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('narrow viewport with a mouse keeps the arrow clickable',
      (tester) async {
    setViewport(tester, const Size(420, 300));
    const path = GoalPath(['long']);
    await pumpRow(tester, paneWidth: 420, path: path);

    // Narrow viewports show no hover actions; the arrow still toggles.
    await toggleFromHoveredArrow(tester, path, expectActions: false);
    expect(tester.takeException(), isNull);
  });

  testWidgets('wide pane control keeps the arrow and actions clickable',
      (tester) async {
    setViewport(tester, const Size(1200, 300));
    const path = GoalPath(['short']);
    await pumpRow(tester, paneWidth: 900, path: path);

    final gesture =
        await toggleFromHoveredArrow(tester, path, expectActions: true);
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
