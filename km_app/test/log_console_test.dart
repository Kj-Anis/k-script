/// The log console scrolls with a visible scrollbar, stops auto-following
/// while an earlier line is being read and offers a way back to the tail.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/controllers/logs_controller.dart';
import 'package:km_app/ui/widgets/log_console.dart';

import 'support/fakes.dart';

Future<void> pumpConsole(
  WidgetTester tester,
  LogsController logs, {
  double height = 220,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 520,
            height: height,
            child: LogConsole(logs: logs),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

void main() {
  testWidgets('many lines fit, the scrollbar is shown and Latest jumps back',
      (tester) async {
    final logs = LogsController(clock: FakeClock());
    for (var i = 0; i < 80; i++) {
      logs.add('pipeline line $i');
    }

    await pumpConsole(tester, logs);
    expect(tester.takeException(), isNull);
    expect(find.byType(Scrollbar), findsOneWidget);
    expect(find.text('Latest'), findsNothing);

    // Scroll up: the console stays where the user put it.
    await tester.drag(find.byType(ListView), const Offset(0, 420));
    await tester.pump();
    await tester.pump();
    expect(find.text('Latest'), findsOneWidget);

    // A new line must not yank the view back to the bottom.
    logs.add('one more line');
    await tester.pump();
    await tester.pump();
    expect(find.text('Latest'), findsOneWidget);

    await tester.tap(find.text('Latest'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Latest'), findsNothing);
  });

  testWidgets('an empty console shows the hint', (tester) async {
    final logs = LogsController(clock: FakeClock());
    await pumpConsole(tester, logs, height: 140);
    expect(tester.takeException(), isNull);
    expect(find.textContaining('No output yet'), findsOneWidget);
  });
}
