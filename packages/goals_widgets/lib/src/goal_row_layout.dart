import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

enum GoalRowSlot { lead, status, arrow, actions }

/// Lays out a goal row: [lead] (bullet and name), the expansion [arrow]
/// anchored to the lead's right edge, the [status] chip after the arrow, and
/// the hover [actions] at the row's trailing edge. The arrow follows the name
/// directly, as in the prototype Matt approved (glass_goals#478).
///
/// The lead, status and arrow share the row's width minus
/// [reservedActionsWidth], so a toolbar that fits in the reserved space never
/// overlaps them. The status keeps its natural width and the name truncates,
/// but the name keeps at least [nameMinWidth] (or its natural width, if
/// smaller); when the status no longer fits beside it, the status is hidden
/// rather than clipped. The actions
/// never change the lead's constraints, so showing them never reflows the
/// name or breadcrumb. If the actions are wider than the reserved space and
/// would cover the arrow, they end at the arrow's left edge instead, so the
/// arrow stays where it was and stays visible and clickable
/// (glass_goals#478).
class GoalRowLayout
    extends SlottedMultiChildRenderObjectWidget<GoalRowSlot, RenderBox> {
  const GoalRowLayout({
    super.key,
    required this.lead,
    this.arrow,
    this.status,
    this.actions,
    this.reservedActionsWidth = 0,
    this.leadMinWidth = 0,
    this.nameMinWidth = 0,
  })  : assert(reservedActionsWidth >= 0),
        assert(leadMinWidth >= 0),
        assert(nameMinWidth >= 0);

  final Widget lead;
  final Widget? status;
  final Widget? arrow;
  final Widget? actions;

  /// Width kept free at the row's trailing edge for [actions], whether or not
  /// they are showing.
  final double reservedActionsWidth;

  /// Width the [lead] needs with an empty name (the bullet). The lead is never
  /// given less, even if the row is narrower.
  final double leadMinWidth;

  /// Width the name keeps before the [status] is hidden to make room.
  final double nameMinWidth;

  @override
  Iterable<GoalRowSlot> get slots => GoalRowSlot.values;

  @override
  Widget? childForSlot(GoalRowSlot slot) => switch (slot) {
        GoalRowSlot.lead => lead,
        GoalRowSlot.status => status,
        GoalRowSlot.arrow => arrow,
        GoalRowSlot.actions => actions,
      };

  @override
  RenderGoalRowLayout createRenderObject(BuildContext context) =>
      RenderGoalRowLayout(
        reservedActionsWidth: reservedActionsWidth,
        leadMinWidth: leadMinWidth,
        nameMinWidth: nameMinWidth,
      );

  @override
  void updateRenderObject(
      BuildContext context, RenderGoalRowLayout renderObject) {
    renderObject
      ..reservedActionsWidth = reservedActionsWidth
      ..leadMinWidth = leadMinWidth
      ..nameMinWidth = nameMinWidth;
  }
}

