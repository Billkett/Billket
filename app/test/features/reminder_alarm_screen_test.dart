import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:billket/features/reminders/reminder_alarm_screen.dart';

void main() {
  testWidgets('alarm page shows the reminders and closes on Dismiss', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(navigatorKey: nav, home: const Text('home')));
    nav.currentState!.push(MaterialPageRoute<void>(
      builder: (_) => const ReminderAlarmScreen(
        title: 'Billket: 2 reminders need attention today',
        lines: ['Milk 1L: expires today', 'Bill INV-7 (Ravi): payment due today'],
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Billket: 2 reminders need attention today'), findsOneWidget);
    expect(find.text('Milk 1L: expires today'), findsOneWidget);
    expect(find.byIcon(Icons.alarm_rounded), findsOneWidget);
    await tester.tap(find.byKey(const Key('alarm_dismiss')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(ReminderAlarmScreen), findsNothing);
  });
}
