// glass_goals#538: Enter in an edited breadcrumb of a goal row saves the
// crumb's goal name and then runs the row's own Enter action, as Enter in a
// single-name row does: exactly one add row opens immediately below the
// displayed row, under the same parent, with the typing focus. The single-name
// row in the same tree is the comparison. Escape, a click away and Enter in
// the `>` picker keep their own behaviour.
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
        Op,
        SyncClient;
import 'package:goals_ui_core/core.dart'
    show
        AddGoalSubmission,
        DisplayedPathSearchRequest,
        DragEventType,
        GoalActionsContext,
        GoalWidgetsContext,
        TimeSlice,
        dragEventProvider,
        expandedGoalsProvider,
        hasMouseProvider,
        hoverEventStream,
        selectedGoalsProvider,
        textFocusProvider,
        worldContextProvider;
import 'package:goals_widgets/goals_widgets.dart'
    show AddSubgoalItemWidget, FlattenedGoalTree, GoalItemWidget, GoalNameField;
import 'package:super_editor/super_editor_test.dart'
    show WebPlatformOverride, debugIsWebOverride;

import 'support/goal_name_field.dart';

/// Linux and macOS, natively and as on the web, where the field handles keys
/// differently.
class _Desktop extends TestVariant<(TargetPlatform, bool)> {
  @override
  final values = const {
    (TargetPlatform.linux, false),
    (TargetPlatform.macOS, false),
    (TargetPlatform.linux, true),
    (TargetPlatform.macOS, true),
  };

  @override
  String describeValue((TargetPlatform, bool) value) =>
      '${value.$1.name}${value.$2 ? ' web' : ''}';

  @override
  Future<void> setUp((TargetPlatform, bool) value) async {
    debugDefaultTargetPlatformOverride = value.$1;
    debugIsWebOverride = value.$2 ? WebPlatformOverride.web : null;
  }

  @override
  Future<void> tearDown((TargetPlatform, bool) value, void memento) async {
    debugDefaultTargetPlatformOverride = null;
    debugIsWebOverride = null;
  }
}

final _desktop = _Desktop();

/// Counts renames, so a test can tell an unchanged name wrote nothing.
class _CountingClient extends SyncClient {
  _CountingClient(MemoryPersistenceService remote)
      : super(localStore: MemoryLocalStore(), persistenceService: remote);

  final List<String> renames = [];

  @override
  Future<void> modifyGoal(GoalDelta delta) {
    if (delta.text != null) renames.add('${delta.id}=${delta.text}');
    return super.modifyGoal(delta);
  }
}

/// A store that keeps every op it is sent, as a real backend does; the
/// plain memory store keeps only the latest batch.
class _Store extends MemoryPersistenceService {
  @override
  Future<void> save(Iterable<Op> values) {
    final batch = values.toList();
    return super.save([
      ...ops.where((old) => !batch.any((op) => op.id == old.id)),
      ...batch,
    ]);
  }
}

typedef _Added = ({
  GoalPath? parent,
  String text,
  GoalPath? before,
  GoalPath? after,
});

