// glass_goals#478, reserved hover actions. Matt approved the layout of
// MEK-Org/goal-row-layout-prototype#1 at f31a0161 for the real app
// (gchat spaces/AAQA29JwOwg/messages/8T700_GSe-w.R5NdRDvOcfY):
// - the row reserves the hover actions' width before hover, including the
//   Download PDF slot on rows that can show it;
// - the title and breadcrumbs share what is left after the arrow, folding
//   middle crumbs first and truncating the title last;
// - the arrow sits right after the visible title;
// - nothing moves on hover, at any width.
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
    show
        Breadcrumb,
        CurrentStatusChip,
        GoalItemWidget,
        HoverActionsExtent,
        PathBreadcrumb;
import 'package:goals_widgets/src/goal_row_layout.dart'
    show GoalRowLayout, RenderGoalRowLayout;

const _toolbarKey = ValueKey('hover-toolbar');
const _slot = 32.0;
const _trailingPadding = 16.0;

/// A stand-in for the app's toolbar: 32px buttons, with the PDF slot left
/// empty until [pdfReady] turns true, the way delayed PDF detection works.
class _Toolbar extends StatelessWidget implements HoverActionsExtent {
  const _Toolbar({
    required this.labels,
    required this.onTap,
    this.reserveSlots,
    this.pdfReady,
  });

  final List<String> labels;
  final ValueChanged<String> onTap;

  /// Slots reported to the row; defaults to one per label.
  final int? reserveSlots;
  final ValueNotifier<bool>? pdfReady;

  @override
  double hoverActionsWidth(BuildContext context) =>
      (reserveSlots ?? labels.length) * _slot;

  Widget _button(String label) => SizedBox(
        key: ValueKey('action-$label'),
        width: _slot,
        height: _slot,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onTap(label),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final pdfReady = this.pdfReady;
    return Row(
      key: _toolbarKey,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final label in labels)
          if (label == 'PDF' && pdfReady != null)
            ValueListenableBuilder<bool>(
              valueListenable: pdfReady,
              builder: (context, ready, _) => ready
                  ? _button(label)
                  : const SizedBox(width: _slot, height: _slot),
            )
          else
            _button(label),
      ],
    );
  }
}

/// The row hides the status chip, rather than clipping it, once the name has
/// no room left beside it.
bool chipShown(WidgetTester tester) => tester
    .renderObject<RenderGoalRowLayout>(find.byType(GoalRowLayout))
    .statusShown;

