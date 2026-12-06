import 'dart:async' show StreamSubscription, Timer;
import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:fade_shimmer/fade_shimmer.dart' show FadeShimmer;
import 'package:flutter/material.dart'
    show
        Colors,
        IconButton,
        Icons,
        Ink,
        Material,
        RoundedRectangleBorder,
        Theme;
import 'package:flutter/foundation.dart' show ValueChanged;
import 'package:flutter/painting.dart'
    show
        Alignment,
        BorderRadius,
        BorderSide,
        CircleBorder,
        Clip,
        EdgeInsets,
        ShapeDecoration,
        TextDecoration,
        TextOverflow,
        TextPainter,
        TextSpan,
        TextStyle,
        VoidCallback;
import 'package:flutter/rendering.dart' show LayerLink, RenderParagraph;
import 'package:flutter/services.dart' show SystemMouseCursors, TextSelection;
import 'package:flutter/widgets.dart'
    show
        Align,
        BoxConstraints,
        BuildContext,
        Column,
        CompositedTransformFollower,
        CompositedTransformTarget,
        ConstrainedBox,
        CrossAxisAlignment,
        DefaultTextStyle,
        Directionality,
        FocusManager,
        FocusNode,
        FocusScopeNode,
        GestureDetector,
        GlobalKey,
        Icon,
        LayoutBuilder,
        MainAxisSize,
        MediaQuery,
        MouseRegion,
        OverlayPortal,
        OverlayPortalController,
        Padding,
        Row,
        SizedBox,
        State,
        StatefulWidget,
        TapUpDetails,
        Text,
        ValueKey,
        Widget,
        WidgetsBinding;
import 'package:goals_core/model.dart' show Goal, GoalPath, isAnchor;
import 'package:goals_core/sync.dart'
    show GoalDelta, SyncClient, WatchedGoalSet;
import 'package:goals_ui_core/core.dart'
    show
        BreadcrumbHoverRequest,
        GoalActionsContext,
        GoalWidgetsContext,
        GoalsTheme,
        hasMouseProvider,
        isCtrlHeld,
        pathsMatch,
        textFocusProvider;
import 'package:rxdart/rxdart.dart' show ThrottleExtensions;
import 'package:super_editor/super_editor.dart'
    show AttributedText, AttributedTextEditingController;

import 'displayed_path_search.dart';
import 'goal_name_field.dart';

enum CrumbAbbreviationStrategy {
  /// Don't abbreviate any parts of the path.
  none,

  /// Abbreviate everything but the last part of the path.
  show_last,

  /// Abbreviate all parts of the path.
  all,
}

enum PathOmissionStrategy {
  /// Truncate from the start (e.g. `… > crumb1 > crumb2`).
  start,

  /// Truncate from the middle (e.g. `crumb0 > … > crumbN`).
  middle,
}

String? _doAbbreviation(String? goalName) {
  if (goalName == null) {
    return null;
  }
  final parts = goalName.split(' - ');
  if (parts.length < 2) {
    return goalName;
  }
  return _abbreviateLocatorName(parts[0]);
}

const ABBREVIATIONS = {
  "article": "Art.",
  "section": "§",
  "clause": "Cl.",
  "chapter": "Ch.",
  "paragraph": "¶",
  "part": "Pt.",
};

String _abbreviateLocatorName(String partyName) {
  var result = '';
  for (var word in partyName.split(' ')) {
    final abbr = ABBREVIATIONS[word.toLowerCase()];
    if (abbr != null) {
      result += abbr;
    } else {
      result += word;
    }
    result += ' ';
  }
  return result.trim();
}

class Breadcrumb extends StatefulWidget {
  final TextStyle? style;
  final GoalPath path;
  final bool allowTapping;
  final bool abbreviateGoalName;
  final double? maxWidth;
  final VoidCallback? onTap;

  /// Told whether the crumb's hover (#404) shows, by a popover that lists
  /// the crumb and must stay open while it does.
  final ValueChanged<bool>? onHoverShowingChanged;

  /// Whether clicking the crumb edits its goal's name in place, as a goal
  /// row's own name does (glass_goals#512), rather than opening the goal.
  /// An editable crumb is not underlined and shows a text cursor.
  final bool editable;

  /// Told the draft while an [editable] crumb is edited, and null once the
  /// edit is saved or cancelled, so the path can give the draft its width.
  final ValueChanged<String?>? onEditingChanged;

  /// What a Ctrl/Cmd-click on an [editable] crumb does instead of editing.
  final VoidCallback? onModifierTap;

  /// The path of the row this [editable] crumb starts or ends, when the row
  /// is drawn as a path: its first crumb and the last one, which names the
  /// row's own goal. `>` typed at the start of the crumb's name then
  /// searches for the path to show the row's goal under, as on a plain row
  /// (glass_goals#505); the crumb's own name is left as it was. Null on the
  /// crumbs in between.
  final GoalPath? displayedPathRowPath;

  const Breadcrumb({
    super.key,
    this.style,
    required this.path,
    this.allowTapping = true,
    this.abbreviateGoalName = false,
    this.maxWidth,
    this.onTap,
    this.onHoverShowingChanged,
    this.editable = false,
    this.onEditingChanged,
    this.onModifierTap,
    this.displayedPathRowPath,
  });

