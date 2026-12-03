import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:billket/core/due_alerts.dart';
import 'package:billket/core/in_app_notice.dart';

void main() {
  testWidgets('reminder banner: shows without blocking, opens details, can be closed, hides by itself', (tester) async {
    var opened = 0;
    var counterTaps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => Column(children: [
            const SizedBox(height: 300),
            TextButton(
              onPressed: () => InAppNotice.show(ctx,
                  icon: Icons.notifications_active_rounded,
                  title: 'Reminders',
                  message: '2 products near expiry · 3 out of stock',
                  onAction: () => opened++),
              child: const Text('notify'),
            ),
            TextButton(onPressed: () => counterTaps++, child: const Text('keep working')),
          ]),
        ),
      ),
    ));

    await tester.tap(find.text('notify'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('in_app_notice')), findsOneWidget);
    expect(find.text('2 products near expiry · 3 out of stock'), findsOneWidget);
    expect(find.byType(Dialog), findsNothing, reason: 'not a popup');

    // The rest of the screen still works while it is showing.
    await tester.tap(find.text('keep working'));
    expect(counterTaps, 1);

    await tester.tap(find.byKey(const Key('in_app_notice_action')));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(find.byKey(const Key('in_app_notice')), findsNothing);

    await tester.tap(find.text('notify'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('in_app_notice_close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('in_app_notice')), findsNothing);

    await tester.tap(find.text('notify'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('in_app_notice')), findsNothing, reason: 'hides by itself');
  });

  test('banner summary line', () {
    final items = buildDueAlertItems(
      expiring: const [],
      dueBills: const [],
    );
    expect(dueAlertSummary(items, outOfStock: 3), '3 out of stock');
  });
}
