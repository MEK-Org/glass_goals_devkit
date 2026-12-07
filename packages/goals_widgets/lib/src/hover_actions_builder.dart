import 'package:flutter/widgets.dart' show Widget;
import 'package:goals_core/model.dart' show GoalPath;

/// Builds the hover toolbar for a goal row. `GoalItemWidget` shows it at the
/// row's trailing edge, at its natural width, while the row is hovered or
/// keyboard-focused, and the name or breadcrumb contracts to make room
/// (glass_goals#537).
typedef HoverActionsBuilder = Widget Function(GoalPath? goalId);