  @override
  State<Breadcrumb> createState() => _BreadcrumbState();
}

class _BreadcrumbState extends State<Breadcrumb> {
  /// Pins just this crumb's goal id. Rebuilds when that goal loads or its
  /// text changes — the crumb only reads the goal's `text`, so the watch is
  /// a single-element set.
  WatchedGoalSet? _watch;
  StreamSubscription? _watchSub;

  /// Reads from the live [stateSubject] rather than tracking the throttled
  /// stream's value in a field. The watch still pins the goal and triggers
  /// rebuilds; this getter eliminates the window where the field lags fresh
  /// state and we'd otherwise render a shimmer for a resident goal.
  Goal? get _goal => GoalWidgetsContext.of(context)
      .syncClient
      .stateSubject
      .value[widget.path.goalId];

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_watch != null) return;
    final syncClient = GoalWidgetsContext.of(context).syncClient;
    _watch = syncClient.watchGoals([widget.path.goalId]);
    _watchSub = _watch!.stream
        .throttleTime(const Duration(milliseconds: 16), trailing: true)
        .listen((_) {
      if (!mounted) return;
      setState(() {});
    });
  }

  @override
  void didUpdateWidget(Breadcrumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path.goalId != widget.path.goalId) {
      _watch?.setIds([widget.path.goalId]);
    }
    if (_pathSearch.active &&
        (oldWidget.path.goalId != widget.path.goalId ||
            !_samePath(
                oldWidget.displayedPathRowPath, widget.displayedPathRowPath))) {
      // The row the `>` search was for is gone, as when sync moves the row
      // or the crumb stops being its first or last. Leave `>` mode after
      // this frame (it notifies the row, which may rebuild) so no stale list
      // or `>…` draft is left behind.
      final revision = _editRevision;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || revision != _editRevision || !_pathSearch.active) {
          return;
        }
        if (_goal?.text == null) {
          _endEditing();
        } else {
          _pathSearch.cancel();
        }
      });
    }
  }

  static bool _samePath(GoalPath? a, GoalPath? b) {
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_focusListener);
    _controller.addListener(_draftListener);
  }

  @override
  void dispose() {
    _watchSub?.cancel();
    _watch?.dispose();
    _pathSearch.dispose();
    if (_editing) {
      final focusPath = _focusPath;
      // Not while the tree is being torn down: listeners may rebuild.
      Future.microtask(() {
        if (pathsMatch(textFocusProvider.value, focusPath)) {
          textFocusProvider.add(null);
        }
      });
    }
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  /// Opens the crumb's goal, as tapping it does.
  void _openGoal() {
    GoalActionsContext.of(context).onFocused(widget.path);
    widget.onTap?.call();
  }

  bool get _isEditable => widget.editable && widget.allowTapping;

  final _controller = AttributedTextEditingController();
  final _focusNode = FocusNode();

  /// The read-only text, asked where in it a click landed.
  final _textKey = GlobalKey();

  bool _editing = false;
  bool _saving = false;

  /// Bumped whenever an edit starts or ends, so late callbacks from an
  /// earlier edit do nothing.
  int _editRevision = 0;
  String _draftText = '';

  String get _draft => _controller.text.toPlainText();

  /// The app-wide text focus while the crumb is edited: the crumb's own path,
  /// which no row shares.
  GoalPath get _focusPath => widget.path;

  void _draftListener() {
    if (!_editing) return;
    final text = _draft;
    if (text == _draftText) return;
    final previous = _draftText;
    _draftText = text;
    widget.onEditingChanged?.call(text);
    _pathSearch.onDraftChanged(previous, text);
  }

  /// Replaces the draft, with the caret at its end.
  void _setDraft(String text) {
    _draftText = text;
    _controller.updateTextAndSelection(
      text: AttributedText(text),
      selection: TextSelection.collapsed(offset: text.length),
    );
    widget.onEditingChanged?.call(text);
  }

  /// `>` mode for the row's goal (glass_goals#505).
  late final DisplayedPathSearch _pathSearch = DisplayedPathSearch(
    fieldFocusNode: _focusNode,
    setDraft: _setDraft,
    goalName: () => _goal?.text,
    onPicked: _endEditing,
    isMounted: () => mounted,
  );

  /// Escape: out of `>` mode back to the name, otherwise out of the edit.
  void _onEscape() {
    if (_pathSearch.active) {
      _pathSearch.cancel();
    } else {
      _endEditing();
    }
  }

  /// A click away saves the name, but never a `>` search.
  void _onTapOutsideField() {
    if (_pathSearch.active) {
      _endEditing();
    } else {
      _save();
    }
  }

  void _focusListener() {
    if (_focusNode.hasFocus ||
        !_editing ||
        !pathsMatch(textFocusProvider.value, _focusPath)) {
      return;
    }
    // Focus went to no field (the window lost it, a scope took it): take it
    // back while the crumb still holds the text focus.
    final revision = _editRevision;
    Future.delayed(Duration.zero, () {
      if (mounted &&
          _editing &&
          revision == _editRevision &&
          pathsMatch(textFocusProvider.value, _focusPath) &&
          FocusManager.instance.primaryFocus is FocusScopeNode) {
        _focusNode.requestFocus();
      }
    });
  }

  void _onTapUp(TapUpDetails tap) {
    if (isCtrlHeld()) {
      widget.onModifierTap?.call();
      return;
    }
    _startEditing(tap);
  }

  /// Edits the goal's whole name with the caret where the click landed, or
  /// at the end when there was no click or the crumb shows an abbreviation
  /// of the name.
  void _startEditing([TapUpDetails? tap]) {
    final goal = _goal;
    if (goal == null || _editing) return;
    final text = goal.text;
    int? caretOffset;
    final paragraph = _textKey.currentContext?.findRenderObject();
    final shown = widget.abbreviateGoalName ? _doAbbreviation(text) : text;
    if (tap != null && shown == text && paragraph is RenderParagraph) {
      caretOffset = paragraph
          .getPositionForOffset(paragraph.globalToLocal(tap.globalPosition))
          .offset;
    }
    _editRevision++;
    _draftText = text;
    _controller.updateTextAndSelection(
      text: AttributedText(text),
      selection: TextSelection.collapsed(
        offset: (caretOffset ?? text.length).clamp(0, text.length),
      ),
    );
    textFocusProvider.add(_focusPath);
    setState(() => _editing = true);
    widget.onEditingChanged?.call(text);
    final revision = _editRevision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editing && revision == _editRevision) {
        _focusNode.requestFocus();
      }
    });
  }

  Future<void> _save() async {
    if (!_editing || _saving || _pathSearch.active) return;
    final revision = _editRevision;
    final draft = _draft;
    if (draft != _goal?.text) {
      _saving = true;
      try {
        await GoalWidgetsContext.of(context)
            .syncClient
            .modifyGoal(GoalDelta(id: widget.path.goalId, text: draft));
      } finally {
        _saving = false;
      }
    }
    if (!mounted || revision != _editRevision) return;
    _endEditing();
  }

  void _endEditing() {
    _pathSearch.close();
    if (!_editing) return;
    _editRevision++;
    setState(() => _editing = false);
    if (pathsMatch(textFocusProvider.value, _focusPath)) {
      textFocusProvider.add(null);
    }
    widget.onEditingChanged?.call(null);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final emphasizedLightBackground = theme.hoverColor;
    final lightBackground = theme.scaffoldBackgroundColor;

    var crumbText =
        widget.abbreviateGoalName ? _doAbbreviation(_goal?.text) : _goal?.text;

    Widget child;
    if (crumbText != null && _editing) {
      _pathSearch.configure(
        builder: GoalWidgetsContext.of(context).displayedPathSearchBuilder,
        rowPath: widget.displayedPathRowPath,
      );
      child = _pathSearch.wrap(
        GoalNameField(
          tapRegionGroupId: this,
          controller: _controller,
          focusNode: _focusNode,
          style: DefaultTextStyle.of(context).style.merge(widget.style),
          shrinkWrap: true,
          wrap: hasMouseProvider.value,
          onSubmit: _save,
          onCancel: _onEscape,
          onTapOutside: _onTapOutsideField,
        ),
        tapRegionGroupId: this,
      );
    } else if (crumbText != null && _isEditable) {
      final hasMouse = hasMouseProvider.value;
      child = MouseRegion(
        cursor: SystemMouseCursors.text,
        child: GestureDetector(
          onTapUp: hasMouse ? _onTapUp : null,
          // With no pointer to hover, no card can open the crumb's goal, so
          // a tap opens it, as before #512, and a long press edits it.
          onTap: hasMouse ? null : _openGoal,
          onLongPress: hasMouse ? null : _startEditing,
          child: Text(
            key: _textKey,
            crumbText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            softWrap: false,
            style: widget.style,
          ),
        ),
      );
      final hoverBuilder =
          GoalWidgetsContext.of(context).breadcrumbHoverBuilder;
      if (hoverBuilder != null) {
        child = hoverBuilder(
          context,
          BreadcrumbHoverRequest(
            path: widget.path,
            child: child,
            onOpenGoal: _openGoal,
            onShowingChanged: widget.onHoverShowingChanged,
          ),
        );
      }
    } else if (crumbText == null) {
      child = FadeShimmer(
        width: 50,
        height: widget.style?.fontSize ?? 14,
        baseColor: emphasizedLightBackground,
        highlightColor: Color.lerp(lightBackground, Colors.white, 0.5)!,
      );
    } else {
      child = MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          child: Text(
            crumbText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            softWrap: false,
            style: widget.style != null
                ? widget.style!.copyWith(decoration: TextDecoration.underline)
                : TextStyle(decoration: TextDecoration.underline),
          ),
          onTap: widget.allowTapping ? _openGoal : null,
        ),
      );
      // A crumb that can't be tapped labels something else (a search
      // result), so it doesn't offer its goal's hover either.
      final hoverBuilder =
          GoalWidgetsContext.of(context).breadcrumbHoverBuilder;
      if (hoverBuilder != null && widget.allowTapping) {
        child = hoverBuilder(
          context,
          BreadcrumbHoverRequest(
            path: widget.path,
            child: child,
            onOpenGoal: _openGoal,
            onShowingChanged: widget.onHoverShowingChanged,
          ),
        );
      }
    }

    if (widget.maxWidth == null) return child;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: widget.maxWidth!),
      child: child,
    );
  }
}

