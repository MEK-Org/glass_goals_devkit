@TestOn('browser')
library;

import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:goals_widgets/src/touch_context_menu_guard_web.dart';
import 'package:web/web.dart' as web;

void main() {
  testWidgets('only the touched row suppresses browser context and selection',
      (tester) async {
    final guard = TouchContextMenuGuard();
    addTearDown(guard.dispose);
    web.MouseEvent contextAt(int x, int y) => web.MouseEvent(
          'contextmenu',
          web.MouseEventInit(
              bubbles: true, cancelable: true, clientX: x, clientY: y),
        );
    bool selectionPrevented() {
      final event = web.Event(
          'selectstart', web.EventInit(bubbles: true, cancelable: true));
      web.document.dispatchEvent(event);
      return event.defaultPrevented;
    }

    bool contextPrevented(int x, int y) {
      final event = contextAt(x, y);
      web.document.dispatchEvent(event);
      return event.defaultPrevented;
    }

    expect(contextPrevented(50, 30), isFalse);
    expect(selectionPrevented(), isFalse);
    guard.start(const Rect.fromLTWH(10, 10, 100, 40));
    expect(contextPrevented(50, 30), isTrue);
    expect(contextPrevented(200, 30), isFalse);
    expect(selectionPrevented(), isTrue);
    guard.release();
    expect(selectionPrevented(), isFalse);
    expect(contextPrevented(50, 30), isTrue);
    guard.start(const Rect.fromLTWH(10, 10, 100, 40));
    expect(selectionPrevented(), isTrue);
    guard.release();
    await tester.pump(const Duration(milliseconds: 751));
    expect(contextPrevented(50, 30), isFalse);
    expect(selectionPrevented(), isFalse);
    guard.start(const Rect.fromLTWH(10, 10, 100, 40));
    guard.dispose();
    expect(contextPrevented(50, 30), isFalse);
    expect(selectionPrevented(), isFalse);
  });
}
