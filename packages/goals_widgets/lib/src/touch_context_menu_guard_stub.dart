import 'dart:ui' show Rect;

/// No browser events exist on this platform.
class TouchContextMenuGuard {
  void start(Rect rowBounds) {}
  void release() {}
  void dispose() {}
}
