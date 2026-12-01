import 'package:flutter/widgets.dart' show BuildContext, Widget;
import 'package:goals_core/model.dart' show GoalPath;

typedef HoverActionsBuilder = Widget Function(GoalPath? goalId);

/// Implemented by a hover toolbar that knows its width before it is shown.
///
/// `GoalItemWidget` reserves that width at the row's trailing edge whenever
/// the toolbar can appear. The name, breadcrumbs and expansion arrow are laid
/// out in the space that is left, so they keep their positions when the
/// toolbar appears (glass_goals#478). A toolbar that does not implement this
/// is overlaid on the row instead.
abstract interface class HoverActionsExtent {
  /// The toolbar's width on the row built in [context]. It must not depend on
  /// whether the row is hovered, or the row would reflow on hover.
  double hoverActionsWidth(BuildContext context);
}
