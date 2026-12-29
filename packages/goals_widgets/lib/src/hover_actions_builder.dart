import 'package:flutter/widgets.dart'
    show
        BuildContext,
        InheritedWidget,
        Offset,
        VoidCallback,
        Widget,
        WidgetsBinding;
import 'package:goals_core/model.dart' show GoalPath;

/// Builds the hover toolbar for a goal row. `GoalItemWidget` shows it at the
/// row's trailing edge, at its natural width, while the row is hovered or
/// keyboard-focused, and the name or breadcrumb contracts to make room
/// (glass_goals#537).
typedef HoverActionsBuilder = Widget Function(GoalPath? goalId);

/// Marks an action widget that can open its More menu from a touch row.
abstract interface class GoalRowActions {}

/// Connects a row to its action widget without changing the toolbar builder.
class GoalRowActionsController {
  void Function(Offset position)? _openMore;
  Offset? _pendingPosition;
  VoidCallback? rename;

  void Function(Offset position)? get openMore => _openMore;
  set openMore(void Function(Offset position)? callback) {
    _openMore = callback;
    final pending = _pendingPosition;
    if (callback == null || pending == null) return;
    _pendingPosition = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_openMore, callback)) callback(pending);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void openAt(Offset position) {
    final open = _openMore;
    if (open == null) {
      _pendingPosition = position;
    } else {
      open(position);
    }
  }
}

class GoalRowActionsScope extends InheritedWidget {
  const GoalRowActionsScope({
    super.key,
    required this.controller,
    required this.touchMenuOnly,
    required super.child,
  });

  final GoalRowActionsController controller;
  final bool touchMenuOnly;

  static GoalRowActionsScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GoalRowActionsScope>();

  @override
  bool updateShouldNotify(GoalRowActionsScope oldWidget) =>
      controller != oldWidget.controller ||
      touchMenuOnly != oldWidget.touchMenuOnly;
}