class PathBreadcrumb extends StatefulWidget {
  static const defaultMaxWidth = 560.0;

  final GoalPath renderedPath;
  final GoalPath contextPath;
  final TextStyle? style;
  final VoidCallback? onRemove;
  final bool allowTappingCrumbs;
  final CrumbAbbreviationStrategy abbreviationStrategy;
  final double? maxWidth;
  final PathOmissionStrategy omissionStrategy;

  /// Whether the crumbs drawn on the path edit their goal's name in place
  /// (glass_goals#512). Crumbs listed in the `…` popup still open their goal.
  final bool editableCrumbs;

  /// Told when an [editableCrumbs] crumb starts and stops being edited.
  final ValueChanged<bool>? onCrumbEditingChanged;

  /// What a Ctrl/Cmd-click on an [editableCrumbs] crumb does.
  final VoidCallback? onCrumbModifierTap;

  /// The row this path draws, so `>` at the start of its first or last crumb
  /// sets the path the row shows (glass_goals#505); see
  /// [Breadcrumb.displayedPathRowPath].
  final GoalPath? displayedPathRowPath;

  const PathBreadcrumb({
    super.key,
    required this.renderedPath,
    this.style,
    this.contextPath = const GoalPath([]),
    this.onRemove,
    this.allowTappingCrumbs = true,
    this.abbreviationStrategy = CrumbAbbreviationStrategy.none,
    this.maxWidth = defaultMaxWidth,
    this.omissionStrategy = PathOmissionStrategy.start,
    this.editableCrumbs = false,
    this.onCrumbEditingChanged,
    this.onCrumbModifierTap,
    this.displayedPathRowPath,
  });

