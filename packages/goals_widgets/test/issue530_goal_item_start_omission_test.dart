// glass_goals#530: a goal row's displayed path contracts from the start
// (`… > B > C`), as ancestor breadcrumbs do, never from the middle
// (`A > … > C`).
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kPrimaryButton;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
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
    show Breadcrumb, GoalItemWidget, GoalNameField, ParentBreadcrumb;

import 'support/goal_name_field.dart';

void main() {
  late SyncClient client;
  late List<GoalPath> focusCalls;
  DisplayedPathSearchRequest? request;

  /// Listed under `container`; the row shows `root > mid > leaf`.
  const rowPath = GoalPath(['container', 'leaf']);
  const renderedPath = GoalPath(['root', 'mid', 'leaf']);

  setUp(() async {
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    expandedGoalsProvider.add([]);
    hasMouseProvider.add(true);
    hoverEventStream.add(null);
    dragEventProvider.add(DragEventType.none);
    worldContextProvider.add(WorldContext(time: DateTime(2026, 12, 6)));
    focusCalls = [];
    request = null;

    client = SyncClient(
      localStore: MemoryLocalStore(),
      persistenceService: MemoryPersistenceService(),
    );
    await client.init();
    for (final (id, text) in [
      ('container', 'Container'),
      ('root', 'Root Goal'),
      ('mid', 'Middle Goal'),
      ('leaf', 'Focused Goal'),
      ('a0', 'Outline Root'),
      ('a1', 'Outline Part'),
      ('a2', 'Outline Section'),
      ('a3', 'Outline Case'),
    ]) {
      await client.modifyGoal(GoalDelta(id: id, text: text));
    }
    final time = DateTime(2026, 12, 6);
    for (final (childId, parentId) in [
      ('mid', 'root'),
      ('leaf', 'mid'),
      ('leaf', 'container'),
      ('a1', 'a0'),
      ('a2', 'a1'),
      ('a3', 'a2'),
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
  });

  tearDown(() {
    textFocusProvider.add(null);
    client.dispose();
    debugDefaultTargetPlatformOverride = null;
  });

  Widget search(BuildContext context, DisplayedPathSearchRequest r) {
    request = r;
    return Focus(
      focusNode: r.popupFocusNode,
      parentNode: r.fieldFocusNode,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          r.onClose();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: const Text('displayed-path list', key: ValueKey('list')),
    );
  }

  Future<void> pumpRow(
    WidgetTester tester, {
    required double rowWidth,
    GoalPath rendered = renderedPath,
  }) async {
    tester.view.physicalSize = Size(rowWidth + 200, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          displayedPathSearchBuilder: search,
          child: GoalActionsContext.empty(child: Builder(builder: (context) {
            return GoalActionsContext.overrideWith(
              context,
              onFocused: (p, {bool? inPlace}) => focusCalls.add(p),
              child: Align(
                alignment: Alignment.topLeft,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: rowWidth,
                      child: GoalItemWidget(
                        key: const ValueKey('row'),
                        path: rowPath,
                        renderedPath: rendered,
                        hasRenderableChildren: false,
                        hoverActionsBuilder: (_) => const SizedBox.shrink(),
                      ),
                    ),
                    const SizedBox(height: 150),
                    const SizedBox(
                        key: ValueKey('elsewhere'), width: 300, height: 100),
                  ],
                ),
              ),
            );
          })),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Finder inRow(Finder finder) =>
      find.descendant(of: find.byKey(const ValueKey('row')), matching: finder);

  Finder field() => inRow(find.byType(GoalNameField));

  Finder list() => find.byKey(const ValueKey('list'));

  /// The crumbs the row draws, left to right, by goal id.
  List<String> drawnCrumbs(WidgetTester tester) {
    final crumbs = inRow(find.byType(Breadcrumb)).evaluate().toList()
      ..sort((a, b) => tester
          .getTopLeft(find.byWidget(a.widget))
          .dx
          .compareTo(tester.getTopLeft(find.byWidget(b.widget)).dx));
    return [for (final e in crumbs) (e.widget as Breadcrumb).path.goalId];
  }

  Future<TestGesture> hover(WidgetTester tester, Finder target) async {
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    await gesture.addPointer(location: Offset.zero);
    await tester.pump();
    await gesture.moveTo(tester.getCenter(target));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    return gesture;
  }

  Future<void> heldClick(WidgetTester tester, Offset at) async {
    final gesture = await tester.startGesture(at,
        kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pump(Duration.zero);
  }

  Future<void> typeAtStart(WidgetTester tester, String char) async {
    tester.nameController(field()).selection =
        const TextSelection.collapsed(offset: 0);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.period, character: char);
    await tester.pump();
    await tester.pump();
  }

  /// Runs [body] as a test on desktop Linux, clearing the override before
  /// the binding checks its debug variables.
  void desktopTest(
      String description, Future<void> Function(WidgetTester) body) {
    testWidgets(description, (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        await body(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  desktopTest(
      'a constrained row path drops leading crumbs behind … and keeps the '
      'crumbs nearest the goal', (tester) async {
    await pumpRow(tester, rowWidth: 640);

    expect(tester.takeException(), isNull);
    expect(inRow(find.text('…')), findsOneWidget);
    expect(inRow(find.text('Root Goal')), findsNothing,
        reason: 'the path contracts from its start, not its middle');
    expect(drawnCrumbs(tester), ['mid', 'leaf'],
        reason: 'reads `… > Middle Goal > Focused Goal`');
    final dotsX = tester.getTopLeft(inRow(find.text('…'))).dx;
    final midX = tester.getTopLeft(inRow(find.text('Middle Goal'))).dx;
    final leafX = tester.getTopLeft(inRow(find.text('Focused Goal'))).dx;
    expect(dotsX, lessThan(midX));
    expect(midX, lessThan(leafX));
  });

  desktopTest(
      'narrower, the row keeps only `… > leaf`; … lists the omitted leading '
      'crumbs in order and each opens its goal', (tester) async {
    await pumpRow(tester, rowWidth: 330);

    expect(tester.takeException(), isNull);
    expect(drawnCrumbs(tester), ['leaf']);
    expect(inRow(find.text('…')), findsOneWidget);

    final gesture = await hover(tester, inRow(find.text('…')));
    expect(find.text('Root Goal'), findsOneWidget);
    expect(find.text('Middle Goal'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Root Goal')).dy,
        lessThan(tester.getTopLeft(find.text('Middle Goal')).dy),
        reason: 'the popover lists the omitted crumbs top to bottom');

    await gesture.moveTo(tester.getCenter(find.text('Middle Goal')));
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('Middle Goal'));
    await tester.pumpAndSettle();
    expect(
        focusCalls.last, const GoalPath(['container', 'leaf', 'root', 'mid']),
        reason: 'a listed crumb opens its goal rather than editing it');
  });

  desktopTest(
      'a two-crumb row path that does not fit drops the first crumb behind … '
      'rather than truncating the goal\'s own name', (tester) async {
    await client.modifyGoal(
        GoalDelta(id: 'leaf', text: 'Focused Goal With A Much Longer Title'));
    await pumpRow(tester,
        rowWidth: 470, rendered: const GoalPath(['mid', 'leaf']));

    expect(tester.takeException(), isNull);
    expect(inRow(find.text('Middle Goal')), findsNothing,
        reason: 'reads `… > Focused Goal…`, not `Middle Goal > Focused…`');
    expect(inRow(find.text('…')), findsOneWidget);
    expect(drawnCrumbs(tester), ['leaf']);
  });

  desktopTest('too narrow for `… >`, the row shows the leaf crumb alone',
      (tester) async {
    // The status chip is hidden at this width and gives its room to the
    // path (#537), so the row itself is too narrow: an 88px row leaves the
    // path 40px (it had 40px of a 150px row before), under `… >`'s 44px.
    await pumpRow(tester, rowWidth: 88);

    expect(tester.takeException(), isNull);
    expect(inRow(find.text('…')), findsNothing);
    expect(drawnCrumbs(tester), ['leaf']);
  });

  desktopTest(
      'with leading crumbs omitted, > at the start of the leaf crumb opens the '
      'displayed-path list for the row', (tester) async {
    await pumpRow(tester, rowWidth: 640);
    expect(drawnCrumbs(tester), ['mid', 'leaf']);

    await heldClick(tester, tester.getCenter(inRow(find.text('Focused Goal'))));
    expect(field(), findsOneWidget);
    await typeAtStart(tester, '>');
    expect(list(), findsOneWidget);
    expect(request!.rowPath, rowPath);
    expect(tester.nameText(field()), '>');
  });

  desktopTest(
      'with leading crumbs omitted, the first visible crumb is not the path\'s '
      'first: > at its start is plain text and the drawn path does not move',
      (tester) async {
    await pumpRow(tester, rowWidth: 640);
    expect(drawnCrumbs(tester), ['mid', 'leaf']);
    final dotsBefore = tester.getTopLeft(inRow(find.text('…')));

    await heldClick(tester, tester.getCenter(inRow(find.text('Middle Goal'))));
    expect(field(), findsOneWidget);
    await typeAtStart(tester, '>');
    expect(list(), findsNothing,
        reason: 'only the path\'s first (omitted) and last crumbs set the '
            'row\'s displayed path (#505)');
    expect(tester.nameText(field()), '>Middle Goal');
    expect(tester.getTopLeft(inRow(find.text('…'))), dotsBefore,
        reason: 'the edit keeps the path as drawn');
    expect(inRow(find.text('Root Goal')), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(client.stateSubject.value['mid']!.text, 'Middle Goal');
  });

  testWidgets('ancestor breadcrumbs still contract from the start',
      (tester) async {
    tester.view.physicalSize = const Size(600, 300);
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
                width: 470,
                child: ParentBreadcrumb(path: const GoalPath(['a3'])),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('…'), findsOneWidget);
    expect(find.text('Outline Root'), findsNothing);
    expect(find.text('Outline Section'), findsOneWidget);
    expect(find.text('Outline Case'), findsOneWidget);
    expect(tester.getTopLeft(find.text('…')).dx,
        lessThan(tester.getTopLeft(find.text('Outline Section')).dx));
  });
}
