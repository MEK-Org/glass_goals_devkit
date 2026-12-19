import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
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

  Widget row({double? width}) => MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: width,
            child: GoalWidgetsContext(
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
        ),
      );

  /// Runs [body] as a widget test on [platform]. The field is the desktop
  /// one only on a desktop platform, and the override has to be gone before
  /// the test's own checks run.
  void testOn(String description, TargetPlatform platform,
      Future<void> Function(WidgetTester tester) body) {
    testWidgets(description, (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        await body(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  /// Clicks the name to edit it and puts the caret at its end.
  Future<GoalNameField> editAtEnd(WidgetTester tester, String name) async {
    await tester.tap(find.text(name));
    await tester.pump();
    await tester.pump(Duration.zero);
    await tester.pump();
    final field = tester.widget<GoalNameField>(find.byType(GoalNameField));
    field.controller.selection = TextSelection.collapsed(offset: name.length);
    await tester.pump();
    return field;
  }

  testOn('clicking a name edits it in place with the caret at the click',
      TargetPlatform.linux, (tester) async {
    await tester.pumpWidget(row());
    await tester.pump();
    final name = find.text('Original Goal Text');
    final before = tester.getRect(name);
    final paragraph = tester.renderObject<RenderParagraph>(name);
    final chipBefore = tester.getRect(find.byType(CurrentStatusChip));
    // A click between "Original" and " Goal".
    final clickAt = paragraph
        .localToGlobal(paragraph.getOffsetForCaret(
            const TextPosition(offset: 8), Rect.zero))
        .translate(0.5, before.height / 2);
    await tester.tapAt(clickAt);
    await tester.pump();
    await tester.pump(Duration.zero);
    await tester.pump();

    expect(find.byType(TextField), findsNothing);
    expect(find.byType(SuperTextField), findsOneWidget);
    final after = tester.getRect(find.byType(SuperText));
    expect(after.topLeft, before.topLeft, reason: 'the text must not move');
    expect(after.height, before.height);
    // What follows the name must not move either: the field takes exactly
    // the width the read-only name did.
    final fieldWidth = tester.getSize(find.byType(GoalNameField)).width;
    expect(fieldWidth, before.width);
    expect(
        tester.getRect(find.byType(CurrentStatusChip)).left, chipBefore.left);

    final field = tester.widget<GoalNameField>(find.byType(GoalNameField));
    expect(
        field.controller.selection, const TextSelection.collapsed(offset: 8));

    await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
    await tester.pump();
    expect(field.controller.text.toPlainText(), 'Originalx Goal Text');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(Duration.zero);
    await tester.pump();
    expect(client.stateSubject.value['g1']!.text, 'Originalx Goal Text');
    expect(find.byType(SuperTextField), findsNothing);
  });

  testOn('a pop-up shares focus with the field as it does in documents',
      TargetPlatform.linux, (tester) async {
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
    expect(popupKeys, [LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.enter]);
    expect(submits, 0, reason: 'Enter picks in the pop-up; it does not submit');
    expect(controller.selection, const TextSelection.collapsed(offset: 3));

    await tester.tap(find.byKey(const ValueKey('popup')));
    await tester.pump();
    expect(tapsOutside, 0, reason: 'a press on the pop-up is not outside');
  });

  for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
    testOn('Home and End move the caret to the ends of the name on $platform',
        platform, (tester) async {
      await tester.pumpWidget(row());
      await tester.pump();
      final field = await editAtEnd(tester, 'Original Goal Text');
      const length = 'Original Goal Text'.length;
      expect(field.controller.selection,
          const TextSelection.collapsed(offset: length));

      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pump();
      expect(
          field.controller.selection, const TextSelection.collapsed(offset: 0));

      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.pump();
      expect(field.controller.selection,
          const TextSelection.collapsed(offset: length));

      // Shift selects to the start, and typing replaces the selection.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(field.controller.selection,
          const TextSelection(baseOffset: length, extentOffset: 0));
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN, character: 'N');
      await tester.pump();
      expect(field.controller.text.toPlainText(), 'N');
    });
  }

  testOn('Cmd+Left and Cmd+Right move the caret to the ends on a Mac',
      TargetPlatform.macOS, (tester) async {
    await tester.pumpWidget(row());
    await tester.pump();
    final field = await editAtEnd(tester, 'Original Goal Text');
    const length = 'Original Goal Text'.length;

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(
        field.controller.selection, const TextSelection.collapsed(offset: 0));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(field.controller.selection,
        const TextSelection.collapsed(offset: length));
  });

  testOn('a name too long for the row wraps while it is edited',
      TargetPlatform.linux, (tester) async {
    const long = 'A goal name that goes on for much longer than the row it '
        'sits in has room to show on a single line of text';
    await client.modifyGoal(GoalDelta(id: 'g1', text: long));
    await tester.pumpWidget(row(width: 320));
    await tester.pump();
    final restHeight = tester.getSize(find.text(long)).height;

    final field = await editAtEnd(tester, long);
    expect(tester.takeException(), isNull);
    final editing = tester.getRect(find.byType(GoalNameField));
    expect(editing.height, greaterThan(restHeight),
        reason: 'the whole name is on screen while it is edited');
    expect(editing.right, lessThanOrEqualTo(320));
    expect(field.controller.selection,
        const TextSelection.collapsed(offset: long.length));

    // Typing at the end and saving keeps every character.
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1, character: '!');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(Duration.zero);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(client.stateSubject.value['g1']!.text, '$long!');
  });

  /// The on-screen keyboard's action button for a field focused on
  /// Android, as the field asked the platform for it.
  Future<Object?> keyboardAction(
      WidgetTester tester, TextInputAction? action) async {
    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: GoalNameField(
          controller: AttributedTextEditingController(),
          focusNode: focusNode,
          style: const TextStyle(fontSize: 16),
          textInputAction: action,
          onSubmit: () {},
          onCancel: () {},
          onTapOutside: () {},
        ),
      ),
    ));
    focusNode.requestFocus();
    await tester.pump();
    await tester.pump();
    return tester.testTextInput.setClientArgs?['inputAction'];
  }

  // glass_goals#550: a Note's title goes on into its text, so its keyboard
  // offers Next rather than a newline the title cannot hold.
  testOn('the on-screen keyboard offers the action the field is given',
      TargetPlatform.android, (tester) async {
    expect(await keyboardAction(tester, TextInputAction.next),
        'TextInputAction.next');
  });

  testOn('with no action given, a wrapping field keeps the newline key',
      TargetPlatform.android, (tester) async {
    expect(await keyboardAction(tester, null), 'TextInputAction.newline');
  });
}
