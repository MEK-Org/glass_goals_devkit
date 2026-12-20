import 'dart:async' show StreamSubscription;

import 'package:material_ui/material_ui.dart' show Colors, Icons, Material, Theme;
import 'package:flutter/painting.dart'
    show EdgeInsets, EdgeInsetsGeometry, TextStyle;
import 'package:flutter/services.dart' show SystemMouseCursors, TextSelection;
import 'package:rxdart/rxdart.dart' show BehaviorSubject;
import 'package:super_editor/super_editor.dart'
    show AttributedText, AttributedTextEditingController;

import 'goal_name_field.dart';
import 'package:flutter/widgets.dart'
    show
        Actions,
        Align,
        Alignment,
        Clip,
        CompositedTransformFollower,
        CompositedTransformTarget,
        LayerLink,
        Offset,
        OverlayPortal,
        OverlayPortalController,
        TapRegion,
        BuildContext,
        CallbackAction,
        Center,
        Column,
        CrossAxisAlignment,
        FocusNode,
        FocusManager,
        FocusScopeNode,
        GestureDetector,
        Icon,
        MouseRegion,
        Padding,
        Row,
        KeyedSubtree,
        SizedBox,
        Text,
        Widget,
        WidgetsBinding,
        ValueKey,
        StatefulWidget,
        State,
        Expanded;
import 'package:goals_core/model.dart';
import 'package:goals_ui_core/core.dart';

import 'flattened_goal_tree.dart' show getChildIndexPathPart, parseChildIndexPathPart;

class AddSubgoalItemWidget extends StatefulWidget {
  final GoalPath path;
  final EdgeInsetsGeometry padding;
  final GoalPath? prevSiblingPath;
  final GoalPath? nextSiblingPath;

  /// Claim a synchronously created goal and return the slot following it.
  final int? Function(String goalId)? onAdd;

  const AddSubgoalItemWidget({
    super.key,
    required this.path,
    this.padding = const EdgeInsets.all(0),
    this.prevSiblingPath,
    this.nextSiblingPath,
    this.onAdd,
  });

  @override
  State<AddSubgoalItemWidget> createState() => _AddSubgoalItemWidgetState();
}

class _AddSubgoalItemWidgetState extends State<AddSubgoalItemWidget> {
  final AttributedTextEditingController _textController =
      AttributedTextEditingController();

  /// The draft as last seen, so a caret move is not counted as an edit.
  String _draftText = '';

  String get _draft => _textController.text.toPlainText();

