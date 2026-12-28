@TestOn('browser')
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goals_core/model.dart' show GoalPath;
import 'package:goals_core/sync.dart'
    show GoalDelta, MemoryLocalStore, SyncClient;
import 'package:goals_ui_core/core.dart'
    show GoalActionsContext, GoalWidgetsContext, hasMouseProvider;
import 'package:goals_widgets/goals_widgets.dart'
    show
        GoalItemWidget,
        GoalNameField,
        GoalRowActions,
        GoalRowActionsController,
        GoalRowActionsScope;
import 'package:web/web.dart' as web;

GoalRowActionsController? rowController;

class _Actions extends StatelessWidget implements GoalRowActions {
  const _Actions();

  @override
  Widget build(BuildContext context) {
    rowController = GoalRowActionsScope.maybeOf(context)!.controller;
    return const SizedBox.shrink();
  }
}

bool selectionPrevented() {
  final event =
      web.Event('selectstart', web.EventInit(bubbles: true, cancelable: true));
  web.document.dispatchEvent(event);
  return event.defaultPrevented;
}

void main() {
  testWidgets('rename clears the row guard and editing touches do not arm it',
      (tester) async {
    hasMouseProvider.add(false);
    addTearDown(() => hasMouseProvider.add(true));
    addTearDown(() => rowController = null);
    final client = SyncClient(localStore: MemoryLocalStore());
    await client.init();
    addTearDown(client.dispose);
    await client.modifyGoal(GoalDelta(id: 'g', text: 'Goal'));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
      body: GoalWidgetsContext(
          syncClient: client,
          child: GoalActionsContext.empty(
              child: GoalItemWidget(
            path: const GoalPath(['g']),
            hasRenderableChildren: false,
            hoverActionsBuilder: (_) => const _Actions(),
          ))),
    )));
    await tester.pumpAndSettle();
    final touch = await tester.startGesture(
        tester.getCenter(find.text('Goal').last),
        kind: PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(selectionPrevented(), isTrue);
    expect(rowController, isNotNull);
    rowController!.rename!();
    await tester.pump();
    expect(find.byType(GoalNameField), findsOneWidget);
    expect(selectionPrevented(), isFalse);
    await touch.up();
    await tester.pump();
    final editTouch = await tester.startGesture(
        tester.getCenter(find.byType(GoalNameField)),
        kind: PointerDeviceKind.touch);
    await tester.pump();
    expect(selectionPrevented(), isFalse);
    await editTouch.up();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });
}
