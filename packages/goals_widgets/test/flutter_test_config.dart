import 'dart:async';

import 'package:super_editor/super_editor.dart' show BlinkController;

/// Goal rows edit names in a `SuperTextField`, whose caret blinks for as long
/// as the field has focus. A blinking caret never settles, so
/// `pumpAndSettle` would time out in every test that leaves a row editing.
/// Tests run with the caret steady instead.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  BlinkController.indeterminateAnimationsEnabled = false;
  await testMain();
}
