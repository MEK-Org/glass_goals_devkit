import 'package:flutter/services.dart'
    show KeyDownEvent, KeyEvent, LogicalKeyboardKey;
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/widgets.dart';
import 'package:super_editor/super_editor.dart'
    show
        AttributedTextEditingController,
        Attribution,
        ComputeTextSpan,
        HintBehavior,
        SuperTextField,
        SuperTextFieldContext,
        TextFieldKeyboardHandlerResult,
        defaultTextFieldKeyboardHandlers,
        italicsAttribution;

/// The text field goal rows edit a name in: the row that renames a goal and
/// the row that adds one.
///
/// It is a [SuperTextField], the field the document editor's own pop-ups use,
/// so it draws its text with the same layout as the row's read-only name and
/// can share focus with a pop-up the way the document editor does: a pop-up's
/// focus node parented to [focusNode] takes the arrow keys and Enter while
/// typing still reaches this field.
///
/// Enter submits, Escape cancels, and a press outside the field's tap region
/// reports [onTapOutside]. A pop-up that belongs to the field joins
/// [tapRegionGroupId] so a press on it is not outside.
class GoalNameField extends StatelessWidget {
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

  static const double _caretRoom = 2;

  TextStyle _styleFor(Set<Attribution> attributions) =>
      attributions.contains(italicsAttribution)
          ? style.copyWith(fontStyle: FontStyle.italic)
          : style;

  TextFieldKeyboardHandlerResult _handleKey({
    required SuperTextFieldContext textFieldContext,
    required KeyEvent keyEvent,
  }) {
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
      groupId: tapRegionGroupId,
      onTapOutside: (_) => onTapOutside(),
      child: SuperTextField(
        focusNode: focusNode,
        textController: controller,
        maxLines: wrap ? null : 1,
        padding: EdgeInsets.zero,
        keyboardHandlers: [_handleKey, ...defaultTextFieldKeyboardHandlers],
        textStyleBuilder: _styleFor,
        hintBehavior: HintBehavior.noHint,
      ),
    );
    if (!shrinkWrap) return field;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, child) {
        final painter = TextPainter(
          text: controller.text.computeInlineSpan(context, _styleFor, const []),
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
