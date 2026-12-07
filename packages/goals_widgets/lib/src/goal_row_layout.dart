import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

enum GoalRowSlot { lead, status, arrow, actions }

/// Lays out a goal row: [lead] (bullet and name), the [status] chip after it,
/// the expansion [arrow] anchored to the right edge of whichever of those is
/// last, and the hover [actions].
///
/// The [actions] are an ordinary member of the row: no width is kept for
/// them while they are absent, so a row at rest uses its full width. When
/// they show, at their natural width, they never move the [arrow] from where
/// it rests, so a pointer aimed at the arrow is still on it once the actions
/// appear (glass_goals#537). If they fit between the resting arrow and the
/// row's trailing edge they go there and nothing else moves. Otherwise they
/// sit right before the resting arrow, and their width comes from the lead
/// and status only: the name or breadcrumb contracts to make room and
/// nothing is covered. They never start before [actionsMinLeft] (past the
/// visible bullet, so a pointer aimed at it still reaches the bullet and its
/// drag target), but their blank [actionsEndPadding] may go under the arrow;
/// only where that still leaves too little room does the arrow move right,
/// as little as it must, never past the row's end. The status keeps its natural width and the name
/// truncates, but the name keeps at least [nameMinWidth] (or its natural
/// width, if smaller); when the status no longer fits beside it, the status
/// is hidden rather than clipped, and the name takes its room. In a row too
/// narrow even for that, the actions still start at [actionsMinLeft], and
/// the arrow paints and hit-tests above them, so it stays visible and
/// clickable. A row without an arrow puts the actions at its trailing edge.
///
/// While [holdActionsWidth] is set (an inline edit is in progress), the row
/// keeps laying out with the width the actions last had, and with the
/// placement they last had (after the arrow or before it), even after they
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
    this.leadKeepWidth = 0,
    this.leadEndPadding = 0,
    this.actionsMinLeft = 0,
    this.actionsEndPadding = 0,
  })  : assert(leadMinWidth >= 0),
        assert(nameMinWidth >= 0),
        assert(leadKeepWidth >= 0),
        assert(leadEndPadding >= 0),
        assert(actionsMinLeft >= 0),
        assert(actionsEndPadding >= 0);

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

  /// How much of the lead's start stays laid out when the actions sit
  /// before the arrow, at most the lead's width at rest: what it keeps in
  /// view at its start (a path's `… >`) stays, and the actions cover only
  /// what follows. 0 lets the lead give up all the actions' width.
  final double leadKeepWidth;

  /// Blank width at the lead's end (a path's trailing padding). With
  /// [leadKeepWidth], the actions may cover this much of the kept start but
  /// nothing it draws: where the room before the actions is narrower still,
  /// the lead keeps nothing and gives up all their width.
  final double leadEndPadding;

  /// Where the [actions] start at the earliest: past what the row must keep
  /// reachable at its start (the visible bullet).
  final double actionsMinLeft;

  /// Blank width at the [actions]' end (their trailing padding), which may
  /// go under the arrow where the row is short of room.
  final double actionsEndPadding;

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
        leadKeepWidth: leadKeepWidth,
        leadEndPadding: leadEndPadding,
        actionsMinLeft: actionsMinLeft,
        actionsEndPadding: actionsEndPadding,
      );

  @override
  void updateRenderObject(
      BuildContext context, RenderGoalRowLayout renderObject) {
    renderObject
      ..holdActionsWidth = holdActionsWidth
      ..leadMinWidth = leadMinWidth
      ..nameMinWidth = nameMinWidth
      ..leadKeepWidth = leadKeepWidth
      ..leadEndPadding = leadEndPadding
      ..actionsMinLeft = actionsMinLeft
      ..actionsEndPadding = actionsEndPadding;
  }
}

