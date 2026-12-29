import 'dart:async';
import 'dart:ui' show Offset, PointerDeviceKind;

import 'package:flutter_dropzone/flutter_dropzone.dart'
    show DropzoneViewController;
import 'package:material_ui/material_ui.dart'
    show Colors, IconButton, Icons, Theme;
import 'dart:ui' show FontWeight;
import 'package:flutter/painting.dart'
    show
        Border,
        BorderRadius,
        BoxDecoration,
        BoxShape,
        EdgeInsets,
        EdgeInsetsGeometry,
        TextDecoration,
        TextOverflow,
        TextStyle;
import 'package:flutter/rendering.dart'
    show HitTestBehavior, MainAxisSize;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyEvent, SystemMouseCursors, TextSelection;
import 'package:flutter/widgets.dart'
    show
        Actions,
        BuildContext,
        CallbackAction,
        Center,
        Stack,
        Positioned,
        Container,
        DragTarget,
        Draggable,
        Flexible,
        Focus,
        FocusNode,
        FocusManager,
        FocusScopeNode,
        GestureDetector,
        Listener,
        Icon,
        MediaQuery,
        MouseRegion,
        Padding,
        Row,
        SizedBox,
        State,
        StatefulWidget,
        StreamBuilder,
        Text,
        GlobalKey,
        TapUpDetails,
        ValueChanged,
        ValueKey,
        Widget,
        WidgetsBinding,
        pointerDragAnchorStrategy;
import 'package:goals_core/model.dart'
    show
        Goal,
        GoalInstance,
        GoalPath,
        getPathParentEntry,
        goalsActedOn,
        isGoalSelected;
import 'package:goals_core/sync.dart';
import 'package:goals_ui_core/core.dart';
import 'package:fade_shimmer/fade_shimmer.dart' show FadeShimmer, FadeTheme;
import 'package:rxdart/rxdart.dart' show ThrottleExtensions;

import 'package:flutter/rendering.dart' show RenderBox, RenderParagraph;
import 'package:super_editor/super_editor.dart'
    show AttributedText, AttributedTextEditingController;

import 'displayed_path_search.dart';
import 'file_drop_detector.dart';
import 'goal_name_field.dart';
import 'goal_breadcrumb.dart';
import 'goal_row_layout.dart';
import 'hover_actions_builder.dart';
import 'status_chip.dart';
import 'touch_context_menu_guard_stub.dart'
    if (dart.library.js_interop) 'touch_context_menu_guard_web.dart';

typedef FileDropOnGoalCallback = Future<void> Function({
  required BuildContext context,
  required DropzoneViewController dropzoneController,
  required dynamic dropEvent,
  required GoalPath targetGoalPath,
  required Map<String, Goal> goalMap,
});

/// Builds what leads a goal row, before its name, from the row's own
/// [bullet] (glass_goals#562). Returning null leads with nothing, so the row
/// starts with its name.
typedef GoalItemPrefixBuilder = Widget? Function(
    BuildContext context, Widget bullet);

/// The default [GoalItemPrefixBuilder]: the goal's bullet.
Widget? goalItemBulletPrefix(BuildContext context, Widget bullet) => bullet;

/// A [GoalItemPrefixBuilder] for a row that leads with its name, such as a
/// goal reference's row in a document, where a bullet in front of it is the
/// document's own list bullet (glass_goals#562).
Widget? goalItemNoPrefix(BuildContext context, Widget bullet) => null;

enum GoalItemDragHandle {
  none,
  bullet,
  item,
}

class GoalItemWidget extends StatefulWidget {
  /// The default prefix's bullet.
  static const bulletKey = ValueKey('goal-item-bullet');

  /// The actions the row shows at its trailing edge while hovered. A row
  /// without them, such as a reference card's title whose card holds the
  /// actions (glass_goals#562), keeps its whole width on hover.
  final HoverActionsBuilder? hoverActionsBuilder;
  final bool hasRenderableChildren;
  final bool showExpansionArrow;
  final GoalItemDragHandle dragHandle;
  final Function(GoalDragDetails goalId)? onDropGoal;
  final Function()? onEnter;

  // TODO: figure out if there's a way to combine path and renderedPath

