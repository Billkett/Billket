import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/billing_engine.dart';
import 'package:billket/core/dates.dart';
import 'package:billket/core/login_guard.dart';
import 'package:billket/core/models.dart';
import 'package:billket/core/subscription_service.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:billket/utils/type_to_confirm.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(sqfliteFfiInit);
  final repo = Repository.instance;
  final plan = SubscriptionService.instance;

  group('Plan quotas are enforced for every way of creating records', () {
    late Database db;
    late int biz;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
          options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema, singleInstance: false));
      AppDatabase.instance.useDatabaseForTesting(db);
      await AppDatabase.instance.migrateForTesting(db);
      biz = await repo.createBusiness(Business(name: 'Shop', state: 'Karnataka', taxRegistered: false, invoicePrefix: 'INV-', phone: '9812345678'));
      repo.session.businessId = biz;
      await plan.setSubscription(tier: SubscriptionTier.free, expiresAt: DateTime.now().add(const Duration(days: 300)));
      plan.debugForceQuotaChecks(true);
    });
    tearDown(() async {
      plan.debugForceQuotaChecks(false);
      await db.close();
    });

    Future<int> sell({String? date}) {
      final quote = BillingEngine.calculateQuote(
        lines: [LineCalcInput(quantity: 1, price: 1000, gstRate: 0)],
        invoiceDiscount: const InvoiceDiscountInput.none(),
        gstEnabled: false, businessTaxRegistered: false, businessState: 'Karnataka', customerState: 'Karnataka',
      );
      return repo.finalizeSale(
        businessId: biz, number: 'INV-${DateTime.now().microsecondsSinceEpoch}', customerId: null,
        customerName: 'Walk-in', date: date ?? todayIso(), gstType: 'intra', quote: quote,
        lines: const [], amountPaid: quote.total.paise,
      );
    }

    test('Free plan: the 11th sales bill of the year is refused with a quota error', () async {
      for (var i = 0; i < 10; i++) {
        await sell();
      }
      await expectLater(sell(), throwsA(isA<PlanQuotaExceeded>()
          .having((e) => e.kind, 'kind', 'invoice')
          .having((e) => e.limit, 'limit', 10)
          .having((e) => e.used, 'used', 10)));
    });

    test('bills from last year do not count toward this year', () async {
      final lastYear = '${DateTime.now().year - 1}-06-01';
      for (var i = 0; i < 10; i++) {
        await sell(date: lastYear);
      }
      expect(await sell(), greaterThan(0));
      expect(await repo.getInvoicesCountThisYear(biz), 1);
    });

    test('customers, suppliers and items stop at the plan limit', () async {
      for (var i = 0; i < 50; i++) {
        await repo.upsertCustomer(Customer(name: 'C$i'), businessIdOverride: biz);
      }
      await expectLater(repo.upsertCustomer(Customer(name: 'One more'), businessIdOverride: biz),
          throwsA(isA<PlanQuotaExceeded>().having((e) => e.kind, 'kind', 'customer')));
      for (var i = 0; i < 100; i++) {
        await repo.upsertProduct(Product(name: 'P$i'), businessIdOverride: biz);
      }
      await expectLater(repo.upsertProduct(Product(name: 'Extra'), businessIdOverride: biz),
          throwsA(isA<PlanQuotaExceeded>().having((e) => e.kind, 'kind', 'item')));
      // Editing an existing one is always allowed.
      final c = (await repo.customers(biz)).first..name = 'Renamed';
      expect(await repo.upsertCustomer(c, businessIdOverride: biz), c.id);
    });

    test('paid plans are not limited; the superuser number never is', () async {
      await plan.setSubscription(tier: SubscriptionTier.starter, expiresAt: DateTime.now().add(const Duration(days: 300)));
      for (var i = 0; i < 12; i++) {
        await sell();
      }
      await plan.setSubscription(tier: SubscriptionTier.free, expiresAt: DateTime.now().add(const Duration(days: 300)));
      await db.update('businesses', {'business_phone': '999999999'}, where: 'id = ?', whereArgs: [biz]);
      expect(await sell(), greaterThan(0));
    });
  });

  group('Login lock: 3 wrong tries lock for 30 minutes', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('counts down, locks, then unlocks after 30 minutes', () async {
      final t0 = DateTime(2026, 12, 3, 10);
      expect(await LoginGuard.recordFailure('otp.9812345678', now: t0), 2);
      expect(await LoginGuard.recordFailure('otp.9812345678', now: t0), 1);
      expect(await LoginGuard.recordFailure('otp.9812345678', now: t0), 0);
      final left = await LoginGuard.lockedFor('otp.9812345678', now: t0.add(const Duration(minutes: 5)));
      expect(left, const Duration(minutes: 25));
      expect(LoginGuard.lockedMessage(left!), contains('25 minutes'));
      expect(await LoginGuard.lockedFor('otp.9812345678', now: t0.add(const Duration(minutes: 31))), isNull);
      expect(await LoginGuard.recordFailure('otp.9812345678', now: t0.add(const Duration(minutes: 32))), 2,
          reason: 'fresh count after the lock ends');
    });

    test('a correct login clears the count; the lock survives restarts (stored on the phone)', () async {
      await LoginGuard.recordFailure('app_pin');
      await LoginGuard.recordFailure('app_pin');
      await LoginGuard.recordSuccess('app_pin');
      expect(await LoginGuard.recordFailure('app_pin'), 2);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('login_guard.app_pin.count'), 1);
    });

    test('owner superuser and Play reviewer numbers are exempt', () {
      expect(LoginGuard.isExempt('999999999'), isTrue);
      expect(LoginGuard.isExempt('+91 99999 99999'), isTrue);
      expect(LoginGuard.isExempt('9812345678'), isFalse);
    });
  });

  group('Deleting needs the business name', () {
    test('matching ignores case and extra spaces, nothing else', () {
      expect(businessNameMatches('  sharma   super mart ', 'Sharma Super Mart'), isTrue);
      expect(businessNameMatches('Sharma Mart', 'Sharma Super Mart'), isFalse);
      expect(businessNameMatches('DELETE', 'Sharma Super Mart'), isFalse);
      expect(businessNameMatches('', ''), isFalse);
    });

    testWidgets('the delete button stays disabled until the name matches', (tester) async {
      bool? result;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
        builder: (ctx) => TextButton(
          onPressed: () async => result = await confirmByTypingBusinessName(ctx,
              businessName: 'Sharma Super Mart', title: 'Delete?', message: 'Gone forever'),
          child: const Text('go'),
        ),
      ))));
      await tester.tap(find.text('go'));
      await tester.pumpAndSettle();
      FilledButton button() => tester.widget<FilledButton>(find.byKey(const Key('type_business_name_confirm')));
      expect(button().onPressed, isNull);
      await tester.enterText(find.byKey(const Key('type_business_name_field')), 'Sharma Mart');
      await tester.pump();
      expect(button().onPressed, isNull);
      expect(find.text('Does not match your business name'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('type_business_name_field')), 'sharma super mart');
      await tester.pump();
      expect(button().onPressed, isNotNull);
      await tester.tap(find.byKey(const Key('type_business_name_confirm')));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });
  });
}
