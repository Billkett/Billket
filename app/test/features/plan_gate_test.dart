import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/models.dart';
import 'package:billket/core/physical_barcode_scanner.dart';
import 'package:billket/core/session.dart';
import 'package:billket/core/subscription_service.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:billket/features/purchases/purchase_order_builder_screen.dart';
import 'package:billket/features/sales/delivery_challan_builder_screen.dart';
import 'package:billket/features/sales/quotation_builder_screen.dart';
import 'package:billket/features/sales/sales_order_builder_screen.dart';
import 'package:billket/features/subscription/plan_gate.dart';
import 'package:billket/l10n/app_localizations.dart';

void main() {
  final repo = Repository.instance;
  late Database db;
  late int businessId;

  setUpAll(() {
    sqfliteFfiInit();
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema, singleInstance: false));
    AppDatabase.instance.useDatabaseForTesting(db);
    businessId = await repo.createBusiness(Business(name: 'Shop', state: 'Karnataka'));
    repo.session.businessId = businessId;
  });

  tearDown(() async {
    await SubscriptionService.instance.reset();
    AppDatabase.instance.resetConnection();
  });

  Widget app(Widget home) => ChangeNotifierProvider<Session>.value(
        value: repo.session,
        child: MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            DefaultMaterialLocalizations.delegate,
            DefaultWidgetsLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: home,
        ),
      );

  Future<void> setTier(SubscriptionTier tier) => SubscriptionService.instance
      .setSubscription(tier: tier, expiresAt: DateTime.now().add(const Duration(days: 300)));

  final silverScreens = <String, Widget Function(int)>{
    'Sales Orders': (b) => SalesOrderBuilderScreen(businessId: b),
    'Purchase Orders': (b) => PurchaseOrderBuilderScreen(businessId: b),
    'Delivery Challans': (_) => const DeliveryChallanBuilderScreen(),
  };

  for (final e in silverScreens.entries) {
    testWidgets('${e.key}: locked on Free and Starter, opens on Silver', (tester) async {
      for (final tier in [SubscriptionTier.free, SubscriptionTier.starter]) {
        await setTier(tier);
        await tester.pumpWidget(app(e.value(businessId)));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(PlanLockedScreen), findsOneWidget, reason: '${e.key} on ${tier.name}');
      }
      await setTier(SubscriptionTier.silver);
      await tester.pumpWidget(app(e.value(businessId)));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(PlanLockedScreen), findsNothing);
    });
  }

  testWidgets('Estimates: locked on Free, open on Starter', (tester) async {
    await SubscriptionService.instance.reset();
    await tester.pumpWidget(app(QuotationBuilderScreen(businessId: businessId)));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(PlanLockedScreen), findsOneWidget);
    await setTier(SubscriptionTier.starter);
    await tester.pumpWidget(app(QuotationBuilderScreen(businessId: businessId)));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(PlanLockedScreen), findsNothing);
  });

  testWidgets('an expired Silver plan is treated as Free', (tester) async {
    await SubscriptionService.instance.setSubscription(
        tier: SubscriptionTier.silver, expiresAt: DateTime.now().subtract(const Duration(days: 1)));
    await tester.pumpWidget(app(SalesOrderBuilderScreen(businessId: businessId)));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(PlanLockedScreen), findsOneWidget);
  });

  testWidgets('barcode gun scans are ignored below Silver', (tester) async {
    final scanned = <String>[];
    Future<void> scanOnce() async {
      await tester.pumpWidget(app(PhysicalBarcodeScannerListener(
        onBarcodeScanned: scanned.add,
        child: const Scaffold(body: SizedBox()),
      )));
      PhysicalBarcodeScanner.instance.dispatchManual('8901234567890');
      await tester.pump();
    }

    await setTier(SubscriptionTier.starter);
    await scanOnce();
    expect(scanned, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();

    await setTier(SubscriptionTier.silver);
    await scanOnce();
    expect(scanned, ['8901234567890']);
  });
}