  void _setDraft(String text) {
    _draftText = text;
    if (!text.startsWith('#')) _searchDismissed = false;
    _textController.updateTextAndSelection(
      text: AttributedText(text),
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _draftListener() {
    final text = _draft;
    if (text == _draftText) return;
    _draftText = text;
    _draftRevision++;
    _syncSearch();
  }

  /// What `#` opens: a list of existing goals under the field
  /// (glass_goals#505). The draft after the `#` is the search.
  final BehaviorSubject<String> _searchQuery = BehaviorSubject.seeded('');
  final FocusNode _searchFocusNode = FocusNode();
  final OverlayPortalController _searchOverlay = OverlayPortalController();
  final LayerLink _fieldLink = LayerLink();

  /// Escape closed the list for this draft; it stays closed until the `#`
  /// is deleted.
  bool _searchDismissed = false;
  AddGoalSearchBuilder? _searchBuilder;

  /// Only a row under a goal can add an existing one: the relationship to
  /// that goal is what the pick writes.
  bool get _canSearch =>
      _searchBuilder != null &&
      widget.path.parentPath.trailingGoalPath.isNotEmpty;

  bool get _searching => _searchOverlay.isShowing;

  void _syncSearch() {
    final text = _draft;
    if (!text.startsWith('#')) _searchDismissed = false;
    final wanted = _editing &&
        _canSearch &&
        text.startsWith('#') &&
        !_searchDismissed;
    if (!wanted) {
      _closeSearch();
      return;
    }
    final query = text.substring(1).trim();
    if (_searchQuery.value != query) _searchQuery.add(query);
    if (_searching) return;
    _searchOverlay.show();
    // The list takes the keys once it is in the tree; typing still reaches
    // the field, its focus parent.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _searching && _focusNode.hasFocus) {
        _searchFocusNode.requestFocus();
      }
    });
  }

  void _closeSearch() {
    if (!_searching) return;
    _searchOverlay.hide();
    if (_searchFocusNode.hasFocus) _focusNode.requestFocus();
  }

  void _dismissSearch() {
    _searchDismissed = true;
    _closeSearch();
  }

  void _onSearchPicked() {
    _draftRevision++;
    _setDraft('');
    _closeSearch();
  }

  Widget _buildSearch(BuildContext context) {
    final builder = _searchBuilder;
    if (builder == null) return const SizedBox.shrink();
    return CompositedTransformFollower(
      link: _fieldLink,
      showWhenUnlinked: false,
      targetAnchor: Alignment.bottomLeft,
      followerAnchor: Alignment.topLeft,
      offset: const Offset(0, 4),
      child: Align(
        alignment: Alignment.topLeft,
        child: TapRegion(
          groupId: this,
          child: Material(
            elevation: 5,
            clipBehavior: Clip.hardEdge,
            // The size of the document `#` list.
            child: SizedBox(
              width: 400,
              height: 100,
              child: builder(
                context,
                AddGoalSearchRequest(
                  parentPath: widget.path.parentPath,
                  pathBefore: widget.prevSiblingPath,
                  pathAfter: widget.nextSiblingPath,
                  query: _searchQuery,
                  fieldFocusNode: _focusNode,
                  popupFocusNode: _searchFocusNode,
                  onPicked: _onSearchPicked,
                  onClose: _dismissSearch,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
  bool _editing = false;
  int _draftRevision = 0;
  int _focusRevision = 0;
  int _pendingSubmissions = 0;
  final Map<String, _PendingGoal> _pendingGoals = {};
  PendingGoalRegistry? _pendingGoalRegistry;
  bool _hasMouse = hasMouseProvider.value;
  final FocusNode _focusNode = FocusNode();
  final List<StreamSubscription> _subscriptions = [];

  @override
  void initState() {
    super.initState();
    this._focusNode.addListener(this._focusListener);
    _textController.addListener(_draftListener);
    _subscriptions.add(
      hasMouseProvider.stream.listen((hasMouse) {
        if (!mounted || hasMouse == _hasMouse) {
          return;
        }
        setState(() {
          _hasMouse = hasMouse;
        });
      }),
    );
    _subscriptions.add(textFocusProvider.stream.listen(_onTextFocusChanged));

    if (pathsMatch(textFocusProvider.value, this.widget.path)) {
      _startEditing();
    }
  }

  _focusListener() {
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
  void didUpdateWidget(AddSubgoalItemWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!pathsMatch(oldWidget.path, widget.path)) {
      _clearPendingGoals();
      _draftRevision++;
      _focusRevision++;
      _textController.clear();
      _closeSearch();
      _editing = false;
      if (pathsMatch(textFocusProvider.value, widget.path)) _startEditing();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final widgetsContext = GoalWidgetsContext.maybeOf(context);
    _pendingGoalRegistry = widgetsContext?.pendingGoalRegistry;
    _searchBuilder = widgetsContext?.addGoalSearchBuilder;
  }

  Iterable<_PendingGoal> get _visiblePendingGoals {
    final registry = _pendingGoalRegistry;
    if (registry == null) return _pendingGoals.values;
    final rendered = _pendingGoals.keys
        .where(registry.isRendered)
        .toList(growable: false);
    if (rendered.isEmpty) return _pendingGoals.values;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() {
        for (final id in rendered) {
          _pendingGoals.remove(id);
        }
      });
      for (final id in rendered) {
        registry.forget(id);
      }
    });
    return _pendingGoals.entries
        .where((entry) => !registry.isRendered(entry.key))
        .map((entry) => entry.value);
  }

  void _clearPendingGoals() {
    final registry = _pendingGoalRegistry;
    for (final id in _pendingGoals.keys) {
      registry?.forget(id);
    }
    _pendingGoals.clear();
  }

  void _removePendingGoal(String id) {
    final removed = _pendingGoals.remove(id);
    _pendingGoalRegistry?.forget(id);
    if (removed != null && mounted) setState(() {});
  }

  void _retirePendingGoalAfterTreePass(String id) {
    final registry = _pendingGoalRegistry;
    if (registry == null) {
      _removePendingGoal(id);
      return;
    }
    registry.beginRetirement(id, () => _removePendingGoal(id));
  }

  /// Switches the row into editing mode and focuses the text field *after*
  /// it has been inserted into the tree. Requesting focus in the same turn we
  /// flip `_editing` to true (which is what we used to do) requests focus on a
  /// node that isn't attached to a `TextField` yet — on web the platform
  /// text-input connection isn't established in time, so the first typed
  /// character is dropped. Deferring the focus request to the post-frame
  /// callback guarantees the field is mounted and its input connection is
  /// open before any keystroke arrives.
  void _startEditing() {
    if (_editing) {
      if (!_focusNode.hasFocus) {
        _focusNode.requestFocus();
      }
      return;
    }
    if (mounted) {
      setState(() => _editing = true);
    } else {
      _editing = true;
    }
    final path = widget.path;
    final revision = _draftRevision;
    final focusRevision = _focusRevision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !pathsMatch(widget.path, path) ||
          !pathsMatch(textFocusProvider.value, path) ||
          revision != _draftRevision ||
          focusRevision != _focusRevision)
        return;
      _focusNode.requestFocus();
      _textController.selection =
          TextSelection.collapsed(offset: _textController.text.length);
    });
  }

  void dispose() {
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _clearPendingGoals();
    _searchQuery.close();
    _searchFocusNode.dispose();
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onTextFocusChanged(GoalPath? newValue) {
    if (pathsMatch(widget.path, newValue)) {
      if (!_editing || !_focusNode.hasFocus) {
        _startEditing();
      }
    } else {
      _focusRevision++;
      _closeSearch();
      if (_editing && mounted) {
        setState(() {
          _editing = false;
        });
      }
    }
  }

  _cancelEditing() {
    _draftRevision++;
    _setDraft('');
    textFocusProvider.add(null);
  }

  Future<void> _addGoal() async {
    // A repeated Enter/click-away must not submit the consumed buffer again.
    if (_pendingSubmissions > 0 && _draft.isEmpty) return;
    final path = widget.path;
    final draft = _draft;
    final revision = ++_draftRevision;
    final focusRevision = _focusRevision;
    final submission = GoalActionsContext.of(context).onAddGoal(
      path.parentPath,
      draft,
      pathBefore: widget.prevSiblingPath,
      pathAfter: widget.nextSiblingPath,
    );
    _pendingSubmissions++;
    // A stream echo may insert the new goal before the callback completes.
    // This reusable row now owns the NEXT draft, not the submitted one.
    _setDraft('');
    int? nextIndex;
    if (_pendingGoalRegistry != null) {
      _pendingGoalRegistry!.register(submission.goalId);
      nextIndex = widget.onAdd?.call(submission.goalId);
      setState(() {
        _pendingGoals[submission.goalId] =
            _PendingGoal(id: submission.goalId, text: draft);
      });
    }
    try {
      await submission.completion;
      // Ask the trees for a post-success pass. A rendered row hands off
      // without a blank frame; a goal no tree renders or is still loading
      // retires its row once those passes prove the absence.
      _retirePendingGoalAfterTreePass(submission.goalId);
      if (!mounted ||
          !pathsMatch(widget.path, path) ||
          _draftRevision != revision ||
          _focusRevision != focusRevision ||
          !_editing ||
          !pathsMatch(textFocusProvider.value, path))
        return;
      // Focus/selection handoff still waits for the mutation contract. Only
      // the submitting row can tell whether the user has started another draft.
      final index = parseChildIndexPathPart(path.goalId);
      if (index != null && index != -1) {
        textFocusProvider.add(
          GoalPath([
            ...path.parentPath,
            getChildIndexPathPart(nextIndex ?? index + 1),
          ]),
        );
      }
    } catch (_) {
      _removePendingGoal(submission.goalId);
      if (mounted &&
          pathsMatch(widget.path, path) &&
          _draftRevision == revision &&
          _draft.isEmpty) {
        _setDraft(draft);
      }
      rethrow;
    } finally {
      _pendingSubmissions--;
    }
  }

  @override
  Widget build(BuildContext context) {
    final goalsTheme = Theme.of(context).extension<GoalsTheme>();
    final theme = Theme.of(context);
    return Actions(
      actions: {
        CancelIntent: CallbackAction<CancelIntent>(
          onInvoke: (_) {
            this._cancelEditing();
          },
        ),
        AcceptIntent: CallbackAction<AcceptIntent>(
          onInvoke: (_) {
            this._addGoal();
          },
        ),
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Padding(
          padding: this.widget.padding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final pending in _visiblePendingGoals)
                KeyedSubtree(
                  key: ValueKey('pending-goal-${pending.id}'),
                  child: Row(
                    children: [
                      SizedBox(
                        width: (goalsTheme?.uiUnit ?? 4) * 10,
                        height:
                            (goalsTheme?.uiUnit ?? 4) * (_hasMouse ? 8 : 12),
                        child: const Center(child: Icon(Icons.circle, size: 8)),
                      ),
                      Expanded(
                        child: Text(
                          pending.text,
                          style: theme.textTheme.bodyLarge ??
                              theme.textTheme.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                ),
              Row(children: [
              GestureDetector(
                onTap: () {
                  textFocusProvider.add(widget.path);
                },
                child: SizedBox(
                  width: (goalsTheme?.uiUnit ?? 4) * 10,
                  height: (goalsTheme?.uiUnit ?? 4) * (_hasMouse ? 8 : 12),
                  child: const Center(child: Icon(Icons.add, size: 18)),
                ),
              ),
              _editing
                  ? Expanded(
                      child: OverlayPortal(
                        controller: _searchOverlay,
                        overlayChildBuilder: _buildSearch,
                        child: CompositedTransformTarget(
                        link: _fieldLink,
                        child: GoalNameField(
                        tapRegionGroupId: this,
                        controller: _textController,
                        focusNode: _focusNode,
                        style: theme.textTheme.bodyLarge ??
                            theme.textTheme.bodyMedium ??
                            const TextStyle(),
                        wrap: _hasMouse,
                        onSubmit: _addGoal,
                        onCancel: _cancelEditing,
                        onTapOutside: () {
                          if (_searching) {
                            // A search left unpicked adds nothing.
                            _cancelEditing();
                            return;
                          }
                          if (_draft.isNotEmpty) {
                            _addGoal();
                          }
                          textFocusProvider.add(null);
                        },
                      ),
                      ),
                      ),
                    )
                  : GestureDetector(
                      onTap: () {
                        textFocusProvider.add(widget.path);
                      },
                      child: Text(
                        ADD_GOAL_TEXT,
                        style:
                            (theme.textTheme.bodyLarge ??
                                    theme.textTheme.bodyMedium)
                                ?.copyWith(color: Colors.black54),
                      ),
                    ),
              ]),
            ],
          ),
        ),
      ),
    );
  }
}

class _PendingGoal {
  final String id;
  final String text;

  const _PendingGoal({required this.id, required this.text});
}
