// glass_goals#537: the hover actions are ordinary members of the goal row
// again. At rest the path, status chip and expansion arrow use the row's
// whole width (no space is held back for the actions, Download PDF
// included). On hover the actions join the row and the path gives up only
// the width they need, contracting from the start, so the leading `…` stays
// at the left edge. The actions always sit at the row's trailing edge,
// after the arrow, at every width (glass_goals#549): the arrow moves left
// with the path instead, and stays visible and clickable. A row being
// edited inline does not move under the caret.
import 'dart:async' show Timer;

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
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
    show Breadcrumb, CurrentStatusChip, GoalItemWidget, GoalItemDragHandle, GoalNameField,
        GoalRowActions, GoalRowActionsController, GoalRowActionsScope;
import 'package:goals_widgets/src/goal_row_layout.dart'
    show GoalRowLayout, RenderGoalRowLayout;

import 'support/goal_name_field.dart';

const _slot = 32.0;
const _trailingPadding = 16.0;

const _omissionKey = ValueKey('omitted-breadcrumbs-ellipsis');

/// A stand-in for the app's toolbar: one 32px button per label.
class _Toolbar extends StatelessWidget {
  const _Toolbar({required this.rowKey, required this.labels, required this.onTap});

  final String rowKey;
  final List<String> labels;
  final void Function(String row, String label) onTap;

  @override
  Widget build(BuildContext context) => Row(
        key: ValueKey('toolbar:$rowKey'),
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final label in labels)
            SizedBox(
              key: ValueKey('action:$rowKey:$label'),
              width: _slot,
              height: _slot,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onTap(rowKey, label),
              ),
            ),
        ],
      );
}

/// A menu-capable stand-in for the application's touch actions.
class _TouchToolbar extends StatefulWidget implements GoalRowActions {
  const _TouchToolbar();

  @override
  State<_TouchToolbar> createState() => _TouchToolbarState();
}

class _TouchToolbarState extends State<_TouchToolbar> {
  final menu = MenuController();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    GoalRowActionsScope.maybeOf(context)?.controller.openMore =
        (position) => menu.open(position: position);
  }

  @override
  Widget build(BuildContext context) => MenuAnchor(
        controller: menu,
        menuChildren: [
          MenuItemButton(onPressed: () {}, child: const Text('More menu item')),
        ],
        child: const SizedBox.shrink(),
      );
}

/// A toolbar whose Download PDF button lands after it first shows, as the
/// app's does once its PDF check returns.
class _LateToolbar extends StatefulWidget {
  const _LateToolbar({required this.rowKey, required this.onTap});

  final String rowKey;
  final void Function(String row, String label) onTap;

  static const delay = Duration(milliseconds: 300);

  @override
  State<_LateToolbar> createState() => _LateToolbarState();
}

class _LateToolbarState extends State<_LateToolbar> {
  late final Timer _timer;
  var _pdf = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(_LateToolbar.delay, () => setState(() => _pdf = true));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Toolbar(
      rowKey: widget.rowKey,
      labels: _pdf ? _pdfActions : _threeActions,
      onTap: widget.onTap);
}

const _threeActions = ['Work on', 'Done', 'More'];
const _pdfActions = ['PDF', 'Work on', 'Done', 'More'];

class _Row {
  const _Row(this.key, this.path,
      {this.rendered, this.labels = _threeActions, this.latePdf = false,
       this.touchActions = false, this.noActions = false,
       this.dragHandle = GoalItemDragHandle.none});
  final String key;
  final GoalPath path;
  final GoalPath? rendered;
  final List<String> labels;

  /// Download PDF lands after the toolbar first shows ([labels] unused).
  final bool latePdf;
  final bool touchActions;
  final bool noActions;
  final GoalItemDragHandle dragHandle;
}

/// Desktop web: the app's platform, where hover and inline editing apply.
class _Desktop extends TestVariant<TargetPlatform> {
  @override
  Iterable<TargetPlatform> get values => const [TargetPlatform.macOS];

  @override
  String describeValue(TargetPlatform value) => value.name;

  @override
  Future<void> setUp(TargetPlatform value) async {
    debugDefaultTargetPlatformOverride = value;
  }

