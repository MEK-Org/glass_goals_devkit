import 'package:flutter/services.dart' show TextSelection;
import 'package:flutter/widgets.dart' show FocusNode;
import 'package:flutter_test/flutter_test.dart';
import 'package:goals_widgets/src/goal_name_field.dart';
import 'package:super_editor/super_editor.dart'
    show AttributedText, AttributedTextEditingController;

/// What row tests need from the field a goal name is edited in.
extension GoalNameFieldTester on WidgetTester {
  AttributedTextEditingController nameController(Finder field) =>
      widget<GoalNameField>(field).controller;

  FocusNode nameFocusNode(Finder field) =>
      widget<GoalNameField>(field).focusNode;

  /// The draft in the field.
  String nameText(Finder field) => nameController(field).text.toPlainText();

  TextSelection nameSelection(Finder field) => nameController(field).selection;

  /// Replaces the whole draft and leaves the caret at its end, as
  /// `enterText` does for a Material field.
  Future<void> enterName(Finder field, String text) async {
    nameController(field).updateTextAndSelection(
      text: AttributedText(text),
      selection: TextSelection.collapsed(offset: text.length),
    );
    await pump();
  }

  /// What Enter in the field runs. Returns whatever the row's submit
  /// returns, which for the add row is the submission's future.
  Object? submitName(Finder field) =>
      Function.apply(widget<GoalNameField>(field).onSubmit, const []);
}
