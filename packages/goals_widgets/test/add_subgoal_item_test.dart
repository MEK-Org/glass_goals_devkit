import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goals_core/model.dart' show GoalPath;
import 'package:goals_ui_core/core.dart'
    show GoalActionsContext, hasMouseProvider, textFocusProvider;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:goals_widgets/src/add_subgoal_item.dart';
import 'package:goals_widgets/src/goal_name_field.dart';

import 'support/goal_name_field.dart';

class _TestHost extends StatefulWidget {
  final GoalPath path;
  const _TestHost({required this.path});

  @override
  State<_TestHost> createState() => _TestHostState();
}

class _TestHostState extends State<_TestHost> {
  int rebuildCount = 0;

  void triggerRebuild() {
    setState(() {
      rebuildCount++;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: GoalActionsContext.empty(
          child: AddSubgoalItemWidget(
            path: widget.path,
          ),
        ),
      ),
    );
  }
}

final _field = find.byType(GoalNameField);

void main() {
  setUp(() {
    textFocusProvider.add(null);
    hasMouseProvider.add(true);
  });

  tearDown(() {
    textFocusProvider.add(null);
  });

  group('AddSubgoalItemWidget', () {
    testWidgets(
        'first activation requests focus and sets initial selection via post-frame callback',
        (tester) async {
      final path = GoalPath(const ['root', 'childIndex:0']);

      await tester.pumpWidget(_TestHost(path: path));
      await tester.pump();

      // Initially inactive: not editing and no field.
      expect(_field, findsNothing);

      // Activate the widget by setting textFocusProvider.
      textFocusProvider.add(path);
      await tester.pump();
      await tester.pump();

      // The field is mounted, empty and focused.
      expect(_field, findsOneWidget);
      expect(tester.nameText(_field), '');
      expect(
        tester.nameSelection(_field),
        const TextSelection.collapsed(offset: 0),
      );
      expect(tester.nameFocusNode(_field).hasFocus, isTrue);
    });

    testWidgets(
        'same-logical-path rebuild preserves collapsed selection offset',
        (tester) async {
      final path = GoalPath(const ['root', 'childIndex:0']);

      await tester.pumpWidget(_TestHost(path: path));
      await tester.pump();

      // 1. Activate AddSubgoalItemWidget.
      textFocusProvider.add(path);
      await tester.pump();
      await tester.pump();

      expect(_field, findsOneWidget);

      // 2. Enter a multi-character draft and leave the caret collapsed at its end.
      await tester.enterName(_field, 'my draft');

      expect(tester.nameText(_field), 'my draft');
      expect(
        tester.nameSelection(_field),
        const TextSelection.collapsed(offset: 8),
      );

      // 3. Rebuild parent with the same logical add-goal path (modeling watched-state emission).
      tester.state<_TestHostState>(find.byType(_TestHost)).triggerRebuild();
      await tester.pump();
      await tester.pump(); // allow post-frame callbacks to run

      // 4. Assert the draft is unchanged and selection is still collapsed at the same offset.
      expect(
        tester.nameText(_field),
        'my draft',
        reason: 'Draft text must be preserved across same-path rebuilds',
      );
      expect(
        tester.nameSelection(_field),
        const TextSelection.collapsed(offset: 8),
        reason:
            'Selection must remain collapsed at offset 8 instead of selecting [0, 8]',
      );
    });

    testWidgets(
        'typing next character after same-logical-path rebuild appends to draft instead of replacing it',
        (tester) async {
      // The field takes keys itself only on a desktop platform. The override
      // has to be gone before the test's own checks run.
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final path = GoalPath(const ['root', 'childIndex:0']);

      await tester.pumpWidget(_TestHost(path: path));
      await tester.pump();

      // 1. Activate AddSubgoalItemWidget.
      textFocusProvider.add(path);
      await tester.pump();
      await tester.pump();

      await tester.enterName(_field, 'my draft');

      // 2. Rebuild parent with same logical path.
      tester.state<_TestHostState>(find.byType(_TestHost)).triggerRebuild();
      await tester.pump();
      await tester.pump();

      // 3. Type next character and assert it appends instead of overwriting.
      await tester.sendKeyEvent(LogicalKeyboardKey.digit1, character: '!');
      await tester.pump();
      debugDefaultTargetPlatformOverride = null;

      expect(
        tester.nameText(_field),
        'my draft!',
        reason:
            'Next character must append to draft instead of replacing full selection',
      );
      expect(
        tester.nameSelection(_field),
        const TextSelection.collapsed(offset: 9),
      );
    });

    testWidgets(
        'active add-goal field re-requests focus after tab/window focus round trip while preserving draft and selection',
        (tester) async {
      final path = GoalPath(const ['root', 'childIndex:0']);

      await tester.pumpWidget(_TestHost(path: path));
      await tester.pump();

      // 1. Activate AddSubgoalItemWidget.
      textFocusProvider.add(path);
      await tester.pump();
      await tester.pump();

      expect(_field, findsOneWidget);

      // 2. Type draft text and set a specific selection range.
      await tester.enterName(_field, 'my new goal draft');
      tester.nameController(_field).selection =
          const TextSelection(baseOffset: 3, extentOffset: 11);
      await tester.pump();

      expect(tester.nameFocusNode(_field).hasFocus, isTrue);

      // 3. Simulate browser tab/window losing focus (unfocus active node while logical text focus is still on this path).
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();

      // In the reference AddNoteCard, _focusListener schedules focus re-request when focus is lost.
      // Resume / allow microtasks / scheduled frames to process.
      await tester.pump(Duration.zero);
      await tester.pump();

      // 4. Assert focus is restored and draft/selection are preserved.
      expect(
        tester.nameFocusNode(_field).hasFocus,
        isTrue,
        reason:
            'Active add-goal field must re-request focus after tab/window focus round trip',
      );
      expect(
        tester.nameText(_field),
        'my new goal draft',
        reason: 'Draft text must be preserved across focus round trip',
      );
      expect(
        tester.nameSelection(_field),
        const TextSelection(baseOffset: 3, extentOffset: 11),
        reason: 'Selection must be preserved across focus round trip',
      );
    });

    testWidgets(
        'inactive add-goal field does not steal focus after window focus loss',
        (tester) async {
      final path = GoalPath(const ['root', 'childIndex:0']);

      await tester.pumpWidget(_TestHost(path: path));
      await tester.pump();

      expect(_field, findsNothing);

      // Simulate window blur / unfocus
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump(Duration.zero);
      await tester.pump();

      expect(_field, findsNothing);
    });
  });
}
