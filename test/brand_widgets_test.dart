import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lawallet_pos/core/theme.dart';
import 'package:lawallet_pos/core/widgets.dart';

void main() {
  testWidgets('a clipped card shows its child', (tester) async {
    // The menu's product tile: a Container that clips to its decoration. A
    // decoration that cannot give a clip path throws, and in release the tile
    // paints empty.
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Center(
        child: Container(
          clipBehavior: Clip.antiAlias,
          decoration: const LwCardDecoration(lit: Colors.blue),
          child: const SizedBox(width: 200, height: 80, child: Text('IPA')),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(find.text('IPA'), findsOneWidget);
  });

  testWidgets('the segmented control reports the tapped value', (tester) async {
    String? picked;
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(
        body: LwSegmented<String>(
          values: const ['SAT', 'ARS', 'USD'],
          value: 'SAT',
          label: (v) => v,
          onChanged: (v) => picked = v,
        ),
      ),
    ));
    await tester.tap(find.text('USD'));
    await tester.pumpAndSettle();
    expect(picked, 'USD');
  });
}