  @override
  State<PathBreadcrumb> createState() => _PathBreadcrumbState();
}

class _PathBreadcrumbState extends State<PathBreadcrumb> {
  static const _maxBreadcrumbWidth = PathBreadcrumb.defaultMaxWidth;
  static const _rightEdgePadding = 8.0;
  static const _chevronWidth = 24.0;
  static const _omissionWidth = 20.0;
  static const _removeButtonWidth = 18.0;

  bool _hovered = false;
  WatchedGoalSet? _watch;
  StreamSubscription? _watchSub;

  /// What the path drew last while no crumb was edited: crumbs by index,
  /// omissions (`omitted` set) and chevrons (neither set).
  List<({int? crumb, List<int>? omitted})>? _lastPlan;

  /// The crumb being edited and its draft. While one is, the path keeps the
  /// crumbs it showed and gives the draft its width, so the crumb does not
  /// move or fold into the `…` as it grows.
  int? _editingIndex;
  String? _editingDraft;

  void _onCrumbEditingChanged(int index, String? draft) {
    // A crumb whose save finished after another crumb started editing must
    // not end the other crumb's edit.
    if (draft == null && _editingIndex != index) return;
    final wasEditing = _editingIndex != null;
    setState(() {
      _editingIndex = draft == null ? null : index;
      _editingDraft = draft;
    });
    if (wasEditing != (draft != null)) {
      widget.onCrumbEditingChanged?.call(draft != null);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_watch != null) return;
    final syncClient = GoalWidgetsContext.of(context).syncClient;
    _watch = syncClient.watchGoals(widget.renderedPath);
    _watchSub = _watch!.stream
        .throttleTime(const Duration(milliseconds: 16), trailing: true)
        .listen((_) {
      if (!mounted) return;
      setState(() {});
    });
  }

