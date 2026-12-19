// glass_goals#512: a goal row's visible breadcrumbs edit their goal's name
// inline in the same field a row's own name uses since #506, while the
// crumbs listed in the `…` popup stay underlined links that open their goal.
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kPrimaryButton;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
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
    show Breadcrumb, GoalItemWidget, GoalNameField, PathBreadcrumb;

import 'package:super_editor/super_editor_test.dart'
    show WebPlatformOverride, debugIsWebOverride;

import 'support/goal_name_field.dart';

/// The field is the desktop one only on a desktop platform; each test runs on
/// Linux and macOS (Ctrl vs Cmd), natively and as on the web, where the
/// field handles keys differently.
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

/// A client whose saves can be made slow, as a save to a real store can
/// outlast a click.
class _SlowSaveClient extends SyncClient {
  _SlowSaveClient()
      : super(
          localStore: MemoryLocalStore(),
          persistenceService: MemoryPersistenceService(),
        );

  Duration saveDelay = Duration.zero;

  @override
  Future<void> modifyGoal(GoalDelta delta) async {
    if (saveDelay > Duration.zero) await Future<void>.delayed(saveDelay);
    return super.modifyGoal(delta);
  }
}

void main() {
  late _SlowSaveClient client;
  late List<GoalPath> selectCalls;
  late List<GoalPath> focusCalls;
  late List<GoalPath> hoverRequests;

  const rowPath = GoalPath(['container', 'leaf']);
  const renderedPath = GoalPath(['root', 'mid', 'leaf']);

  /// The path a visible crumb of the row is drawn under.
  GoalPath crumbPath(int index) => GoalPath(
      [...rowPath, ...renderedPath.sublist(0, index + 1)]);

  setUp(() async {
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    expandedGoalsProvider.add([]);
    hasMouseProvider.add(true);
    hoverEventStream.add(null);
    dragEventProvider.add(DragEventType.none);
    worldContextProvider.add(WorldContext(time: DateTime(2026, 12, 5)));
    selectCalls = [];
    focusCalls = [];
    hoverRequests = [];

    client = _SlowSaveClient();
    await client.init();
    for (final (id, text) in [
      ('container', 'Container'),
      ('root', 'Root Goal'),
      // Abbreviated to "Art. 3" when it is not the last crumb.
      ('mid', 'Article 3 - Definitions'),
      ('leaf', 'Focused Goal'),
      ('a', 'Alpha Ancestor With A Long Name'),
      ('b', 'Bravo Ancestor With A Long Name'),
      ('c', 'Charlie Ancestor With A Long Name'),
      ('d', 'Delta Leaf'),
    ]) {
      await client.modifyGoal(GoalDelta(id: id, text: text));
    }
    final time = DateTime(2026, 12, 5);
    for (final (childId, parentId) in [
      ('mid', 'root'),
      ('leaf', 'mid'),
      ('b', 'a'),
      ('c', 'b'),
      ('d', 'c'),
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
  });

  Future<void> pumpRow(
    WidgetTester tester, {
    GoalPath path = rowPath,
    GoalPath rendered = renderedPath,
    double width = 700,
  }) async {
    tester.view.physicalSize = Size(width + 200, 300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          breadcrumbHoverBuilder: (context, request) {
            hoverRequests.add(request.path);
            return KeyedSubtree(
              key: ValueKey('hover:${request.path.join('/')}'),
              child: request.child,
            );
          },
          child: Builder(builder: (context) {
            final empty = GoalActionsContext.empty(child: const SizedBox());
            return GoalActionsContext(
              onSelected: (p) => selectCalls.add(GoalPath(p)),
              onFocused: (p, {bool? inPlace}) => focusCalls.add(p),
              onExpanded: empty.onExpanded,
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
                  width: width,
                  child: GoalItemWidget(
                    key: const ValueKey('row'),
                    path: path,
                    renderedPath: rendered,
                    hasRenderableChildren: false,
                    hoverActionsBuilder: (_) => const SizedBox.shrink(),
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

  Finder inRow(Finder finder) =>
      find.descendant(of: find.byKey(const ValueKey('row')), matching: finder);

  Finder crumbText(String text) => inRow(find.text(text));

  Finder field() => inRow(find.byType(GoalNameField));

  /// A held click (down, ~100 ms, up), as a person clicks.
  Future<void> heldClick(WidgetTester tester, Offset at) async {
    final gesture =
        await tester.startGesture(at, kind: PointerDeviceKind.mouse, buttons: kPrimaryButton);
    await tester.pump(const Duration(milliseconds: 100));
    await gesture.up();
    await tester.pump();
    // The field takes focus a frame after it mounts.
    await tester.pump();
    await tester.pump();
  }

  /// Where in [text]'s paragraph the character at [offset] starts, globally.
  Offset caretPoint(WidgetTester tester, Finder text, int offset) {
    final paragraph = tester.renderObject<RenderParagraph>(text);
    final local = paragraph.getOffsetForCaret(
        TextPosition(offset: offset), Rect.zero);
    return paragraph.localToGlobal(
        local + Offset(1, paragraph.size.height / 2));
  }

  testWidgets('visible crumbs are not underlined and show a text cursor',
      (tester) async {
    await pumpRow(tester);

    for (final label in ['Root Goal', 'Art. 3', 'Focused Goal']) {
      final text = crumbText(label);
      expect(text, findsOneWidget, reason: label);
      final style = tester.widget<Text>(text).style;
      expect(style?.decoration, isNot(TextDecoration.underline),
          reason: '"$label" must not be underlined at rest');
      final region = tester.widget<MouseRegion>(find
          .ancestor(of: text, matching: find.byType(MouseRegion))
          .first);
      expect(region.cursor, SystemMouseCursors.text, reason: label);
    }
    // Hovering a visible crumb still shows its goal (#404).
    expect(hoverRequests, containsAll([crumbPath(0), crumbPath(1), crumbPath(2)]));
  }, variant: _desktop);

  testWidgets(
      'clicking into a crumb edits its goal inline with the caret where '
      'clicked, without moving the row; Enter saves and nothing navigates',
      (tester) async {
    // Wide enough that the longer saved name still fits; a path that
    // overflows folds its first crumb into `…` (glass_goals#530).
    await pumpRow(tester, width: 860);

    final rootText = crumbText('Root Goal');
    final restTopLeft = tester.getTopLeft(rootText);
    final chevronX = tester.getTopLeft(inRow(find.byIcon(Icons.chevron_right)).first).dx;

    await heldClick(tester, caretPoint(tester, rootText, 5));

    expect(field(), findsOneWidget);
    expect(tester.nameText(field()), 'Root Goal');
    expect(tester.nameSelection(field()), const TextSelection.collapsed(offset: 5),
        reason: 'the caret goes where the click landed, not select-all');
    expect(tester.nameFocusNode(field()).hasFocus, isTrue);
    expect(tester.getTopLeft(field()), restTopLeft,
        reason: 'the field sits exactly where the crumb was');
    expect(
        tester.getTopLeft(inRow(find.byIcon(Icons.chevron_right)).first).dx,
        chevronX,
        reason: 'what follows the crumb does not move');
    expect(focusCalls, isEmpty, reason: 'clicking a crumb no longer navigates');
    expect(selectCalls, isEmpty);
    expect(textFocusProvider.value, isNotNull,
        reason: 'typing in the crumb holds the app-wide text focus');

    await tester.enterName(field(), 'Root Goal Renamed');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(client.stateSubject.value['root']!.text, 'Root Goal Renamed');
    expect(field(), findsNothing);
    expect(crumbText('Root Goal Renamed'), findsOneWidget);
    expect(textFocusProvider.value, isNull);
    expect(focusCalls, isEmpty);
  }, variant: _desktop);

  testWidgets('Escape cancels a crumb edit', (tester) async {
    await pumpRow(tester);
    await heldClick(tester, tester.getCenter(crumbText('Focused Goal')));
    expect(field(), findsOneWidget);

    await tester.enterName(field(), 'Thrown away');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(field(), findsNothing);
    expect(client.stateSubject.value['leaf']!.text, 'Focused Goal');
    expect(crumbText('Focused Goal'), findsOneWidget);
    expect(textFocusProvider.value, isNull);
  }, variant: _desktop);

  testWidgets(
      'clicking away saves a crumb edit; the click on the row does not open '
      'the row while a crumb is edited', (tester) async {
    await pumpRow(tester);
    await heldClick(tester, tester.getCenter(crumbText('Focused Goal')));
    await tester.enterName(field(), 'Focused Goal Edited');

    // The row's empty space to the right of the path.
    final row = tester.getRect(find.byKey(const ValueKey('row')));
    await heldClick(tester, Offset(row.right - 40, row.center.dy));
    await tester.pumpAndSettle();

    expect(client.stateSubject.value['leaf']!.text, 'Focused Goal Edited');
    expect(field(), findsNothing);
    expect(focusCalls, isEmpty);
    expect(selectCalls, isEmpty);
  }, variant: _desktop);

  testWidgets(
      'clicking into another crumb while the first one is still saving keeps '
      'the row in editing: a click on the row saves and does not open it',
      (tester) async {
    await pumpRow(tester);
    client.saveDelay = const Duration(milliseconds: 400);

    await heldClick(tester, tester.getCenter(crumbText('Root Goal')));
    await tester.enterName(field(), 'Root Goal Changed');

    // The press saves the first crumb (slowly); the release edits the second.
    await heldClick(tester, tester.getCenter(crumbText('Focused Goal')));
    // The first crumb's save finishes while the second is being edited.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();

    expect(client.stateSubject.value['root']!.text, 'Root Goal Changed');
    expect(field(), findsOneWidget);
    expect(tester.nameText(field()), 'Focused Goal');
    expect(tester.nameFocusNode(field()).hasFocus, isTrue);

    // The row's empty space to the right of the path.
    final row = tester.getRect(find.byKey(const ValueKey('row')));
    await heldClick(tester, Offset(row.right - 40, row.center.dy));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(field(), findsNothing,
        reason: 'the click on the row ends the second crumb\'s edit');
    expect(focusCalls, isEmpty,
        reason: 'the row must not open while a crumb is edited');
    expect(selectCalls, isEmpty);
    expect(textFocusProvider.value, isNull);
  }, variant: _desktop);

  testWidgets('Ctrl/Cmd-click on a crumb selects the row instead of editing',
      (tester) async {
    await pumpRow(tester);

    for (final key in [
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.metaLeft,
    ]) {
      selectCalls.clear();
      focusCalls.clear();
      await tester.sendKeyDownEvent(key);
      await heldClick(tester, tester.getCenter(crumbText('Root Goal')));
      await tester.sendKeyUpEvent(key);
      await tester.pumpAndSettle();

      expect(field(), findsNothing, reason: '$key-click must not edit');
      expect(selectCalls, [rowPath],
          reason: '$key-click selects the row, as on the row itself');
      expect(focusCalls, [rowPath]);
    }
  }, variant: _desktop);

  testWidgets(
      'clicking an abbreviated ancestor edits its full name, laid out on one '
      'line rather than wrapped in the abbreviation\'s width', (tester) async {
    // A row wide enough for the full name beside the leaf.
    await pumpRow(tester, width: 860);

    final abbreviated = crumbText('Art. 3');
    final lineHeight = tester.getSize(abbreviated).height;
    final abbreviatedWidth = tester.getSize(abbreviated).width;
    await heldClick(tester, tester.getCenter(abbreviated));

    expect(field(), findsOneWidget);
    expect(tester.nameText(field()), 'Article 3 - Definitions');
    expect(tester.nameSelection(field()),
        const TextSelection.collapsed(offset: 'Article 3 - Definitions'.length));
    expect(tester.getSize(field()).width, greaterThan(abbreviatedWidth * 2));
    expect(tester.getSize(field()).height, lessThan(lineHeight * 1.5),
        reason: 'the full name has room on the row and does not wrap');
    // The leaf stays on the row.
    expect(crumbText('Focused Goal'), findsOneWidget);

    await tester.enterName(field(), 'Article 3 - Definitions and Scope');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(client.stateSubject.value['mid']!.text,
        'Article 3 - Definitions and Scope');
    expect(crumbText('Art. 3'), findsOneWidget,
        reason: 'once saved the ancestor is abbreviated again');
  }, variant: _desktop);

  testWidgets(
      'crumbs in the … popup stay underlined and clicking one opens its goal',
      (tester) async {
    const longRendered = GoalPath(['a', 'b', 'c', 'd']);
    await pumpRow(tester,
        path: const GoalPath(['container', 'd']),
        rendered: longRendered,
        width: 420);

    final ellipsis = inRow(find.byKey(const ValueKey('omitted-breadcrumbs-ellipsis')));
    expect(ellipsis, findsOneWidget);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(ellipsis));
    await mouse.moveTo(tester.getCenter(ellipsis));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    final listed = find.descendant(
        of: find.byType(Material).last, matching: find.byType(Breadcrumb));
    expect(listed, findsWidgets);
    final listedText = find.descendant(of: listed.first, matching: find.byType(Text));
    final label = tester.widget<Text>(listedText.first);
    expect(label.style?.decoration, TextDecoration.underline,
        reason: 'popup crumbs stay underlined links');
    final region = tester.widget<MouseRegion>(find
        .ancestor(of: listedText.first, matching: find.byType(MouseRegion))
        .first);
    expect(region.cursor, SystemMouseCursors.click);

    final listedPath = tester.widget<Breadcrumb>(listed.first).path;
    await mouse.moveTo(tester.getCenter(listedText.first));
    await tester.pump();
    await heldClick(tester, tester.getCenter(listedText.first));
    await tester.pumpAndSettle();

    expect(focusCalls, [listedPath], reason: 'a popup crumb opens its goal');
    expect(find.byType(GoalNameField), findsNothing);
    await mouse.removePointer();
  }, variant: _desktop);

  testWidgets(
      'on touch, where no hover card can open a crumb\'s goal, a tap on a '
      'crumb opens it and a long press edits it', (tester) async {
    hasMouseProvider.add(false);
    await pumpRow(tester);

    await tester.tap(crumbText('Root Goal'));
    await tester.pumpAndSettle();
    expect(field(), findsNothing, reason: 'a tap does not edit on touch');
    expect(focusCalls, [GoalPath([...rowPath, 'root'])],
        reason: 'a tap opens the crumb\'s goal, not the row\'s');

    focusCalls.clear();
    await tester.longPress(crumbText('Root Goal'));
    await tester.pump();
    await tester.pump();
    expect(field(), findsOneWidget, reason: 'a long press edits the crumb');
    expect(focusCalls, isEmpty);
  });

  testWidgets('PathBreadcrumb outside a goal row keeps tap-to-open links',
      (tester) async {
    tester.view.physicalSize = const Size(900, 300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          child: GoalActionsContext.empty(
            child: Builder(
              builder: (context) => GoalActionsContext.overrideWith(
                context,
                onFocused: (p, {inPlace}) => focusCalls.add(p),
                child: const Align(
                  alignment: Alignment.topLeft,
                  child: SizedBox(
                    width: 700,
                    child: PathBreadcrumb(
                        renderedPath: renderedPath, maxWidth: null),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final root = find.text('Root Goal');
    expect(tester.widget<Text>(root).style?.decoration, TextDecoration.underline);
    await heldClick(tester, tester.getCenter(root));
    expect(focusCalls, [const GoalPath(['root'])]);
    expect(find.byType(GoalNameField), findsNothing);
  }, variant: _desktop);
}