  /// This is the overall path of this item including the context.
  final GoalPath path;

  /// This is the part of the path that will actually be rendered by this widget.
  /// If unspecified, we'll just render the last part of the path.
  final GoalPath? renderedPath;
  final EdgeInsetsGeometry padding;
  final bool pendingShiftSelect;
  final FileDropOnGoalCallback? onFileDropOnGoal;
  final void Function(GoalPath? path)? onSelectDisplayedPath;

  /// Whether the row is being written in: its name, a `>` search for the
  /// path it shows, or one of its crumbs. Called as that changes, for a host
  /// that keeps the row on screen meanwhile, such as a hover card
  /// (glass_goals#562).
  final ValueChanged<bool>? onEditingChanged;

  /// Whether the row is being dragged. Called as a drag of it starts and
  /// ends, for a host that keeps the row on screen meanwhile (glass_goals#562).
  final ValueChanged<bool>? onDraggingChanged;

  /// What leads the row before its name; by default the goal's bullet
  /// ([goalItemBulletPrefix]). With [GoalItemDragHandle.bullet], the prefix
  /// is what drags.
  final GoalItemPrefixBuilder prefixBuilder;

  /// Merged into the style the row names its goal in: its name and the field
  /// it is renamed in or, for a row showing a path, the whole path (every
  /// crumb, the `>` between them and the `…` it folds into). For a row used as
  /// a card's title, which reads in the title's bold (glass_goals#562).
  final TextStyle? nameStyle;

  const GoalItemWidget({
    super.key,
    this.hoverActionsBuilder,
    required this.hasRenderableChildren,
    this.showExpansionArrow = true,
    this.dragHandle = GoalItemDragHandle.none,
    this.onDropGoal,
    required this.path,
    this.padding = const EdgeInsets.all(0),
    this.pendingShiftSelect = false,
    this.renderedPath,
    this.onEnter,
    this.onFileDropOnGoal,
    this.onSelectDisplayedPath,
    this.onEditingChanged,
    this.onDraggingChanged,
    this.prefixBuilder = goalItemBulletPrefix,
    this.nameStyle,
  });

  @override
  State<GoalItemWidget> createState() => _GoalItemWidgetState();
}

class _GoalItemWidgetState extends State<GoalItemWidget> {
  static const _hoverActionsTrailingPadding = 16.0;

  final AttributedTextEditingController _textController =
      AttributedTextEditingController();

  /// The draft as last seen, so a caret move is not counted as an edit.
  String _draftText = '';

  /// The read-only name, asked where in the text a click landed.
  final GlobalKey _nameTextKey = GlobalKey();
  final GlobalKey _rowKey = GlobalKey();
  final GoalRowActionsController _rowActions = GoalRowActionsController();
  final TouchContextMenuGuard _touchContextMenu = TouchContextMenuGuard();

  String get _draft => _textController.text.toPlainText();

  void _setDraft(String text, {int? caretOffset}) {
    _draftText = text;
    _textController.updateTextAndSelection(
      text: AttributedText(text),
      selection: TextSelection.collapsed(
        offset: (caretOffset ?? text.length).clamp(0, text.length),
      ),
    );
  }

  void _draftListener() {
    final text = _draft;
    if (text == _draftText) return;
    final previous = _draftText;
    _draftText = text;
    _editRevision++;
    if (_editing) _pathSearch.onDraftChanged(previous, text);
  }
  final FocusNode _focusNode = FocusNode();

  /// `>` at the start of the name searches for the path to show the goal
  /// under (glass_goals#505).
  late final DisplayedPathSearch _pathSearch = DisplayedPathSearch(
    fieldFocusNode: _focusNode,
    setDraft: _setDraft,
    goalName: () => goal?.text,
    onPicked: _cancelEditing,
    isMounted: () => mounted,
    onActiveChanged: (_) => _scheduleReportEditing(),
  );

  /// Whether [GoalItemWidget.onEditingChanged] last heard the row was being
  /// written in.
  bool _reportedEditing = false;

  bool get _writtenIn => _editing || _crumbEditing || _pathSearch.active;

