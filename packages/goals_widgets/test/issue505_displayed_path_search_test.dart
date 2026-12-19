// glass_goals#505: `>` typed at the very start of a goal's name, on a row
// listed under a parent, turns the name field into a search for the
// ancestors to show the goal under. The app supplies the list through
// GoalWidgetsContext.displayedPathSearchBuilder and writes the pick; the row
// never saves `>…` as the goal's name.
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
    show GoalItemWidget, GoalNameField;
import 'package:super_editor/super_editor.dart' show SuperTextField;

import 'support/goal_name_field.dart';

/// Counts renames, so a test can tell no `>…` name was ever written.
class _CountingClient extends SyncClient {
  _CountingClient()
      : super(
          localStore: MemoryLocalStore(),
          persistenceService: MemoryPersistenceService(),
        );

  final List<String> renames = [];

  @override
  Future<void> modifyGoal(GoalDelta delta) {
    if (delta.text != null) renames.add('${delta.id}=${delta.text}');
    return super.modifyGoal(delta);
  }
}

void main() {
  late _CountingClient client;
  late List<GoalPath> focusCalls;
  final picks = <(GoalPath, String)>[];
  DisplayedPathSearchRequest? request;

  /// Listed under `container`; a path row shows `root > mid > leaf`.
  const rowPath = GoalPath(['container', 'leaf']);
  const renderedPath = GoalPath(['root', 'mid', 'leaf']);

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    expandedGoalsProvider.add([]);
    hasMouseProvider.add(true);
    hoverEventStream.add(null);
    dragEventProvider.add(DragEventType.none);
    worldContextProvider.add(WorldContext(time: DateTime(2026, 12, 6)));
    focusCalls = [];
    picks.clear();
    request = null;

    client = _CountingClient();
    await client.init();
    for (final (id, text) in [
      ('container', 'Container'),
      ('root', 'Root Goal'),
      ('mid', 'Middle Goal'),
      ('leaf', 'Focused Goal'),
    ]) {
      await client.modifyGoal(GoalDelta(id: id, text: text));
    }
    final time = DateTime(2026, 12, 6);
    for (final (childId, parentId) in [
      ('mid', 'root'),
      ('leaf', 'mid'),
      ('leaf', 'container'),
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
    client.renames.clear();
  });

  tearDown(() {
    textFocusProvider.add(null);
    client.dispose();
    debugDefaultTargetPlatformOverride = null;
  });

  Widget search(BuildContext context, DisplayedPathSearchRequest r) {
    request = r;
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
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          r.onClose();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: StreamBuilder<String>(
        stream: r.query,
        builder: (context, snapshot) => Text(
            'chains for "${snapshot.data ?? ''}"',
            key: const ValueKey('list')),
      ),
    );
  }

  Future<void> pumpRow(
    WidgetTester tester, {
    GoalPath path = rowPath,
    GoalPath? rendered,
    bool withSearch = true,
    Widget? below,
    double rowWidth = 700,
  }) async {
    tester.view.physicalSize = Size(rowWidth + 200, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          displayedPathSearchBuilder: withSearch ? search : null,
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
                        path: path,
                        renderedPath: rendered,
                        hasRenderableChildren: false,
                        hoverActionsBuilder: (_) => const SizedBox.shrink(),
                      ),
                    ),
                    const SizedBox(height: 150),
                    const SizedBox(
                        key: ValueKey('elsewhere'), width: 300, height: 100),
                    if (below != null) below,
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

  Future<void> editName(WidgetTester tester, String shown) async {
    await heldClick(tester, tester.getCenter(inRow(find.text(shown))));
    expect(field(), findsOneWidget, reason: 'clicking "$shown" edits it');
  }

  Future<void> type(WidgetTester tester, String text) async {
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      await tester.sendKeyEvent(
          switch (char) {
            '>' => LogicalKeyboardKey.period, // Shift+. on a US layout
            ' ' => LogicalKeyboardKey.space,
            _ => LogicalKeyboardKey.keyA,
          },
          character: char);
    }
    await tester.pump();
    await tester.pump();
  }

  /// Puts the caret before the name's first character and types [text].
  Future<void> typeAtStart(WidgetTester tester, String text) async {
    tester.nameController(field()).selection =
        const TextSelection.collapsed(offset: 0);
    await tester.pump();
    await type(tester, text);
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pump();
    await tester.pump();
  }

  String leafName() => client.stateSubject.value['leaf']!.text;

  testWidgets(
      '> before a plain row\'s name searches its ancestors without touching '
      'the name; Enter picks and leaves the name as it was', (tester) async {
    await pumpRow(tester);
    await editName(tester, 'Focused Goal');
    expect(list(), findsNothing);

    await typeAtStart(tester, '>');
    expect(find.text('chains for ""'), findsOneWidget);
    expect(request!.rowPath, rowPath);
    expect(request!.popupFocusNode.hasPrimaryFocus, isTrue);
    expect(tester.nameText(field()), '>',
        reason: 'the field holds the search, not the name');

    await type(tester, 'ab c');
    expect(find.text('chains for "ab c"'), findsOneWidget,
        reason: 'typing reaches the field while the list has the keys');

    await key(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picks, [(rowPath, 'ab c')]);
    expect(list(), findsNothing);
    expect(field(), findsNothing, reason: 'a pick ends the edit');
    expect(inRow(find.text('Focused Goal')), findsOneWidget);
    expect(leafName(), 'Focused Goal');
    expect(client.renames, isEmpty, reason: 'no `>…` rename is ever saved');
    expect(textFocusProvider.value, isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('> typed into a cleared name also opens the search',
      (tester) async {
    await pumpRow(tester);
    await editName(tester, 'Focused Goal');
    await tester.enterName(field(), '');
    await type(tester, '>');
    expect(find.text('chains for ""'), findsOneWidget);
    expect(tester.nameText(field()), '>');
    expect(client.renames, isEmpty);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'Escape and deleting the > each put the name back and keep editing',
      (tester) async {
    await pumpRow(tester);
    await editName(tester, 'Focused Goal');

    await typeAtStart(tester, '>');
    await type(tester, 'ab');
    expect(list(), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(list(), findsNothing);
    expect(field(), findsOneWidget, reason: 'Escape leaves `>` mode only');
    expect(tester.nameText(field()), 'Focused Goal');
    expect(tester.nameFocusNode(field()).hasPrimaryFocus, isTrue);

    await typeAtStart(tester, '>');
    expect(list(), findsOneWidget);
    await key(tester, LogicalKeyboardKey.backspace);
    expect(list(), findsNothing);
    expect(tester.nameText(field()), 'Focused Goal');

    // Back in the name, Enter saves an ordinary edit as before.
    await tester.enterName(field(), 'Focused Goal 2');
    await key(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(leafName(), 'Focused Goal 2');
    expect(client.renames, ['leaf=Focused Goal 2']);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'clicking the list is not a click away; clicking away ends the edit '
      'and saves no name', (tester) async {
    await pumpRow(tester);
    await editName(tester, 'Focused Goal');
    await typeAtStart(tester, '>');
    await type(tester, 'ab');

    await tester.tap(list());
    await tester.pump();
    expect(list(), findsOneWidget,
        reason: 'a press on the list is not a click away');
    expect(field(), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('elsewhere')),
        warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(list(), findsNothing);
    expect(field(), findsNothing);
    expect(leafName(), 'Focused Goal');
    expect(client.renames, isEmpty);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'on a path row, > at the start of the last crumb searches the row\'s '
      'goal; Enter picks', (tester) async {
    await pumpRow(tester, rendered: renderedPath);
    await editName(tester, 'Focused Goal');

    await typeAtStart(tester, '>');
    expect(find.text('chains for ""'), findsOneWidget);
    expect(request!.rowPath, rowPath,
        reason: 'the relationship is the row\'s, not the crumb\'s');
    expect(request!.popupFocusNode.hasPrimaryFocus, isTrue);

    await key(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picks, [(rowPath, '')]);
    expect(field(), findsNothing);
    expect(inRow(find.text('Focused Goal')), findsOneWidget);
    expect(client.renames, isEmpty);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('on a path row\'s last crumb, Escape puts the name back',
      (tester) async {
    await pumpRow(tester, rendered: renderedPath);
    await editName(tester, 'Focused Goal');
    await typeAtStart(tester, '>');
    await key(tester, LogicalKeyboardKey.escape);
    expect(list(), findsNothing);
    expect(tester.nameText(field()), 'Focused Goal');

    await tester.tap(find.byKey(const ValueKey('elsewhere')),
        warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(leafName(), 'Focused Goal');
    expect(client.renames, isEmpty);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'on a path row, > at the start of the first crumb also searches the '
      'row\'s goal; Enter picks and leaves that crumb\'s name as it was',
      (tester) async {
    // Wide enough to draw the first crumb rather than fold it into `…`
    // (glass_goals#530).
    await pumpRow(tester, rendered: renderedPath, rowWidth: 1400);
    expect(inRow(find.text('…')), findsNothing,
        reason: 'precondition: every crumb is drawn');
    await editName(tester, 'Root Goal');

    await typeAtStart(tester, '>');
    expect(find.text('chains for ""'), findsOneWidget,
        reason: 'a goal already drawn as a path can be given another path '
            'from where the path starts');
    expect(request!.rowPath, rowPath,
        reason: 'the relationship is the row\'s, not the crumb\'s');
    expect(request!.popupFocusNode.hasPrimaryFocus, isTrue);
    expect(tester.nameText(field()), '>');

    await type(tester, 'ab');
    expect(find.text('chains for "ab"'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(picks, [(rowPath, 'ab')]);
    expect(list(), findsNothing);
    expect(field(), findsNothing, reason: 'a pick ends the edit');
    expect(inRow(find.text('Root Goal')), findsOneWidget);
    expect(client.stateSubject.value['root']!.text, 'Root Goal');
    expect(leafName(), 'Focused Goal');
    expect(client.renames, isEmpty, reason: 'no `>…` rename is ever saved');
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'on a path row\'s first crumb, Escape and deleting the > put that '
      'crumb\'s name back; clicking away saves no name', (tester) async {
    // Wide enough to draw the first crumb rather than fold it into `…`
    // (glass_goals#530).
    await pumpRow(tester, rendered: renderedPath, rowWidth: 1400);
    expect(inRow(find.text('…')), findsNothing,
        reason: 'precondition: every crumb is drawn');
    await editName(tester, 'Root Goal');

    await typeAtStart(tester, '>');
    await type(tester, 'ab');
    expect(list(), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(list(), findsNothing);
    expect(field(), findsOneWidget, reason: 'Escape leaves `>` mode only');
    expect(tester.nameText(field()), 'Root Goal');

    await typeAtStart(tester, '>');
    expect(list(), findsOneWidget);
    await key(tester, LogicalKeyboardKey.backspace);
    expect(list(), findsNothing);
    expect(tester.nameText(field()), 'Root Goal');

    await typeAtStart(tester, '>');
    await type(tester, 'ab');
    expect(list(), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('elsewhere')),
        warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(list(), findsNothing);
    expect(field(), findsNothing);
    expect(client.stateSubject.value['root']!.text, 'Root Goal');
    expect(client.renames, isEmpty);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      '> stays an ordinary character on an intermediate crumb, on a '
      'top-level row, later in a name, and without a builder',
      (tester) async {
    // A crumb between the first and the last of a path row, on a row wide
    // enough to draw it rather than `…`.
    await pumpRow(tester, rendered: renderedPath, rowWidth: 1400);
    expect(inRow(find.text('…')), findsNothing,
        reason: 'precondition: every crumb is drawn');
    await editName(tester, 'Middle Goal');
    await typeAtStart(tester, '>');
    expect(list(), findsNothing);
    expect(tester.nameText(field()), '>Middle Goal');
    await key(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // A row with no parent in the list.
    await pumpRow(tester, path: const GoalPath(['leaf']));
    await editName(tester, 'Focused Goal');
    await typeAtStart(tester, '>');
    expect(list(), findsNothing);
    expect(tester.nameText(field()), '>Focused Goal');
    await key(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // Later in the name.
    await pumpRow(tester);
    await editName(tester, 'Focused Goal');
    tester.nameController(field()).selection =
        const TextSelection.collapsed(offset: 'Focused Goal'.length);
    await tester.pump();
    await type(tester, ' > x');
    expect(list(), findsNothing);
    expect(tester.nameText(field()), 'Focused Goal > x');
    await key(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // No builder.
    await pumpRow(tester, withSearch: false);
    await editName(tester, 'Focused Goal');
    await typeAtStart(tester, '>');
    expect(list(), findsNothing);
    expect(tester.nameText(field()), '>Focused Goal');
    expect(request, isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'clicking straight from > mode into another text field leaves that '
      'field focused and saves no name', (tester) async {
    for (final rendered in [null, renderedPath]) {
      final otherFocus = FocusNode(debugLabel: 'other field');
      addTearDown(otherFocus.dispose);
      await pumpRow(
        tester,
        rendered: rendered,
        below: SizedBox(
          key: const ValueKey('other field'),
          width: 300,
          height: 40,
          child: SuperTextField(focusNode: otherFocus),
        ),
      );
      await editName(tester, 'Focused Goal');
      await typeAtStart(tester, '>');
      await type(tester, 'ab');
      expect(list(), findsOneWidget);

      // The other field takes focus on pointer down, in the same dispatch
      // as the row's click-away.
      await heldClick(
          tester, tester.getCenter(find.byKey(const ValueKey('other field'))));
      await tester.pumpAndSettle();
      final where = rendered == null ? 'plain row' : 'path row';
      expect(list(), findsNothing, reason: '$where: the list closes');
      expect(field(), findsNothing, reason: '$where: the edit ends');
      expect(otherFocus.hasPrimaryFocus, isTrue,
          reason: '$where: the clicked field keeps the focus it took, not '
              '${FocusManager.instance.primaryFocus}');
      expect(leafName(), 'Focused Goal');
      expect(client.renames, isEmpty);

      // Reset for the next row kind.
      otherFocus.unfocus();
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
      'a path row\'s last crumb leaves > mode and puts the name back when '
      'the row it searched for changes', (tester) async {
    await pumpRow(tester, rendered: renderedPath);
    await editName(tester, 'Focused Goal');
    await typeAtStart(tester, '>');
    await type(tester, 'ab');
    expect(request!.rowPath, rowPath);

    // Sync moves the row under another parent; the crumb stays.
    await pumpRow(tester,
        path: const GoalPath(['other', 'leaf']), rendered: renderedPath);
    expect(list(), findsNothing,
        reason: 'no stale list for a row that is gone');
    if (field().evaluate().isNotEmpty) {
      expect(tester.nameText(field()), 'Focused Goal',
          reason: 'no `>…` draft is left behind');
    }

    await tester.tap(find.byKey(const ValueKey('elsewhere')),
        warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(leafName(), 'Focused Goal');
    expect(client.renames, isEmpty);
    debugDefaultTargetPlatformOverride = null;
  });
}