  @override
  void didUpdateWidget(PathBreadcrumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.renderedPath != widget.renderedPath) {
      _watch?.setIds(widget.renderedPath);
    }
  }

  @override
  void dispose() {
    _watchSub?.cancel();
    _watch?.dispose();
    super.dispose();
  }

  List<double> _naturalCrumbWidths(BuildContext context) {
    final goalMap =
        GoalWidgetsContext.of(context).syncClient.stateSubject.value;
    final defaultStyle = DefaultTextStyle.of(context).style;
    final crumbStyle = defaultStyle.merge((widget.style ?? const TextStyle())
        .copyWith(decoration: TextDecoration.underline));
    return List.generate(widget.renderedPath.length, (index) {
      final shouldAbbreviate = switch (widget.abbreviationStrategy) {
        CrumbAbbreviationStrategy.none => false,
        CrumbAbbreviationStrategy.show_last =>
          index != widget.renderedPath.length - 1,
        CrumbAbbreviationStrategy.all => true,
      };
      final text = shouldAbbreviate
          ? _doAbbreviation(goalMap[widget.renderedPath[index]]?.text)
          : goalMap[widget.renderedPath[index]]?.text;
      if (text == null) return 50.0;
      final painter = TextPainter(
        text: TextSpan(text: text, style: crumbStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      return painter.width;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final goalsTheme = theme.extension<GoalsTheme>();
    double uiUnit([double numUnits = 1]) =>
        (goalsTheme?.uiUnit ?? 4.0) * numUnits;
    final palePinkColor = Colors.pink.shade50;
    final deepRedColor = Colors.red.shade900;
    final visibleRemoveColor = theme.iconTheme.color ?? Colors.black54;

    final content = Padding(
      padding: const EdgeInsets.only(right: _rightEdgePadding),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final availableWidth = constraints.hasBoundedWidth
                ? constraints.maxWidth
                : (widget.maxWidth ?? _maxBreadcrumbWidth);
            final removeWidth = widget.onRemove == null
                ? 0.0
                : uiUnit(2) + _removeButtonWidth;
            final pathLength = widget.renderedPath.length;
            final availableCrumbWidth =
                (availableWidth - removeWidth).clamp(0.0, availableWidth);
            final naturalWidths = _naturalCrumbWidths(context);
            final allCrumbsWidth = naturalWidths.fold<double>(
                  0.0,
                  (sum, width) => sum + width,
                ) +
                (pathLength - 1) * _chevronWidth;
            final widgets = <Widget>[];
            final plan = <({int? crumb, List<int>? omitted})>[];
            final editingIndex = _editingIndex;
            final frozenPlan = editingIndex != null &&
                    _lastPlan != null &&
                    _lastPlan!.every((slot) =>
                        (slot.crumb ?? 0) < pathLength &&
                        (slot.omitted ?? const []).every((i) => i < pathLength))
                ? _lastPlan
                : null;

            void addBreadcrumb(int index, double maxWidth) {
              plan.add((crumb: index, omitted: null));
              final shouldAbbreviate = switch (widget.abbreviationStrategy) {
                CrumbAbbreviationStrategy.none => false,
                CrumbAbbreviationStrategy.show_last =>
                  index != pathLength - 1,
                CrumbAbbreviationStrategy.all => true,
              };
              widgets.add(Breadcrumb(
                key: ValueKey('crumb-$index'),
                style: widget.style,
                maxWidth: maxWidth,
                path: GoalPath([
                  ...widget.contextPath,
                  ...widget.renderedPath.sublist(0, index + 1),
                ]),
                allowTapping: widget.allowTappingCrumbs,
                abbreviateGoalName: shouldAbbreviate,
                editable: widget.editableCrumbs,
                onEditingChanged: widget.editableCrumbs
                    ? (draft) => _onCrumbEditingChanged(index, draft)
                    : null,
                onModifierTap: widget.onCrumbModifierTap,
                displayedPathRowPath: widget.editableCrumbs &&
                        (index == 0 || index == pathLength - 1)
                    ? widget.displayedPathRowPath
                    : null,
              ));
            }

            void addOmission(List<int> omittedIndices) {
              plan.add((crumb: null, omitted: omittedIndices));
              if (omittedIndices.isEmpty) {
                widgets.add(const SizedBox(
                  width: _omissionWidth,
                  child: Text('…', maxLines: 1),
                ));
                return;
              }
              widgets.add(_OmittedBreadcrumbsEllipsis(
                key: const ValueKey('omitted-breadcrumbs-ellipsis'),
                omittedIndices: omittedIndices,
                contextPath: widget.contextPath,
                renderedPath: widget.renderedPath,
                allowTappingCrumbs: widget.allowTappingCrumbs,
                style: widget.style,
              ));
            }

            void addChevron() {
              plan.add((crumb: null, omitted: null));
              widgets.add(const Icon(Icons.chevron_right));
            }

            if (frozenPlan != null) {
              // A crumb is being edited: draw the same crumbs, with the
              // edited one as wide as its draft (as far as the row allows)
              // and the last crumb taking what is left.
              final visible = [
                for (final slot in frozenPlan)
                  if (slot.crumb != null) slot.crumb!,
              ];
              final chevrons = frozenPlan
                  .where((slot) => slot.crumb == null && slot.omitted == null)
                  .length;
              final omissions =
                  frozenPlan.where((slot) => slot.omitted != null).length;
              final overhead =
                  chevrons * _chevronWidth + omissions * _omissionWidth;
              final last = visible.last;
              final others = visible
                  .where((i) => i != last && i != editingIndex)
                  .fold<double>(0.0, (sum, i) => sum + naturalWidths[i]);
              final draftPainter = TextPainter(
                text: TextSpan(
                  text: _editingDraft ?? '',
                  style: DefaultTextStyle.of(context).style.merge(widget.style),
                ),
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
                maxLines: 1,
              )..layout();
              final draftWidth = draftPainter.width.ceilToDouble();
              draftPainter.dispose();
              var editedWidth = 0.0;
              if (editingIndex != last) {
                final leafMin = math.min(naturalWidths[last], 48.0);
                editedWidth = math.min(
                    draftWidth,
                    math.max(0.0,
                        availableCrumbWidth - overhead - others - leafMin));
              }
              final leafWidth = math.max(0.0,
                  availableCrumbWidth - overhead - others - editedWidth);
              for (final slot in frozenPlan) {
                if (slot.crumb case final index?) {
                  addBreadcrumb(
                    index,
                    index == last
                        ? leafWidth
                        : index == editingIndex
                            ? editedWidth
                            : naturalWidths[index],
                  );
                } else if (slot.omitted case final omitted?) {
                  addOmission(omitted);
                } else {
                  addChevron();
                }
              }
            } else if (pathLength == 0) {
              // No crumbs to display.
            } else if (pathLength == 1) {
              addBreadcrumb(0, availableCrumbWidth);
            } else if (allCrumbsWidth <= availableCrumbWidth) {
              // Full path fits within available width.
              for (var i = 0; i < pathLength; i++) {
                addBreadcrumb(i, naturalWidths[i]);
                if (i != pathLength - 1) {
                  addChevron();
                }
              }
            } else if (widget.omissionStrategy == PathOmissionStrategy.middle) {
              if (pathLength == 2) {
                // Two-crumb path: no inner crumbs exist between index 0 and 1.
                final prefixOverhead = naturalWidths[0] + _chevronWidth;
                if (availableCrumbWidth > prefixOverhead) {
                  addBreadcrumb(0, naturalWidths[0]);
                  addChevron();
                  addBreadcrumb(1, availableCrumbWidth - prefixOverhead);
                } else {
                  final startOverhead = _omissionWidth + _chevronWidth;
                  if (availableCrumbWidth > startOverhead) {
                    addOmission(const [0]);
                    addChevron();
                    addBreadcrumb(1, availableCrumbWidth - startOverhead);
                  } else {
                    addBreadcrumb(1, availableCrumbWidth);
                  }
                }
              } else {
                // Middle omission: keep index 0 and index pathLength - 1, place `…` in middle.
                final middleOverhead =
                    naturalWidths[0] + 2 * _chevronWidth + _omissionWidth;
                if (availableCrumbWidth > middleOverhead) {
                  var prefixEnd = 0;
                  var suffixStart = pathLength - 1;
                  var visibleWidth = naturalWidths[0] +
                      naturalWidths.last +
                      2 * _chevronWidth +
                      _omissionWidth;

                  while (prefixEnd < suffixStart - 1) {
                    final suffixCandidate = suffixStart - 1;
                    final suffixCandidateWidth = visibleWidth +
                        _chevronWidth +
                        naturalWidths[suffixCandidate];
                    if (suffixCandidateWidth <= availableCrumbWidth) {
                      suffixStart = suffixCandidate;
                      visibleWidth = suffixCandidateWidth;
                      if (prefixEnd < suffixStart - 1) {
                        final prefixCandidate = prefixEnd + 1;
                        final prefixCandidateWidth = visibleWidth +
                            _chevronWidth +
                            naturalWidths[prefixCandidate];
                        if (prefixCandidateWidth <= availableCrumbWidth) {
                          prefixEnd = prefixCandidate;
                          visibleWidth = prefixCandidateWidth;
                          continue;
                        }
                      }
                    } else {
                      final prefixCandidate = prefixEnd + 1;
                      final prefixCandidateWidth = visibleWidth +
                          _chevronWidth +
                          naturalWidths[prefixCandidate];
                      if (prefixCandidateWidth <= availableCrumbWidth) {
                        prefixEnd = prefixCandidate;
                        visibleWidth = prefixCandidateWidth;
                        continue;
                      }
                      break;
                    }
                  }

                  final separatorCount =
                      (prefixEnd + 1) + (pathLength - suffixStart);
                  final displayedCrumbWidth = (availableCrumbWidth -
                          (separatorCount * _chevronWidth) -
                          _omissionWidth)
                      .clamp(0.0, availableCrumbWidth);

                  final earlierVisibleWidths = naturalWidths
                          .sublist(0, prefixEnd + 1)
                          .fold<double>(0.0, (s, w) => s + w) +
                      naturalWidths
                          .sublist(suffixStart, pathLength - 1)
                          .fold<double>(0.0, (s, w) => s + w);

                  final leafWidth = (displayedCrumbWidth - earlierVisibleWidths)
                      .clamp(0.0, displayedCrumbWidth);

                  for (var i = 0; i <= prefixEnd; i++) {
                    addBreadcrumb(i, naturalWidths[i]);
                    addChevron();
                  }

                  addOmission([
                    for (var i = prefixEnd + 1; i < suffixStart; i++) i,
                  ]);
                  addChevron();

                  for (var i = suffixStart; i < pathLength; i++) {
                    final isLast = i == pathLength - 1;
                    addBreadcrumb(i, isLast ? leafWidth : naturalWidths[i]);
                    if (!isLast) {
                      addChevron();
                    }
                  }
                } else {
                  // Ultra-narrow fallback where index 0 + chevrons + omission leaves no room for leaf.
                  final startOverhead = _omissionWidth + _chevronWidth;
                  if (availableCrumbWidth > startOverhead) {
                    addOmission([
                      for (var i = 0; i < pathLength - 1; i++) i,
                    ]);
                    addChevron();
                    addBreadcrumb(
                        pathLength - 1, availableCrumbWidth - startOverhead);
                  } else {
                    addBreadcrumb(pathLength - 1, availableCrumbWidth);
                  }
                }
              }
            } else {
              // Start omission (PathOmissionStrategy.start)
              var firstVisible = pathLength - 1;
              var visibleWidth =
                  _omissionWidth + _chevronWidth + naturalWidths.last;
              for (var index = pathLength - 2; index >= 0; index--) {
                final candidateWidth =
                    visibleWidth + _chevronWidth + naturalWidths[index];
                if (candidateWidth > availableCrumbWidth) break;
                firstVisible = index;
                visibleWidth = candidateWidth;
              }
              final targetVisible = pathLength - firstVisible;
              final hasOmission = firstVisible > 0 &&
                  availableCrumbWidth >= (_omissionWidth + _chevronWidth);
              final separatorCount =
                  (targetVisible - 1) + (hasOmission ? 1 : 0);
              final displayedCrumbWidth = (availableCrumbWidth -
                      (separatorCount * _chevronWidth) -
                      (hasOmission ? _omissionWidth : 0.0))
                  .clamp(0.0, availableCrumbWidth);

              if (hasOmission) {
                addOmission([
                  for (var i = 0; i < firstVisible; i++) i,
                ]);
                addChevron();
              }

              for (var i = firstVisible; i < pathLength; i++) {
                final isNearestVisibleCrumb = i == pathLength - 1;
                final earlierVisibleWidths = naturalWidths
                    .sublist(firstVisible, i)
                    .fold<double>(0.0, (sum, width) => sum + width);
                final crumbWidth = isNearestVisibleCrumb
                    ? (displayedCrumbWidth - earlierVisibleWidths)
                        .clamp(0.0, displayedCrumbWidth)
                    : naturalWidths[i];
                addBreadcrumb(i, crumbWidth);
                if (i != pathLength - 1) {
                  addChevron();
                }
              }
            }

            if (widget.onRemove != null) {
              widgets.add(SizedBox(width: uiUnit(2)));
              widgets.add(Ink(
                decoration: ShapeDecoration(
                  color: _hovered ? palePinkColor : Colors.transparent,
                  shape: CircleBorder(),
                ),
                child: SizedBox(
                  width: _removeButtonWidth,
                  height: _removeButtonWidth,
                  child: IconButton(
                    color: _hovered ? deepRedColor : visibleRemoveColor,
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.close, size: 16.0),
                    onPressed: widget.onRemove,
                  ),
                ),
              ));
            }

            if (frozenPlan == null) _lastPlan = plan;
            return Row(mainAxisSize: MainAxisSize.min, children: widgets);
          },
        ),
      ),
    );

    if (widget.maxWidth != null) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.maxWidth!),
        child: content,
      );
    }
    return content;
  }
}

