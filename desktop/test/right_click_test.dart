import 'package:classic_desk/desk/keys.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a Back from the mouse becomes a right-click where the mouse is', (t) async {
    var right = 0;
    var left = 0;
    await t.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => left++,
        onSecondaryTapUp: (_) => right++,
        child: const SizedBox.expand(),
      ),
    ));
    lastPointer = const Offset(100, 100);
    rightClickAtPointer();
    await t.pump();
    expect(right, 1);
    expect(left, 0);
  });
}