void main() {
  late MemoryPersistenceService remote;
  late _CountingClient client;
  late List<_Added> added;
  late List<(GoalPath, String)> picks;

  const tree = GoalPath(['ui:tree']);

  /// The tree shows `Container` expanded, listing a single-name row, the
  /// goal `leaf` drawn as the path `Root Goal > Middle Goal > Focused Goal`
  /// (as the app shows a goal listed under a parent with a displayed path),
  /// and a row after it.
  const container = GoalPath(['ui:tree', 'container']);
  const soloRow = GoalPath(['ui:tree', 'container', 'solo']);
  const pathRow = GoalPath(['ui:tree', 'container', 'leaf']);
  const afterRow = GoalPath(['ui:tree', 'container', 'after']);

  setUp(() async {
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    expandedGoalsProvider.add([container]);
    hasMouseProvider.add(true);
    hoverEventStream.add(null);
    dragEventProvider.add(DragEventType.none);
    worldContextProvider.add(WorldContext(time: DateTime(2026, 12, 7)));
    added = [];
    picks = [];

    remote = _Store();
    client = _CountingClient(remote);
    await client.init();
    for (final (id, text) in [
      ('container', 'Container'),
      ('solo', 'Solo Goal'),
      ('root', 'Root Goal'),
      ('mid', 'Middle Goal'),
      ('leaf', 'Focused Goal'),
      ('after', 'After Goal'),
    ]) {
      await client.modifyGoal(GoalDelta(id: id, text: text));
    }
    final time = DateTime(2026, 12, 7);
    for (final (i, (childId, parentId, shown)) in [
      ('mid', 'root', null),
      ('leaf', 'mid', null),
      ('solo', 'container', null),
      ('leaf', 'container', ['root', 'mid', 'leaf']),
      ('after', 'container', null),
    ].indexed) {
      await client.modifyGoal(GoalDelta(
        id: childId,
        logEntry: AddParentLogEntry(
          id: '$childId-$parentId',
          parentId: parentId,
          creationTime: time.add(Duration(minutes: i)),
          displayedChildPath: shown,
        ),
      ));
    }
    await client.sync();
    client.renames.clear();
  });

  tearDown(() {
    textFocusProvider.add(null);
    client.dispose();
  });

  Widget search(BuildContext context, DisplayedPathSearchRequest r) {
    // What the app's list builds: a Focus parented to the field.
    return Focus(
      focusNode: r.popupFocusNode,
      parentNode: r.fieldFocusNode,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.enter) {
          picks.add((r.rowPath, r.query.value));
          r.onPicked();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: const Text('chains', key: ValueKey('list')),
    );
  }

  Future<void> pumpTree(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1100, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          displayedPathSearchBuilder: search,
          child: GoalActionsContext.empty(
            child: Builder(
              builder: (context) => GoalActionsContext.overrideWith(
                context,
                onAddGoal: (GoalPath? parent, String text,
                    {TimeSlice? slice,
                    GoalPath? pathBefore,
                    GoalPath? pathAfter}) {
                  added.add((
                    parent: parent,
                    text: text,
                    before: pathBefore,
                    after: pathAfter,
                  ));
                  final id = 'created-${added.length}';
                  return AddGoalSubmission(
                    goalId: id,
                    completion:
                        client.modifyGoal(GoalDelta(id: id, text: text)),
                  );
                },
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 900,
                      child: FlattenedGoalTree(
                        path: tree,
                        rootGoalPaths: [const GoalPath(['container'])],
                        showAddGoal: false,
                        hoverActionsBuilder: (_) => const SizedBox.shrink(),
                      ),
                    ),
                    const SizedBox(
                        key: ValueKey('elsewhere'), width: 300, height: 100),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final shown = [
      for (final e in find.byType(GoalItemWidget).evaluate())
        (tester.getTopLeft(find.byWidget(e.widget)).dy,
            (e.widget as GoalItemWidget).path)
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    expect([for (final r in shown) r.$2], [container, soloRow, pathRow, afterRow],
        reason: 'precondition: the tree lists the rows in this order');
  }

  Finder row(GoalPath path) => find.byWidgetPredicate(
      (w) => w is GoalItemWidget && w.path == path,
      description: 'row $path');

  Finder inRow(GoalPath path, Finder finder) =>
      find.descendant(of: row(path), matching: finder);

  Finder addRows() => find.byType(AddSubgoalItemWidget);

  Finder addField() =>
      find.descendant(of: addRows(), matching: find.byType(GoalNameField));

  /// A held click (down, ~100 ms, up), as a person clicks.
  Future<void> heldClick(WidgetTester tester, Offset at) async {
    final gesture = await tester.startGesture(at,
        kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pump();
    // The field takes focus a frame after it mounts.
    await tester.pump();
    await tester.pump();
    await tester.pump(Duration.zero);
  }

  /// Clicks [shown] in [rowPath] and returns the field that edits it.
  Future<Finder> edit(
      WidgetTester tester, GoalPath rowPath, String shown) async {
    await heldClick(tester, tester.getCenter(inRow(rowPath, find.text(shown))));
    final field = inRow(rowPath, find.byType(GoalNameField));
    expect(field, findsOneWidget, reason: 'clicking "$shown" edits it');
    expect(tester.nameText(field), shown);
    return field;
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pump();
    await tester.pump();
  }

  Future<void> type(WidgetTester tester, String text) async {
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      await tester.sendKeyEvent(
          switch (char) {
            '>' => LogicalKeyboardKey.period,
            ' ' => LogicalKeyboardKey.space,
            _ => LogicalKeyboardKey.keyA,
          },
          character: char);
    }
    await tester.pump();
    await tester.pump();
  }

  /// What Enter on [rowPath] did, checked the same way for every row: one
  /// add row, for the slot right after [rowPath] under `Container`, drawn
  /// between [rowPath] and [nextRow], holding the typing focus; typing a
  /// name into it adds that goal under the same parent between the two
  /// rows.
  Future<void> expectAddsBelow(WidgetTester tester, GoalPath rowPath,
      GoalPath nextRow, int slot, String typed) async {
    expect(addRows(), findsOneWidget,
        reason: 'exactly one new item opens after Enter on $rowPath');
    expect(textFocusProvider.value,
        GoalPath([...container, 'childIndex:$slot']),
        reason: 'the new item is the slot right after the row');
    final rowRect = tester.getRect(row(rowPath));
    final addRect = tester.getRect(addRows());
    final nextRect = tester.getRect(row(nextRow));
    expect(addRect.top, greaterThanOrEqualTo(rowRect.bottom),
        reason: 'the new item is below the row');
    expect(addRect.bottom, lessThanOrEqualTo(nextRect.top),
        reason: 'and above the next row');
    expect(
        find.byWidgetPredicate((w) =>
            w is GoalItemWidget || w is AddSubgoalItemWidget).evaluate().where(
            (e) {
          final top = tester.getRect(find.byWidget(e.widget)).top;
          return top > rowRect.top && top < nextRect.top;
        }).length,
        1,
        reason: 'nothing else sits between the row and the next one');
    expect(tester.nameFocusNode(addField()).hasFocus, isTrue,
        reason: 'typing goes straight into the new item');

    await type(tester, typed);
    expect(tester.nameText(addField()), typed);
    await key(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(added.last,
        (parent: container, text: typed, before: rowPath, after: nextRow),
        reason: 'the new goal goes under the same parent, between the rows');
  }

  /// A fresh client on the same store sees [expected].
  Future<void> expectAfterReload(
      WidgetTester tester, Map<String, String> expected) async {
    await tester.runAsync(() async {
      await client.sync();
      final fresh = SyncClient(
          localStore: MemoryLocalStore(), persistenceService: remote);
      await fresh.init();
      for (final MapEntry(key: id, value: text) in expected.entries) {
        expect((await fresh.loadGoal(id))?.text, text,
            reason: '$id after reload');
      }
      fresh.dispose();
    });
  }

  testWidgets(
      'comparison: Enter on the single-name row saves and opens one item '
      'below it with the typing focus', (tester) async {
    await pumpTree(tester);
    final field = await edit(tester, soloRow, 'Solo Goal');
    await tester.enterName(field, 'Solo Renamed');
    await key(tester, LogicalKeyboardKey.enter);
    await tester.pump();

    expect(client.stateSubject.value['solo']!.text, 'Solo Renamed');
    await expectAddsBelow(tester, soloRow, pathRow, 1, 'aaa');
    await expectAfterReload(
        tester, {'solo': 'Solo Renamed', 'created-1': 'aaa'});
  }, variant: _desktop);

  testWidgets(
      'Enter on an edited ancestor crumb saves the ancestor and opens one '
      'item below the row, as on the single-name row', (tester) async {
    await pumpTree(tester);
    final field = await edit(tester, pathRow, 'Root Goal');
    await tester.enterName(field, 'Root Renamed');
    await key(tester, LogicalKeyboardKey.enter);
    await tester.pump();

    expect(client.stateSubject.value['root']!.text, 'Root Renamed');
    expect(inRow(pathRow, find.byType(GoalNameField)), findsNothing,
        reason: 'the crumb edit ends');
    await expectAddsBelow(tester, pathRow, afterRow, 2, 'aaa');
    await expectAfterReload(
        tester, {'root': 'Root Renamed', 'created-1': 'aaa'});
  }, variant: _desktop);

  testWidgets(
      'Enter on the edited last crumb saves the row\'s goal and opens one '
      'item below the row', (tester) async {
    await pumpTree(tester);
    final field = await edit(tester, pathRow, 'Focused Goal');
    await tester.enterName(field, 'Focused Renamed');
    await key(tester, LogicalKeyboardKey.enter);
    await tester.pump();

    expect(client.stateSubject.value['leaf']!.text, 'Focused Renamed');
    await expectAddsBelow(tester, pathRow, afterRow, 2, 'aaa');
    await expectAfterReload(
        tester, {'leaf': 'Focused Renamed', 'created-1': 'aaa'});
  }, variant: _desktop);

  testWidgets(
      'Enter on an unchanged crumb writes nothing and still opens one item '
      'below the row, as an unchanged single name does', (tester) async {
    await pumpTree(tester);
    await edit(tester, pathRow, 'Middle Goal');
    await key(tester, LogicalKeyboardKey.enter);
    await tester.pump();

    expect(client.renames, isEmpty);
    await expectAddsBelow(tester, pathRow, afterRow, 2, 'aaa');

    // The same with the single-name row.
    added.clear();
    final field = await edit(tester, soloRow, 'Solo Goal');
    expect(tester.nameText(field), 'Solo Goal');
    await key(tester, LogicalKeyboardKey.enter);
    await tester.pump();
    expect(client.renames, ['created-1=aaa']);
    await expectAddsBelow(tester, soloRow, pathRow, 1, 'bbb');
  }, variant: _desktop);

  testWidgets('Escape in a crumb cancels and opens nothing', (tester) async {
    await pumpTree(tester);
    final field = await edit(tester, pathRow, 'Root Goal');
    await tester.enterName(field, 'Thrown away');
    await key(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(client.stateSubject.value['root']!.text, 'Root Goal');
    expect(addRows(), findsNothing);
    expect(textFocusProvider.value, isNull);
  }, variant: _desktop);

  testWidgets('a click away saves a crumb and opens nothing', (tester) async {
    await pumpTree(tester);
    final field = await edit(tester, pathRow, 'Root Goal');
    await tester.enterName(field, 'Root Clicked Away');
    await heldClick(
        tester, tester.getCenter(find.byKey(const ValueKey('elsewhere'))));
    await tester.pumpAndSettle();

    expect(client.stateSubject.value['root']!.text, 'Root Clicked Away');
    expect(addRows(), findsNothing);
    expect(textFocusProvider.value, isNull);
  }, variant: _desktop);

  testWidgets(
      'Enter in the last crumb\'s > picker picks, as before, and opens '
      'nothing', (tester) async {
    await pumpTree(tester);
    final field = await edit(tester, pathRow, 'Focused Goal');
    tester.nameController(field).selection =
        const TextSelection.collapsed(offset: 0);
    await tester.pump();
    await type(tester, '>');
    expect(find.byKey(const ValueKey('list')), findsOneWidget);

    await key(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(picks, [(pathRow, '')]);
    expect(client.renames, isEmpty);
    expect(addRows(), findsNothing);
    expect(inRow(pathRow, find.byType(GoalNameField)), findsNothing);
  }, variant: _desktop);
}
