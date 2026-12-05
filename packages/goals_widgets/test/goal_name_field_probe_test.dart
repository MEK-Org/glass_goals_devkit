import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goals_core/model.dart' show GoalPath;
import 'package:goals_core/sync.dart'
    show GoalDelta, MemoryLocalStore, MemoryPersistenceService, SyncClient;
import 'package:goals_ui_core/core.dart'
    show
        GoalActionsContext,
        GoalWidgetsContext,
        hasMouseProvider,
        selectedGoalsProvider,
        textFocusProvider;
import 'package:goals_widgets/src/goal_item.dart';
import 'package:goals_widgets/src/goal_name_field.dart';
import 'package:goals_widgets/src/status_chip.dart' show CurrentStatusChip;
import 'package:super_editor/super_editor.dart'
    show AttributedTextEditingController, SuperTextField;
// ignore: depend_on_referenced_packages
import 'package:super_text_layout/super_text_layout.dart' show SuperText;

void main() {
  late SyncClient client;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    textFocusProvider.add(null);
    hasMouseProvider.add(true);
    selectedGoalsProvider.add([]);
    client = SyncClient(
      localStore: MemoryLocalStore(),
      persistenceService: MemoryPersistenceService(),
    );
    await client.init();
    await client.modifyGoal(GoalDelta(id: 'g1', text: 'Original Goal Text'));
  });

  tearDown(() {
    textFocusProvider.add(null);
    client.dispose();
  });

  Widget row() => MaterialApp(
        home: Scaffold(
          body: GoalWidgetsContext(
            syncClient: client,
            child: GoalActionsContext.empty(
              child: GoalItemWidget(
                path: GoalPath(const ['g1']),
                hasRenderableChildren: false,
                hoverActionsBuilder: (_) => const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );

  testWidgets('clicking a name edits it in place with the caret at the click',
      (tester) async {
    await tester.pumpWidget(row());
    await tester.pump();
    final name = find.text('Original Goal Text');
    final before = tester.getRect(name);
    final paragraph = tester.renderObject<RenderParagraph>(name);
    final chipBefore = tester.getRect(find.byType(CurrentStatusChip));
    // A click between "Original" and " Goal".
    final clickAt = paragraph
        .localToGlobal(paragraph
            .getOffsetForCaret(const TextPosition(offset: 8), Rect.zero))
        .translate(0.5, before.height / 2);
    await tester.tapAt(clickAt);
    await tester.pump();
    await tester.pump(Duration.zero);
    await tester.pump();

    expect(find.byType(TextField), findsNothing);
    expect(find.byType(SuperTextField), findsOneWidget);
    final after = tester.getRect(find.byType(SuperText));
    debugPrint('PROBE name rect before=$before after=$after');
    expect(after.topLeft, before.topLeft, reason: 'the text must not move');
    expect(after.height, before.height);
    // What follows the name must not move either: the field takes exactly
    // the width the read-only name did.
    final fieldWidth = tester.getSize(find.byType(GoalNameField)).width;
    debugPrint('PROBE width before=${before.width} editing=$fieldWidth');
    expect(fieldWidth, before.width);
    expect(tester.getRect(find.byType(CurrentStatusChip)).left, chipBefore.left);

    final field = tester.widget<GoalNameField>(find.byType(GoalNameField));
    debugPrint('PROBE selection=${field.controller.selection}');
    expect(field.controller.selection,
        const TextSelection.collapsed(offset: 8));

    await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
    await tester.pump();
    expect(field.controller.text.toPlainText(), 'Originalx Goal Text');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(Duration.zero);
    await tester.pump();
    expect(client.stateSubject.value['g1']!.text, 'Originalx Goal Text');
    expect(find.byType(SuperTextField), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a pop-up shares focus with the field as it does in documents',
      (tester) async {
    final controller = AttributedTextEditingController();
    final fieldFocus = FocusNode();
    final popupFocus = FocusNode();
    final popupKeys = <LogicalKeyboardKey>[];
    var submits = 0;
    var tapsOutside = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          GoalNameField(
            controller: controller,
            focusNode: fieldFocus,
            style: const TextStyle(fontSize: 16),
            onSubmit: () => submits++,
            onCancel: () {},
            onTapOutside: () => tapsOutside++,
            tapRegionGroupId: 'row',
          ),
          // What SuperEditorPopover builds: a Focus parented to the field.
          TapRegion(
            groupId: 'row',
            child: Focus(
              focusNode: popupFocus,
              parentNode: fieldFocus,
              onKeyEvent: (node, event) {
                if (event is! KeyDownEvent) return KeyEventResult.ignored;
                if (event.logicalKey == LogicalKeyboardKey.arrowDown ||
                    event.logicalKey == LogicalKeyboardKey.enter) {
                  popupKeys.add(event.logicalKey);
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: const ColoredBox(
                  key: ValueKey('popup'),
                  color: Colors.white,
                  child: SizedBox(width: 200, height: 100)),
            ),
          ),
        ]),
      ),
    ));
    fieldFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.digit3, character: '#');
    await tester.pump();
    expect(controller.text.toPlainText(), '#');

    // The pop-up opens and takes primary focus, as the `#` menu does.
    popupFocus.requestFocus();
    await tester.pump();
    expect(popupFocus.hasPrimaryFocus, isTrue);
    expect(fieldFocus.hasFocus, isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: 'a');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB, character: 'b');
    await tester.pump();
    expect(controller.text.toPlainText(), '#ab',
        reason: 'typing reaches the field while the pop-up has focus');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(popupKeys,
        [LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.enter]);
    expect(submits, 0, reason: 'Enter picks in the pop-up; it does not submit');
    expect(controller.selection, const TextSelection.collapsed(offset: 3));

    await tester.tap(find.byKey(const ValueKey('popup')));
    await tester.pump();
    expect(tapsOutside, 0, reason: 'a press on the pop-up is not outside');
    debugDefaultTargetPlatformOverride = null;
  });
}
