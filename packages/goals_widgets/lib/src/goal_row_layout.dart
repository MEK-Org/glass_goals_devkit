import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

enum GoalRowSlot { lead, arrow, actions }

/// Lays out a goal row: [lead] (bullet, name and status chip), the expansion
/// [arrow] anchored to the lead's right edge, and the hover [actions] overlaid
/// at the row's trailing edge.
///
/// The actions never change the lead's constraints, so showing them never
/// reflows the name or breadcrumb. When the actions would cover the arrow,
/// they end at the arrow's left edge instead, so the arrow stays where it was
/// and stays visible and clickable (glass_goals#478).
class GoalRowLayout
    extends SlottedMultiChildRenderObjectWidget<GoalRowSlot, RenderBox> {
  const GoalRowLayout({
    super.key,
    required this.lead,
    this.arrow,
    this.actions,
  });

  final Widget lead;
  final Widget? arrow;
  final Widget? actions;

  @override
  Iterable<GoalRowSlot> get slots => GoalRowSlot.values;

  @override
  Widget? childForSlot(GoalRowSlot slot) => switch (slot) {
        GoalRowSlot.lead => lead,
        GoalRowSlot.arrow => arrow,
        GoalRowSlot.actions => actions,
      };

  @override
  RenderGoalRowLayout createRenderObject(BuildContext context) =>
      RenderGoalRowLayout();
}

class RenderGoalRowLayout extends RenderBox
    with SlottedContainerRenderObjectMixin<GoalRowSlot, RenderBox> {
  RenderBox? get _lead => childForSlot(GoalRowSlot.lead);
  RenderBox? get _arrow => childForSlot(GoalRowSlot.arrow);
  RenderBox? get _actions => childForSlot(GoalRowSlot.actions);

  /// Paint order, bottom to top. The arrow paints last so nothing covers it.
  @override
  Iterable<RenderBox> get children =>
      [_lead, _actions, _arrow].whereType<RenderBox>();

  static Size _sizeOf(RenderBox? box, BoxConstraints constraints,
      {required bool dry}) {
    if (box == null) return Size.zero;
    if (dry) return box.getDryLayout(constraints);
    box.layout(constraints, parentUsesSize: true);
    return box.size;
  }

  /// Lays out (or dry-lays out) the row and returns its size together with
  /// the lead's and arrow's sizes.
  (Size, Size, Size) _computeLayout(BoxConstraints constraints,
      {required bool dry}) {
    final arrowSize = _sizeOf(_arrow, constraints.loosen(), dry: dry);
    final leadMaxWidth = constraints.hasBoundedWidth
        ? math.max(0.0, constraints.maxWidth - arrowSize.width)
        : double.infinity;
    final leadSize = _sizeOf(
      _lead,
      BoxConstraints(maxWidth: leadMaxWidth, maxHeight: constraints.maxHeight),
      dry: dry,
    );
    final width = constraints.hasBoundedWidth
        ? constraints.maxWidth
        : leadSize.width + arrowSize.width;
    final height = math.max(leadSize.height, arrowSize.height);
    return (constraints.constrain(Size(width, height)), leadSize, arrowSize);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _computeLayout(constraints, dry: true).$1;

  @override
  void performLayout() {
    final (rowSize, leadSize, arrowSize) =
        _computeLayout(constraints, dry: false);
    size = rowSize;

    final lead = _lead;
    if (lead != null) {
      (lead.parentData! as BoxParentData).offset =
          Offset(0, (size.height - leadSize.height) / 2);
    }

    final arrow = _arrow;
    final arrowLeft = leadSize.width;
    if (arrow != null) {
      (arrow.parentData! as BoxParentData).offset =
          Offset(arrowLeft, (size.height - arrowSize.height) / 2);
    }

    final actions = _actions;
    if (actions != null) {
      actions.layout(BoxConstraints.tightFor(height: size.height),
          parentUsesSize: true);
      var left = size.width - actions.size.width;
      if (arrow != null && arrowLeft + arrowSize.width > left) {
        left = arrowLeft - actions.size.width;
      }
      (actions.parentData! as BoxParentData).offset =
          Offset(math.max(0.0, left), 0);
    }
  }

  double _leadWidthPlusArrow(double Function(RenderBox) measure) =>
      (_lead == null ? 0.0 : measure(_lead!)) +
      (_arrow == null ? 0.0 : measure(_arrow!));

  double _maxHeight(double Function(RenderBox) measure) => math.max(
      _lead == null ? 0.0 : measure(_lead!),
      _arrow == null ? 0.0 : measure(_arrow!));

  @override
  double computeMinIntrinsicWidth(double height) =>
      _leadWidthPlusArrow((box) => box.getMinIntrinsicWidth(height));

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _leadWidthPlusArrow((box) => box.getMaxIntrinsicWidth(height));

  @override
  double computeMinIntrinsicHeight(double width) =>
      _maxHeight((box) => box.getMinIntrinsicHeight(width));

  @override
  double computeMaxIntrinsicHeight(double width) =>
      _maxHeight((box) => box.getMaxIntrinsicHeight(width));

  @override
  double? computeDistanceToActualBaseline(TextBaseline baseline) {
    final lead = _lead;
    if (lead == null) return null;
    final distance = lead.getDistanceToActualBaseline(baseline);
    if (distance == null) return null;
    return distance + (lead.parentData! as BoxParentData).offset.dy;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final child in children) {
      context.paintChild(
          child, offset + (child.parentData! as BoxParentData).offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (final child in children.toList().reversed) {
      final childOffset = (child.parentData! as BoxParentData).offset;
      final hit = result.addWithPaintOffset(
        offset: childOffset,
        position: position,
        hitTest: (result, transformed) =>
            child.hitTest(result, position: transformed),
      );
      if (hit) return true;
    }
    return false;
  }
}