class _OmittedBreadcrumbsEllipsis extends StatefulWidget {
  final List<int> omittedIndices;
  final GoalPath contextPath;
  final GoalPath renderedPath;
  final bool allowTappingCrumbs;
  final TextStyle? style;

  const _OmittedBreadcrumbsEllipsis({
    super.key,
    required this.omittedIndices,
    required this.contextPath,
    required this.renderedPath,
    required this.allowTappingCrumbs,
    this.style,
  });

  @override
  State<_OmittedBreadcrumbsEllipsis> createState() =>
      _OmittedBreadcrumbsEllipsisState();
}

class _OmittedBreadcrumbsEllipsisState
    extends State<_OmittedBreadcrumbsEllipsis> {
  static const _hoverShowDelay = Duration(milliseconds: 150);
  static const _hoverDismissGrace = Duration(milliseconds: 180);
  static const _maxPopoverWidth = 360.0;

  final _layerLink = LayerLink();
  final _overlayController = OverlayPortalController();
  Timer? _showTimer;
  Timer? _hideTimer;
  bool _targetHovered = false;
  bool _popoverHovered = false;

  /// Listed crumbs whose hover (#404) shows. A hover draws outside this
  /// popover, so the pointer resting in one has left the popover; it stays
  /// open until every hover it opened has gone.
  final _showingHovers = <int>{};

  @override
  void didUpdateWidget(_OmittedBreadcrumbsEllipsis oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.omittedIndices.isEmpty) {
      _showTimer?.cancel();
      _hideTimer?.cancel();
      _popoverHovered = false;
      _showingHovers.clear();
      if (_overlayController.isShowing) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              widget.omittedIndices.isEmpty &&
              _overlayController.isShowing) {
            _overlayController.hide();
          }
        });
      }
    }
  }

  @override
  void dispose() {
    _showTimer?.cancel();
    _hideTimer?.cancel();
    super.dispose();
  }

  void _onTargetEnter() {
    _targetHovered = true;
    _hideTimer?.cancel();
    if (_overlayController.isShowing || (_showTimer?.isActive ?? false)) {
      return;
    }
    _showTimer = Timer(_hoverShowDelay, () {
      if (!mounted || !_targetHovered || widget.omittedIndices.isEmpty) return;
      _overlayController.show();
    });
  }

  void _onTargetExit() {
    _targetHovered = false;
    _showTimer?.cancel();
    _scheduleHide();
  }

  void _onPopoverEnter() {
    _popoverHovered = true;
    _hideTimer?.cancel();
  }

  void _onPopoverExit() {
    _popoverHovered = false;
    _scheduleHide();
  }

  void _onCrumbHoverShowingChanged(int index, bool showing) {
    if (showing) {
      _showingHovers.add(index);
      _hideTimer?.cancel();
    } else if (_showingHovers.remove(index)) {
      _scheduleHide();
    }
  }

  bool get _held =>
      _targetHovered || _popoverHovered || _showingHovers.isNotEmpty;

  void _scheduleHide() {
    if (_held) return;
    _hideTimer?.cancel();
    _hideTimer = Timer(_hoverDismissGrace, () {
      if (!mounted || _held) return;
      _dismissPopover();
    });
  }

  void _dismissPopover() {
    _showTimer?.cancel();
    _hideTimer?.cancel();
    _popoverHovered = false;
    _showingHovers.clear();
    if (mounted && _overlayController.isShowing) {
      _overlayController.hide();
    }
  }

  Widget _buildPopover(BuildContext context) {
    if (widget.omittedIndices.isEmpty) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.topLeft,
      child: CompositedTransformFollower(
        link: _layerLink,
        showWhenUnlinked: false,
        targetAnchor: Alignment.bottomLeft,
        followerAnchor: Alignment.topLeft,
        child: MouseRegion(
          onEnter: (_) => _onPopoverEnter(),
          onExit: (_) => _onPopoverExit(),
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _maxPopoverWidth),
              child: Material(
                color: theme.colorScheme.surface,
                elevation: 6,
                shadowColor: Colors.black26,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                  side: BorderSide(color: theme.dividerColor),
                ),
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < widget.omittedIndices.length; i++)
                        Padding(
                          padding: EdgeInsets.only(top: i == 0 ? 0 : 4),
                          child: Breadcrumb(
                            path: GoalPath([
                              ...widget.contextPath,
                              ...widget.renderedPath.sublist(
                                0,
                                widget.omittedIndices[i] + 1,
                              ),
                            ]),
                            allowTapping: widget.allowTappingCrumbs,
                            abbreviateGoalName: false,
                            style: widget.style,
                            onTap: _dismissPopover,
                            onHoverShowingChanged: (showing) =>
                                _onCrumbHoverShowingChanged(
                                    widget.omittedIndices[i], showing),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      link: _layerLink,
      child: OverlayPortal(
        controller: _overlayController,
        overlayChildBuilder: _buildPopover,
        child: MouseRegion(
          onEnter: (_) => _onTargetEnter(),
          onExit: (_) => _onTargetExit(),
          child: const SizedBox(
            width: _PathBreadcrumbState._omissionWidth,
            child: Text('…', maxLines: 1),
          ),
        ),
      ),
    );
  }
}

