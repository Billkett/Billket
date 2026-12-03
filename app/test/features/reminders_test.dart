import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:billket/core/dates.dart';
import 'package:billket/core/due_alerts.dart';
import 'package:billket/core/models.dart';
import 'package:billket/core/reminder_notifications.dart';

void main() {
  final now = DateTime(2026, 12, 3, 8, 0); // 8 AM, before the 9 AM reminder
  Product item(String name, DateTime expiry) =>
      Product(id: name.hashCode, name: name, expiryDate: isoDate(expiry));

  group('Editing an expiry date', () {
    test('changes the fingerprint, so the popup shows again the same day', () {
      final before = buildDueAlertItems(
          expiring: [item('Milk', now.add(const Duration(days: 4)))], dueBills: const [], now: now);
      final after = buildDueAlertItems(
          expiring: [item('Milk', now.add(const Duration(days: 1)))], dueBills: const [], now: now);
      expect(before.single.detail, 'expires in 4 days');
      expect(after.single.detail, 'expires in 1 day');
      expect(dueAlertFingerprint(before), isNot(dueAlertFingerprint(after)));
      expect(dueAlertFingerprint(before),
          dueAlertFingerprint(buildDueAlertItems(
              expiring: [item('Milk', now.add(const Duration(days: 4)))], dueBills: const [], now: now)),
          reason: 'same data: no repeat popup');
    });
  });

  group('Reminders while the app is closed', () {
    test('morning summaries for the next days, counting down to the expiry', () {
      final plan = planReminders(
        products: [item('Bread', DateTime(2026, 12, 6))],
        bills: const [],
        now: now,
      );
      // Dec 3, 4, 5, 6 (expires) and the week after (expired ≤ 7 days ago, within 7-day window).
      expect(plan.first.when, DateTime(2026, 12, 3, 9));
      expect(plan.first.lines.single, 'Bread: expires in 3 days');
      expect(plan[3].when, DateTime(2026, 12, 6, 9));
      expect(plan[3].lines.single, 'Bread: expires today');
      expect(plan[3].title, contains('need attention today'));
      expect(plan.map((p) => p.id).toSet().length, plan.length, reason: 'unique ids');
    });

    test('far-off expiry and due dates get their own reminders', () {
      final plan = planReminders(
        products: [item('Oil', DateTime(2026, 12, 30))],
        bills: [
          Invoice(id: 1, number: 'INV-9', customerName: 'Ravi', date: '2026-12-01', dueDate: '2026-12-20',
              total: 50000, amountPaid: 10000),
          Invoice(id: 2, number: 'INV-10', date: '2026-12-01', dueDate: '2026-12-20', total: 1000, amountPaid: 1000),
        ],
        now: now,
      );
      String at(int day) => plan.firstWhere((p) => p.when == DateTime(2026, 12, day, 9)).lines.join(' | ');
      expect(at(25), 'Oil: expires in 5 days');
      expect(at(30), 'Oil: expires today');
      expect(at(19), 'Bill INV-9 (Ravi): payment due tomorrow');
      expect(at(20), 'Bill INV-9 (Ravi): payment due today');
      expect(plan.any((p) => p.body.contains('INV-10')), isFalse, reason: 'paid bills are not reminded');
    });

    test('nothing is scheduled in the past and the count stays within the id range', () {
      final late = DateTime(2026, 12, 3, 18);
      final many = List.generate(300, (i) => item('P$i', DateTime(2026, 12, 3).add(Duration(days: i % 40))));
      final plan = planReminders(products: many, bills: const [], now: late);
      expect(plan.every((p) => p.when.isAfter(late)), isTrue);
      expect(plan.length, lessThanOrEqualTo(kReminderIdMax - kReminderIdBase));
      expect(plan.every((p) => p.id >= kReminderIdBase && p.id < kReminderIdMax), isTrue);
    });
  });

  testWidgets('reminder popup lists stock and payments with status badges', (tester) async {
    final items = buildDueAlertItems(
      expiring: [item('Curd', DateTime.now().subtract(const Duration(days: 2))), item('Paneer', DateTime.now())],
      dueBills: [
        Invoice(id: 5, number: 'INV-5', customerName: 'Asha', date: todayIso(),
            dueDate: isoDate(DateTime.now().add(const Duration(days: 3))), total: 120000, amountPaid: 20000),
      ],
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (ctx) => TextButton(
        onPressed: () => showDialog<void>(context: ctx, builder: (_) => DueAlertsDialog(items: items)),
        child: const Text('open'),
      ),
    ))));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Reminders'), findsOneWidget);
    expect(find.text('Stock near expiry'), findsOneWidget);
    expect(find.text('Payments to collect'), findsOneWidget);
    expect(find.text('Expired'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('3 days'), findsOneWidget);
    expect(find.textContaining('Asha'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(find.text('Reminders'), findsNothing);
  });
}
