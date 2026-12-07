import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

enum GoalRowSlot { lead, status, arrow, actions }

/// Lays out a goal row: [lead] (bullet and name), the [status] chip after it,
/// the expansion [arrow] anchored to the right edge of whichever of those is
/// last, and the hover [actions] at the row's trailing edge.
///
/// The [actions] are an ordinary member of the row: no width is kept for
/// them while they are absent, so a row at rest uses its full width. When
/// they show, at their natural width, the lead, status and arrow share what
/// is left of the row, so the name or breadcrumb contracts to make room and
/// nothing is covered (glass_goals#537). The status keeps its natural width
/// and the name truncates, but the name keeps at least [nameMinWidth] (or its
/// natural width, if smaller); when the status no longer fits beside it, the
/// status is hidden rather than clipped, and the name takes its room. In a
/// row too narrow for the lead's minimum, the arrow and the actions, the
/// actions end at the arrow's left edge instead (never before the row's
/// start), and the arrow paints and hit-tests above them, so it stays
/// visible and clickable.
///
/// While [holdActionsWidth] is set (an inline edit is in progress), the row
/// keeps laying out with the width the actions last had, even after they
/// are removed, so neither starting the edit nor the pointer leaving or
/// entering moves the text under the caret. The held width is dropped at the
/// first layout after the hold ends without actions.
class GoalRowLayout
    extends SlottedMultiChildRenderObjectWidget<GoalRowSlot, RenderBox> {
  const GoalRowLayout({
    super.key,
    required this.lead,
    this.arrow,
    this.status,
    this.actions,
    this.holdActionsWidth = false,
    this.leadMinWidth = 0,
    this.nameMinWidth = 0,
  })  : assert(leadMinWidth >= 0),
        assert(nameMinWidth >= 0);

  final Widget lead;
  final Widget? status;
  final Widget? arrow;
  final Widget? actions;

  /// Whether to keep the width the [actions] last had while they are absent.
  final bool holdActionsWidth;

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
        holdActionsWidth: holdActionsWidth,
        leadMinWidth: leadMinWidth,
        nameMinWidth: nameMinWidth,
      );

  @override
  void updateRenderObject(
      BuildContext context, RenderGoalRowLayout renderObject) {
    renderObject
      ..holdActionsWidth = holdActionsWidth
      ..leadMinWidth = leadMinWidth
      ..nameMinWidth = nameMinWidth;
  }
}

class RenderGoalRowLayout extends RenderBox
    with SlottedContainerRenderObjectMixin<GoalRowSlot, RenderBox> {
  RenderGoalRowLayout({
    bool holdActionsWidth = false,
    double leadMinWidth = 0,
    double nameMinWidth = 0,
  })  : _holdActionsWidth = holdActionsWidth,
        _leadMinWidth = leadMinWidth,
        _nameMinWidth = nameMinWidth;

  bool _holdActionsWidth;
  bool get holdActionsWidth => _holdActionsWidth;
  set holdActionsWidth(bool value) {
    if (value == _holdActionsWidth) return;
    _holdActionsWidth = value;
    markNeedsLayout();
  }

  /// The width the actions took in the last layout that had them, kept
  /// while [holdActionsWidth] is set.
  double _heldActionsWidth = 0;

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
  /// status's, arrow's and actions' sizes, and whether the status is shown.
  /// The actions' size is their natural width at the row's height; with no
  /// actions it is the held width, if any.
  (Size, Size, Size, Size, Size, bool) _computeLayout(
      BoxConstraints constraints,
      {required bool dry}) {
    final loose = BoxConstraints(maxHeight: constraints.maxHeight);
    final arrowSize = _sizeOf(_arrow, constraints.loosen(), dry: dry);
    final actionsWidth = _actions != null
        ? _sizeOf(_actions, loose, dry: dry).width
        : (holdActionsWidth ? _heldActionsWidth : 0.0);
    final statusSize = _sizeOf(_status, loose, dry: dry);
    Size leadSize;
    final bool statusShown;
    final double width;
    if (constraints.hasBoundedWidth) {
      final available = math.max(
          0.0, constraints.maxWidth - arrowSize.width - actionsWidth);
      var leadMaxWidth = math.max(leadMinWidth, available - statusSize.width);
      if (leadMaxWidth - leadMinWidth < nameMinWidth) {
        leadMaxWidth = math.max(
            leadMaxWidth, math.min(available, leadMinWidth + nameMinWidth));
      }
      leadSize =
          _sizeOf(_lead, loose.copyWith(maxWidth: leadMaxWidth), dry: dry);
      statusShown = _status != null &&
          leadSize.width + statusSize.width <= available + _epsilon;
      if (_status != null && !statusShown && available > leadMaxWidth) {
        // The hidden status gives its width back to the name.
        leadSize = _sizeOf(
            _lead, loose.copyWith(maxWidth: math.max(leadMinWidth, available)),
            dry: dry);
      }
      width = constraints.maxWidth;
    } else {
      leadSize = _sizeOf(_lead, loose, dry: dry);
      statusShown = _status != null;
      width = leadSize.width +
          statusSize.width +
          arrowSize.width +
          actionsWidth;
    }
    final height = math.max(
        math.max(leadSize.height, statusSize.height), arrowSize.height);
    return (
      constraints.constrain(Size(width, height)),
      leadSize,
      statusSize,
      arrowSize,
      Size(actionsWidth, height),
      statusShown,
    );
  }

  static const _epsilon = 1e-6;

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _computeLayout(constraints, dry: true).$1;

  @override
  void performLayout() {
    final (rowSize, leadSize, statusSize, arrowSize, actionsSize, statusShown) =
        _computeLayout(constraints, dry: false);
    size = rowSize;
    _statusShown = statusShown;
    _heldActionsWidth =
        _actions != null || holdActionsWidth ? actionsSize.width : 0.0;

    final lead = _lead;
    if (lead != null) {
      (lead.parentData! as BoxParentData).offset =
          Offset(0, (size.height - leadSize.height) / 2);
    }

    final status = _status;
    if (status != null) {
      (status.parentData! as BoxParentData).offset =
          Offset(leadSize.width, (size.height - statusSize.height) / 2);
    }

    final arrow = _arrow;
    final arrowLeft = leadSize.width + (statusShown ? statusSize.width : 0.0);
    if (arrow != null) {
      (arrow.parentData! as BoxParentData).offset =
          Offset(arrowLeft, (size.height - arrowSize.height) / 2);
    }

    final actions = _actions;
    if (actions != null) {
      // The row's height (it is as tall as its other members). The width
      // stays loose: tight constraints would make the actions a relayout
      // boundary, and a button they add later (a PDF check landing) would
      // then overflow them instead of laying the row out again.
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

  /// The row at rest: the hover actions are not measured.
  @override
  double computeMinIntrinsicWidth(double height) =>
      _sumOfWidths((box) => box.getMinIntrinsicWidth(height));

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _sumOfWidths((box) => box.getMaxIntrinsicWidth(height));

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
