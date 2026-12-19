// glass_goals#562 (review https://github.com/MEK-Org/glass_goals/pull/568#issuecomment-7650636220):
// what leads a goal row is the host's to choose. Ordinary rows keep their
// bullet; a goal reference's row (an embedded Item, a hover card's title)
// leads with no bullet, as a bullet in front of an Item is the document's own
// list bullet. A row used as a card's title reads in the title's style, bold,
// across its whole path: every crumb, the `>` between them and the `…` a long
// path folds into (review
// https://github.com/MEK-Org/glass_goals/pull/568#issuecomment-7655270919).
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
    show
        GoalItemPrefixBuilder,
        GoalItemWidget,
        GoalNameField,
        goalItemNoPrefix;

const _rowKey = ValueKey('row');
const _bold = TextStyle(fontWeight: FontWeight.bold);

void main() {
  late SyncClient client;
  late List<List<String>> selected;
  late List<GoalPath> focused;

  setUp(() async {
    textFocusProvider.add(null);
    selectedGoalsProvider.add([]);
    expandedGoalsProvider.add([]);
    hasMouseProvider.add(true);
    hoverEventStream.add(null);
    dragEventProvider.add(DragEventType.none);
    worldContextProvider.add(WorldContext(time: DateTime(2026, 12, 12)));
    selected = [];
    focused = [];
    client = SyncClient(
      localStore: MemoryLocalStore(),
      persistenceService: MemoryPersistenceService(),
    );
    await client.init();
    await client.modifyGoal(GoalDelta(id: 'parent', text: 'Parent'));
    await client.modifyGoal(GoalDelta(id: 'child', text: 'Child'));
    await client.modifyGoal(GoalDelta(id: 'root', text: 'Root'));
  });

  tearDown(() {
    hoverEventStream.add(null);
    textFocusProvider.add(null);
    hasMouseProvider.add(false);
    client.dispose();
  });

  Future<void> pumpRow(
    WidgetTester tester, {
    GoalPath path = const GoalPath(['child']),
    GoalPath? renderedPath,
    GoalItemPrefixBuilder? prefixBuilder,
    TextStyle? nameStyle,
    double width = 900,
  }) async {
    tester.view.physicalSize = const Size(1000, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final empty = GoalActionsContext.empty(child: const SizedBox());
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalWidgetsContext(
          syncClient: client,
          child: GoalActionsContext(
            onSelected: (path) => selected.add(path),
            onFocused: (path, {bool? inPlace}) => focused.add(path),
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
                child: prefixBuilder == null
                    ? GoalItemWidget(
                        key: _rowKey,
                        path: path,
                        renderedPath: renderedPath,
                        hasRenderableChildren: false,
                        showExpansionArrow: false,
                        nameStyle: nameStyle,
                      )
                    : GoalItemWidget(
                        key: _rowKey,
                        path: path,
                        renderedPath: renderedPath,
                        hasRenderableChildren: false,
                        showExpansionArrow: false,
                        prefixBuilder: prefixBuilder,
                        nameStyle: nameStyle,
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

  FontWeight? weightOf(WidgetTester tester, String text) =>
      tester.widget<Text>(inRow(find.text(text))).style?.fontWeight;

  testWidgets('a row leads with its bullet by default', (tester) async {
    await pumpRow(tester);
    final bullet = inRow(find.byKey(GoalItemWidget.bulletKey));
    expect(bullet, findsOneWidget);
    expect(tester.getRect(inRow(find.text('Child'))).left,
        greaterThanOrEqualTo(tester.getRect(bullet).right));
  });

  testWidgets('a row given no prefix leads with its name', (tester) async {
    await pumpRow(tester, prefixBuilder: goalItemNoPrefix);
    expect(inRow(find.byKey(GoalItemWidget.bulletKey)), findsNothing);
    expect(tester.getRect(inRow(find.text('Child'))).left,
        tester.getRect(find.byKey(_rowKey)).left);
  });

  testWidgets('a row leads with the prefix its host builds', (tester) async {
    await pumpRow(tester,
        prefixBuilder: (context, bullet) =>
            const Text('*', key: ValueKey('custom-prefix')));
    expect(inRow(find.byKey(GoalItemWidget.bulletKey)), findsNothing);
    final prefix = inRow(find.byKey(const ValueKey('custom-prefix')));
    expect(prefix, findsOneWidget);
    expect(tester.getRect(inRow(find.text('Child'))).left,
        greaterThanOrEqualTo(tester.getRect(prefix).right));
  });

  testWidgets('a name style styles the row\'s own name', (tester) async {
    await pumpRow(tester);
    expect(weightOf(tester, 'Child'), isNot(FontWeight.bold),
        reason: 'an ordinary row reads in the body style');

    await pumpRow(tester, nameStyle: _bold);
    expect(weightOf(tester, 'Child'), FontWeight.bold);
  });

  /// The `>` icons between the row's crumbs.
  List<Icon> separators(WidgetTester tester) =>
      tester.widgetList<Icon>(inRow(find.byIcon(Icons.chevron_right))).toList();

  /// Whether [icon] is drawn emboldened, as a bold path draws its `>`.
  bool emboldened(Icon icon) => icon.shadows?.isNotEmpty ?? false;

  Matcher boldIf(bool styled) =>
      styled ? equals(FontWeight.bold) : isNot(FontWeight.bold);

  for (final styled in [false, true]) {
    testWidgets(
        styled
            ? 'a name style styles the whole path: every crumb and every >'
            : 'with no name style, every crumb and every > reads as on any row',
        (tester) async {
      await pumpRow(tester,
          path: const GoalPath(['root', 'parent', 'child']),
          renderedPath: const GoalPath(['root', 'parent', 'child']),
          nameStyle: styled ? _bold : null);
      for (final crumb in ['Root', 'Parent', 'Child']) {
        expect(weightOf(tester, crumb), boldIf(styled), reason: crumb);
      }
      final chevrons = separators(tester);
      expect(chevrons, hasLength(2));
      for (final chevron in chevrons) {
        expect(emboldened(chevron), styled);
      }
    });
  }

  for (final styled in [false, true]) {
    testWidgets(
        'a ${styled ? 'styled' : 'plain'} path folded behind its … draws the … '
        '${styled ? 'in the name style' : 'as any row does'}', (tester) async {
      await client.modifyGoal(GoalDelta(
          id: 'root', text: 'A Root Goal With A Name Long Enough To Fold'));
      await client.modifyGoal(GoalDelta(
          id: 'parent', text: 'A Parent Goal Whose Name Also Runs Long'));
      await pumpRow(tester,
          path: const GoalPath(['root', 'parent', 'child']),
          renderedPath: const GoalPath(['root', 'parent', 'child']),
          nameStyle: styled ? _bold : null,
          width: 260);
      final fold = inRow(find.text('…'));
      expect(fold, findsOneWidget, reason: 'the path folds at this width');
      expect(tester.widget<Text>(fold).style?.fontWeight, boldIf(styled));
      expect(weightOf(tester, 'Child'), boldIf(styled));
      final chevrons = separators(tester);
      expect(chevrons, isNotEmpty);
      for (final chevron in chevrons) {
        expect(emboldened(chevron), styled);
      }
    });
  }

  testWidgets('a styled name keeps its style while it is renamed in place',
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
      (tester) async {
    await pumpRow(tester, nameStyle: _bold);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(999, 599));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(inRow(find.text('Child'))));
    await tester.pump();
    await mouse.down(tester.getCenter(inRow(find.text('Child'))));
    await mouse.up();
    await tester.pumpAndSettle();
    final field = tester.widget<GoalNameField>(inRow(find.byType(GoalNameField)));
    expect(field.style.fontWeight, FontWeight.bold);
  });

  for (final noPrefix in [false, true]) {
    testWidgets(
        'a tap on the row past its name selects and opens its goal'
        '${noPrefix ? ' (no prefix)' : ''}', (tester) async {
      await pumpRow(tester,
          prefixBuilder: noPrefix ? goalItemNoPrefix : null);
      final row = tester.getRect(find.byKey(_rowKey));
      await tester.tapAt(Offset(row.right - 8, row.center.dy));
      await tester.pumpAndSettle();
      expect(selected, [const GoalPath(['child'])]);
      expect(focused, [const GoalPath(['child'])]);
    });
  }
}