  /// Tells [GoalItemWidget.onEditingChanged] whether the row is being
  /// written in, once that has changed: after the frame, as the change can
  /// come in the middle of one and the host may rebuild for it.
  void _scheduleReportEditing() {
    if (widget.onEditingChanged == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final editing = _writtenIn;
      if (editing == _reportedEditing) return;
      _reportedEditing = editing;
      widget.onEditingChanged?.call(editing);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Escape: out of `>` mode back to the name, otherwise out of the edit.
  void _onEscape() {
    if (_pathSearch.active) {
      _pathSearch.cancel();
    } else {
      _cancelEditing();
    }
  }

  /// A click away saves the name, but never a `>` search.
  void _onTapOutsideField() {
    if (_pathSearch.active) {
      _cancelEditing();
    } else {
      _updateGoal();
    }
  }

  // TODO: maybe this should be a state machine?
  bool _editing = false;
  bool _editHasFocus = false;
  bool _touchActionsMounted = false;

  /// Whether one of the row's breadcrumbs is editing its goal's name
  /// (glass_goals#512). The row then neither opens on a click nor drags.
  bool _crumbEditing = false;
  int _editRevision = 0;
  int _focusRevision = 0;
  final Set<int> _pendingEdits = {};
  bool _hovering = false;
  bool _dragging = false;
  List<GoalPath> _expandedGoals = expandedGoalsProvider.value;
  List<GoalPath> _selectedGoals = selectedGoalsProvider.value;
  bool _hasMouse = hasMouseProvider.value;

  List<StreamSubscription> subscriptions = [];

  /// Pins the goals along [widget.path] so this leaf can resolve its own
  /// goal, walk parent relationships (`getPathParentEntry`), and supply a
  /// path-bounded `goalMap` to file-drop handlers — without depending on a
  /// tree-wide context map.
  WatchedGoalSet? _watch;

  /// Reads the live state directly rather than tracking the throttled stream's
  /// emissions in a field. The watch is still essential — it pins these goals
  /// against eviction and triggers rebuilds when they change — but the value
  /// at build time comes from [stateSubject] so there's no window where this
  /// widget renders a shimmer for a goal that is actually resident.
  Map<String, Goal> get _goalMap =>
      GoalWidgetsContext.of(context).syncClient.stateSubject.value;

  Goal? get goal => _goalMap[widget.path.goalId];

  @override
  void initState() {
    super.initState();
    this._focusNode.addListener(this._focusListener);
    _textController.addListener(_draftListener);
    subscriptions.add(
      textFocusProvider.stream.listen((path) {
        if (!pathsMatch(path, widget.path)) _focusRevision++;
      }),
    );

    subscriptions.add(hoverEventStream.listen((hoveredPath) {
      if (!pathsMatch(hoveredPath, widget.path) && _hovering) {
        setState(() {
          _hovering = false;
        });
      } else if (pathsMatch(hoveredPath, widget.path) && !_hovering) {
        setState(() {
          _hovering = true;
        });
      }

      if (pathsMatch(hoveredPath, this.widget.path) &&
          textFocusProvider.value == null &&
          dragEventProvider.value != DragEventType.start) {
        this._focusNode.requestFocus();
      }
    }));
    subscriptions.add(expandedGoalsProvider.stream.listen((expandedGoals) {
      if (!mounted) {
        return;
      }
      setState(() {
        _expandedGoals = expandedGoals;
      });
    }));
    subscriptions.add(selectedGoalsProvider.stream.listen((selectedGoals) {
      if (!mounted) {
        return;
      }
      setState(() {
        _selectedGoals = selectedGoals;
      });
    }));
    subscriptions.add(hasMouseProvider.stream.listen((hasMouse) {
      if (!mounted) {
        return;
      }
      setState(() {
        _hasMouse = hasMouse;
      });
    }));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_watch != null) return;
    final syncClient = GoalWidgetsContext.of(context).syncClient;
    _watch = syncClient.watchGoals(widget.path);
    subscriptions.add(_watch!.stream
        .throttleTime(const Duration(milliseconds: 16), trailing: true)
        .listen((_) {
      if (!mounted) return;
      setState(() {});
    }));
  }

  _focusListener() {
    if (_focusNode.hasFocus && _editing) _editHasFocus = true;
    if (!_hasMouse && !_focusNode.hasFocus && _editing &&
        _editHasFocus && !_pathSearch.active) {
      _updateGoal();
      return;
    }
    if (!this._focusNode.hasFocus &&
        pathsMatch(textFocusProvider.value, this.widget.path)) {
      final revision = _focusRevision;
      Future.delayed(Duration.zero, () {
        if (mounted &&
            revision == _focusRevision &&
            pathsMatch(textFocusProvider.value, widget.path) &&
            FocusManager.instance.primaryFocus is FocusScopeNode) {
          _focusNode.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    for (final subscription in this.subscriptions) {
      subscription.cancel();
    }
    _watch?.dispose();
    _touchContextMenu.dispose();
    _pathSearch.dispose();
    _focusNode.dispose();
    _textController.dispose();

    super.dispose();
  }

  _cancelEditing() {
    _pathSearch.close();
    _editRevision++;
    hoverEventStream.add(null);
    if (pathsMatch(textFocusProvider.value, widget.path)) {
      textFocusProvider.add(null);
    }
    if (goal != null) {
      _setDraft(goal!.text);
    }
    setState(() {
      this._editing = false;
    });
  }

  @override
  didUpdateWidget(GoalItemWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pendingShiftSelect != widget.pendingShiftSelect) {
      setState(() {});
    }
    if (!_pathEquals(oldWidget.path, widget.path)) {
      _editRevision++;
      _focusRevision++;
      _pathSearch.close();
      _editing = false;
      _setDraft('');
      _watch?.setIds(widget.path);
    }
    final shouldHover = pathsMatch(hoverEventStream.value, widget.path);
    if (_hovering != shouldHover) {
      setState(() {
        _hovering = shouldHover;
      });
    }
  }

  static bool _pathEquals(GoalPath a, GoalPath b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<void> _updateGoal({bool advance = false}) async {
    if (!_editing ||
        _pathSearch.active ||
        _pendingEdits.contains(_editRevision)) return;
    final path = widget.path;
    final revision = _editRevision;
    final focusRevision = _focusRevision;
    final onEnter = widget.onEnter;
    // An unchanged draft is a focus handoff, not a new undoable mutation.
    // An older pending edit can still replace the live value, so submitting a
    // reversion to that value must remain an awaited mutation in that case.
    final shouldSave =
        _pendingEdits.isNotEmpty || _draft != goal?.text;
    _pendingEdits.add(revision);
    try {
      // Preserve the editor until the async contract guarantees the updated
      // model. build reads the live state, even inside the watch throttle window.
      if (shouldSave) {
        await GoalWidgetsContext.of(context).syncClient.modifyGoal(
          GoalDelta(id: path.goalId, text: _draft),
        );
      }
      if (!mounted ||
          !_pathEquals(widget.path, path) ||
          !_editing ||
          _editRevision != revision)
        return;
      final ownsFocus =
          _focusRevision == focusRevision &&
          pathsMatch(textFocusProvider.value, path);
      final advanceFocus = ownsFocus && _focusNode.hasFocus;
      setState(() => _editing = false);
      if (ownsFocus) {
        textFocusProvider.add(null);
        if (advance && advanceFocus) onEnter?.call();
      }
    } finally {
      _pendingEdits.remove(revision);
    }
  }

  Widget _dragWrapWidget({
    required Widget child,
    required List<GoalPath> selectedGoals,
    bool enabled = true,
  }) {
    return Draggable<GoalDragDetails>(
      maxSimultaneousDrags: enabled ? null : 0,
      data: GoalDragDetails(
        path: this.widget.path,
        referencePath: this.widget.renderedPath,
      ),
      hitTestBehavior: HitTestBehavior.opaque,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      onDragStarted: () {
        this._focusNode.requestFocus();
        if (dragEventProvider.value == DragEventType.start) {
          dragEventProvider.add(DragEventType.cancel);
        }
        dragEventProvider.add(DragEventType.start);
        setState(() {
          this._dragging = true;
        });
        widget.onDraggingChanged?.call(true);
      },
      onDragCompleted: () {
        if (dragEventProvider.value == DragEventType.start) {
          dragEventProvider.add(DragEventType.end);
        }
        setState(() {
          this._dragging = false;
        });
      },
      onDraggableCanceled: (_, __) {
        if (dragEventProvider.value == DragEventType.start) {
          dragEventProvider.add(DragEventType.cancel);
        }
        setState(() {
          this._dragging = false;
        });
      },
      // After either of the above, accepted or not.
      onDragEnd: (_) {
        if (mounted) widget.onDraggingChanged?.call(false);
      },
      feedback: _GoalDragFeedback(
        count: goalsActedOn(selectedGoals, widget.path).length,
      ),
      child: child,
    );
  }

  // A ctrl/cmd-click on the name is a multi-selection gesture: route it
  // exactly like a click elsewhere on the row instead of editing.
  void _onNameTap(TapUpDetails tap) {
    if (isCtrlHeld()) {
      final actions = GoalActionsContext.of(context);
      actions.onSelected.call(widget.path);
      actions.onFocused.call(widget.path);
      return;
    }
    _startEditing(tap);
  }

  /// Starts editing with the caret where the click landed in the name, or at
  /// the end of it when there was no click.
  _startEditing([TapUpDetails? tap]) {
    if (goal == null || _editing) {
      return;
    }
    _touchContextMenu.dispose();
    _editRevision++;
    int? caretOffset;
    final nameBox = _nameTextKey.currentContext?.findRenderObject();
    if (tap != null && nameBox is RenderParagraph) {
      caretOffset = nameBox
          .getPositionForOffset(nameBox.globalToLocal(tap.globalPosition))
          .offset;
    }
    _setDraft(goal!.text, caretOffset: caretOffset);
    _editHasFocus = false;
    textFocusProvider.add(this.widget.path);
    this._focusNode.unfocus();
    setState(() {
      _editing = true;
      final revision = _editRevision;
      Future.delayed(Duration.zero, () {
        if (mounted &&
            _editing &&
            revision == _editRevision &&
            pathsMatch(textFocusProvider.value, widget.path)) {
          _focusNode.requestFocus();
        }
      });
    });
  }

  /// [name] wrapped in the app's goal-name hover, if it gives one
  /// (glass_goals#410). Opening the goal from the hover does what tapping the
  /// row does.
  Widget _nameHover(BuildContext context, Widget name) {
    final builder = GoalWidgetsContext.maybeOf(context)?.goalNameHoverBuilder;
    if (builder == null) return name;
    final actions = GoalActionsContext.of(context);
    return builder(
      context,
      BreadcrumbHoverRequest(
        path: widget.path,
        child: name,
        onOpenGoal: () {
          actions.onSelected.call(widget.path);
          actions.onFocused.call(widget.path);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_writtenIn != _reportedEditing) _scheduleReportEditing();
    final theme = Theme.of(context);
    final goalsTheme = theme.extension<GoalsTheme>();
    double uiUnit([double numUnits = 1]) =>
        (goalsTheme?.uiUnit ?? 4.0) * numUnits;
    final darkElementColor =
        goalsTheme?.primaryColor ?? theme.colorScheme.onSurface;
    final emphasizedLightBackground = theme.hoverColor;
    final mainTextStyle = theme.textTheme.bodyLarge ?? const TextStyle();
    final focusedFontStyle = goalsTheme?.focusedFontStyle ??
        const TextStyle(fontWeight: FontWeight.bold);

    final expandedGoals = _expandedGoals;
    final isExpanded = expandedGoals.contains(widget.path);
    final selectedGoals = _selectedGoals;
    final hasMouse = _hasMouse;

    // By goal id: the same goal can be rendered under several paths (other
    // panes, nested occurrences), and operations act on goals.
    final isSelected = isGoalSelected(selectedGoals, widget.path);
    final isNarrow = MediaQuery.of(context).size.width < 600;
    _pathSearch.configure(
      builder: GoalWidgetsContext.maybeOf(context)?.displayedPathSearchBuilder,
      rowPath: widget.path,
      onSelectPath: widget.onSelectDisplayedPath,
    );
    final onExpanded = GoalActionsContext.of(context).onExpanded;
    final onFocused = GoalActionsContext.of(context).onFocused;
    final onSelected = GoalActionsContext.of(context).onSelected;
    final pathParentEntry = getPathParentEntry(_goalMap, widget.path);
    final isInstanceSpecific = pathParentEntry?.path != null;
    final isGoalInstance = goal is GoalInstance;
    // Touch rows mount their menu on first use without reserving toolbar
    // space. Desktop retains the existing hover-only layout.
    final actions = (!hasMouse || !isNarrow)
        ? widget.hoverActionsBuilder?.call(widget.path)
        : null;
    final touchActions = !hasMouse &&
        actions is GoalRowActions &&
        widget.dragHandle != GoalItemDragHandle.item &&
        goal != null;
    _rowActions.rename = _startEditing;
    final hoverActions = hasMouse && actions != null
        ? GoalRowActionsScope(
            controller: _rowActions,
            touchMenuOnly: false,
            child: actions,
          )
        : null;
    final bullet = SizedBox(
      key: GoalItemWidget.bulletKey,
      width: uiUnit(10),
      height: uiUnit(hasMouse ? 8 : 12),
      child: Center(
          child: Container(
        width: uiUnit(1.5),
        height: uiUnit(1.5),
        decoration: BoxDecoration(
          color: isGoalInstance ? null : darkElementColor,
          borderRadius:
              isInstanceSpecific ? null : BorderRadius.circular(uiUnit()),
          border: isGoalInstance
              ? Border.all(color: darkElementColor, width: 1.25)
              : null,
        ),
      )),
    );
    final prefix = widget.prefixBuilder(context, bullet);
    final nameStyle = widget.nameStyle;
    final ownNameStyle = (isSelected
            ? mainTextStyle.merge(focusedFontStyle)
            : mainTextStyle)
        .merge(nameStyle);
    final content = MouseRegion(
      cursor: SystemMouseCursors.click,
      onHover: (event) {
        if (!_hovering) {
          hoverEventStream.add(this.widget.path);
          setState(() {
            _hovering = true;
          });
        }
      },
      child: GestureDetector(
        onLongPressStart: touchActions && !_writtenIn
            ? (details) {
                final rowBox = _rowKey.currentContext?.findRenderObject();
                if (rowBox is RenderBox) {
                  final position = rowBox.globalToLocal(details.globalPosition);
                  _rowActions.openAt(position);
                  if (!_touchActionsMounted) {
                    setState(() => _touchActionsMounted = true);
                  }
                }
              }
            : null,
        onTap: _editing || _crumbEditing
            ? null
            : () {
                onSelected.call(widget.path);
                onFocused.call(widget.path);
              },
        onTertiaryTapUp: _editing || _crumbEditing
            ? null
            : (details) {
                onFocused.call(widget.path, inPlace: true);
              },
        child: Container(
          decoration: BoxDecoration(
            color: _hovering || widget.pendingShiftSelect
                ? emphasizedLightBackground
                : Colors.transparent,
          ),
          child: Padding(
            padding: widget.padding,
            // The hover actions join the row at its trailing edge and the
            // name or breadcrumb contracts from its start to make room; at
            // rest the row uses its full width. The status chip and the
            // expansion arrow stay anchored to the right edge of the name,
            // before the actions (glass_goals#549). During an inline edit
            // the row holds the actions' width, so the text under the caret
            // never reflows as they come and go.
            child: GoalRowLayout(
              holdActionsWidth: _editing || _crumbEditing,
              leadMinWidth: uiUnit(goal == null ? 40 : 10),
              nameMinWidth: uiUnit(12),
              lead: Row(mainAxisSize: MainAxisSize.min, children: [
                        if (prefix != null)
                          widget.dragHandle == GoalItemDragHandle.bullet &&
                                  !this._editing
                              ? _dragWrapWidget(
                                  child: prefix,
                                  selectedGoals: selectedGoals,
                                  enabled: !_crumbEditing,
                                )
                              : prefix,
                        goal == null
                            ? FadeShimmer(
                                width: uiUnit(30),
                                height: uiUnit(10),
                                fadeTheme: FadeTheme.light,
                              )
                            : _editing
                                ? Flexible(
                                    child: _pathSearch.wrap(
                                      GoalNameField(
                                        tapRegionGroupId: this,
                                        controller: _textController,
                                        focusNode: _focusNode,
                                        style: ownNameStyle,
                                        shrinkWrap: true,
                                        wrap: hasMouse,
                                        onSubmit: () =>
                                            _updateGoal(advance: true),
                                        onCancel: _onEscape,
                                        onTapOutside: _onTapOutsideField,
                                      ),
                                      tapRegionGroupId: this,
                                    ),
                                  )
                                : (widget.renderedPath?.length ?? 1) > 1
                                    ? Flexible(
                                        child: PathBreadcrumb(
                                          renderedPath: widget.renderedPath!,
                                          style: mainTextStyle
                                              .merge(nameStyle),
                                          contextPath: widget.path,
                                          maxWidth: null,
                                          editableCrumbs: true,
                                          touchLongPressToEdit: !touchActions,
                                          // `>` on the row's own goal sets
                                          // the path shown (#505).
                                          displayedPathRowPath: widget.path,
                                          onSelectDisplayedPath:
                                              widget.onSelectDisplayedPath,
                                          // Enter in a crumb, once saved,
                                          // does what Enter in the row's
                                          // single name does (#538).
                                          onCrumbSubmitted: widget.onEnter,
                                          onCrumbEditingChanged: (editing) {
                                            if (editing) {
                                              _touchContextMenu.dispose();
                                            }
                                            setState(() =>
                                                _crumbEditing = editing);
                                          },
                                          // As on the row's own name (#506).
                                          onCrumbModifierTap: () {
                                            onSelected.call(widget.path);
                                            onFocused.call(widget.path);
                                          },
                                          abbreviationStrategy:
                                              CrumbAbbreviationStrategy
                                                  .show_last,
                                        ),
                                      )
                                    : Flexible(
                                        child: Focus(
                                          focusNode: _focusNode,
                                          child: _nameHover(
                                            context,
                                            MouseRegion(
                                              cursor: SystemMouseCursors.text,
                                              child: GestureDetector(
                                                onTapUp: hasMouse
                                                    ? _onNameTap
                                                    : null,
                                                onLongPress: !hasMouse && !touchActions
                                                    ? _startEditing
                                                    : null,
                                                child: Text(
                                                    key: _nameTextKey,
                                                    goal?.text.length == 0
                                                        ? " "
                                                        : goal?.text ?? " ",
                                                    style: ownNameStyle
                                                        .copyWith(
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                    )),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                      ]),
              // chip-like container widget around text status widget:
              status: goal == null
                  ? null
                  : CurrentStatusChip(
                      goal: goal!,
                      padding: EdgeInsets.only(left: uiUnit(2)),
                      path: widget.path,
                    ),
              arrow: this.widget.showExpansionArrow &&
                      widget.hasRenderableChildren
                  ? SizedBox(
                      width: 32,
                      height: 32,
                      child: IconButton(
                          padding: EdgeInsets.zero,
                          onPressed: () => onExpanded(widget.path),
                          icon: Icon(
                              size: 24,
                              isExpanded
                                  ? Icons.arrow_drop_down
                                  : Icons.arrow_right)),
                    )
                  : null,
              actions: hoverActions != null &&
                      !_editing &&
                      !_crumbEditing &&
                      _hovering
                  ? Padding(
                      padding: const EdgeInsets.only(
                          right: _hoverActionsTrailingPadding),
                      child: Center(child: hoverActions),
                    )
                  : null,
            ),
          ),
        ),
      ),
    );

    final actionsWidget = Actions(
      actions: {
        if (this._editing)
          CancelIntent: CallbackAction<CancelIntent>(
            onInvoke: (_) {
              _onEscape();
            },
          ),
        if (this._dragging)
          CancelIntent: CallbackAction<CancelIntent>(
            onInvoke: (_) {
              dragEventProvider.add(DragEventType.cancel);
              setState(() {
                this._dragging = false;
              });
            },
          ),
        if (this._editing)
          AcceptIntent: CallbackAction<AcceptIntent>(
            onInvoke: (_) {
              _updateGoal(advance: true);
            },
          ),
        if (this._editing)
          AcceptMultiLineTextIntent: CallbackAction<AcceptMultiLineTextIntent>(
            onInvoke: (_) {
              _updateGoal(advance: true);
            },
          ),
        if (!this._editing && !_crumbEditing)
          ActivateIntent:
              CallbackAction<ActivateIntent>(onInvoke: (ActivateIntent intent) {
            onExpanded.call(GoalPath(widget.path));
          }),
        if (!this._editing && !_crumbEditing)
          AcceptIntent: CallbackAction<AcceptIntent>(
            onInvoke: (_) {
              onSelected.call(widget.path);
              onFocused.call(GoalPath(widget.path));
            },
          ),
      },
      child: DragTarget<GoalDragDetails>(
        onAcceptWithDetails: (details) {
          if (dragEventProvider.value == DragEventType.start) {
            this.widget.onDropGoal?.call(details.data);
          }
        },
        onMove: (details) {
          if (!_hovering) {
            hoverEventStream.add(this.widget.path);
            setState(() {
              _hovering = true;
            });
          }
        },
        builder: (context, _, __) =>
            widget.dragHandle == GoalItemDragHandle.item && !this._editing
                ? _dragWrapWidget(
                    selectedGoals: selectedGoals,
                    child: content,
                    // Kept in the tree, so an edited crumb under it stays.
                    enabled: !_crumbEditing,
                  )
                : touchActions
                    ? Listener(
                        onPointerDown: (event) {
                          if (event.kind != PointerDeviceKind.touch ||
                              _writtenIn) return;
                          final box =
                              _rowKey.currentContext?.findRenderObject();
                          if (box is RenderBox) {
                            _touchContextMenu.start(
                                box.localToGlobal(Offset.zero) & box.size);
                          }
                        },
                        onPointerUp: (_) => _touchContextMenu.release(),
                        onPointerCancel: (_) => _touchContextMenu.release(),
                        child: Stack(
                          key: _rowKey,
                          children: [
                            content,
                            if (_touchActionsMounted)
                              Positioned(
                                left: 0,
                                top: 0,
                                child: GoalRowActionsScope(
                                  controller: _rowActions,
                                  touchMenuOnly: true,
                                  child: actions!,
                                ),
                              ),
                          ],
                        ),
                      )
                    : content,
      ),
    );

    // Wrap with file drop detector if handler is available
    final onFileDropOnGoal = widget.onFileDropOnGoal;
    if (onFileDropOnGoal != null) {
      return FileDropDetector(
        onFileDrop: (controller, event) async {
          await onFileDropOnGoal(
            context: context,
            dropzoneController: controller,
            dropEvent: event,
            targetGoalPath: widget.path,
            goalMap: _goalMap,
          );
        },
        onFileHover: () {
          hoverEventStream.add(widget.path);
        },
        onFileLeave: () {
          if (_hovering) {
            hoverEventStream.add(null);
          }
        },
        child: actionsWidget,
      );
    }

    return actionsWidget;
  }
}

class _GoalDragFeedback extends StatefulWidget {
  final int count;
  const _GoalDragFeedback({required this.count});

  @override
  State<_GoalDragFeedback> createState() => _GoalDragFeedbackState();
}

class _GoalDragFeedbackState extends State<_GoalDragFeedback> {
  bool _isAdditive = false;

  @override
  void initState() {
    super.initState();
    _isAdditive = isAltHeld();
    HardwareKeyboard.instance.addHandler(_handleKeyEvent);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleKeyEvent);
    super.dispose();
  }

  bool _handleKeyEvent(KeyEvent event) {
    final additive = isAltHeld();
    if (_isAdditive != additive) {
      setState(() {
        _isAdditive = additive;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder(
      stream: dragEventProvider.stream,
      builder: (context, snapshot) {
        if (snapshot.hasData && snapshot.data == DragEventType.cancel) {
          return Container();
        }
        final label = _isAdditive ? '+${widget.count}' : '${widget.count}';
        return Container(
          decoration: const BoxDecoration(
            color: Colors.red,
            shape: BoxShape.circle,
          ),
          child: Padding(
            padding: const EdgeInsets.all(8.0),
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 20,
                decoration: TextDecoration.none,
                color: Colors.white,
              ),
            ),
          ),
        );
      },
    );
  }
}
