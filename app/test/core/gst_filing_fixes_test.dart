import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/billing_engine.dart';
import 'package:billket/core/gst_reports_service.dart';
import 'package:billket/core/models.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';

/// GST filing fixes (2026-12-08): credit notes reach GSTR-1, cancelled bills
/// and credit notes are handled in GSTR-3B, HSN B2B/B2C split, real units,
/// no made-up HSN, empty sections left out.
void main() {
  final repo = Repository.instance;
  late Database db;
  late int bizId;
  late Business biz;
  late int regCust;
  late int walkIn;

  setUpAll(sqfliteFfiInit);

  Future<int> sell(int custId, String name, String state, {String hsn = '10063020', String unit = 'kg', int qty = 2}) async {
    final quote = BillingEngine.calculateQuote(
      lines: [LineCalcInput(quantity: qty.toDouble(), price: 100000, gstRate: 5)],
      invoiceDiscount: const InvoiceDiscountInput.none(),
      businessState: 'Karnataka',
      customerState: state,
    );
    final l = quote.lines.first;
    return repo.finalizeSale(
      businessId: bizId,
      number: await repo.nextInvoiceNumber(bizId, 'INV'),
      customerId: custId,
      customerName: name,
      date: '2026-11-10',
      gstType: state == 'Karnataka' ? 'intra' : 'inter',
      quote: quote,
      lines: [
        InvoiceLine(name: 'Rice', hsn: hsn, unit: unit, gstRate: 5, quantity: qty.toDouble(), price: 100000, taxable: l.taxable.paise, tax: l.tax.paise),
      ],
      paymentMode: 'Cash',
      amountPaid: quote.total.paise,
    );
  }

  Future<void> creditNote(int invoiceId, int custId, String name) async {
    await repo.finalizeReturn(TransactionReturn(
      businessId: bizId,
      number: 'CN-0001',
      invoiceId: invoiceId,
      partyId: custId,
      partyName: name,
      partyType: 'customer',
      date: '2026-11-12',
      taxable: 100000,
      tax: 5000,
      total: 105000,
      lines: [InvoiceLine(name: 'Rice', hsn: '10063020', unit: 'kg', gstRate: 5, quantity: 1, price: 100000, taxable: 100000, tax: 5000)],
    ));
  }

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema));
    AppDatabase.instance.useDatabaseForTesting(db);
    bizId = await repo.createBusiness(Business(name: 'Kirana', gstin: '29ABCDE1234F1Z5', state: 'Karnataka', taxRegistered: true, currency: 'INR'));
    repo.session.businessId = bizId;
    biz = (await repo.getBusiness(bizId))!;
    regCust = await repo.upsertCustomer(Customer(name: 'Reg Buyer', gstin: '29BBBBB0000B1Z2', phone: '9000000001', state: 'Karnataka'), businessIdOverride: bizId);
    walkIn = await repo.upsertCustomer(Customer(name: 'Walk-in', phone: '9000000002', state: 'Karnataka'), businessIdOverride: bizId);
  });
  tearDown(() => db.close());

  Future<Map<String, dynamic>> gstr1() async => jsonDecode(await GstReportsService.instance
      .generateGstr1Json(business: biz, from: DateTime(2026, 11, 1), to: DateTime(2026, 11, 30))) as Map<String, dynamic>;

  test('credit note to a registered buyer is in CDNR with its tax', () async {
    final inv = await sell(regCust, 'Reg Buyer', 'Karnataka');
    await creditNote(inv, regCust, 'Reg Buyer');
    final data = await gstr1();
    final nt = (data['cdnr'] as List).single['nt'].single as Map<String, dynamic>;
    expect((data['cdnr'] as List).single['ctin'], '29BBBBB0000B1Z2');
    expect(nt['ntty'], 'C');
    expect(nt['inv_typ'], 'R');
    final det = nt['itms'][0]['itm_det'];
    expect(det['txval'], 1000.0);
    expect(det['camt'] + det['samt'], 50.0);
  });

  test('credit note to an unregistered buyer reduces B2C small', () async {
    final inv = await sell(walkIn, 'Walk-in', 'Karnataka'); // taxable 2000
    await creditNote(inv, walkIn, 'Walk-in'); // returns 1000
    final data = await gstr1();
    expect(data.containsKey('cdnr'), isFalse);
    final b2cs = (data['b2cs'] as List).single;
    expect(b2cs['txval'], 1000.0);
    expect(b2cs['camt'] + b2cs['samt'], 50.0);
  });

  test('HSN is split B2B / B2C with rate and the real unit', () async {
    await sell(regCust, 'Reg Buyer', 'Karnataka');
    await sell(walkIn, 'Walk-in', 'Karnataka', unit: 'pcs', hsn: '19053100');
    final hsn = (await gstr1())['hsn'] as Map<String, dynamic>;
    final b2b = (hsn['hsn_b2b'] as List).single;
    final b2c = (hsn['hsn_b2c'] as List).single;
    expect(b2b['hsn_sc'], '10063020');
    expect(b2b['uqc'], 'KGS');
    expect(b2b['rt'], 5);
    expect(b2c['uqc'], 'PCS');
  });

  test('a product with no HSN is never given a made-up code, and blocks the export', () async {
    await sell(walkIn, 'Walk-in', 'Karnataka', hsn: '');
    final hsnRows = await repo.getHsnSummary(bizId);
    expect(hsnRows.single.hsn, '');
    final issues = await GstReportsService.instance.auditGstr1Data(business: biz);
    expect(issues.any((i) => i.isError && i.title.startsWith('Missing HSN')), isTrue);
  });

  test('empty sections are left out (the portal rejects empty lists)', () async {
    await sell(walkIn, 'Walk-in', 'Karnataka');
    final data = await gstr1();
    for (final k in ['b2b', 'b2cl', 'cdnr', 'exp']) {
      expect(data.containsKey(k), isFalse, reason: k);
    }
    expect((data['hsn'] as Map).containsKey('hsn_b2b'), isFalse);
  });

  test('no export without a valid business GSTIN', () async {
    await repo.updateBusiness(biz.copyWith(gstin: ''));
    final noGst = (await repo.getBusiness(bizId))!;
    expect(() => GstReportsService.instance.generateGstr1Json(business: noGst), throwsException);
  });

  test('GSTR-3B: cancelled bills are not taxed and credit notes reduce tax', () async {
    final a = await sell(walkIn, 'Walk-in', 'Karnataka'); // 2000 + 100 tax
    final b = await sell(walkIn, 'Walk-in', 'Karnataka'); // 2000 + 100 tax
    await repo.cancelInvoice(bizId, b, reason: 'test');
    await creditNote(a, walkIn, 'Walk-in'); // -1000, -50 tax
    final data = jsonDecode(await GstReportsService.instance
        .generateGstr3bJson(business: biz, from: DateTime(2026, 11, 1), to: DateTime(2026, 11, 30))) as Map<String, dynamic>;
    final o = data['sup_details']['osup_det'];
    expect(o['txval'], 1000.0);
    expect(o['camt'] + o['samt'], 50.0);
  });
}
