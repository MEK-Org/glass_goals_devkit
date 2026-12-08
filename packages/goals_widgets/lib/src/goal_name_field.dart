import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart'
    show
        HardwareKeyboard,
        KeyDownEvent,
        KeyEvent,
        KeyRepeatEvent,
        LogicalKeyboardKey,
        TextInputAction;
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/widgets.dart';
import 'package:super_editor/super_editor.dart'
    show
        AttributedTextEditingController,
        Attribution,
        ComputeTextSpan,
        HintBehavior,
        MovementModifier,
        SuperTextField,
        SuperTextFieldContext,
        TextFieldKeyboardHandlerResult,
        defaultTextFieldKeyboardHandlers;

/// The text field goal rows edit a name in: the row that renames a goal and
/// the row that adds one.
///
/// It is a [SuperTextField], the field the document editor's own pop-ups use,
/// so it draws its text with the same layout as the row's read-only name and
/// can share focus with a pop-up the way the document editor does: a pop-up's
/// focus node parented to [focusNode] takes the arrow keys and Enter while
/// typing still reaches this field.
///
/// The field drops its selection when it loses focus. This widget puts it
/// back when focus returns, so leaving the browser tab and coming back keeps
/// the caret where it was.
///
/// Enter submits, Escape cancels, and a press outside the field's tap region
/// reports [onTapOutside]. A pop-up that belongs to the field joins
/// [tapRegionGroupId] so a press on it is not outside.
class GoalNameField extends StatefulWidget {
  const GoalNameField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.style,
    required this.onSubmit,
    required this.onCancel,
    required this.onTapOutside,
    this.shrinkWrap = false,
    this.wrap = true,
    this.tapRegionGroupId,
    this.textInputAction,
  });

  final AttributedTextEditingController controller;
  final FocusNode focusNode;
  final TextStyle style;
  final VoidCallback onSubmit;
  final VoidCallback onCancel;
  final VoidCallback onTapOutside;

  /// Whether the field is only as wide as its text, so what follows it in the
  /// row stays next to the name. Otherwise it fills the width it is given.
  final bool shrinkWrap;

  /// Whether a long name wraps onto more lines while it is edited.
  final bool wrap;

  final Object? tapRegionGroupId;

  /// The action button the on-screen keyboard offers, such as
  /// [TextInputAction.next] for a field that goes on into another one. Null
  /// keeps [SuperTextField]'s own: a newline while the name [wrap]s, done on
  /// one line. Pressing it runs the controller's `onPerformActionPressed`
  /// when one is set.
  final TextInputAction? textInputAction;

  @override
  State<GoalNameField> createState() => _GoalNameFieldState();
}

class _GoalNameFieldState extends State<GoalNameField> {
  static const double _caretRoom = 2;

  TextStyle get style => widget.style;
  VoidCallback get onSubmit => widget.onSubmit;
  VoidCallback get onCancel => widget.onCancel;

  /// The selection while the field has focus.
  TextSelection? _focusedSelection;

  /// The selection the field had when it lost focus.
  TextSelection? _selectionToRestore;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_rememberSelection);
    widget.focusNode.addListener(_onFocusChange);
    _rememberSelection();
  }

  @override
  void didUpdateWidget(GoalNameField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_rememberSelection);
      widget.controller.addListener(_rememberSelection);
      _focusedSelection = null;
      _selectionToRestore = null;
    }
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChange);
      widget.focusNode.addListener(_onFocusChange);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_rememberSelection);
    widget.focusNode.removeListener(_onFocusChange);
    super.dispose();
  }

  void _rememberSelection() {
    final selection = widget.controller.selection;
    if (widget.focusNode.hasFocus && selection.isValid) {
      _focusedSelection = selection;
    }
  }

  void _onFocusChange() {
    if (!widget.focusNode.hasFocus) {
      _selectionToRestore = _focusedSelection;
      _focusedSelection = null;
      return;
    }
    final selection = _selectionToRestore;
    _selectionToRestore = null;
    if (selection != null && selection.end <= widget.controller.text.length) {
      widget.controller.selection = selection;
    }
    _rememberSelection();
  }

  /// Names are plain text, so every run is drawn in the one style.
  TextStyle _styleFor(Set<Attribution> attributions) => style;

  /// Home and End go to the ends of the line everywhere but on Apple
  /// platforms, where they scroll and Cmd+Left and Cmd+Right move the caret.
  static bool get _homeAndEndMoveTheCaret =>
      defaultTargetPlatform != TargetPlatform.macOS &&
      defaultTargetPlatform != TargetPlatform.iOS;

  TextFieldKeyboardHandlerResult _handleKey({
    required SuperTextFieldContext textFieldContext,
    required KeyEvent keyEvent,
  }) {
    if (keyEvent is KeyRepeatEvent || keyEvent is KeyDownEvent) {
      final key = keyEvent.logicalKey;
      if ((key == LogicalKeyboardKey.home || key == LogicalKeyboardKey.end) &&
          _homeAndEndMoveTheCaret &&
          !HardwareKeyboard.instance.isControlPressed) {
        // In a browser the field's own handlers scroll the page on Home and
        // End before the caret can move.
        textFieldContext.controller.moveCaretHorizontally(
          textLayout: textFieldContext.getTextLayout(),
          expandSelection: HardwareKeyboard.instance.isShiftPressed,
          moveLeft: key == LogicalKeyboardKey.home,
          movementModifier: MovementModifier.line,
        );
        return TextFieldKeyboardHandlerResult.handled;
      }
    }
    if (keyEvent is! KeyDownEvent) {
      return TextFieldKeyboardHandlerResult.notHandled;
    }
    switch (keyEvent.logicalKey) {
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        onSubmit();
        return TextFieldKeyboardHandlerResult.handled;
      case LogicalKeyboardKey.escape:
        onCancel();
        return TextFieldKeyboardHandlerResult.handled;
    }
    return TextFieldKeyboardHandlerResult.notHandled;
  }

  @override
  Widget build(BuildContext context) {
    final field = TapRegion(
      groupId: widget.tapRegionGroupId,
      onTapOutside: (_) => widget.onTapOutside(),
      child: SuperTextField(
        focusNode: widget.focusNode,
        textController: widget.controller,
        maxLines: widget.wrap ? null : 1,
        textInputAction: widget.textInputAction,
        padding: EdgeInsets.zero,
        keyboardHandlers: [_handleKey, ...defaultTextFieldKeyboardHandlers],
        textStyleBuilder: _styleFor,
        hintBehavior: HintBehavior.noHint,
      ),
    );
    if (!widget.shrinkWrap) return field;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, child) {
        final painter = TextPainter(
          text: widget.controller.text
              .computeInlineSpan(context, _styleFor, const []),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        // The same width the read-only name lays out at, so what follows the
        // name stays where it is when the row goes into editing.
        final width = painter.width;
        painter.dispose();
        return ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width),
          child: LayoutBuilder(
            builder: (context, constraints) {
              // A name too long for the row wraps in the width it has.
              if (constraints.maxWidth < width) return child!;
              // The field needs a little more than the text's width, or the
              // last word wraps and the caret after it is cut off. It gets
              // that room by painting past its box, not by taking space.
              final fieldWidth = width.ceilToDouble() + _caretRoom;
              return OverflowBox(
                alignment: AlignmentDirectional.centerStart,
                fit: OverflowBoxFit.deferToChild,
                minWidth: fieldWidth,
                maxWidth: fieldWidth,
                child: child,
              );
            },
          ),
        );
      },
      child: field,
    );
  }
}
