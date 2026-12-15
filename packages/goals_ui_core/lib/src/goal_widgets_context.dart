import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/foundation.dart' show ValueChanged, VoidCallback;
import 'package:flutter/widgets.dart'
    show BuildContext, FocusNode, InheritedWidget, Widget, WidgetsBinding;
import 'package:goals_core/model.dart' show GoalPath;
import 'package:goals_core/sync.dart' show SyncClient;
import 'package:rxdart/rxdart.dart' show BehaviorSubject;

import 'services/cloudstore_service.dart' show CloudstoreService;
import 'services/document_service.dart' show DocumentService;
import 'services/pending_operation_service.dart' show PendingOperationService;

/// Coordinates one pending UI row with its authoritative tree row by id.
class PendingGoalRegistry {
  final Set<String> _registeredGoalIds = {};
  final Set<String> _renderedGoalIds = {};

  /// Retiring ids with the callback that drops their pending row once every
  /// attached tree has proven it will not render them.
  final Map<String, void Function()> _onUnrenderable = {};

  /// Attached trees whose post-success pass is still owed, per retiring id.
  final Map<String, Set<Object>> _awaitedPasses = {};

  /// Ids each tree visited without loaded goal data in its latest pass.
  final Map<Object, Set<String>> _loadingByTree = {};
  final Map<Object, void Function()> _trees = {};

  bool isRendered(String goalId) => _renderedGoalIds.contains(goalId);

  /// Whether [tree] reported a retiring goal as still loading.
  bool isLoadingFor(Object tree) =>
      _loadingByTree[tree]?.any(_onUnrenderable.containsKey) ?? false;

  void register(String goalId) {
    _registeredGoalIds.add(goalId);
    _onUnrenderable.remove(goalId);
    _awaitedPasses.remove(goalId);
  }

  void acknowledge(String goalId) {
    if (_registeredGoalIds.contains(goalId)) {
      _renderedGoalIds.add(goalId);
    }
  }

  /// Lets [tree] take part in retirement; [renderPass] must flatten it
  /// synchronously and report via [completeRenderPass].
  void attachTree(Object tree, void Function() renderPass) {
    _trees[tree] = renderPass;
  }

  void detachTree(Object tree) {
    _trees.remove(tree);
    _loadingByTree.remove(tree);
    for (final awaited in _awaitedPasses.values) {
      awaited.remove(tree);
    }
    _evaluateAll();
  }

  /// Starts retiring [goalId] after its save succeeded. At the end of the next
  /// frame, once the trees have rebuilt with the saved state, every attached
  /// tree runs a fresh pass. A rendered goal hands off through [isRendered];
  /// one that no tree renders or is still loading calls [onUnrenderable].
  void beginRetirement(String goalId, void Function() onUnrenderable) {
    if (!_registeredGoalIds.contains(goalId)) return;
    _onUnrenderable[goalId] = onUnrenderable;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_onUnrenderable[goalId] != onUnrenderable) return;
      _awaitedPasses[goalId] = {..._trees.keys};
      for (final renderPass in _trees.values.toList()) {
        renderPass();
      }
      _evaluate(goalId);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Records [tree]'s latest pass. [loadingGoalIds] are ids it reached but has
  /// not loaded yet; they may still render, so they are not proven absent.
  void completeRenderPass(Object tree,
      {Set<String> loadingGoalIds = const {}}) {
    _loadingByTree[tree] = loadingGoalIds;
    for (final awaited in _awaitedPasses.values) {
      awaited.remove(tree);
    }
    _evaluateAll();
  }

  void _evaluateAll() {
    for (final goalId in _awaitedPasses.keys.toList()) {
      _evaluate(goalId);
    }
  }

