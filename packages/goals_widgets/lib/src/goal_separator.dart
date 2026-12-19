import 'dart:async';

import 'package:flutter_dropzone/flutter_dropzone.dart'
    show DropzoneViewController;
import 'package:material_ui/material_ui.dart' show Colors, Theme;
import 'package:flutter/widgets.dart';
import 'package:goals_core/model.dart';
import 'package:goals_ui_core/core.dart';

import 'file_drop_detector.dart';
import 'flattened_goal_tree.dart' show parseChildIndexPathPart;

typedef FileDropBetweenGoalsCallback = Future<void> Function({
  required BuildContext context,
  required DropzoneViewController dropzoneController,
  required dynamic dropEvent,
  required GoalPath prevGoalPath,
  required GoalPath nextGoalPath,
  required Map<String, Goal> goalMap,
});

class GoalSeparator extends StatefulWidget {
  final Map<String, Goal> goalMap;
  final List<String> prevGoalPath;
  final List<String> nextGoalPath;
  final bool isFirst;

  /// Whether this separator follows the last row, with nothing below it.
  final bool isLast;

  /// The tree depth the resting hairline indents to. The hairline is inset
  /// `uiUnit(4) * (1 + separatorDepth)` on the left and `uiUnit(4)` on the
  /// right.
  final int separatorDepth;
  final Function(GoalDragDetails, bool)? onDropGoal;
  final List<String> path;
  final bool pendingShiftSelect;
  final GoalPath? shiftSelectStartPath;
  final GoalPath? shiftSelectEndPath;
  final FileDropBetweenGoalsCallback? onFileDropBetweenGoals;
  const GoalSeparator({
    super.key,
    required this.goalMap,
    required this.prevGoalPath,
    required this.nextGoalPath,
    this.onDropGoal,
    required this.isFirst,
    this.isLast = false,
    this.separatorDepth = 0,
    this.path = const [],
    this.pendingShiftSelect = false,
    this.shiftSelectStartPath,
    this.shiftSelectEndPath,
    this.onFileDropBetweenGoals,
  });

  @override
  State<GoalSeparator> createState() => _GoalSeparatorState();
}

class _GoalSeparatorState extends State<GoalSeparator> {
  bool _dragHovered = false;
  bool _topHovered = false;

  bool _adjacentHover = false;

  final List<StreamSubscription> _subscriptions = [];

  @override
  initState() {
    super.initState();

    _subscriptions.add(hoverEventStream.listen((newHoveredPath) {
      if (pathsMatch(newHoveredPath, this.widget.nextGoalPath) ||
          pathsMatch(newHoveredPath, this.widget.prevGoalPath)) {
        setState(() {
          this._adjacentHover = true;
        });
      } else {
        if (this._adjacentHover) {
          setState(() {
            this._adjacentHover = false;
          });
        }
      }
    }));
  }

  @override
  void didUpdateWidget(GoalSeparator oldWidget) {
    super.didUpdateWidget(oldWidget);
    final shouldAdjacentHover =
        pathsMatch(hoverEventStream.value, widget.nextGoalPath) ||
        pathsMatch(hoverEventStream.value, widget.prevGoalPath);
    if (_adjacentHover != shouldAdjacentHover) {
      setState(() {
        _adjacentHover = shouldAdjacentHover;
      });
    }
  }

  @override
  dispose() {
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }

