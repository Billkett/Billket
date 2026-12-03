import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/due_alerts.dart';
import 'package:billket/core/models.dart';
import 'package:billket/core/subscription_service.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:billket/features/sales/invoice_builder_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(sqfliteFfiInit);
  final repo = Repository.instance;
  late Database db;
  late int bizId;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: AppDatabase.instance.createSchema,
        singleInstance: false,
      ),
    );
    AppDatabase.instance.useDatabaseForTesting(db);
    await AppDatabase.instance.migrateForTesting(db);
    bizId = await repo.createBusiness(Business(name: 'Shop', state: 'Karnataka', taxRegistered: true, invoicePrefix: 'INV-'));
    repo.session.businessId = bizId;
  });

  tearDown(() async => db.close());

  String day(int offset) {
    final d = DateTime.now().add(Duration(days: offset));
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  group('billing expiry warning (5 days)', () {
    final now = DateTime(2026, 12, 2, 15, 30);
    Product p(String? exp) => Product(name: 'Milk', expiryDate: exp);

    test('no expiry date, bad date or far away: no warning', () {
      expect(productExpiryWarning(p(null), now: now), isNull);
      expect(productExpiryWarning(p(''), now: now), isNull);
      expect(productExpiryWarning(p('not-a-date'), now: now), isNull);
      expect(productExpiryWarning(p('2026-12-08'), now: now), isNull); // 6 days
    });

    test('warns 5 days before, on the day, and after expiry', () {
      expect(productExpiryWarning(p('2026-12-07'), now: now), contains('expires in 5 days'));
      expect(productExpiryWarning(p('2026-12-03'), now: now), contains('expires in 1 day'));
      expect(productExpiryWarning(p('2026-12-02'), now: now), contains('expires today'));
      expect(productExpiryWarning(p('2026-11-30'), now: now), contains('expired on'));
      expect(productExpiryWarning(p('2026-12-07T00:00:00.000'), now: now), contains('5 days'));
    });
  });

  test('near-expiry list and count work (the SQL used an invalid "" literal)', () async {
    Future<void> add(String name, String? exp) =>
        repo.upsertProduct(Product(name: name, expiryDate: exp));
    await add('Expired', day(-2));
    await add('Soon', day(3));
    await add('Later', day(60));
    await add('None', null);
    await add('Blank', '');

    expect(await repo.nearExpiryProductsCount(bizId, daysThreshold: 5), 2);
    final names = (await repo.nearExpiryProducts(bizId, daysThreshold: 5)).map((e) => e.name).toSet();
    expect(names, {'Expired', 'Soon'});
  });

  test('a paid plan saved at login survives an app restart', () async {
    final expires = DateTime.now().add(const Duration(days: 300)).toIso8601String();
    final biz = (await repo.allBusinesses()).first;
    await repo.updateBusiness(
      biz.copyWith(subscriptionTier: 'gold', subscriptionStatus: 'active', subscriptionExpiresAt: expires),
      businessIdOverride: bizId,
    );
    await SubscriptionService.instance.init(businessId: bizId);
    expect(SubscriptionService.instance.currentTier, SubscriptionTier.gold);
    expect(SubscriptionService.instance.canAccessNearExpiryAlert, isTrue);
    await SubscriptionService.instance.reset();
  });

  group('daily reminder popup (expiry and payment due, 5 days)', () {
    final now = DateTime(2026, 12, 2, 9);
    Invoice bill(String no, String? due, {int total = 10000, int paid = 0, String? who}) =>
        Invoice(number: no, date: '2026-11-20', dueDate: due, total: total, amountPaid: paid, customerName: who);

    test('nothing near: no popup', () {
      expect(
        buildDueAlertLines(
          expiring: [Product(name: 'Rice', expiryDate: '2027-01-01')],
          dueBills: [bill('INV-1', '2026-12-20'), bill('INV-2', null)],
          now: now,
        ),
        isEmpty,
      );
    });

    test('lists expiring products and due / overdue bills, skips paid ones', () {
      final lines = buildDueAlertLines(
        expiring: [
          Product(name: 'Milk', expiryDate: '2026-12-04'),
          Product(name: 'Bread', expiryDate: '2026-11-30'),
          Product(name: 'Jam', expiryDate: '2026-12-02'),
        ],
        dueBills: [
          bill('INV-7', '2026-12-07', who: 'Ravi'),
          bill('INV-3', '2026-11-29'),
          bill('INV-9', '2026-12-01', total: 5000, paid: 5000),
        ],
        now: now,
      );
      expect(lines, [
        '• Bread: expired 2 days ago',
        '• Jam: expires today',
        '• Milk: expires in 2 days',
        startsWith('• Bill INV-3: '),
        startsWith('• Bill INV-7 (Ravi): '),
      ]);
      expect(lines[3], endsWith('overdue by 3 days'));
      expect(lines[4], endsWith('due in 5 days'));
    });

    test('caps the list and summarises the rest', () {
      final many = List.generate(8, (i) => Product(name: 'P$i', expiryDate: '2026-12-03'));
      final lines = buildDueAlertLines(expiring: many, dueBills: const [], now: now);
      expect(lines.length, 6);
      expect(lines.last, '• +3 more products near expiry');
    });
  });

  test('invoicesDueSoon returns unpaid, non-cancelled bills due within 5 days or overdue', () async {
    Future<void> add(String no, String? due, {String status = 'Finalized', int total = 1000, int paid = 0}) =>
        db.insert('invoices', {
          'business_id': bizId, 'number': no, 'date': day(-10), 'due_date': due,
          'status': status, 'total': total, 'amount_paid': paid,
        });
    await add('A-overdue', day(-3));
    await add('B-soon', day(5));
    await add('C-later', day(6));
    await add('D-paid', day(1), status: 'Paid', paid: 1000);
    await add('E-cancelled', day(1), status: 'Cancelled');
    await add('F-nodue', null);
    await add('G-fullypaid', day(1), paid: 1000);
    final got = (await repo.invoicesDueSoon(bizId)).map((i) => i.number).toList();
    expect(got, ['A-overdue', 'B-soon']);
  });
}