  void _evaluate(String goalId) {
    final awaited = _awaitedPasses[goalId];
    if (awaited == null ||
        awaited.isNotEmpty ||
        _renderedGoalIds.contains(goalId) ||
        _loadingByTree.values.any((ids) => ids.contains(goalId))) {
      return;
    }
    _awaitedPasses.remove(goalId);
    final onUnrenderable = _onUnrenderable.remove(goalId);
    if (onUnrenderable == null) return;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      // A pass from didUpdateWidget runs mid-build; drop the row after it.
      WidgetsBinding.instance.addPostFrameCallback((_) => onUnrenderable());
    } else {
      onUnrenderable();
    }
  }

  void forget(String goalId) {
    _registeredGoalIds.remove(goalId);
    _renderedGoalIds.remove(goalId);
    _onUnrenderable.remove(goalId);
    _awaitedPasses.remove(goalId);
  }

  void dispose() {
    _registeredGoalIds.clear();
    _renderedGoalIds.clear();
    _onUnrenderable.clear();
    _awaitedPasses.clear();
    _loadingByTree.clear();
    _trees.clear();
  }
}

/// What a goal breadcrumb hands a [BreadcrumbHoverBuilder] (#404).
class BreadcrumbHoverRequest {
  /// The crumb's goal path; its last goal is the crumb's goal.
  final GoalPath path;

  /// The crumb's label, already tappable. The builder returns it wrapped,
  /// with the same size, so hovering a crumb never moves the path around it.
  final Widget child;

  /// Opens the crumb's goal as tapping the crumb does, closing any popover
  /// the crumb is listed in.
  final VoidCallback onOpenGoal;

  /// Reports whether the hover shows, so a popover the crumb is listed in
  /// (the `…` list) stays open while the pointer, focus or a menu is in the
  /// crumb's hover, which draws outside that popover.
  final ValueChanged<bool>? onShowingChanged;

  const BreadcrumbHoverRequest({
    required this.path,
    required this.child,
    required this.onOpenGoal,
    this.onShowingChanged,
  });
}

/// Wraps a goal breadcrumb so hovering it shows its goal (#404). The app
/// supplies one through [GoalWidgetsContext.breadcrumbHoverBuilder]; without
/// one a crumb is just its label.
typedef BreadcrumbHoverBuilder = Widget Function(
    BuildContext context, BreadcrumbHoverRequest request);

/// What an add-goal row hands the app when `#` opens a search for an existing
/// goal to add (glass_goals#505).
class AddGoalSearchRequest {
  const AddGoalSearchRequest({
    required this.parentPath,
    required this.query,
    required this.fieldFocusNode,
    required this.popupFocusNode,
    required this.onPicked,
    required this.onClose,
    this.pathBefore,
    this.pathAfter,
  });

  /// The goal the row adds under.
  final GoalPath parentPath;

  /// The rows the picked goal goes between.
  final GoalPath? pathBefore;
  final GoalPath? pathAfter;

  /// What is typed after the `#`.
  final BehaviorSubject<String> query;

  /// The row's text field keeps taking typing; the list takes the arrow
  /// keys, Enter and Escape through [popupFocusNode], parented to it.
  final FocusNode fieldFocusNode;
  final FocusNode popupFocusNode;

  /// The app has added the picked goal; the row clears its draft.
  final VoidCallback onPicked;

  /// Close the list and leave the draft as typed.
  final VoidCallback onClose;
}

/// Builds the list an add-goal row shows under its field while its draft
/// starts with `#`. The app supplies one through
/// [GoalWidgetsContext.addGoalSearchBuilder]; without one `#` is an ordinary
/// character.
typedef AddGoalSearchBuilder = Widget Function(
    BuildContext context, AddGoalSearchRequest request);

/// What a goal row hands the app when `>` at the start of its name opens a
/// search for the ancestors to show the goal under (glass_goals#505).
class DisplayedPathSearchRequest {
  const DisplayedPathSearchRequest({
    required this.rowPath,
    required this.query,
    required this.fieldFocusNode,
    required this.popupFocusNode,
    required this.onPicked,
    required this.onClose,
    this.onSelectPath,
  });

  /// The row's or reference's path. When [onSelectPath] is null, the pick sets
  /// the displayed path of its goal under the goal it is listed under,
  /// [GoalPath.parentId].
  final GoalPath rowPath;

  /// What is typed after the `>`.
  final BehaviorSubject<String> query;

  /// The row's text field keeps taking typing; the list takes the arrow
  /// keys, Enter and Escape through [popupFocusNode], parented to it.
  final FocusNode fieldFocusNode;
  final FocusNode popupFocusNode;

