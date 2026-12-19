import 'package:material_ui/material_ui.dart' show Material;
import 'package:flutter/widgets.dart';
import 'package:goals_core/model.dart' show GoalPath;
import 'package:goals_ui_core/core.dart'
    show DisplayedPathSearchBuilder, DisplayedPathSearchRequest;
import 'package:rxdart/rxdart.dart' show BehaviorSubject;

/// `>` mode of a goal's name field (glass_goals#505).
///
/// On a row listed under a parent, `>` typed at the very start of the name
/// turns the field into a search for the ancestors to show the goal under.
/// The app's list (a [DisplayedPathSearchBuilder]) opens under the field;
/// the name is not edited while the mode lasts, and leaving the mode puts the
/// goal's name back.
///
/// The owning row feeds it every draft change through [onDraftChanged] and
/// wraps its field with [wrap]. While [active], the row's Enter, Escape and
/// click-away go to [cancel] or nowhere instead of saving the name.
class DisplayedPathSearch {
  DisplayedPathSearch({
    required this.fieldFocusNode,
    required this.setDraft,
    required this.goalName,
    required this.onPicked,
    required this.isMounted,
    this.onActiveChanged,
  });

  final FocusNode fieldFocusNode;

  /// Replaces the field's text, with the caret at its end.
  final void Function(String text) setDraft;

  /// The goal's saved name, put back when `>` mode ends without a pick.
  final String? Function() goalName;

  /// The app has written the pick: the row ends its edit without saving.
  final VoidCallback onPicked;

  final bool Function() isMounted;

  /// Optional callback notified when `>` search mode opens (`true`) or closes
  /// (`false`), so hosts such as hover cards can stay mounted while the popup
  /// holds focus.
  final ValueChanged<bool>? onActiveChanged;

  final BehaviorSubject<String> _query = BehaviorSubject.seeded('');
  final FocusNode _popupFocusNode =
      FocusNode(debugLabel: 'displayed path search');
  final OverlayPortalController _overlay = OverlayPortalController();
  final LayerLink _link = LayerLink();

  DisplayedPathSearchBuilder? _builder;
  GoalPath? _rowPath;
  ValueChanged<GoalPath?>? _onSelectPath;
  bool _active = false;

  bool get active => _active;

  /// Rebinds the app's builder, the row's path, and any custom selection
  /// callback on every build. [rowPath] is null where `>` has nothing to set
  /// (an intermediate ancestor crumb).
  void configure({
    DisplayedPathSearchBuilder? builder,
    GoalPath? rowPath,
    ValueChanged<GoalPath?>? onSelectPath,
  }) {
    _builder = builder;
    _rowPath = rowPath;
    _onSelectPath = onSelectPath;
  }

  /// Available when a builder is provided and either a custom [onSelectPath]
  /// handler is supplied (e.g. document references) or the row is listed under
  /// a parent.
  bool get _available =>
      _builder != null &&
      _rowPath != null &&
      (_onSelectPath != null || _rowPath!.parentId != null);

  /// Call with the field's text before and after each change the user made
  /// (not the row's own [setDraft]s).
  void onDraftChanged(String previous, String text) {
    if (!_active) {
      if (_available &&
          !previous.startsWith('>') &&
          text.startsWith('>')) {
        _activate(previous, text);
      }
      return;
    }
    if (!text.startsWith('>')) {
      // The `>` was deleted.
      cancel();
      return;
    }
    final query = text.substring(1).trim();
    if (_query.value != query) _query.add(query);
  }

  void _activate(String previous, String text) {
    _active = true;
    onActiveChanged?.call(true);
    // `>` typed before the name (or into an empty field) starts an empty
    // search; anything else typed with it, such as a pasted `>a > b`, is
    // the search.
    final search = text == '>$previous' ? '>' : text;
    if (search != text) setDraft(search);
    _query.add(search.substring(1).trim());
    _overlay.show();
    // The list takes the keys once it is in the tree; typing still reaches
    // the field, its focus parent.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (isMounted() && _active && fieldFocusNode.hasFocus) {
        _popupFocusNode.requestFocus();
      }
    });
  }

  /// Leaves `>` mode and puts the goal's name back in the field, which
  /// keeps the focus: the edit goes on.
  void cancel() {
    if (!_active) return;
    close(restoreFocus: true);
    final name = goalName();
    if (name != null) setDraft(name);
  }

  /// Leaves `>` mode without touching the field, as when the edit ends.
  ///
  /// Only [restoreFocus] when the edit goes on. On a click away, the clicked
  /// widget may already have asked for focus in the same pointer down (focus
  /// changes land a microtask later, so the list still looks focused here);
  /// asking for the field's focus then would take it back from that widget.
  void close({bool restoreFocus = false}) {
    if (!_active) return;
    _active = false;
    onActiveChanged?.call(false);
    if (_overlay.isShowing) _overlay.hide();
    if (restoreFocus && _popupFocusNode.hasFocus) {
      fieldFocusNode.requestFocus();
    }
  }

  void _onPicked() {
    close();
    onPicked();
  }

  /// [field] with the list anchored under it. [tapRegionGroupId] must be the
  /// field's, so a press on the list is not a click away from the field.
  Widget wrap(Widget field, {required Object tapRegionGroupId}) {
    return OverlayPortal(
      controller: _overlay,
      overlayChildBuilder: (context) =>
          _buildList(context, tapRegionGroupId),
      child: CompositedTransformTarget(link: _link, child: field),
    );
  }

  Widget _buildList(BuildContext context, Object tapRegionGroupId) {
    final builder = _builder;
    final rowPath = _rowPath;
    if (builder == null || rowPath == null || !_active) {
      return const SizedBox.shrink();
    }
    return CompositedTransformFollower(
      link: _link,
      showWhenUnlinked: false,
      targetAnchor: Alignment.bottomLeft,
      followerAnchor: Alignment.topLeft,
      offset: const Offset(0, 4),
      child: Align(
        alignment: Alignment.topLeft,
        child: TapRegion(
          groupId: tapRegionGroupId,
          child: Material(
            elevation: 5,
            clipBehavior: Clip.hardEdge,
            // The size of the add row's `#` list.
            child: SizedBox(
              width: 400,
              height: 100,
              child: builder(
                context,
                DisplayedPathSearchRequest(
                  rowPath: rowPath,
                  query: _query,
                  fieldFocusNode: fieldFocusNode,
                  popupFocusNode: _popupFocusNode,
                  onPicked: _onPicked,
                  onClose: cancel,
                  onSelectPath: _onSelectPath,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void dispose() {
    _active = false;
    _query.close();
    _popupFocusNode.dispose();
  }
}