class ParentBreadcrumb extends StatefulWidget {
  final GoalPath path;
  final VoidCallback? onRemove;
  const ParentBreadcrumb({
    super.key,
    required this.path,
    this.onRemove,
  });

  @override
  State<ParentBreadcrumb> createState() => _ParentBreadcrumbState();
}

class _ParentBreadcrumbState extends State<ParentBreadcrumb> {
  /// Pins the chain `[widget.path.goalId, parent, grandparent, ...]` up to
  /// the first anchor. The watched set grows as each parent loads, since we
  /// can't know the chain length without reading the goals.
  WatchedGoalSet? _watch;
  StreamSubscription? _watchSub;
  SyncClient? _syncClient;

  /// Reads the live [stateSubject] rather than tracking the throttled stream
  /// in a field. The watch still pins the chain and drives rebuilds; this
  /// getter avoids the lag window between an emission landing and the next
  /// build that would otherwise render a stale chain.
  Map<String, Goal> get _goalMap =>
      GoalWidgetsContext.of(context).syncClient.stateSubject.value;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_watch != null) return;
    _syncClient = GoalWidgetsContext.of(context).syncClient;
    _watch = _syncClient!.watchGoals(_computeChainIds(_goalMap));
    _watchSub = _watch!.stream
        .throttleTime(const Duration(milliseconds: 16), trailing: true)
        .listen((_) {
      if (!mounted) return;
      setState(() {});
      // Each emission may expose a new parent — re-walk the chain using the
      // fresh live state and extend the watched set if needed.
      _watch?.setIds(_computeChainIds(_goalMap));
    });
  }

  @override
  void didUpdateWidget(ParentBreadcrumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path.goalId != widget.path.goalId) {
      _watch?.setIds(_computeChainIds(_goalMap));
    }
  }

  @override
  void dispose() {
    _watchSub?.cancel();
    _watch?.dispose();
    super.dispose();
  }

  /// Walks up `superGoalIds.firstOrNull` from [widget.path.goalId] using the
  /// loaded entries in [goalMap]. Stops at the first anchor, the first
  /// missing ancestor, or a cycle. Includes the start id so [Breadcrumb]
  /// can render the leaf even before any parent has loaded.
  Set<String> _computeChainIds(Map<String, Goal> goalMap) {
    final ids = <String>{widget.path.goalId};
    Goal? curGoal = goalMap[widget.path.goalId];
    while (curGoal != null) {
      if (isAnchor(curGoal) != null) break;
      final parentId = curGoal.superGoalIds.firstOrNull;
      if (parentId == null || ids.contains(parentId)) break;
      ids.add(parentId);
      curGoal = goalMap[parentId];
    }
    return ids;
  }

  @override
  Widget build(BuildContext context) {
    Goal? curGoal = _goalMap[widget.path.goalId];
    GoalPath parentPath = widget.path.parentPath;
    final renderedPath = <String>[];
    final visited = <String>{};

    while (curGoal != null && visited.add(curGoal.id)) {
      renderedPath.add(curGoal.id);

      if (isAnchor(curGoal) != null) {
        break;
      }
      curGoal = _goalMap[curGoal.superGoalIds.firstOrNull];
    }

    return PathBreadcrumb(
      renderedPath: GoalPath(renderedPath.reversed.toList()),
      contextPath: parentPath,
      onRemove: widget.onRemove,
      abbreviationStrategy: CrumbAbbreviationStrategy.show_last,
    );
  }
}