const _threeActions = ['Work on', 'Done', 'More'];
const _pdfActions = ['Work on', 'Done', 'PDF', 'More'];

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
    worldContextProvider.add(WorldContext(time: DateTime(2026, 12, 1)));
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
      ('short', 'Short'),
      ('g0', 'Root'),
      ('mid', 'Mid'),
      ('hidden', 'Hidden'),
      ('near', 'Near'),
      ('leaf', 'Leaf goal'),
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

  Future<void> pumpRow(
    WidgetTester tester, {
    required double paneWidth,
    required GoalPath path,
    GoalPath? renderedPath,
    List<String> labels = _threeActions,
    int? reserveSlots,
    ValueNotifier<bool>? pdfReady,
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
                    hoverActionsBuilder: (_) => _Toolbar(
                      labels: labels,
                      onTap: actionTaps.add,
                      reserveSlots: reserveSlots,
                      pdfReady: pdfReady,
                    ),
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

  Finder arrow() => find.descendant(
        of: find.byType(GoalItemWidget),
        matching: find.byType(IconButton),
      );

  Finder action(String label) => find.byKey(ValueKey('action-$label'));

  /// Everything the row draws before the hover actions: each visible crumb or
  /// the name, the omission marker, the status chip and the arrow.
  Map<String, Rect> leadRects(WidgetTester tester) => {
        for (final (i, element) in find.byType(Breadcrumb).evaluate().indexed)
          'crumb$i': tester.getRect(find.byWidget(element.widget)),
        if (find.byType(PathBreadcrumb).evaluate().isNotEmpty)
          'path': tester.getRect(find.byType(PathBreadcrumb)),
        if (find.byType(PathBreadcrumb).evaluate().isEmpty)
          'name': tester.getRect(find
              .descendant(
                  of: find.byType(GoalItemWidget), matching: find.byType(Text))
              .first),
        for (final (i, element) in find.text('…').evaluate().indexed)
          'omission$i': tester.getRect(find.byWidget(element.widget)),
        if (chipShown(tester))
          'chip': tester.getRect(find.byType(CurrentStatusChip)),
        'arrow': tester.getRect(arrow()),
      };

  /// Master's order, which #478 keeps (glass_goals#487 review 6142015212):
  /// the name or breadcrumb path, the status chip, then the expand arrow.
  /// A shown chip sits right after the title and the arrow right after the
  /// chip; with the chip hidden, the arrow sits right after the title.
  void expectChipThenArrow(Map<String, Rect> lead, String why) {
    final title = lead['path'] ?? lead['name']!;
    final arrowRect = lead['arrow']!;
    final chip = lead['chip'];
    if (chip == null) {
      expect(arrowRect.left, moreOrLessEquals(title.right),
          reason: 'With the chip hidden the arrow sits right after the '
              'title$why.');
      return;
    }
    expect(chip.left, moreOrLessEquals(title.right),
        reason: 'The status chip sits right after the title$why.');
    expect(chip.right, lessThanOrEqualTo(arrowRect.left + 0.01),
        reason: 'The status chip comes before the arrow$why.');
    expect(arrowRect.left, moreOrLessEquals(chip.right),
        reason: 'The arrow sits right after the status chip$why.');
  }

  bool isTopHit(WidgetTester tester, Finder target, Offset point) {
    final box = tester.renderObject(target);
    return tester
        .hitTestOnBinding(point)
        .path
        .any((entry) => identical(entry.target, box));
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

  /// The hover actions sit in the reserved strip at the row's trailing edge,
  /// clear of everything else the row draws.
  void expectActionsInReservedStrip(
      WidgetTester tester, Map<String, Rect> lead, int reservedSlots) {
    final row = tester.getRect(find.byType(GoalItemWidget));
    final toolbar = tester.getRect(find.byKey(_toolbarKey));
    final stripLeft = row.right - _trailingPadding - reservedSlots * _slot;
    expect(toolbar.right, moreOrLessEquals(row.right - _trailingPadding),
        reason: 'The actions end at the row trailing padding.');
    expect(toolbar.left, greaterThanOrEqualTo(stripLeft - 0.01),
        reason: 'The actions stay inside the reserved strip.');
    for (final MapEntry(:key, :value) in lead.entries) {
      expect(value.right, lessThanOrEqualTo(stripLeft + 0.01),
          reason: '$key ends before the reserved strip.');
      expect(value.overlaps(toolbar), isFalse,
          reason: 'The actions must not cover $key.');
    }
  }

  /// Rests the mouse on the arrow, checks that nothing moved and the actions
  /// sit in the reserved strip, toggles both ways and clicks every action.
  Future<void> hoverToggleAndClick(
    WidgetTester tester,
    GoalPath path, {
    required List<String> labels,
    int? reserveSlots,
    String? context,
  }) async {
    final why = context == null ? '' : ' ($context)';
    expect(find.byKey(_toolbarKey), findsNothing);
    final before = leadRects(tester);
    expectChipThenArrow(before, why);
    final resting = before['arrow']!.center;

    final gesture = await createMouse(tester);
    await moveMouse(tester, gesture, resting);
    expect(find.byKey(_toolbarKey), findsOneWidget);
    expect(leadRects(tester), before, reason: 'Nothing moves on hover$why.');
    expectActionsInReservedStrip(tester, before, reserveSlots ?? labels.length);
    expect(isTopHit(tester, arrow(), resting), isTrue,
        reason: 'The arrow wins the hit test at its resting point$why.');

    await clickAt(tester, gesture, resting);
    expect(expandCalls, [path], reason: 'The arrow expands$why.');
    expect(find.byIcon(Icons.arrow_drop_down), findsOneWidget);
    expect(leadRects(tester), before, reason: 'Expanding moves nothing$why.');
    await clickAt(tester, gesture, resting);
    expect(expandCalls, [path, path], reason: 'The arrow collapses$why.');
    expect(find.byIcon(Icons.arrow_right), findsOneWidget);
    expect(leadRects(tester), before, reason: 'Collapsing moves nothing$why.');
    expect(selectCalls, isEmpty, reason: 'Arrow clicks are not row taps$why.');

    for (final label in labels) {
      final center = tester.getCenter(action(label));
      expect(isTopHit(tester, action(label), center), isTrue,
          reason: '$label is reachable$why.');
      await clickAt(tester, gesture, center);
    }
    expect(actionTaps, labels, reason: 'Every action click lands$why.');
    expect(expandCalls.length, 2, reason: 'Action clicks do not toggle$why.');
    expect(leadRects(tester), before, reason: 'Nothing moved$why.');
    await gesture.removePointer();
    hoverEventStream.add(null);
    await tester.pumpAndSettle();
  }

  // Down to the prototype's 248px minimum pane, up to a wide pane.
  const widths = [248.0, 280.0, 320.0, 360.0, 420.0, 480.0, 560.0, 900.0];
  final rows = <(String, GoalPath, GoalPath?)>[
    ('short name', const GoalPath(['short']), null),
    ('long name', const GoalPath(['long']), null),
    (
      'breadcrumbs',
      const GoalPath(['leaf']),
      const GoalPath(['g0', 'mid', 'hidden', 'near', 'leaf']),
    ),
  ];

  for (final (actionsLabel, labels) in [
    ('Work on, Done, More', _threeActions),
    ('with Download PDF', _pdfActions),
  ]) {
    for (final (rowLabel, path, renderedPath) in rows) {
      testWidgets(
          'width sweep, $rowLabel, $actionsLabel: nothing moves on hover',
          (tester) async {
        setViewport(tester, const Size(1000, 300));
        final chipSeen = <double, bool>{};
        for (final width in widths) {
          expandCalls.clear();
          selectCalls.clear();
          actionTaps.clear();
          await pumpRow(tester,
              paneWidth: width,
              path: path,
              renderedPath: renderedPath,
              labels: labels);
          await hoverToggleAndClick(tester, path,
              labels: labels, context: '${width}px');
          chipSeen[width] = chipShown(tester);
        }
        // A goal with no status shows the To Do chip, as on a fresh guest
        // Home row, so the sweep checks the order with the chip shown and,
        // for the long name, with it hidden.
        expect(chipSeen[900.0], isTrue,
            reason: 'The wide pane shows the To Do chip.');
        expect(find.text('To Do'), findsOneWidget);
        if (rowLabel == 'long name') {
          expect(chipSeen[248.0], isFalse,
              reason: 'The narrowest pane hides the chip.');
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('middle crumbs fold before the title truncates', (tester) async {
    setViewport(tester, const Size(1000, 300));
    const path = GoalPath(['leaf']);
    const rendered = GoalPath(['g0', 'mid', 'hidden', 'near', 'leaf']);
    var sawFolded = false;
    var sawTruncated = false;
    for (var width = 248.0; width <= 900; width += 8) {
      await pumpRow(tester,
          paneWidth: width, path: path, renderedPath: rendered);
      final crumbs = find.byType(Breadcrumb).evaluate().toList();
      final truncated = tester.getSize(find.text('Leaf goal')).width + 0.5 <
          _naturalWidth(tester, 'Leaf goal');
      final folded = find.text('…').evaluate().isNotEmpty;
      if (truncated) {
        sawTruncated = true;
        expect(crumbs.length, lessThanOrEqualTo(2),
            reason: 'At ${width}px the title truncates only once every '
                'middle crumb has folded.');
        // Below room for `… >` the existing fallback shows the title alone.
        expect(folded || crumbs.length == 1, isTrue);
      }
      if (folded) sawFolded = true;
      expectChipThenArrow(leadRects(tester), ' at ${width}px');
    }
    expect(sawFolded, isTrue);
    expect(sawTruncated, isTrue);
  });

  testWidgets('delayed PDF detection fills the reserved slot in place',
      (tester) async {
    setViewport(tester, const Size(1000, 300));
    const path = GoalPath(['long']);
    final pdfReady = ValueNotifier(false);
    addTearDown(pdfReady.dispose);
    await pumpRow(tester,
        paneWidth: 360, path: path, labels: _pdfActions, pdfReady: pdfReady);
    final before = leadRects(tester);

    final gesture = await createMouse(tester);
    await moveMouse(tester, gesture, before['arrow']!.center);
    expect(action('PDF'), findsNothing);
    expect(leadRects(tester), before);
    expectActionsInReservedStrip(tester, before, 4);
    final pending = {
      for (final label in ['Work on', 'Done', 'More'])
        label: tester.getRect(action(label)),
    };

    pdfReady.value = true;
    await tester.pumpAndSettle();
    expect(action('PDF'), findsOneWidget);
    expect(leadRects(tester), before,
        reason: 'PDF detection landing during hover moves nothing.');
    for (final MapEntry(:key, :value) in pending.entries) {
      expect(tester.getRect(action(key)), value,
          reason: '$key keeps its place when PDF detection lands.');
    }
    expectActionsInReservedStrip(tester, before, 4);
    await clickAt(tester, gesture, tester.getCenter(action('PDF')));
    expect(actionTaps, ['PDF']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a toolbar wider than its reservation still yields to the arrow',
      (tester) async {
    setViewport(tester, const Size(1000, 300));
    const path = GoalPath(['long']);
    await pumpRow(tester,
        paneWidth: 320, path: path, labels: _pdfActions, reserveSlots: 3);
    final before = leadRects(tester);
    final gesture = await createMouse(tester);
    await moveMouse(tester, gesture, before['arrow']!.center);
    expect(leadRects(tester), before);
    final toolbar = tester.getRect(find.byKey(_toolbarKey));
    expect(toolbar.overlaps(before['arrow']!), isFalse);
    expect(isTopHit(tester, arrow(), before['arrow']!.center), isTrue);
    for (final label in _pdfActions) {
      await clickAt(tester, gesture, tester.getCenter(action(label)));
    }
    expect(actionTaps, _pdfActions);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow viewport reserves nothing and shows no actions',
      (tester) async {
    setViewport(tester, const Size(420, 300));
    const path = GoalPath(['long']);
    await pumpRow(tester, paneWidth: 420, path: path);
    final before = leadRects(tester);
    expect(before['arrow']!.right, greaterThan(420 - 2 * _slot),
        reason: 'Without hover actions the title uses the whole row.');
    expectChipThenArrow(before, ' (narrow viewport)');
    final gesture = await createMouse(tester);
    await moveMouse(tester, gesture, before['arrow']!.center);
    expect(find.byKey(_toolbarKey), findsNothing);
    expect(leadRects(tester), before);
    await clickAt(tester, gesture, before['arrow']!.center);
    await clickAt(tester, gesture, before['arrow']!.center);
    expect(expandCalls, [path, path]);
  });

  testWidgets('touch keeps the reserved layout and toggles both ways',
      (tester) async {
    setViewport(tester, const Size(1000, 300));
    hasMouseProvider.add(false);
    const path = GoalPath(['long']);
    await pumpRow(tester, paneWidth: 280, path: path);
    final before = leadRects(tester);
    final row = tester.getRect(find.byType(GoalItemWidget));
    expect(before['arrow']!.right,
        lessThanOrEqualTo(row.right - _trailingPadding - 3 * _slot + 0.01));
    await tester.tap(arrow());
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.arrow_drop_down), findsOneWidget);
    await tester.tap(arrow());
    await tester.pumpAndSettle();
    expect(expandCalls, [path, path]);
    expect(leadRects(tester), before);
    expect(find.byKey(_toolbarKey), findsNothing);
  });
}

double _naturalWidth(WidgetTester tester, String text) {
  final element = tester.element(find.text(text));
  final widget = element.widget as Text;
  final painter = TextPainter(
    text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(element).style.merge(widget.style)),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}
