// glass_goals#537 review (DevKit #80, 6226994344): GoalRowLayout fits its
// status chip again from the current lead. A row whose chip was hidden for a
// long name shows it again once the name gets short enough, at the same row
// width and chip width.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:goals_widgets/src/goal_row_layout.dart'
    show GoalRowLayout, RenderGoalRowLayout;

void main() {
  Future<RenderGoalRowLayout> pumpRow(
      WidgetTester tester, double leadWidth) async {
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 160,
          height: 20,
          child: GoalRowLayout(
            nameMinWidth: 120,
            lead: SizedBox(key: const ValueKey('lead'), width: leadWidth, height: 20),
            status: const SizedBox(key: ValueKey('status'), width: 60, height: 20),
            arrow: const SizedBox(key: ValueKey('arrow'), width: 20, height: 20),
          ),
        ),
      ),
    ));
    return tester.renderObject<RenderGoalRowLayout>(find.byType(GoalRowLayout));
  }

  testWidgets('the status chip returns when the lead gets shorter',
      (tester) async {
    var row = await pumpRow(tester, 180);
    expect(row.statusShown, isFalse,
        reason: 'A 180px lead leaves no room for the chip in 140px.');

    row = await pumpRow(tester, 30);
    expect(row.statusShown, isTrue,
        reason: 'A 30px lead and the 60px chip fit in the 140px beside the '
            'arrow, so the chip shows again.');
    expect(tester.getTopLeft(find.byKey(const ValueKey('status'))).dx, 30);
    expect(tester.getTopLeft(find.byKey(const ValueKey('arrow'))).dx, 90);

    row = await pumpRow(tester, 180);
    expect(row.statusShown, isFalse, reason: 'And hides again when it grows.');
    row = await pumpRow(tester, 30);
    expect(row.statusShown, isTrue);
  });
}
