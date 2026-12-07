// The goal row's hover actions across pane widths. glass_goals#478 kept the
// expansion arrow visible and clickable by reserving the actions' width at
// rest; glass_goals#537 drops the reservation and brings the actions back
// into the row:
// - at rest the title, chip and arrow use the row's full width, with no
//   slot held for the actions (Download PDF included);
// - on hover the actions join the row at its trailing edge, at their own
//   width, and the title or path gives up just that width, so a leading `…`
//   keeps its x;
// - the arrow sits right after the visible title and chip, clear of the
//   actions, and stays clickable, at any width.
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goals_core/model.dart' show GoalPath, WorldContext;
import 'package:goals_core/sync.dart'
    show GoalDelta, MemoryLocalStore, MemoryPersistenceService, SyncClient;
import 'package:goals_ui_core/core.dart'
    show
        DragEventType,
        GoalDragDetails,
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
        GoalItemDragHandle,
        GoalItemWidget,
        PathBreadcrumb;
import 'package:goals_widgets/src/goal_row_layout.dart'
    show GoalRowLayout, RenderGoalRowLayout;

const _toolbarKey = ValueKey('hover-toolbar');
const _slot = 32.0;
const _trailingPadding = 16.0;

/// A stand-in for the app's toolbar: 32px buttons, with the PDF button
/// absent until [pdfReady] turns true, the way the app's delayed PDF
/// detection adds it.
class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.labels,
    required this.onTap,
    this.pdfReady,
  });

  final List<String> labels;
  final ValueChanged<String> onTap;
  final ValueNotifier<bool>? pdfReady;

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
              builder: (context, ready, _) =>
                  ready ? _button(label) : const SizedBox.shrink(),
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
    ValueNotifier<bool>? pdfReady,
    GoalItemDragHandle dragHandle = GoalItemDragHandle.none,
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
                    dragHandle: dragHandle,
                    hoverActionsBuilder: (_) => _Toolbar(
                      labels: labels,
                      onTap: actionTaps.add,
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

  /// Master's order, which #478 keeps (glass_goals#487 review 6142015212):
  /// the name or breadcrumb path, the status chip, then the expand arrow.
  /// A shown chip sits right after the title and the arrow right after the
  /// chip; with the chip hidden, the arrow sits right after the title. When
  /// the hover actions do not fit after the resting arrow they sit right
  /// before it (#537 product pass), between the title or chip and the arrow.
  void expectChipThenArrow(WidgetTester tester, Map<String, Rect> lead,
      String why) {
    final title = lead['path'] ?? lead['name']!;
    final arrowRect = lead['arrow']!;
    final chip = lead['chip'];
    final toolbar = find.byKey(_toolbarKey);
    final bar = toolbar.evaluate().isEmpty ? null : tester.getRect(toolbar);
    final beforeArrow = bar != null && bar.right <= arrowRect.left + 0.01;
    if (chip != null) {
      expect(chip.left, moreOrLessEquals(title.right),
          reason: 'The status chip sits right after the title$why.');
    }
    if (beforeArrow) {
      expect(
          chip?.right ??
              (lead.containsKey('path')
                  ? inkRight(find.byType(PathBreadcrumb))
                  : title.right),
          lessThanOrEqualTo(bar.left + 0.01),
          reason: 'The title and chip end before the actions, which sit '
              'before the arrow$why.');
      return;
    }
    if (chip == null) {
      expect(arrowRect.left, moreOrLessEquals(title.right),
          reason: 'With the chip hidden the arrow sits right after the '
              'title$why.');
      return;
    }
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

  /// At rest no actions show and nothing is held back for them: the
  /// title's width budget, the chip and the arrow reach the row's trailing
  /// edge.
  void expectFillsRow(WidgetTester tester, Map<String, Rect> lead, String why) {
    expect(find.byKey(_toolbarKey), findsNothing);
    final row = tester.getRect(find.byType(GoalItemWidget));
    expect(row.right - _budgetEnd(tester, lead), lessThan(1.0),
        reason: 'At rest the row holds no room for the actions$why.');
  }

  /// The hover actions sit in the row at their own width: at its trailing
  /// edge, after the arrow, when they fit there, else right before the
  /// arrow, which stays at its resting x (#537 product pass). They are clear
  /// of everything else the row draws, and the title gave up only their
  /// width.
  void expectActionsInRow(WidgetTester tester, Map<String, Rect> lead,
      int buttons, String why) {
    final row = tester.getRect(find.byType(GoalItemWidget));
    final toolbar = tester.getRect(find.byKey(_toolbarKey));
    final arrowRect = lead['arrow']!;
    final afterArrow = arrowRect.right <= toolbar.left + 0.01;
    expect(toolbar.right,
        moreOrLessEquals((afterArrow ? row.right : arrowRect.left) -
            _trailingPadding),
        reason: afterArrow
            ? 'After the arrow, the actions end at the row trailing '
                'padding$why.'
            : 'Otherwise the actions end, with their trailing padding, at '
                'the arrow$why.');
    expect(toolbar.width, moreOrLessEquals(buttons * _slot),
        reason: 'The actions take their own width$why.');
    for (final MapEntry(:key, :value) in lead.entries) {
      expect(value.overlaps(toolbar), isFalse,
          reason: 'The actions must not cover $key$why.');
      if (key == 'arrow') continue;
      expect(value.right, lessThanOrEqualTo(toolbar.left + 0.01),
          reason: '$key ends before the actions$why.');
    }
    expect(
        toolbar.left -
            (_budgetEnd(tester, lead) - (afterArrow ? 0.0 : arrowRect.width)),
        lessThan(0.01),
        reason: 'The title gives up only the width of the actions$why.');
  }

  /// Rests the mouse on the arrow. The actions join the row; a leading `…`
  /// keeps its x; the arrow still follows the title and chip and wins the
  /// hit test where it now sits, toggles both ways without moving, and every
  /// action click lands. Leaving the row restores the resting layout.
  /// Returns whether the hovered row showed the chip.
  Future<bool> hoverToggleAndClick(
    WidgetTester tester,
    GoalPath path, {
    required List<String> labels,
    String? context,
  }) async {
    final why = context == null ? '' : ' ($context)';
    final before = leadRects(tester);
    expectFillsRow(tester, before, why);
    expectChipThenArrow(tester, before, why);

    final gesture = await createMouse(tester);
    await moveMouse(tester, gesture, before['arrow']!.center);
    expect(find.byKey(_toolbarKey), findsOneWidget);
    final hovered = leadRects(tester);
    expect(hovered['arrow'], before['arrow'],
        reason: 'Hover leaves the arrow under the pointer (#537 product '
            'pass)$why.');
    expectChipThenArrow(tester, hovered, why);
    expectActionsInRow(tester, hovered, labels.length, why);
    final hoveredChipShown = chipShown(tester);
    if (before['omission0'] case final omission?) {
      if (hovered['omission0'] case final hoveredOmission?) {
        expect(hoveredOmission.left, moreOrLessEquals(omission.left),
            reason: '… keeps its x on hover$why.');
      } else {
        // Too narrow for `… >` once the actions show: the existing fallback
        // shows the row's own crumb alone.
        expect(find.byType(Breadcrumb), findsOneWidget,
            reason: '… goes only for the crumb-alone fallback$why.');
      }
    }
    final arrowPoint = hovered['arrow']!.center;
    await moveMouse(tester, gesture, arrowPoint);
    expect(leadRects(tester), hovered,
        reason: 'Moving within the hovered row moves nothing$why.');
    expect(isTopHit(tester, arrow(), arrowPoint), isTrue,
        reason: 'The arrow wins the hit test with the actions showing$why.');

    await clickAt(tester, gesture, arrowPoint);
    expect(expandCalls, [path], reason: 'The arrow expands$why.');
    expect(find.byIcon(Icons.arrow_drop_down), findsOneWidget);
    expect(leadRects(tester), hovered, reason: 'Expanding moves nothing$why.');
    await clickAt(tester, gesture, arrowPoint);
    expect(expandCalls, [path, path], reason: 'The arrow collapses$why.');
    expect(find.byIcon(Icons.arrow_right), findsOneWidget);
    expect(leadRects(tester), hovered, reason: 'Collapsing moves nothing$why.');
    expect(selectCalls, isEmpty, reason: 'Arrow clicks are not row taps$why.');

    for (final label in labels) {
      final center = tester.getCenter(action(label));
      expect(isTopHit(tester, action(label), center), isTrue,
          reason: '$label is reachable$why.');
      await clickAt(tester, gesture, center);
    }
    expect(actionTaps, labels, reason: 'Every action click lands$why.');
    expect(expandCalls.length, 2, reason: 'Action clicks do not toggle$why.');
    expect(leadRects(tester), hovered, reason: 'Nothing moved$why.');
    await gesture.removePointer();
    hoverEventStream.add(null);
    await tester.pumpAndSettle();
    expect(leadRects(tester), before,
        reason: 'Leaving the row restores its resting layout$why.');
    return hoveredChipShown;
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
          'width sweep, $rowLabel, $actionsLabel: full width at rest, actions '
          'in the row on hover',
          (tester) async {
        setViewport(tester, const Size(1000, 300));
        final chipSeen = <double, bool>{};
        final hoveredChipSeen = <double, bool>{};
        for (final width in widths) {
          expandCalls.clear();
          selectCalls.clear();
          actionTaps.clear();
          await pumpRow(tester,
              paneWidth: width,
              path: path,
              renderedPath: renderedPath,
              labels: labels);
          hoveredChipSeen[width] = await hoverToggleAndClick(tester, path,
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
          expect(chipSeen[248.0], isTrue,
              reason: 'At rest the narrowest pane has room for the chip.');
          expect(hoveredChipSeen[248.0], isFalse,
              reason: 'With the actions showing, the narrowest pane hides '
                  'the chip.');
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  // #537 product pass on the narrowest pane: the arrow stays where it
  // rests, and the actions may use the spare padding in the bullet's box
  // only while the visible bullet, its drag target and every action button
  // stay usable.
  for (final (actionsLabel, labels) in [
    ('Work on, Done, More', _threeActions),
    ('with Download PDF', _pdfActions),
  ]) {
    for (final name in const ['short', 'long']) {
      testWidgets(
          'narrow pane, $name name, $actionsLabel, bullet drag handle: the '
          'bullet, its drag target and every action stay usable on hover',
          (tester) async {
        setViewport(tester, const Size(1000, 300));
        for (final width in const [
          184.0, 200.0, 216.0, 232.0, 248.0, 264.0, 280.0, 320.0
        ]) {
          final why = ' (${width}px)';
          final path = GoalPath([name]);
          expandCalls.clear();
          actionTaps.clear();
          await pumpRow(tester,
              paneWidth: width,
              path: path,
              labels: labels,
              dragHandle: GoalItemDragHandle.bullet);
          final handle = find.byType(Draggable<GoalDragDetails>);
          expect(handle, findsOneWidget);
          final restingHandle = tester.getRect(handle);
          final before = leadRects(tester);
          final gesture = await createMouse(tester);
          await moveMouse(tester, gesture, before['arrow']!.center);
          expect(find.byKey(_toolbarKey), findsOneWidget);
          final hovered = leadRects(tester);
          final bar = tester.getRect(find.byKey(_toolbarKey));
          final row = tester.getRect(find.byType(GoalItemWidget));
          // The actions start past the bullet's dot (uiUnit(7)); their blank
          // trailing padding may go under the arrow.
          const actionsMinLeft = 28.0;
          final fitsBeforeRestingArrow =
              actionsMinLeft + labels.length * _slot <=
                  before['arrow']!.left + 0.01;
          if (fitsBeforeRestingArrow) {
            expect(hovered['arrow'], before['arrow'],
                reason: 'The arrow stays under the pointer$why.');
          } else {
            // Only where no placement keeps both the bullet and the buttons
            // clear does the arrow move, right and as little as it must.
            expect(hovered['arrow']!.left,
                greaterThanOrEqualTo(before['arrow']!.left),
                reason: 'The arrow moves only right$why.');
            expect(hovered['arrow']!.right, lessThanOrEqualTo(row.right + 0.01),
                reason: 'The arrow stays in the row$why.');
            expect(
                hovered['arrow']!.left,
                moreOrLessEquals(math.min(actionsMinLeft + labels.length * _slot,
                    row.right - hovered['arrow']!.width)),
                reason: 'The arrow moves no further than the buttons need$why.');
          }
          expect(bar.left, greaterThanOrEqualTo(actionsMinLeft - 0.01),
              reason: 'The actions start past the bullet$why.');
          if (hovered['arrow']!.left >= bar.right - 0.01) {
            expect(isTopHit(tester, arrow(), hovered['arrow']!.center), isTrue,
                reason: 'The arrow is reachable$why.');
          }
          expect(tester.getRect(handle), restingHandle,
              reason: 'The bullet keeps its place$why.');
          final dot = Rect.fromCenter(
              center: restingHandle.center, width: 6, height: 6);
          expect(bar.overlaps(dot), isFalse,
              reason: 'The actions leave the visible bullet uncovered$why.');
          final hits = tester
              .hitTestOnBinding(restingHandle.center)
              .path
              .map((e) => e.target)
              .toList();
          for (final label in labels) {
            expect(hits, isNot(contains(tester.renderObject(action(label)))),
                reason: 'A pointer on the bullet does not reach $label$why.');
          }
          expect(isTopHit(tester, handle, restingHandle.center), isTrue,
              reason: 'A pointer on the bullet reaches its drag target$why.');
          for (final label in labels) {
            final center = tester.getCenter(action(label));
            expect(isTopHit(tester, action(label), center), isTrue,
                reason: '$label is reachable$why.');
            expect(isTopHit(tester, handle, center), isFalse,
                reason: 'A click on $label does not start a drag$why.');
            await clickAt(tester, gesture, center);
          }
          expect(actionTaps, labels, reason: 'Every action click lands$why.');
          await clickAt(tester, gesture, hovered['arrow']!.center);
          expect(expandCalls, [path], reason: 'The arrow expands$why.');
          await gesture.removePointer();
          hoverEventStream.add(null);
          await tester.pumpAndSettle();
          expandedGoalsProvider.add([]);
          await tester.pumpAndSettle();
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
      expectChipThenArrow(tester, leadRects(tester), ' at ${width}px');
    }
    expect(sawFolded, isTrue);
    expect(sawTruncated, isTrue);
  });

  testWidgets(
      'delayed PDF detection adds its button in the row; the title gives up '
      'its width and … keeps its x', (tester) async {
    setViewport(tester, const Size(1000, 300));
    const path = GoalPath(['leaf']);
    final pdfReady = ValueNotifier(false);
    addTearDown(pdfReady.dispose);
    await pumpRow(tester,
        paneWidth: 360,
        path: path,
        renderedPath: const GoalPath(['g0', 'mid', 'hidden', 'near', 'leaf']),
        labels: _pdfActions,
        pdfReady: pdfReady);
    final rest = leadRects(tester);
    expectFillsRow(tester, rest, ' (PDF row at rest)');

    final gesture = await createMouse(tester);
    await moveMouse(tester, gesture, rest['arrow']!.center);
    expect(action('PDF'), findsNothing);
    expectActionsInRow(tester, leadRects(tester), 3, ' (before detection)');

    pdfReady.value = true;
    await tester.pumpAndSettle();
    expect(action('PDF'), findsOneWidget);
    final detected = leadRects(tester);
    expectActionsInRow(tester, detected, 4, ' (after detection)');
    expectChipThenArrow(tester, detected, ' (after detection)');
    expect(detected['arrow'], rest['arrow'],
        reason: 'The arrow stays where it rests when PDF detection lands.');
    expect(detected['omission0']?.left,
        moreOrLessEquals(rest['omission0']!.left),
        reason: '… keeps its x when PDF detection lands.');
    await clickAt(tester, gesture, tester.getCenter(action('PDF')));
    expect(actionTaps, ['PDF']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'a row too narrow for the actions still keeps the arrow visible and '
      'clickable', (tester) async {
    setViewport(tester, const Size(1000, 300));
    const path = GoalPath(['long']);
    // Bullet (40) + arrow (32) + four actions and padding (144) > 200.
    await pumpRow(tester, paneWidth: 200, path: path, labels: _pdfActions);
    final gesture = await createMouse(tester);
    await moveMouse(tester, gesture, leadRects(tester)['arrow']!.center);
    final hovered = leadRects(tester);
    final row = tester.getRect(find.byType(GoalItemWidget));
    expect(find.byKey(_toolbarKey), findsOneWidget);
    // The actions end at the arrow's left edge where they can, and never
    // start before the row; the arrow paints and hit-tests above them.
    expect(hovered['arrow']!.left, greaterThanOrEqualTo(row.left));
    expect(hovered['arrow']!.right, lessThanOrEqualTo(row.right));
    final arrowPoint = hovered['arrow']!.center;
    expect(isTopHit(tester, arrow(), arrowPoint), isTrue);
    await clickAt(tester, gesture, arrowPoint);
    expect(expandCalls, [path]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow viewport shows no actions',
      (tester) async {
    setViewport(tester, const Size(420, 300));
    const path = GoalPath(['long']);
    await pumpRow(tester, paneWidth: 420, path: path);
    final before = leadRects(tester);
    expect(before['arrow']!.right, greaterThan(420 - 2 * _slot),
        reason: 'Without hover actions the title uses the whole row.');
    expectChipThenArrow(tester, before, ' (narrow viewport)');
    final gesture = await createMouse(tester);
    await moveMouse(tester, gesture, before['arrow']!.center);
    expect(find.byKey(_toolbarKey), findsNothing);
    expect(leadRects(tester), before);
    await clickAt(tester, gesture, before['arrow']!.center);
    await clickAt(tester, gesture, before['arrow']!.center);
    expect(expandCalls, [path, path]);
  });

  testWidgets('touch uses the full row width and toggles both ways',
      (tester) async {
    setViewport(tester, const Size(1000, 300));
    hasMouseProvider.add(false);
    const path = GoalPath(['long']);
    await pumpRow(tester, paneWidth: 280, path: path);
    final before = leadRects(tester);
    final row = tester.getRect(find.byType(GoalItemWidget));
    expect(before['arrow']!.right, moreOrLessEquals(row.right),
        reason: 'With no hover the title, chip and arrow fill the row.');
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

/// Where the row's members could reach: the lead's (bullet and title)
/// width budget from `GoalRowLayout`, then the chip and the arrow. A title
/// that truncates fills its budget; a short one, or a path of whole crumbs,
/// ends short of it. Where the name keeps a minimum width and the chip is
/// hidden to make room, the budget runs past the row's edge.
double _budgetEnd(WidgetTester tester, Map<String, Rect> lead) {
  final leadRow = find
      .descendant(of: find.byType(GoalRowLayout), matching: find.byType(Row))
      .first;
  return tester.getTopLeft(leadRow).dx +
      tester.renderObject<RenderBox>(leadRow).constraints.maxWidth +
      tester.getSize(find.byType(CurrentStatusChip)).width +
      lead['arrow']!.width;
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