class RenderGoalRowLayout extends RenderBox
    with SlottedContainerRenderObjectMixin<GoalRowSlot, RenderBox> {
  RenderGoalRowLayout({
    bool holdActionsWidth = false,
    double leadMinWidth = 0,
    double nameMinWidth = 0,
    double leadKeepWidth = 0,
    double leadEndPadding = 0,
    double actionsMinLeft = 0,
    double actionsEndPadding = 0,
  })  : _holdActionsWidth = holdActionsWidth,
        _actionsMinLeft = actionsMinLeft,
        _actionsEndPadding = actionsEndPadding,
        _leadKeepWidth = leadKeepWidth,
        _leadEndPadding = leadEndPadding,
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

  /// Whether, in the last layout that had them, the actions sat before the
  /// resting arrow (they did not fit after it), and where that arrow was;
  /// kept with [_heldActionsWidth]. The edit field can measure differently
  /// from the text it replaces, so the arrow is not placed again while held.
  bool _heldBeforeArrow = false;
  double _heldArrowLeft = 0;

  /// Where the arrow sat in the last layout at rest (no actions, nothing
  /// held), and the row's width then. Showing the actions reuses it instead
  /// of laying the lead out again at the resting width: a lead that builds
  /// from its constraints (a breadcrumb) would rebuild at each width every
  /// frame, and lose the state of what it shows (the `…` hover).
  double? _restingArrowLeft;
  double _restingMaxWidth = double.nan;

  /// The lead's width in the last layout at rest, kept with
  /// [_restingArrowLeft].
  double _restingLeadWidth = 0;

  double _leadKeepWidth;
  double get leadKeepWidth => _leadKeepWidth;
  set leadKeepWidth(double value) {
    if (value == _leadKeepWidth) return;
    _leadKeepWidth = value;
    markNeedsLayout();
  }

  double _leadEndPadding;
  double get leadEndPadding => _leadEndPadding;
  set leadEndPadding(double value) {
    if (value == _leadEndPadding) return;
    _leadEndPadding = value;
    markNeedsLayout();
  }

  double _actionsMinLeft;
  double get actionsMinLeft => _actionsMinLeft;
  set actionsMinLeft(double value) {
    if (value == _actionsMinLeft) return;
    _actionsMinLeft = value;
    markNeedsLayout();
  }

  double _actionsEndPadding;
  double get actionsEndPadding => _actionsEndPadding;
  set actionsEndPadding(double value) {
    if (value == _actionsEndPadding) return;
    _actionsEndPadding = value;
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

  /// The width available to the lead and status, the status's width and
  /// the lead's least width, in the last fit where the status did not fit.
  (double, double, double)? _hiddenStatusFit;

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

  /// In paint order: the arrow last, above the actions.
  Iterable<RenderBox> get _visibleChildren => [
        _lead,
        if (_statusShown) _status,
        _actions,
        _arrow,
      ].whereType<RenderBox>();

  static Size _sizeOf(RenderBox? box, BoxConstraints constraints,
      {required bool dry}) {
    if (box == null) return Size.zero;
    if (dry) return box.getDryLayout(constraints);
    box.layout(constraints, parentUsesSize: true);
    return box.size;
  }

  /// Lays out (or dry-lays out) the lead within [available], the width
  /// left for it and the status, and returns its size and whether the
  /// status fits beside it. The lead is never narrower than [leadMin].
  (Size, bool) _fitLead(
      double available, Size statusSize, BoxConstraints loose,
      {required bool dry, required double leadMin}) {
    if (!dry &&
        _status != null &&
        _hiddenStatusFit == (available, statusSize.width, leadMin)) {
      // As last time the status did not fit: lay the lead out once, at the
      // width it ended with, rather than first at a narrower one (a lead
      // that builds from its constraints would rebuild at both widths each
      // frame). If the lead has since got short enough for the status, fit
      // again below.
      final leadSize = _sizeOf(
          _lead, loose.copyWith(maxWidth: math.max(leadMin, available)),
          dry: false);
      if (leadSize.width + statusSize.width > available + _epsilon) {
        return (leadSize, false);
      }
    }
    var leadMaxWidth = math.max(leadMin, available - statusSize.width);
    if (leadMaxWidth - leadMin < nameMinWidth) {
      leadMaxWidth = math.max(
          leadMaxWidth, math.min(available, leadMin + nameMinWidth));
    }
    var leadSize =
        _sizeOf(_lead, loose.copyWith(maxWidth: leadMaxWidth), dry: dry);
    final statusShown = _status != null &&
        leadSize.width + statusSize.width <= available + _epsilon;
    if (_status != null && !statusShown && available > leadMaxWidth) {
      // The hidden status gives its width back to the name.
      leadSize = _sizeOf(
          _lead, loose.copyWith(maxWidth: math.max(leadMin, available)),
          dry: dry);
    }
    if (!dry) {
      _hiddenStatusFit = _status != null && !statusShown
          ? (available, statusSize.width, leadMin)
          : null;
    }
    return (leadSize, statusShown);
  }

  /// Lays out (or dry-lays out) the row and returns its geometry. The
  /// actions' size is their natural width at the row's height; with no
  /// actions it is the held width, if any.
  _RowGeometry _computeLayout(BoxConstraints constraints,
      {required bool dry}) {
    final loose = BoxConstraints(maxHeight: constraints.maxHeight);
    final arrowSize = _sizeOf(_arrow, constraints.loosen(), dry: dry);
    final actionsWidth = _actions != null
        ? _sizeOf(_actions, loose, dry: dry).width
        : (holdActionsWidth ? _heldActionsWidth : 0.0);
    final statusSize = _sizeOf(_status, loose, dry: dry);
    Size leadSize;
    bool statusShown;
    var actionsBeforeArrow = false;
    double? restingArrowLeft;
    // Where the arrow sits when the actions are before it.
    double? arrowLeft;
    var restingLeadWidth = 0.0;
    final double width;
    if (constraints.hasBoundedWidth) {
      if (_arrow != null && _actions == null && actionsWidth > 0) {
        // Held: as when the actions were last shown.
        actionsBeforeArrow = _heldBeforeArrow;
        restingArrowLeft = math.min(_heldArrowLeft,
            math.max(0.0, constraints.maxWidth - arrowSize.width));
        restingLeadWidth = _restingLeadWidth;
      } else if (_arrow != null && actionsWidth > 0) {
        // Where the arrow rests with no actions; it stays there.
        if (_restingArrowLeft != null &&
            _restingMaxWidth == constraints.maxWidth) {
          restingArrowLeft = _restingArrowLeft!;
          restingLeadWidth = _restingLeadWidth;
        } else {
          // Not seen at rest at this width (shown with the actions from the
          // start, or resized meanwhile): lay out the rest once.
          final (restLead, restStatusShown) = _fitLead(
              math.max(0.0, constraints.maxWidth - arrowSize.width),
              statusSize,
              loose,
              dry: dry,
              leadMin: leadMinWidth);
          restingArrowLeft =
              restLead.width + (restStatusShown ? statusSize.width : 0.0);
          restingLeadWidth = restLead.width;
          if (!dry) {
            _restingArrowLeft = restingArrowLeft;
            _restingMaxWidth = constraints.maxWidth;
            _restingLeadWidth = restingLeadWidth;
          }
        }
        actionsBeforeArrow = restingArrowLeft + arrowSize.width +
                actionsWidth >
            constraints.maxWidth + _epsilon;
      }
      if (actionsBeforeArrow && _actions != null) {
        // Too little room between the bullet and the resting arrow: the
        // arrow moves right only as far as the actions' buttons need, never
        // past the row's end.
        final needed = actionsMinLeft +
            actionsWidth -
            math.min(actionsEndPadding, actionsWidth);
        if (needed > restingArrowLeft! + _epsilon) {
          arrowLeft = math.min(
              needed,
              math.max(restingArrowLeft,
                  constraints.maxWidth - arrowSize.width));
        }
      }
      final leadAvailable = math.max(
          0.0,
          actionsBeforeArrow
              ? restingArrowLeft! - actionsWidth
              : constraints.maxWidth - arrowSize.width - actionsWidth);
      // Before the arrow the lead keeps the start it shows (at most what it
      // showed at rest), if the actions then cover only its end padding.
      final keep = math.min(leadKeepWidth, restingLeadWidth);
      (leadSize, statusShown) = _fitLead(leadAvailable, statusSize, loose,
          dry: dry,
          leadMin: actionsBeforeArrow &&
                  keep <= leadAvailable + leadEndPadding + _epsilon
              ? math.max(leadMinWidth, keep)
              : leadMinWidth);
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
      size: constraints.constrain(Size(width, height)),
      lead: leadSize,
      status: statusSize,
      arrow: arrowSize,
      actions: Size(actionsWidth, height),
      statusShown: statusShown,
      arrowLeft: actionsBeforeArrow
          ? arrowLeft ?? restingArrowLeft!
          : leadSize.width + (statusShown ? statusSize.width : 0.0),
      actionsBeforeArrow: actionsBeforeArrow,
    );
  }

  static const _epsilon = 1e-6;

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _computeLayout(constraints, dry: true).size;

  @override
  void performLayout() {
    final geometry = _computeLayout(constraints, dry: false);
    final leadSize = geometry.lead;
    final statusSize = geometry.status;
    final arrowSize = geometry.arrow;
    size = geometry.size;
    _statusShown = geometry.statusShown;
    final holding = _actions != null || holdActionsWidth;
    _heldActionsWidth = holding ? geometry.actions.width : 0.0;
    _heldBeforeArrow = holding && geometry.actionsBeforeArrow;
    _heldArrowLeft = _heldBeforeArrow ? geometry.arrowLeft : 0.0;
    if (_actions == null && geometry.actions.width == 0) {
      _restingArrowLeft = geometry.arrowLeft;
      _restingMaxWidth = constraints.maxWidth;
      _restingLeadWidth = leadSize.width;
    }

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
    final arrowLeft = geometry.arrowLeft;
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
      if (arrow != null &&
          (geometry.actionsBeforeArrow ||
              arrowLeft + arrowSize.width > left)) {
        left = math.max(actionsMinLeft, arrowLeft - actions.size.width);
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

typedef _RowGeometry = ({
  Size size,
  Size lead,
  Size status,
  Size arrow,
  Size actions,
  bool statusShown,
  double arrowLeft,
  bool actionsBeforeArrow,
});