    super.dispose();
  }

  /// Shows the drop indicator for the upper ([isTop]) or lower half. Moving
  /// straight from one half to the other switches it.
  void _dragHover(bool isTop) {
    if (!_dragHovered || _topHovered != isTop) {
      setState(() {
        _dragHovered = true;
        _topHovered = isTop;
      });
    }
  }

  /// Hides the indicator when the pointer leaves the half that shows it.
  void _dragLeave(bool isTop) {
    if (_dragHovered && _topHovered == isTop) {
      setState(() {
        _dragHovered = false;
        _topHovered = false;
      });
    }
  }

  /// Delivers a drop. The indicator clears even if [onDropGoal] throws.
  void _acceptDrop(GoalDragDetails data, bool isTop) {
    try {
      if (dragEventProvider.value == DragEventType.start) {
        this.widget.onDropGoal?.call(data, isTop);
      }
    } finally {
      if (mounted) {
        setState(() {
          _dragHovered = false;
          _topHovered = false;
        });
      }
    }
  }

  Widget _wrapWithFileDrop({
    required Widget child,
    required bool isTop,
  }) {
    final onFileDropBetweenGoals = widget.onFileDropBetweenGoals;
    if (onFileDropBetweenGoals == null) {
      return child;
    }

    return FileDropDetector(
      onFileDrop: (controller, event) async {
        await onFileDropBetweenGoals(
          context: context,
          dropzoneController: controller,
          dropEvent: event,
          prevGoalPath: GoalPath(widget.prevGoalPath),
          nextGoalPath: GoalPath(widget.nextGoalPath),
          goalMap: widget.goalMap,
        );
        setState(() {
          _dragHovered = false;
          _topHovered = false;
        });
      },
      onFileHover: () {
        if (!_dragHovered) {
          setState(() {
            _dragHovered = true;
            _topHovered = isTop;
          });
        }
      },
      onFileLeave: () {
        if (_dragHovered) {
          setState(() {
            _dragHovered = false;
            _topHovered = false;
          });
        }
      },
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final goalsTheme = theme.extension<GoalsTheme>();
    double uiUnit([double numUnits = 1]) => (goalsTheme?.uiUnit ?? 4.0) * numUnits;
    final darkElementColor = goalsTheme?.primaryColor ?? theme.colorScheme.onSurface;
    final emphasizedLightBackground = theme.hoverColor;
    final itemSeparatorColor = goalsTheme?.itemSeparatorColor ??
        GoalsTheme.defaultItemSeparatorColor;

    final isActive = (this.widget.shiftSelectStartPath == null &&
            (this._adjacentHover || this._dragHovered)) ||
        pathsMatch(this.widget.shiftSelectStartPath, this.widget.nextGoalPath) ||
        pathsMatch(this.widget.shiftSelectEndPath, this.widget.prevGoalPath);
    // The resting hairline sits between rows only, and gives way to the
    // active indicator.
    final showRestingLine =
        !isActive && !this.widget.isFirst && !this.widget.isLast;

    // Only the indicator line indents to the drop's depth. The drop regions
    // stay full width so the indent never moves them out from under the
    // pointer.
    return Stack(
        children: [
          // The line's top sits on a whole pixel, uiUnit(1) into the slot.
          // Centred, it would start at 3.5 and blur across two rows at DPR 1.
          if (showRestingLine)
            Positioned(
              top: uiUnit(1),
              left: uiUnit(4) * (1 + this.widget.separatorDepth),
              right: uiUnit(4),
              height: 1,
              child: Container(color: itemSeparatorColor),
            ),
          Padding(
            padding: EdgeInsets.only(
                left: this._dragHovered
                    ? uiUnit(4) *
                        ((_topHovered &&
                                        widget.prevGoalPath.length >
                                            widget.nextGoalPath.length
                                    ? widget.prevGoalPath
                                    : widget.nextGoalPath)
                                .length -
                            (this.widget.path.length))
                    : 0),
            child: SizedBox(
              height: uiUnit(2),
              child: Center(
                child: Container(
                  color: isActive ? darkElementColor : Colors.transparent,
                  height: 2,
                ),
              ),
            ),
          ),
          if (!this.widget.isFirst)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: uiUnit(),
              child: _wrapWithFileDrop(
                isTop: true,
                child: DragTarget<GoalDragDetails>(
                  onAcceptWithDetails: (details) =>
                      _acceptDrop(details.data, true),
                  onMove: (details) {
                    _dragHover(true);

                    if (hoverEventStream.value != null) {
                      hoverEventStream.add(null);
                    }
                  },
                  onLeave: (data) => _dragLeave(true),
                  builder: (_, __, ___) => MouseRegion(
                      onHover: (event) {
                        if (!pathsMatch(hoverEventStream.value,
                                this.widget.prevGoalPath) &&
                            this.widget.prevGoalPath.isNotEmpty &&
                            parseChildIndexPathPart(
                                    this.widget.prevGoalPath.last) ==
                                null) {
                          hoverEventStream.add(this.widget.prevGoalPath);
                        }
                      },
                      child: Container(
                        color: pathsMatch(hoverEventStream.value,
                                    this.widget.prevGoalPath) ||
                                this.widget.pendingShiftSelect ||
                                pathsMatch(this.widget.shiftSelectStartPath,
                                    this.widget.prevGoalPath)
                            ? emphasizedLightBackground
                            : Colors.transparent,
                      )),
                ),
              ),
            ),
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            height: uiUnit(),
            child: _wrapWithFileDrop(
              isTop: false,
              child: DragTarget<GoalDragDetails>(
                  onAcceptWithDetails: (details) =>
                      _acceptDrop(details.data, false),
                  onMove: (details) {
                    _dragHover(false);

                    if (hoverEventStream.value != null) {
                      hoverEventStream.add(null);
                    }
                  },
                  onLeave: (data) => _dragLeave(false),
                  builder: (_, __, ___) => MouseRegion(
                        onHover: (event) {
                          if (!pathsMatch(hoverEventStream.value,
                                  this.widget.nextGoalPath) &&
                              this.widget.nextGoalPath.isNotEmpty &&
                              parseChildIndexPathPart(
                                      this.widget.nextGoalPath.last) ==
                                  null) {
                            hoverEventStream.add(this.widget.nextGoalPath);
                          }
                        },
                        child: Container(
                          color: pathsMatch(hoverEventStream.value,
                                      this.widget.nextGoalPath) ||
                                  this.widget.pendingShiftSelect ||
                                  pathsMatch(this.widget.shiftSelectStartPath,
                                      this.widget.prevGoalPath)
                              ? emphasizedLightBackground
                              : Colors.transparent,
                        ),
                      )),
            ),
          ),
        ],
    );
  }
}