  @override
  Future<void> tearDown(TargetPlatform value, void memento) async {
    debugDefaultTargetPlatformOverride = null;
  }
}

final _desktop = _Desktop();

void main() {
  late SyncClient client;
  late List<GoalPath> expandCalls;
  late List<String> actionTaps;

  setUp(() async {
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    expandedGoalsProvider.add([]);
    hasMouseProvider.add(true);
    hoverEventStream.add(null);
    dragEventProvider.add(DragEventType.none);
    worldContextProvider.add(WorldContext(time: DateTime(2026, 12, 7)));
    expandCalls = [];
    actionTaps = [];

    client = SyncClient(
      localStore: MemoryLocalStore(),
      persistenceService: MemoryPersistenceService(),
    );
    await client.init();
    for (final (id, text) in [
      // The test font draws every character 1em wide, so these are short:
      // the whole path fits a wide pane at rest but not beside the buttons.
      ('root', 'Con Law'),
      ('part', 'Part II'),
      ('chapter', 'Commerce'),
      ('section', 'Limits'),
      ('leaf', 'Gibbons'),
      ('leaf2', 'Wickard'),
      ('leaf3', 'Lopez'),
      ('leaf4', 'Raich'),
      ('long', 'A goal whose own name is long enough to fill a narrow pane'),
    ]) {
      await client.modifyGoal(GoalDelta(id: id, text: text));
    }
  });

  tearDown(() {
    hoverEventStream.add(null);
    textFocusProvider.add(null);
    client.dispose();
  });

  const ancestors = ['root', 'part', 'chapter', 'section'];
  GoalPath rendered(String leaf) => GoalPath([...ancestors, leaf]);

  _Row pathRow(String key, String leaf,
          {List<String> labels = _threeActions, bool latePdf = false}) =>
      _Row(key, GoalPath(['container', leaf]),
          rendered: rendered(leaf), labels: labels, latePdf: latePdf);

  Future<void> pumpRows(
    WidgetTester tester, {
    required double paneWidth,
    required List<_Row> rows,
    double viewportWidth = 1000,
  }) async {
    tester.view.physicalSize = Size(viewportWidth, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          child: Builder(builder: (context) {
            final empty = GoalActionsContext.empty(child: const SizedBox());
            return GoalActionsContext(
              onSelected: empty.onSelected,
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
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final row in rows)
                        GoalItemWidget(
                          key: ValueKey('row:${row.key}'),
                          path: row.path,
                          renderedPath: row.rendered,
                          hasRenderableChildren: true,
                          dragHandle: row.dragHandle,
                          hoverActionsBuilder: (_) => row.noActions
                              ? Container()
                              : row.touchActions
                              ? const _TouchToolbar()
                              : row.latePdf
                              ? _LateToolbar(
                                  rowKey: row.key,
                                  onTap: (r, label) =>
                                      actionTaps.add('$r:$label'),
                                )
                              : _Toolbar(
                                  rowKey: row.key,
                                  labels: row.labels,
                                  onTap: (r, label) =>
                                      actionTaps.add('$r:$label'),
                                ),
                        ),
                    ],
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

  Finder rowFinder(String key) => find.byKey(ValueKey('row:$key'));
  Finder inRow(String key, Finder finder) =>
      find.descendant(of: rowFinder(key), matching: finder);
  Finder toolbar(String key) => find.byKey(ValueKey('toolbar:$key'));
  Finder action(String key, String label) =>
      find.byKey(ValueKey('action:$key:$label'));
  Finder arrow(String key) => inRow(key, find.byType(IconButton));
  Finder omission(String key) => inRow(key, find.byKey(_omissionKey));

  Rect? rectOf(WidgetTester tester, Finder finder) =>
      finder.evaluate().isEmpty ? null : tester.getRect(finder);

  bool statusShown(WidgetTester tester, String key) => tester
      .renderObject<RenderGoalRowLayout>(inRow(key, find.byType(GoalRowLayout)))
      .statusShown;

  /// What the row draws besides its actions: each visible crumb (or the
  /// name), the `…`, the status chip (unless hidden for lack of room) and
  /// the arrow.
  /// The crumbs drawn in the row itself, not those listed in its `…`
  /// popover (which hangs below the row but belongs to it).
  List<Rect> crumbRects(WidgetTester tester, String key) {
    final row = tester.getRect(rowFinder(key));
    return [
      for (final element in inRow(key, find.byType(Breadcrumb)).evaluate())
        if (tester.getRect(find.byWidget(element.widget)) case final rect
            when row.contains(rect.center))
          rect,
    ];
  }

  Map<String, Rect> leadRects(WidgetTester tester, String key) => {
        for (final (i, rect) in crumbRects(tester, key).indexed)
          'crumb$i': rect,
        if (inRow(key, find.byType(Breadcrumb)).evaluate().isEmpty &&
            inRow(key, find.byType(GoalNameField)).evaluate().isEmpty)
          'name': tester.getRect(inRow(key, find.byType(Text)).first),
        if (rectOf(tester, omission(key)) case final rect?) '…': rect,
        if (rectOf(tester, inRow(key, find.byType(CurrentStatusChip)))
            case final rect? when statusShown(tester, key))
          'chip': rect,
        'arrow': tester.getRect(arrow(key)),
      };

  bool isTopHit(WidgetTester tester, Finder target, Offset point) {
    final box = tester.renderObject(target);
    return tester
        .hitTestOnBinding(point)
        .path
        .any((entry) => identical(entry.target, box));
  }

  Future<TestGesture> createMouse(WidgetTester tester) async {
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: const Offset(999, 599));
    addTearDown(gesture.removePointer);
    await tester.pump();
    return gesture;
  }

  Future<void> moveMouse(
      WidgetTester tester, TestGesture gesture, Offset to) async {
    await gesture.moveTo(to);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    // A region that hover adds under the resting pointer (a `…`) is entered
    // after the frame that lays it out; give its hover delay time to run.
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
  }

  /// A held click (down, ~100 ms, up), as a person clicks.
  Future<void> heldClick(
      WidgetTester tester, TestGesture gesture, Offset at) async {
    await gesture.moveTo(at);
    await tester.pump();
    await gesture.down(at);
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pump();
    // The name field takes focus on a zero-delay timer after it mounts.
    await tester.pump(const Duration(milliseconds: 1));
    await tester.pump();
  }

  /// Where the row's members could reach: the lead's (bullet and title)
  /// width budget from `GoalRowLayout`, then the chip and the arrow. A title
  /// that truncates fills its budget; a path of whole crumbs can end short
  /// of it, by less than the next crumb.
  double budgetEnd(WidgetTester tester, String key) {
    final leadRow = inRow(
            key,
            find.descendant(
                of: find.byType(GoalRowLayout), matching: find.byType(Row)))
        .first;
    return tester.getTopLeft(leadRow).dx +
        tester.renderObject<RenderBox>(leadRow).constraints.maxWidth +
        tester.getSize(inRow(key, find.byType(CurrentStatusChip))).width +
        tester.getRect(arrow(key)).width;
  }

  /// 1. At rest nothing is held back for the actions: the lead's width
  /// budget, the chip and the arrow reach the row's trailing edge. A row
  /// whose last crumb (or name) is truncated also draws all the way to that
  /// edge; a path of whole crumbs can end short of its budget, by less than
  /// the next crumb.
  void expectFillsRowAtRest(WidgetTester tester, String key, String why,
      {bool truncated = false}) {
    expect(toolbar(key), findsNothing, reason: 'No actions at rest$why.');
    final row = tester.getRect(rowFinder(key));
    final end = budgetEnd(tester, key);
    expect(row.right - end, lessThan(1.0),
        reason: "At rest the row's width budget leaves no room for the "
            'buttons$why (short by ${row.right - end}).');
    if (truncated) {
      final arrowRect = tester.getRect(arrow(key));
      expect(row.right - arrowRect.right, lessThan(1.0),
          reason: 'A long row at rest fills its width, with no empty gap '
              'where the buttons would go$why '
              '(gap ${row.right - arrowRect.right}).');
    }
  }

  /// 2 and 3. The actions sit in the row at its trailing edge, after the
  /// arrow, at every width (glass_goals#549); the path gave up only their
  /// width; the arrow is clear of them. With [truncated], the row's last
  /// crumb or name is cut short, so the arrow sits right before the actions.
  void expectActionsInRow(
      WidgetTester tester, String key, List<String> labels, String why,
      {bool truncated = false}) {
    final row = tester.getRect(rowFinder(key));
    final bar = tester.getRect(toolbar(key));
    final lead = leadRects(tester, key);
    expect(bar.width, moreOrLessEquals(labels.length * _slot),
        reason: 'The toolbar is as wide as its visible buttons$why.');
    expect(bar.right, moreOrLessEquals(row.right - _trailingPadding),
        reason: 'The actions end at the row trailing padding$why.');
    for (final MapEntry(:key, :value) in lead.entries) {
      expect(value.right, lessThanOrEqualTo(bar.left + 0.01),
          reason: '$key ends before the actions$why.');
    }
    expect(bar.left - budgetEnd(tester, key), lessThan(0.01),
        reason: 'The row gives up only the width the buttons need$why.');
    if (truncated) {
      expect(bar.left - lead['arrow']!.right, lessThan(1.0),
          reason: 'The arrow sits right before the buttons$why.');
    }
  }

  for (final (paneLabel, paneWidth) in [('wide', 900.0), ('narrow', 420.0)]) {
    for (final (actionsLabel, labels) in [
      ('without Download PDF', _threeActions),
      ('with Download PDF', _pdfActions),
    ]) {
      testWidgets(
          '$paneLabel pane, $actionsLabel: a long path fills the row at '
          'rest; hover adds the buttons in the row, keeps … in place and its '
          'popover opening, and the arrow expands (#537 1-3, 5)',
          (tester) async {
        final row = pathRow('a', 'leaf', labels: labels);
        // A long path whose own goal's name is long too, so its last crumb
        // truncates, and a goal whose long name is not a path.
        final rows = [
          row,
          pathRow('f', 'long', labels: labels),
          _Row('n', const GoalPath(['long']), labels: labels),
        ];
        await pumpRows(tester, paneWidth: paneWidth, rows: rows);
        final why = ' ($paneLabel, $actionsLabel)';

        // 1. Fills the row at rest.
        expectFillsRowAtRest(tester, 'a', why);
        expectFillsRowAtRest(tester, 'f', why, truncated: true);
        expectFillsRowAtRest(tester, 'n', why, truncated: true);
        final rest = leadRects(tester, 'a');
        expect(toolbar('a'), findsNothing);

        // 2. Hover over the leading `…` (or the first crumb, which hover
        // folds into it in the wide pane).
        final gesture = await createMouse(tester);
        final restingPoint = (rest['…'] ?? rest['crumb0']!).centerLeft +
            const Offset(6, 0);
        await moveMouse(tester, gesture, restingPoint);
        expect(toolbar('a'), findsOneWidget, reason: 'Hover shows the actions$why.');
        expectActionsInRow(tester, 'a', labels, why);
        final hovered = leadRects(tester, 'a');
        expect(hovered['…'], isNotNull,
            reason: 'The path contracted from the start to fit the buttons$why.');
        expect(hovered['…']!.left, moreOrLessEquals((rest['…'] ?? rest['crumb0']!).left),
            reason: '… stays at the left edge on hover$why.');
        expect(hovered['…']!.contains(restingPoint), isTrue,
            reason: 'The pointer is still on …$why.');
        // The popover lists the omitted crumbs, the root first.
        expect(find.text('Con Law'), findsOneWidget,
            reason: 'Resting on … opens its popover$why.');

        // 3. The arrow is visible, wins the hit test and expands while the
        // buttons show.
        final arrowCenter = hovered['arrow']!.center;
        await moveMouse(tester, gesture, arrowCenter);
        expect(toolbar('a'), findsOneWidget);
        expect(isTopHit(tester, arrow('a'), arrowCenter), isTrue,
            reason: 'The arrow wins the hit test with the buttons showing$why.');
        await heldClick(tester, gesture, arrowCenter);
        await tester.pumpAndSettle();
        expect(expandCalls, [row.path], reason: 'The arrow expands$why.');
        expect(find.descendant(of: rowFinder('a'), matching: find.byIcon(Icons.arrow_drop_down)),
            findsOneWidget);
        expect(toolbar('a'), findsOneWidget,
            reason: 'The buttons still show after the click$why.');

        // Every button is reachable.
        for (final label in labels) {
          final center = tester.getCenter(action('a', label));
          expect(isTopHit(tester, action('a', label), center), isTrue,
              reason: '$label is reachable$why.');
          await heldClick(tester, gesture, center);
          await tester.pumpAndSettle();
        }
        expect(actionTaps, [for (final label in labels) 'a:$label']);

        // The long-named rows give up exactly the buttons' width too.
        for (final key in ['f', 'n']) {
          await moveMouse(tester, gesture, tester.getCenter(arrow(key)));
          expectActionsInRow(tester, key, labels, ' ($key)$why',
              truncated: true);
          expect(isTopHit(tester, arrow(key), tester.getCenter(arrow(key))),
              isTrue);
        }
        expect(tester.takeException(), isNull);
      }, variant: _desktop);
    }
  }

  testWidgets(
      'rows with and without Download PDF lay out the same at rest: no slot '
      'is held for it (#537 5)', (tester) async {
    await pumpRows(tester, paneWidth: 420, rows: [
      pathRow('plain', 'leaf'),
      pathRow('pdf', 'leaf', labels: _pdfActions),
    ]);
    final plain = leadRects(tester, 'plain');
    final pdf = leadRects(tester, 'pdf');
    expect(pdf.keys, plain.keys);
    for (final key in plain.keys) {
      expect(pdf[key]!.left, moreOrLessEquals(plain[key]!.left), reason: key);
      expect(pdf[key]!.width, moreOrLessEquals(plain[key]!.width), reason: key);
    }
    expectFillsRowAtRest(tester, 'pdf', ' (Download PDF row)');
  }, variant: _desktop);

  for (final (paneLabel, paneWidth) in [('wide', 900.0), ('narrow', 420.0)]) {
    testWidgets(
        '$paneLabel pane: moving the pointer down a list does not shift any '
        "row's … (#537 4)", (tester) async {
      final rows = [
        pathRow('r0', 'leaf'),
        pathRow('r1', 'leaf2', labels: _pdfActions),
        pathRow('r2', 'leaf3'),
        pathRow('r3', 'leaf4', labels: _pdfActions),
      ];
      await pumpRows(tester, paneWidth: paneWidth, rows: rows);

      double omissionOrStart(String key) =>
          (rectOf(tester, omission(key)) ??
                  tester.getRect(inRow(key, find.byType(Breadcrumb)).first))
              .left;
      final rest = {for (final row in rows) row.key: omissionOrStart(row.key)};

      // Columns clear of `…`, whose popover would cover the rows below it.
      final gesture = await createMouse(tester);
      for (final x in [paneWidth / 2, paneWidth - 30]) {
        for (final row in rows) {
          final center = tester.getRect(rowFinder(row.key)).center;
          await moveMouse(tester, gesture, Offset(x, center.dy));
          expect(toolbar(row.key), findsOneWidget);
          for (final other in rows) {
            expect(omissionOrStart(other.key), moreOrLessEquals(rest[other.key]!),
                reason: "Hovering ${row.key} at x=$x keeps ${other.key}'s … "
                    '(or first crumb) in place.');
          }
          if (rectOf(tester, omission(row.key)) case final hovered?) {
            expect(hovered.left, moreOrLessEquals(rest[row.key]!),
                reason: '… is at the left edge of the hovered row.');
          }
        }
      }
      expect(tester.takeException(), isNull);
    }, variant: _desktop);
  }

  testWidgets(
      'a row with keyboard focus shows its actions in the row without a '
      'pointer', (tester) async {
    final row = pathRow('k', 'leaf');
    await pumpRows(tester, paneWidth: 420, rows: [row]);
    final rest = leadRects(tester, 'k');
    hoverEventStream.add(row.path);
    await tester.pumpAndSettle();
    expect(toolbar('k'), findsOneWidget);
    expectActionsInRow(tester, 'k', _threeActions, ' (keyboard focus)');
    expect(leadRects(tester, 'k')['…']!.left, moreOrLessEquals(rest['…']!.left));
  }, variant: _desktop);

  /// 6. Starts an inline edit with the pointer on the row (buttons showing),
  /// then moves the pointer out and back in: the edited text, its caret and
  /// the rest of the row stay where they were.
  Future<void> expectEditHoldsStill(
    WidgetTester tester, {
    required String key,
    required Finder clickTarget,
    required String why,
  }) async {
    final gesture = await createMouse(tester);
    // Hover first: the path contracts from the start to make room for the
    // buttons, so the text to click may move left; aim where it is then.
    await moveMouse(tester, gesture, tester.getCenter(arrow(key)));
    final clickPoint = tester.getCenter(clickTarget);
    await moveMouse(tester, gesture, clickPoint);
    expect(toolbar(key), findsOneWidget, reason: 'Hovered before editing$why.');
    final beforeClick = leadRects(tester, key);
    final targetRect = tester.getRect(clickTarget);

    await heldClick(tester, gesture, clickPoint);
    final field = inRow(key, find.byType(GoalNameField));
    expect(field, findsOneWidget, reason: 'The click starts an inline edit$why.');
    expect(tester.nameFocusNode(field).hasFocus, isTrue);
    final selection = tester.nameSelection(field);
    expect(selection.isCollapsed, isTrue);
    final fieldRect = tester.getRect(field);
    expect(fieldRect.left, moreOrLessEquals(targetRect.left),
        reason: 'The field sits where the clicked text was$why.');

    Map<String, Rect> layout() => {
          ...leadRects(tester, key),
          'field': tester.getRect(field),
        };
    final editing = layout();
    for (final entry in beforeClick.entries) {
      if (!editing.containsKey(entry.key)) continue;
      if (entry.value.left == targetRect.left) continue; // the edited text
      // Horizontal only: the text field is taller than the text it replaces,
      // so the row grows when an edit starts (as on master).
      final now = editing[entry.key]!;
      expect((now.left, now.right), (entry.value.left, entry.value.right),
          reason: 'Starting the edit moves nothing else in the row sideways '
              '(${entry.key})$why.');
    }

    final row = tester.getRect(rowFinder(key));
    for (final (label, point) in [
      ('leaves the row', Offset(row.center.dx, 590)),
      ('re-enters the row', Offset(row.right - 24, row.center.dy)),
      ('leaves again', Offset(row.center.dx, 590)),
      ('returns to the caret', clickPoint),
    ]) {
      await gesture.moveTo(point);
      await tester.pump();
      expect(layout(), editing,
          reason: 'The row does not reflow as the pointer $label$why.');
      expect(tester.nameSelection(field), selection,
          reason: 'The caret stays put as the pointer $label$why.');
      expect(tester.nameFocusNode(field).hasFocus, isTrue);
      await tester.pump(const Duration(milliseconds: 250));
      expect(layout(), editing,
          reason: 'The row does not reflow after the pointer $label$why.');
    }
    expect(selection, isA<TextSelection>());
  }

  for (final (paneLabel, paneWidth) in [('wide', 900.0), ('narrow', 420.0)]) {
    testWidgets(
        '$paneLabel pane: editing a crumb inline keeps the caret and text in '
        'place as the pointer enters and leaves the row (#537 6)',
        (tester) async {
      await pumpRows(tester, paneWidth: paneWidth, rows: [
        pathRow('e', 'leaf'),
        pathRow('below', 'leaf2'),
      ]);
      // The visible ancestor crumb right before the row's own goal, or the
      // goal's own crumb when it is the only one left (`… > leaf`).
      final crumbs = inRow('e', find.byType(Breadcrumb)).evaluate().toList();
      expect(crumbs, isNotEmpty);
      // By key: hover rebuilds the crumbs.
      final crumb = find.descendant(
          of: inRow('e', find.byKey(
              crumbs[crumbs.length >= 2 ? crumbs.length - 2 : 0].widget.key!)),
          matching: find.byType(Text));
      expect(crumb, findsOneWidget);
      await expectEditHoldsStill(tester,
          key: 'e', clickTarget: crumb, why: ' (crumb, $paneLabel)');
      expect(tester.takeException(), isNull);
    }, variant: _desktop);

    testWidgets(
        "$paneLabel pane: editing the row's own name inline keeps the caret "
        'and text in place as the pointer enters and leaves (#537 6)',
        (tester) async {
      await pumpRows(tester, paneWidth: paneWidth, rows: [
        const _Row('e', GoalPath(['long'])),
        pathRow('below', 'leaf2'),
      ]);
      final name = inRow(
          'e', find.text('A goal whose own name is long enough to fill a '
              'narrow pane'));
      expect(name, findsOneWidget);
      await expectEditHoldsStill(tester,
          key: 'e', clickTarget: name, why: ' (name, $paneLabel)');
      expect(tester.takeException(), isNull);
    }, variant: _desktop);
  }

  testWidgets('a viewport under 600px shows no actions and fills the row',
      (tester) async {
    await pumpRows(tester, paneWidth: 900, rows: [pathRow('a', 'leaf')]);
    tester.view.physicalSize = const Size(420, 600);
    await tester.pumpAndSettle();
    final gesture = await createMouse(tester);
    await moveMouse(tester, gesture, tester.getCenter(arrow('a')));
    expect(toolbar('a'), findsNothing);
    expect(isTopHit(tester, arrow('a'), tester.getCenter(arrow('a'))), isTrue);
  }, variant: _desktop);

  // glass_goals#549: the row's order never depends on its width. Entering
  // any row (from outside, as a person aims at the arrow they see) shows the
  // buttons at the trailing edge, after the arrow: a row with room keeps its
  // arrow where it rested, and a truncated row's arrow moves left by exactly
  // the buttons' width, with the path and chip before it.
  for (final (paneLabel, paneWidth) in [('wide', 900.0), ('narrow', 420.0)]) {
    for (final (actionsLabel, labels, latePdf) in [
      ('without Download PDF', _threeActions, false),
      ('with Download PDF', _pdfActions, false),
      ('with Download PDF landing after hover', _threeActions, true),
    ]) {
      testWidgets(
          '$paneLabel pane, $actionsLabel: hover keeps the order path, chip, '
          'arrow, then the buttons at the trailing edge (#549)',
          (tester) async {
        final rows = [
          // Its last crumb truncates.
          pathRow('f', 'long', labels: labels, latePdf: latePdf),
          // A long name that is not a path.
          _Row('n', const GoalPath(['long']), labels: labels, latePdf: latePdf),
          // Whole crumbs: fits the wide pane at rest, not beside the buttons.
          pathRow('a', 'leaf', labels: labels, latePdf: latePdf),
          // Short: the buttons fit after the arrow.
          _Row('s', const GoalPath(['leaf']), labels: labels, latePdf: latePdf),
        ];
        await pumpRows(tester, paneWidth: paneWidth, rows: rows);
        final gesture = await createMouse(tester);
        final why = ' ($paneLabel, $actionsLabel)';
        final shown = latePdf ? _pdfActions : labels;

        for (final row in rows) {
          final rowRect = tester.getRect(rowFinder(row.key));
          await moveMouse(
              tester, gesture, Offset(paneWidth + 40, rowRect.center.dy));
          expect(toolbar(row.key), findsNothing,
              reason: 'The row is at rest before the approach$why.');
          final resting = tester.getRect(arrow(row.key));
          final restingOmission = rectOf(tester, omission(row.key));

          await moveMouse(tester, gesture, resting.center);
          expect(toolbar(row.key), findsOneWidget,
              reason: 'Entering ${row.key} shows its buttons$why.');
          if (shown.contains('PDF')) {
            expect(action(row.key, 'PDF'), findsOneWidget,
                reason: 'Download PDF has landed$why.');
          }
          final bar = tester.getRect(toolbar(row.key));
          final hovered = leadRects(tester, row.key);
          final arrowNow = hovered['arrow']!;
          expect(bar.right, moreOrLessEquals(rowRect.right - _trailingPadding),
              reason: "${row.key}'s buttons sit at the trailing edge$why.");
          expect(arrowNow.right, lessThanOrEqualTo(bar.left + 0.01),
              reason: "${row.key}'s arrow stays before the buttons$why.");
          for (final MapEntry(:key, :value) in hovered.entries) {
            if (key == 'arrow') continue;
            expect(value.right, lessThanOrEqualTo(arrowNow.left + 0.01),
                reason: '${row.key} $key ends before the arrow$why.');
          }
          expect(arrowNow.top, resting.top);
          expect(arrowNow.left, lessThanOrEqualTo(resting.left + 0.01),
              reason: "${row.key}'s arrow moves only left$why.");
          if (resting.right + shown.length * _slot + _trailingPadding <=
              rowRect.right + 0.01) {
            expect((arrowNow.left, arrowNow.right),
                (resting.left, resting.right),
                reason: "The buttons fit after ${row.key}'s arrow, so it "
                    'stays where it rested$why.');
          }
          if (row.key == 'f' || row.key == 'n') {
            expect(bar.left - arrowNow.right, lessThan(1.0),
                reason: "Truncated ${row.key}'s arrow sits right before the "
                    'buttons$why.');
          }
          if (restingOmission != null) {
            expect(rectOf(tester, omission(row.key))?.left,
                moreOrLessEquals(restingOmission.left),
                reason: "${row.key}'s … keeps its x$why.");
          }

          // The arrow, where it now sits, expands the row.
          final expandsBefore = expandCalls.length;
          await moveMouse(tester, gesture, arrowNow.center);
          expect(isTopHit(tester, arrow(row.key), arrowNow.center), isTrue,
              reason: "${row.key}'s arrow wins the hit test$why.");
          await heldClick(tester, gesture, arrowNow.center);
          await tester.pumpAndSettle();
          expect(expandCalls.skip(expandsBefore), [row.path],
              reason: '${row.key} expands$why.');
        }
        expect(actionTaps, isEmpty);
        expect(tester.takeException(), isNull);
      }, variant: _desktop);
    }
  }

  testWidgets('a touch menu request waits for its new anchor to mount',
      (tester) async {
    final controller = GoalRowActionsController();
    final opened = <Offset>[];
    controller.openAt(const Offset(42, 18));
    expect(opened, isEmpty);
    controller.openMore = opened.add;
    expect(opened, isEmpty);
    await tester.pump();
    expect(opened, [const Offset(42, 18)]);
  });

  testWidgets('touch bullet opens More on hold and still starts a drag',
      (tester) async {
    hasMouseProvider.add(false);
    await pumpRows(tester, paneWidth: 390, viewportWidth: 390, rows: [
      const _Row('touch', GoalPath(['leaf']), touchActions: true,
          dragHandle: GoalItemDragHandle.bullet),
    ]);
    final bullet = inRow('touch', find.byKey(GoalItemWidget.bulletKey));
    await tester.longPress(bullet);
    await tester.pumpAndSettle();
    expect(find.text('More menu item'), findsOneWidget);
    await tester.tapAt(const Offset(10, 500));
    await tester.pumpAndSettle();
    final drag = await tester.startGesture(tester.getCenter(bullet),
        kind: PointerDeviceKind.touch);
    await drag.moveBy(const Offset(50, 0));
    await tester.pump();
    expect(dragEventProvider.value, DragEventType.start);
    await drag.up();
    await tester.pumpAndSettle();
  });

  for (final itemDrag in [false, true]) {
    testWidgets('touch actionless row does not open More (itemDrag=$itemDrag)',
        (tester) async {
      hasMouseProvider.add(false);
      await pumpRows(tester, paneWidth: 390, viewportWidth: 390, rows: [
        _Row('touch', const GoalPath(['leaf']),
            noActions: !itemDrag, touchActions: itemDrag,
            dragHandle: itemDrag ? GoalItemDragHandle.item : GoalItemDragHandle.none),
      ]);
      await tester.longPress(find.text('Gibbons').last);
      await tester.pumpAndSettle();
      expect(find.text('More menu item'), findsNothing);
    });
  }

  for (final width in [390.0, 800.0]) {
    for (final multiCrumb in [false, true]) {
      testWidgets('touch long press opens More at $width, multi=$multiCrumb',
          (tester) async {
        hasMouseProvider.add(false);
        final row = multiCrumb
            ? _Row('touch', const GoalPath(['container', 'leaf']),
                rendered: rendered('leaf'),
                touchActions: true)
            : _Row('touch', const GoalPath(['leaf']), touchActions: true);
        await pumpRows(tester, paneWidth: width, viewportWidth: width, rows: [row]);
        await tester.longPress(find.text('Gibbons').last);
        await tester.pumpAndSettle();
        expect(find.text('More menu item'), findsOneWidget);
        expect(find.byType(GoalNameField), findsNothing);
      });
    }
  }

}
