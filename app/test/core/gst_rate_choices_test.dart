import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/billing_engine.dart';
import 'package:billket/core/dates.dart';
import 'package:billket/core/models.dart';
import 'package:billket/core/money.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('0.25%, 3% and 40% are offered wherever GST is picked', () {
    expect(kGstRateChoices, containsAll([0, 0.25, 3, 5, 12, 18, 28, 40]));
    expect(gstRateText(0.25), '0.25');
    expect(gstRateText(5.0), '5');
    expect(gstRateText(40), '40');
    expect(gstRateText(7.5), '7.5');
  });

  test('bill maths for 0.25%, 3% and 40%, with tax added and tax included', () {
    Money tax(double rate, {bool incl = false}) {
      final q = BillingEngine.calculateQuote(
        lines: [LineCalcInput(quantity: 1, price: 100000, gstRate: rate, taxIncluded: incl)],
        invoiceDiscount: const InvoiceDiscountInput.none(),
        gstEnabled: true, businessTaxRegistered: true, businessState: 'Karnataka', customerState: 'Karnataka',
      );
      return Money(q.cgst.paise + q.sgst.paise);
    }
    expect(tax(0.25).paise, 250, reason: '0.25% of ₹1000 = ₹2.50');
    expect(tax(3).paise, 3000);
    expect(tax(40).paise, 40000);
    expect(tax(0.25, incl: true).paise, 249, reason: '₹1000 already includes 0.25% GST: ₹2.49');
  });

  test('an item at 0.25% keeps its rate through save, sale and sync', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema, singleInstance: false));
    AppDatabase.instance.useDatabaseForTesting(db);
    await AppDatabase.instance.migrateForTesting(db);
    final repo = Repository.instance;
    final biz = await repo.createBusiness(Business(name: 'Diamond House', state: 'Gujarat', taxRegistered: true, gstin: '24ABCDE1234F1Z5', invoicePrefix: 'DH-'));
    repo.session.businessId = biz;
    final id = await repo.upsertProduct(Product(name: 'Rough diamond', salePrice: 100000, stock: 5, gstRate: 0.25), businessIdOverride: biz);
    final saved = (await repo.products(biz)).firstWhere((p) => p.id == id);
    expect(saved.gstRate, 0.25);

    final quote = BillingEngine.calculateQuote(
      lines: [LineCalcInput(quantity: 1, price: 100000, gstRate: saved.gstRate)],
      invoiceDiscount: const InvoiceDiscountInput.none(),
      gstEnabled: true, businessTaxRegistered: true, businessState: 'Gujarat', customerState: 'Gujarat',
    );
    final invId = await repo.finalizeSale(
      businessId: biz, number: 'DH-1', customerId: null, customerName: 'Walk-in', date: todayIso(),
      gstType: 'intra', quote: quote, amountPaid: quote.total.paise,
      lines: [InvoiceLine(productId: id, name: 'Rough diamond', quantity: 1, price: 100000, taxable: 100000, tax: 250, gstRate: 0.25)],
    );
    final row = (await db.query('invoice_items', where: 'invoice_id = ?', whereArgs: [invId])).first;
    expect((row['gst_rate'] as num).toDouble(), 0.25);
    final queued = await db.query('sync_queue', where: "entity = 'invoice'");
    expect(queued.last['payload'].toString(), contains('0.25'));
    await db.close();
  });
}