  /// The app has written the picked path; the row stops editing and leaves
  /// the goal's name as it was.
  final VoidCallback onPicked;

  /// Leave `>` mode: the row puts the goal's name back and keeps editing.
  final VoidCallback onClose;

  /// Optional override for applying the picked path (glass_goals#562). When
  /// provided (e.g. for an embedded document reference or hover card header),
  /// the search list invokes this callback instead of mutating a graph parent
  /// relationship's `displayedChildPath`. `null` means "Name only".
  final ValueChanged<GoalPath?>? onSelectPath;
}

/// Builds the list a goal row shows under its name while it is in `>` mode.
/// The app supplies one through [GoalWidgetsContext.displayedPathSearchBuilder];
/// without one `>` is an ordinary character.
typedef DisplayedPathSearchBuilder = Widget Function(
    BuildContext context, DisplayedPathSearchRequest request);

/// App-wide dependency context for the goals widget package.
///
/// Bundles the services that goal-rendering widgets (Breadcrumb, GoalItem,
/// CurrentStatusChip, FlattenedGoalTree, etc.) need to read goal state and
/// dispatch mutations. Provide it once near the app root — typically right
/// inside the app's own context widget — so descendants can look it up
/// regardless of whether they happen to sit inside a FlattenedGoalTree.
class GoalWidgetsContext extends InheritedWidget {
  final SyncClient syncClient;
  final CloudstoreService? cloudstoreService;
  final DocumentService? documentService;
  final PendingOperationService? pendingOperationService;
  final PendingGoalRegistry? pendingGoalRegistry;

  /// Builds the hover every goal breadcrumb shows; null shows none.
  final BreadcrumbHoverBuilder? breadcrumbHoverBuilder;

  /// Builds the hover a goal row's name shows (glass_goals#410); null shows
  /// none. It gets the request a breadcrumb gets: the row's path, the name
  /// to wrap (still a click to edit the title), and an
  /// [BreadcrumbHoverRequest.onOpenGoal] that selects and focuses the row's
  /// goal as tapping the row does. A row drawn as a path of crumbs leaves
  /// its names to [breadcrumbHoverBuilder].
  final BreadcrumbHoverBuilder? goalNameHoverBuilder;

  /// Builds the existing-goal list an add-goal row opens on `#`; null
  /// leaves `#` an ordinary character.
  final AddGoalSearchBuilder? addGoalSearchBuilder;

  /// Builds the ancestor list a goal row opens on `>` at the start of its
  /// name, on a row listed under a parent; null leaves `>` an ordinary
  /// character.
  final DisplayedPathSearchBuilder? displayedPathSearchBuilder;

  const GoalWidgetsContext({
    super.key,
    required this.syncClient,
    this.cloudstoreService,
    this.documentService,
    this.pendingOperationService,
    this.pendingGoalRegistry,
    this.breadcrumbHoverBuilder,
    this.goalNameHoverBuilder,
    this.addGoalSearchBuilder,
    this.displayedPathSearchBuilder,
    required Widget child,
  }) : super(child: child);

  static GoalWidgetsContext of(BuildContext context) {
    final maybe = maybeOf(context);
    if (maybe == null) {
      throw StateError('GoalWidgetsContext not found in widget tree');
    }
    return maybe;
  }

  static GoalWidgetsContext? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<GoalWidgetsContext>();
  }

  @override
  bool updateShouldNotify(covariant GoalWidgetsContext oldWidget) {
    return syncClient != oldWidget.syncClient ||
        cloudstoreService != oldWidget.cloudstoreService ||
        documentService != oldWidget.documentService ||
        pendingOperationService != oldWidget.pendingOperationService ||
        pendingGoalRegistry != oldWidget.pendingGoalRegistry ||
        breadcrumbHoverBuilder != oldWidget.breadcrumbHoverBuilder ||
        goalNameHoverBuilder != oldWidget.goalNameHoverBuilder ||
        addGoalSearchBuilder != oldWidget.addGoalSearchBuilder ||
        displayedPathSearchBuilder != oldWidget.displayedPathSearchBuilder;
  }
}
