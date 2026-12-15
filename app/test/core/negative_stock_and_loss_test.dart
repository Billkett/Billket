import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/billing_engine.dart';
import 'package:billket/core/models.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:billket/core/dates.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('selling 5 of an item with 0 stock leaves stock at -5, and selling below cost is a loss', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema, singleInstance: false));
    AppDatabase.instance.useDatabaseForTesting(db);
    await AppDatabase.instance.migrateForTesting(db);
    final repo = Repository.instance;
    final biz = await repo.createBusiness(Business(name: 'Below Zero', state: 'Karnataka'));
    repo.session.businessId = biz;
    // Costs ₹100, sold at ₹0 (like today's INV-0025), no stock at all.
    final id = await repo.upsertProduct(Product(name: 'Desktop', salePrice: 0, purchasePrice: 10000, stock: 0), businessIdOverride: biz);

    final quote = BillingEngine.calculateQuote(
      lines: [LineCalcInput(quantity: 5, price: 0, gstRate: 0)],
      invoiceDiscount: const InvoiceDiscountInput.none(),
      gstEnabled: false, businessTaxRegistered: false, businessState: 'Karnataka', customerState: 'Karnataka',
    );
    await repo.finalizeSale(
      businessId: biz, number: 'BZ-1', customerId: null, customerName: 'Walk-in', date: todayIso(),
      gstType: 'intra', quote: quote, amountPaid: 0,
      lines: [InvoiceLine(productId: id, name: 'Desktop', quantity: 5, price: 0, taxable: 0, tax: 0, gstRate: 0)],
    );

    final p = (await repo.products(biz)).firstWhere((x) => x.id == id);
    expect(p.stock, -5, reason: 'sold 5 with no stock');

    final t = await repo.dashboardTotals(biz);
    final profit = t['taxableToday']! - t['cogsToday']! - t['expensesToday']!;
    expect(profit, -50000, reason: '5 sold at ₹0 that cost ₹100 each = ₹500 loss, shown as Net Loss');
    await db.close();
  });
}
