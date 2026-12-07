// ignore_for_file: invalid_use_of_visible_for_testing_member
// Phone-side load test: a shop with 3,000 customers, 3,000 products and
// 15,000 bills in the app's own database (a real database file, like on a
// phone). Times the screens a shopkeeper uses every day.
//
// Run: flutter test test_perf/big_shop_perf_test.dart
// (kept out of test/ so the normal test run stays fast)
import 'dart:io';

import 'package:billket/core/billing_engine.dart';
import 'package:billket/core/dates.dart';
import 'package:billket/core/models.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const nCustomers = 3000;
const nProducts = 3000;
const nBills = 15000;

void main() {
  test('3,000 customers, 3,000 products, 15,000 bills', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({});
    final dir = await Directory.systemTemp.createTemp('billket_perf');
    final db = await databaseFactoryFfi.openDatabase('${dir.path}/billket.db',
        options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema));
    AppDatabase.instance.useDatabaseForTesting(db);
    final repo = Repository.instance;
    final biz = await repo.createBusiness(Business(
        name: 'Big Shop', state: 'Maharashtra', gstin: '27AABCU9603R1ZM', taxRegistered: true));
    repo.session.businessId = biz;

    final results = <String, double>{};
    Future<T> timed<T>(String name, Future<T> Function() fn) async {
      final sw = Stopwatch()..start();
      final r = await fn();
      results[name] = sw.elapsedMicroseconds / 1000;
      return r;
    }

    final load = Stopwatch()..start();
    final customers = <int>[];
    for (var i = 0; i < nCustomers; i++) {
      customers.add(await repo.upsertCustomer(Customer(
          name: 'Customer $i', phone: '9${(100000000 + i).toString().substring(1)}', state: 'Maharashtra')));
    }
    final products = <int>[];
    for (var i = 0; i < nProducts; i++) {
      products.add(await repo.upsertProduct(Product(
          name: 'Product $i', sku: 'SKU-$i', barcode: '890${(1000000000 + i)}',
          salePrice: 10000 + (i % 500) * 100, purchasePrice: 8000, stock: 1000000, hsn: '1905', gstRate: 18)));
    }
    final setupMs = load.elapsedMilliseconds;

    final saveTimes = <double>[];
    for (var i = 0; i < nBills; i++) {
      final lines = <InvoiceLine>[];
      final inputs = <LineCalcInput>[];
      for (var k = 0; k < 3; k++) {
        inputs.add(LineCalcInput(quantity: (1 + k).toDouble(), price: 11800, gstRate: 18));
      }
      final quote = BillingEngine.calculateQuote(
        lines: inputs,
        invoiceDiscount: const InvoiceDiscountInput.none(),
        businessState: 'Maharashtra',
        customerState: 'Maharashtra',
      );
      for (var k = 0; k < 3; k++) {
        final p = (i * 3 + k) % nProducts;
        lines.add(InvoiceLine(
          productId: products[p], name: 'Product $p', hsn: '1905', gstRate: 18,
          quantity: (1 + k).toDouble(), price: 11800,
          taxable: quote.lines[k].taxable.paise, tax: quote.lines[k].tax.paise));
      }
      final c = i % nCustomers;
      final sw = Stopwatch()..start();
      await repo.finalizeSale(
        businessId: biz,
        number: await repo.nextInvoiceNumber(biz, 'INV'),
        customerId: customers[c],
        customerName: 'Customer $c',
        date: isoDate(DateTime.now().subtract(Duration(days: i % 365))),
        gstType: 'intra',
        quote: quote,
        lines: lines,
        paymentMode: i % 3 == 0 ? null : 'Cash',
        amountPaid: i % 3 == 0 ? 0 : quote.total.paise,
      );
      saveTimes.add(sw.elapsedMicroseconds / 1000);
    }
    final loadMs = load.elapsedMilliseconds;
    saveTimes.sort();

    // The screens a shopkeeper opens every day.
    final cs = await timed('Customer list (3,000)', () => repo.customers(biz));
    final ps = await timed('Product list (3,000)', () => repo.products(biz));
    final inv = await timed('All bills list (15,000)', () => repo.invoices(biz));
    await timed('Home: recent 50 transactions', () => repo.recentTransactions(biz));
    await timed('Home: today totals', () => repo.dashboardTotals(biz));
    await timed('Home: this month performance', () => repo.dashboardPerformance(biz, 'month'));
    await timed('Home: receivables', () => repo.receivablesSummary(biz));
    await timed('Home: overdue bills', () => repo.overdueInvoicesSummary(biz));
    await timed('Home: low stock count', () => repo.lowStockCount(biz));
    await timed('GST summary (all bills)', () => repo.getGstTaxSummary(biz));
    await timed('Sales summary report (1 yr)', () => repo.salesSummaryReport(biz));
    await timed('Search "Customer 2999"', () => repo.globalSearch(biz, 'Customer 2999'));
    await timed('Customer ledger (5 bills)', () => repo.partyLedger(biz, 'customer', customers[2999]));
    await timed('Customer balance', () => repo.customerBalance(biz, customers[1234]));
    await timed('Scan barcode lookup', () => repo.productBySku(biz, '8901000002999'));
    await timed('Next bill number', () => repo.nextInvoiceNumber(biz, 'INV'));
    await timed('Open one bill', () => repo.invoice(biz, inv.first.id!));

    final file = File('${dir.path}/billket.db');
    final sizeMb = (await file.length()) / 1048576;
    final queued = (await db.rawQuery('SELECT COUNT(*) AS n FROM sync_queue')).first['n'];

    // ignore: avoid_print
    print('\n=== PHONE: $nCustomers customers, $nProducts products, $nBills bills ===');
    // ignore: avoid_print
    print('Loaded in ${(loadMs / 1000).toStringAsFixed(1)} s (customers+products ${(setupMs / 1000).toStringAsFixed(1)} s)');
    // ignore: avoid_print
    print('Saving one bill: median ${saveTimes[saveTimes.length ~/ 2].toStringAsFixed(1)} ms, '
        '95% under ${saveTimes[(saveTimes.length * 0.95).floor()].toStringAsFixed(1)} ms, '
        'slowest ${saveTimes.last.toStringAsFixed(1)} ms');
    for (final e in results.entries) {
      // ignore: avoid_print
      print('${e.key.padRight(32)} ${e.value.toStringAsFixed(1).padLeft(9)} ms');
    }
    // ignore: avoid_print
    print('Database file: ${sizeMb.toStringAsFixed(1)} MB; waiting in sync queue: $queued');

    expect(cs.length, nCustomers);
    expect(ps.length, nProducts);
    expect(inv.length, nBills);
    await db.close();
    await dir.delete(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 40)));
}