class RenderGoalRowLayout extends RenderBox
    with SlottedContainerRenderObjectMixin<GoalRowSlot, RenderBox> {
  RenderGoalRowLayout({
    double reservedActionsWidth = 0,
    double leadMinWidth = 0,
    double nameMinWidth = 0,
  })  : _reservedActionsWidth = reservedActionsWidth,
        _leadMinWidth = leadMinWidth,
        _nameMinWidth = nameMinWidth;

  double _reservedActionsWidth;
  double get reservedActionsWidth => _reservedActionsWidth;
  set reservedActionsWidth(double value) {
    if (value == _reservedActionsWidth) return;
    _reservedActionsWidth = value;
    markNeedsLayout();
  }

  double _leadMinWidth;
  double get leadMinWidth => _leadMinWidth;
  set leadMinWidth(double value) {
    if (value == _leadMinWidth) return;
    _leadMinWidth = value;
    markNeedsLayout();
  }

  double _nameMinWidth;
  double get nameMinWidth => _nameMinWidth;
  set nameMinWidth(double value) {
    if (value == _nameMinWidth) return;
    _nameMinWidth = value;
    markNeedsLayout();
  }

  /// Whether the status fit beside the lead in the last layout.
  bool _statusShown = false;

  /// Whether the last layout showed the status (it is hidden, not clipped,
  /// when the name has no room left beside it).
  bool get statusShown => _statusShown;

  RenderBox? get _lead => childForSlot(GoalRowSlot.lead);
  RenderBox? get _status => childForSlot(GoalRowSlot.status);
  RenderBox? get _arrow => childForSlot(GoalRowSlot.arrow);
  RenderBox? get _actions => childForSlot(GoalRowSlot.actions);

  /// Paint order, bottom to top. The arrow paints last so nothing covers it.
  @override
  Iterable<RenderBox> get children =>
      [_lead, _status, _actions, _arrow].whereType<RenderBox>();

  Iterable<RenderBox> get _visibleChildren =>
      children.where((child) => child != _status || _statusShown);

  static Size _sizeOf(RenderBox? box, BoxConstraints constraints,
      {required bool dry}) {
    if (box == null) return Size.zero;
    if (dry) return box.getDryLayout(constraints);
    box.layout(constraints, parentUsesSize: true);
    return box.size;
  }

  /// Lays out (or dry-lays out) the row and returns its size, the lead's,
  /// status's and arrow's sizes, and whether the status is shown.
  (Size, Size, Size, Size, bool) _computeLayout(BoxConstraints constraints,
      {required bool dry}) {
    final loose = BoxConstraints(maxHeight: constraints.maxHeight);
    final arrowSize = _sizeOf(_arrow, constraints.loosen(), dry: dry);
    final statusSize = _sizeOf(_status, loose, dry: dry);
    final Size leadSize;
    final bool statusShown;
    final double width;
    if (constraints.hasBoundedWidth) {
      final available = math.max(
          0.0, constraints.maxWidth - arrowSize.width - reservedActionsWidth);
      var leadMaxWidth = math.max(leadMinWidth, available - statusSize.width);
      if (leadMaxWidth - leadMinWidth < nameMinWidth) {
        leadMaxWidth = math.max(
            leadMaxWidth, math.min(available, leadMinWidth + nameMinWidth));
      }
      leadSize =
          _sizeOf(_lead, loose.copyWith(maxWidth: leadMaxWidth), dry: dry);
      statusShown = _status != null &&
          leadSize.width + statusSize.width <= available + _epsilon;
      width = constraints.maxWidth;
    } else {
      leadSize = _sizeOf(_lead, loose, dry: dry);
      statusShown = _status != null;
      width = leadSize.width +
          statusSize.width +
          arrowSize.width +
          reservedActionsWidth;
    }
    final height = math.max(
        math.max(leadSize.height, statusSize.height), arrowSize.height);
    return (
      constraints.constrain(Size(width, height)),
      leadSize,
      statusSize,
      arrowSize,
      statusShown,
    );
  }

  static const _epsilon = 1e-6;

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _computeLayout(constraints, dry: true).$1;

  @override
  void performLayout() {
    final (rowSize, leadSize, statusSize, arrowSize, statusShown) =
        _computeLayout(constraints, dry: false);
    size = rowSize;
    _statusShown = statusShown;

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

    final status = _status;
    if (status != null) {
      (status.parentData! as BoxParentData).offset = Offset(
          arrowLeft + arrowSize.width, (size.height - statusSize.height) / 2);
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

  Iterable<RenderBox> get _measuredChildren =>
      [_lead, _status, _arrow].whereType<RenderBox>();

  double _sumOfWidths(double Function(RenderBox) measure) =>
      _measuredChildren.fold(0.0, (sum, box) => sum + measure(box));

  double _maxHeight(double Function(RenderBox) measure) => _measuredChildren
      .fold(0.0, (height, box) => math.max(height, measure(box)));

  @override
  double computeMinIntrinsicWidth(double height) =>
      _sumOfWidths((box) => box.getMinIntrinsicWidth(height)) +
      reservedActionsWidth;

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _sumOfWidths((box) => box.getMaxIntrinsicWidth(height)) +
      reservedActionsWidth;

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

  /// A hidden status is not painted, hit or announced.
  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) =>
      _visibleChildren.forEach(visitor);

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final child in _visibleChildren) {
      context.paintChild(
          child, offset + (child.parentData! as BoxParentData).offset);
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (final child in _visibleChildren.toList().reversed) {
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
