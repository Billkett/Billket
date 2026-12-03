import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/billing_engine.dart';
import 'package:billket/core/dates.dart';
import 'package:billket/core/models.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';

/// Every figure on the home screen checked against a hand-worked example.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(sqfliteFfiInit);
  final repo = Repository.instance;
  late Database db;
  late int biz;
  late int rice;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema, singleInstance: false));
    AppDatabase.instance.useDatabaseForTesting(db);
    await AppDatabase.instance.migrateForTesting(db);
    biz = await repo.createBusiness(Business(name: 'Shop', state: 'Karnataka', taxRegistered: false, invoicePrefix: 'INV-'));
    repo.session.businessId = biz;
    // Bought at ₹60, sold at ₹100.
    rice = await repo.upsertProduct(
        Product(name: 'Rice', salePrice: 10000, purchasePrice: 6000, costAverage: 6000, stock: 100),
        businessIdOverride: biz);
  });
  tearDown(() async => db.close());

  Future<int> sell(double qty, {String? date}) {
    final quote = BillingEngine.calculateQuote(
      lines: [LineCalcInput(quantity: qty, price: 10000, gstRate: 0)],
      invoiceDiscount: const InvoiceDiscountInput.none(),
      gstEnabled: false,
      businessTaxRegistered: false,
      businessState: 'Karnataka',
      customerState: 'Karnataka',
    );
    return repo.finalizeSale(
      businessId: biz,
      number: 'INV-${DateTime.now().microsecondsSinceEpoch}',
      customerId: null,
      customerName: 'Walk-in',
      date: date ?? todayIso(),
      gstType: 'intra',
      quote: quote,
      lines: [InvoiceLine(productId: rice, name: 'Rice', quantity: qty, price: 10000, taxable: quote.lines[0].taxable.paise)],
      amountPaid: quote.total.paise,
    );
  }

  test('cancelled bills are not sales or profit', () async {
    await sell(3); // ₹300 sale, ₹180 cost
    final cancelled = await sell(2);
    await repo.cancelInvoice(biz, cancelled);
    final t = await repo.dashboardTotals(biz);
    expect(t['salesToday'], 30000);
    expect(t['cogsToday'], 18000);
    expect(t['taxableToday']! - t['cogsToday']! - t['expensesToday']!, 12000, reason: 'profit ₹120');
    final perf = await repo.dashboardPerformance(biz, 'Today');
    expect(perf.totals['salesToday'], 30000);
  });

  test('a sales return takes back its revenue and its cost: profit stays correct', () async {
    await sell(5); // revenue ₹500, cost ₹300
    await repo.finalizeReturn(TransactionReturn(
      businessId: biz, number: 'CN-1', partyType: 'customer', partyName: 'Walk-in', date: todayIso(),
      taxable: 20000, total: 20000,
      lines: [InvoiceLine(productId: rice, name: 'Rice', quantity: 2, price: 10000, taxable: 20000)],
    ));
    final t = await repo.dashboardTotals(biz);
    // Net: 3 sold → revenue ₹300, cost ₹180, profit ₹120.
    expect(t['taxableToday'], 30000);
    expect(t['cogsToday'], 18000);
    final pl = await repo.profitAndLossReport(biz, todayIso(), todayIso());
    expect(pl['netProfit'], 12000);
  });

  test('bank balance includes named bank accounts; stock value is realistic', () async {
    await repo.upsertBankAccount(BankAccount(bankName: 'HDFC', accountNumber: '1', openingBalance: 500000));
    await repo.upsertProduct(Product(name: 'New item', purchasePrice: 2500, stock: 4), businessIdOverride: biz);
    await repo.upsertProduct(Product(name: 'Oversold', purchasePrice: 1000, stock: -3), businessIdOverride: biz);
    final t = await repo.dashboardTotals(biz);
    expect(t['bank'], 500000);
    // Rice 100 × ₹60 + New item 4 × ₹25 (no average cost yet) + Oversold counted as 0.
    expect(t['stockValue'], 600000 + 10000);
    final sheet = await repo.balanceSheet(biz);
    expect(sheet['bank'], 500000);
    expect(sheet['stock'], 610000);
  });

  test('"This Month" is compared with the same days of last month', () async {
    final now = DateTime.now();
    final prevFirst = DateTime(now.year, now.month - 1, 1);
    final lastOfPrev = DateTime(now.year, now.month, 0);
    final lateInPrev = DateTime(now.year, now.month - 1, now.day + 1);
    await sell(1, date: isoDate(DateTime(now.year, now.month, 1))); // this month: ₹100
    await sell(1, date: isoDate(prevFirst)); // same span last month: ₹100
    if (!lateInPrev.isAfter(lastOfPrev)) {
      await sell(4, date: isoDate(lateInPrev)); // after the same span: not compared
    }
    final perf = await repo.dashboardPerformance(biz, 'This Month');
    expect(perf.salesTrend.formatted, '0.0%', reason: '₹100 vs ₹100, not vs the whole of last month');
  });
}
