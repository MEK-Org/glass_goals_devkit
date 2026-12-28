import 'dart:async' show Timer;
import 'dart:js_interop';
import 'dart:ui' show Offset, Rect;

import 'package:web/web.dart' as web;

/// Suppresses browser context menus and text selection during a row touch.
/// Listeners exist only for the active gesture and its short trailing window.
class TouchContextMenuGuard {
  Rect? _rowBounds;
  Timer? _releaseTimer;
  late final JSFunction _contextMenu = ((web.Event event) {
    final mouse = event as web.MouseEvent;
    if (_rowBounds?.contains(
            Offset(mouse.clientX.toDouble(), mouse.clientY.toDouble())) ??
        false) {
      event.preventDefault();
    }
  }).toJS;
  late final JSFunction _selection = ((web.Event event) {
    event.preventDefault();
  }).toJS;

  void start(Rect rowBounds) {
    _releaseTimer?.cancel();
    if (_rowBounds == null) {
      web.window.addEventListener('contextmenu', _contextMenu, true.toJS);
    }
    web.window.addEventListener('selectstart', _selection, true.toJS);
    _rowBounds = rowBounds;
  }

  void release() {
    _releaseTimer?.cancel();
    web.window.removeEventListener('selectstart', _selection, true.toJS);
    // Some browsers issue contextmenu after pointer cancellation or release.
    _releaseTimer = Timer(const Duration(milliseconds: 750), dispose);
  }

  void dispose() {
    _releaseTimer?.cancel();
    _releaseTimer = null;
    web.window.removeEventListener('contextmenu', _contextMenu, true.toJS);
    web.window.removeEventListener('selectstart', _selection, true.toJS);
    _rowBounds = null;
  }
}
