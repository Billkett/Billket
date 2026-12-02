import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/billing_engine.dart';
import 'package:billket/core/models.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';

/// Two phones in one process: each has its own database, business and device id.
/// Changes queued on one phone are delivered to the other the way the server's
/// pull delivers them (entityId = the record's global uid).
class Phone {
  Phone(this.name, this.db, this.businessId);
  final String name;
  final Database db;
  final int businessId;
  int _delivered = 0;

  void activate() {
    AppDatabase.instance.useDatabaseForTesting(db);
    Repository.instance.session.businessId = businessId;
    Repository.instance.syncDeviceIdForTesting = 'device-$name';
  }

  /// Changes queued since the last call, in queue order, as the server returns them.
  Future<List<Map<String, dynamic>>> takeOutgoing() async {
    final rows = await db.query('sync_queue', where: 'id > ?', whereArgs: [_delivered], orderBy: 'id ASC');
    if (rows.isNotEmpty) _delivered = rows.last['id'] as int;
    return rows.map((r) {
      final payload = r['payload'] as String;
      final uid = (jsonDecode(payload) as Map)['uid'];
      return <String, dynamic>{
        'entity': r['entity'],
        'entityId': uid ?? r['entity_id'].toString(),
        'op': r['op'] == 'update' ? 'upsert' : r['op'],
        'payload': payload,
      };
    }).toList();
  }
}

void main() {
  final repo = Repository.instance;
  late Phone phoneA;
  late Phone phoneB;

  setUpAll(sqfliteFfiInit);

  Future<Phone> openPhone(String name) async {
    final db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: AppDatabase.instance.createSchema,
        singleInstance: false,
      ),
    );
    AppDatabase.instance.useDatabaseForTesting(db);
    await AppDatabase.instance.migrateForTesting(db);
    final bizId = await repo.createBusiness(Business(
      name: 'Shop',
      state: 'Karnataka',
      taxRegistered: true,
      invoicePrefix: 'INV-',
    ));
    final phone = Phone(name, db, bizId);
    phone.activate();
    await phone.takeOutgoing(); // business creation is not part of these scenarios
    return phone;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    phoneA = await openPhone('A');
    phoneB = await openPhone('B');
  });

  tearDown(() async {
    await phoneA.db.close();
    await phoneB.db.close();
  });

  Future<void> deliver(Phone to, List<Map<String, dynamic>> changes) async {
    to.activate();
    for (final c in changes) {
      await repo.reconcileRemoteChange(c);
    }
  }

  Future<int> sell(Phone phone, {required String number, required int? customerId, required String customerName,
      required int productId, required double qty, int price = 10000, int amountPaid = 0}) async {
    phone.activate();
    final quote = BillingEngine.calculateQuote(
      lines: [LineCalcInput(quantity: qty, price: price, gstRate: 0)],
      invoiceDiscount: const InvoiceDiscountInput.none(),
      gstEnabled: false,
      businessTaxRegistered: true,
      businessState: 'Karnataka',
      customerState: 'Karnataka',
    );
    return repo.finalizeSale(
      businessId: phone.businessId,
      number: number,
      customerId: customerId,
      customerName: customerName,
      date: '2026-12-01',
      gstType: 'intra',
      quote: quote,
      lines: [
        InvoiceLine(
          productId: productId,
          name: 'Rice 5kg',
          quantity: qty,
          price: price,
          taxable: quote.lines[0].taxable.paise,
          tax: quote.lines[0].tax.paise,
        ),
      ],
      amountPaid: amountPaid,
    );
  }

  Future<Map<String, Object?>> invoiceByNumber(Phone p, String number) async =>
      (await p.db.query('invoices', where: 'number = ?', whereArgs: [number])).single;

  Future<double> stockOf(Phone p, String name) async =>
      ((await p.db.query('products', where: 'name = ?', whereArgs: [name])).single['stock'] as num).toDouble();

  /// Phone A: customers Alpha (#1) and Beta (#2), product Rice (stock 50).
  /// Phone B already has its own customer Zeta (#1) before it receives anything,
  /// so the same local ids mean different customers on the two phones.
  Future<({int beta, int rice})> seedPhones() async {
    phoneA.activate();
    await repo.upsertCustomer(Customer(name: 'Alpha Traders', phone: '9000000001'), businessIdOverride: phoneA.businessId);
    final beta = await repo.upsertCustomer(Customer(name: 'Beta Stores', phone: '9000000002'), businessIdOverride: phoneA.businessId);
    final rice = await repo.upsertProduct(
      Product(name: 'Rice 5kg', sku: 'RICE5', salePrice: 10000, purchasePrice: 8000, stock: 50),
      businessIdOverride: phoneA.businessId,
    );
    phoneB.activate();
    await repo.upsertCustomer(Customer(name: 'Zeta Mart', phone: '9000000009'), businessIdOverride: phoneB.businessId);
    await phoneB.takeOutgoing();
    await deliver(phoneB, await phoneA.takeOutgoing());
    return (beta: beta, rice: rice);
  }

  test('a bill made on phone A appears on phone B with the right customer, stock and ledger', () async {
    final s = await seedPhones();
    await sell(phoneA, number: 'INV-0001', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 5);
    await deliver(phoneB, await phoneA.takeOutgoing());

    final inv = await invoiceByNumber(phoneB, 'INV-0001');
    final betaOnB = (await phoneB.db.query('customers', where: 'name = ?', whereArgs: ['Beta Stores'])).single['id'];
    expect(inv['customer_id'], betaOnB, reason: 'linked by uid, not by phone A\'s local id 2');
    expect(inv['total'], 50000);
    expect(inv['date'], '2026-12-01');
    expect(await stockOf(phoneB, 'Rice 5kg'), 45.0);
    final receivable = await phoneB.db.rawQuery(
        "SELECT SUM(debit) AS d FROM ledger WHERE account = ? AND ref_type = 'invoice'", ['customer:$betaOnB']);
    expect(receivable.single['d'], 50000);
  });

  test('an edit on phone A updates the bill, items and stock on phone B', () async {
    final s = await seedPhones();
    final invId = await sell(phoneA, number: 'INV-0001', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 5);
    await deliver(phoneB, await phoneA.takeOutgoing());

    phoneA.activate();
    final quote = BillingEngine.calculateQuote(
      lines: [LineCalcInput(quantity: 2, price: 10000, gstRate: 0)],
      invoiceDiscount: const InvoiceDiscountInput.none(),
      gstEnabled: false,
      businessTaxRegistered: true,
      businessState: 'Karnataka',
      customerState: 'Karnataka',
    );
    await repo.updateSale(
      businessId: phoneA.businessId,
      invoiceId: invId,
      number: 'INV-0001',
      customerId: s.beta,
      customerName: 'Beta Stores',
      date: '2026-12-02',
      gstType: 'intra',
      quote: quote,
      lines: [InvoiceLine(productId: s.rice, name: 'Rice 5kg', quantity: 2, price: 10000, taxable: 20000)],
      amountPaid: 0,
    );
    await deliver(phoneB, await phoneA.takeOutgoing());

    final inv = await invoiceByNumber(phoneB, 'INV-0001');
    expect(inv['total'], 20000);
    expect(inv['date'], '2026-12-02');
    final items = await phoneB.db.query('invoice_items', where: 'invoice_id = ?', whereArgs: [inv['id']]);
    expect(items.single['quantity'], 2.0);
    expect(await stockOf(phoneB, 'Rice 5kg'), 48.0);
  });

  test('cancelling on phone A cancels on phone B and keeps the bill details', () async {
    final s = await seedPhones();
    final invId = await sell(phoneA, number: 'INV-0001', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 5);
    await deliver(phoneB, await phoneA.takeOutgoing());

    phoneA.activate();
    await repo.cancelInvoice(phoneA.businessId, invId, reason: 'wrong item');
    await deliver(phoneB, await phoneA.takeOutgoing());

    final inv = await invoiceByNumber(phoneB, 'INV-0001');
    expect(inv['status'], 'Cancelled');
    expect(inv['total'], 50000, reason: 'total must not be zeroed');
    expect(inv['customer_name'], 'Beta Stores');
    expect(inv['date'], '2026-12-01');
    expect(await stockOf(phoneB, 'Rice 5kg'), 50.0, reason: 'stock restored like on phone A');
  });

  test('payments are applied once: no duplicates from echoes or repeated delivery', () async {
    final s = await seedPhones();
    final invId = await sell(phoneA, number: 'INV-0001', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 5);
    await deliver(phoneB, await phoneA.takeOutgoing());

    phoneA.activate();
    await repo.recordPayment(
      businessId: phoneA.businessId,
      partyType: 'customer',
      amount: 20000,
      date: '2026-12-01',
      mode: 'Cash',
      invoiceIds: [invId],
      partyId: s.beta,
      partyName: 'Beta Stores',
    );
    final changes = await phoneA.takeOutgoing();

    // The server sends phone A its own change back: nothing must change there.
    await deliver(phoneA, changes);
    expect(await phoneA.db.query('payments', where: "reference = 'receipt'"), hasLength(1));

    // Phone B may receive the same change twice (retry): applied once.
    await deliver(phoneB, changes);
    await deliver(phoneB, changes);
    final paymentsB = await phoneB.db.query('payments', where: "reference = 'receipt'");
    expect(paymentsB, hasLength(1));
    expect((await invoiceByNumber(phoneB, 'INV-0001'))['amount_paid'], 20000);
  });

  test('deleting a payment on phone A deletes it on phone B and restores the balance', () async {
    final s = await seedPhones();
    final invId = await sell(phoneA, number: 'INV-0001', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 5);
    phoneA.activate();
    final payId = await repo.recordPayment(
      businessId: phoneA.businessId,
      partyType: 'customer',
      amount: 20000,
      date: '2026-12-01',
      invoiceIds: [invId],
      partyId: s.beta,
      partyName: 'Beta Stores',
    );
    await deliver(phoneB, await phoneA.takeOutgoing());

    phoneA.activate();
    await repo.deletePayment(phoneA.businessId, payId);
    await deliver(phoneB, await phoneA.takeOutgoing());

    expect(await phoneB.db.query('payments', where: "reference = 'receipt'"), isEmpty);
    expect((await invoiceByNumber(phoneB, 'INV-0001'))['amount_paid'], 0);
    final zeroPayments = await phoneB.db.query('payments', where: 'amount = 0');
    expect(zeroPayments, isEmpty, reason: 'a delete must not create a ₹0 payment');
  });

  test('the same bill number issued on both phones keeps both bills', () async {
    final s = await seedPhones();
    final riceOnB = (await phoneB.db.query('products', where: 'name = ?', whereArgs: ['Rice 5kg'])).single['id'] as int;
    // Both phones are offline and issue INV-0001 to different customers.
    await sell(phoneB, number: 'INV-0001', customerId: null, customerName: 'Walk-in Customer', productId: riceOnB, qty: 1);
    await phoneB.takeOutgoing();
    await sell(phoneA, number: 'INV-0001', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 5);

    await deliver(phoneB, await phoneA.takeOutgoing());

    final bills = await phoneB.db.query('invoices', orderBy: 'number ASC');
    expect(bills.map((b) => [b['number'], b['customer_name']]).toList(), [
      ['INV-0001', 'Beta Stores'],
      ['INV-0001-2', 'Walk-in Customer'],
    ]);
    final resent = await phoneB.takeOutgoing();
    expect(resent.any((c) => jsonDecode(c['payload'] as String)['number'] == 'INV-0001-2'), isTrue,
        reason: 'phone B sends its renumbered bill to the cloud');
  });

  test('a clash with a bill already in the cloud keeps both until the cloud renumbers one', () async {
    final s = await seedPhones();
    final riceOnB = (await phoneB.db.query('products', where: 'name = ?', whereArgs: ['Rice 5kg'])).single['id'] as int;
    await sell(phoneB, number: 'INV-0001', customerId: null, customerName: 'Walk-in Customer', productId: riceOnB, qty: 1);
    await phoneB.db.update('sync_queue', {'status': 'synced'}); // phone B's bill reached the cloud first
    await phoneB.takeOutgoing();

    await sell(phoneA, number: 'INV-0001', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 5);
    final fromA = await phoneA.takeOutgoing();
    await deliver(phoneB, fromA);
    Future<List<List<Object?>>> bills(Phone p) async =>
        (await p.db.query('invoices', orderBy: 'number ASC')).map((b) => [b['number'], b['customer_name']]).toList();
    expect(await bills(phoneB), [
      ['INV-0001', 'Walk-in Customer'], // already in the cloud: untouched
      ['INV-0001-2', 'Beta Stores'], // temporary number until the cloud's correction
    ]);

    // The cloud renumbers phone A's later bill and sends the correction to everyone.
    final created = fromA.firstWhere((c) => c['entity'] == 'invoice');
    final corrected = Map<String, dynamic>.from(jsonDecode(created['payload'] as String) as Map)
      ..['number'] = 'INV-0001-2'
      ..['_serverAdjusted'] = true;
    final correction = {...created, 'payload': jsonEncode(corrected)};
    await deliver(phoneB, [correction]);
    await deliver(phoneA, [correction]);
    expect(await bills(phoneB), [
      ['INV-0001', 'Walk-in Customer'],
      ['INV-0001-2', 'Beta Stores'],
    ]);
    expect((await phoneA.db.query('invoices')).single['number'], 'INV-0001-2');
    expect(await phoneB.takeOutgoing(), isEmpty, reason: 'phone B must not renumber a bill the cloud already has');
  });

  test('a renumbering decided by the server is applied on the phone that made the bill', () async {
    final s = await seedPhones();
    await sell(phoneA, number: 'INV-0007', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 1);
    final sent = (await phoneA.takeOutgoing()).single;
    final adjusted = Map<String, dynamic>.from(jsonDecode(sent['payload'] as String) as Map)
      ..['number'] = 'INV-0007-2'
      ..['_serverAdjusted'] = true;
    await deliver(phoneA, [{...sent, 'payload': jsonEncode(adjusted)}]);
    final numbers = (await phoneA.db.query('invoices')).map((r) => r['number']).toList();
    expect(numbers, ['INV-0007-2']);
  });

  test('server rows with timestamps are stored as plain dates', () async {
    phoneB.activate();
    await repo.reconcileRemoteChange({
      'entity': 'invoice',
      'entityId': 'srv-1',
      'op': 'upsert',
      'payload': jsonEncode({
        'uid': 'srv-1',
        'number': 'WEB-1',
        'customerName': 'Web Customer',
        'date': '2026-12-01T00:00:00.000Z',
        'total': 1000,
        'subtotal': 1000,
        'items': [
          {'name': 'Service', 'quantity': 1, 'price': 1000}
        ],
        '_serverRow': true,
      }),
    });
    expect((await invoiceByNumber(phoneB, 'WEB-1'))['date'], '2026-12-01');
  });

  test('a parked remote change is applied on retry and not lost', () async {
    phoneB.activate();
    final change = {
      'entity': 'customer',
      'entityId': 'cust-uid-1',
      'op': 'upsert',
      'payload': jsonEncode({'uid': 'cust-uid-1', 'name': 'Parked Customer', 'phone': '9111111111'}),
    };
    await repo.parkRemoteChange(change, 'simulated failure');
    expect(await repo.retryParkedRemoteChanges(), 1);
    expect(await phoneB.db.query('customers', where: 'uid = ?', whereArgs: ['cust-uid-1']), hasLength(1));
    expect(await phoneB.db.query('sync_remote_failures'), isEmpty);
  });

  test('a stock adjustment on phone A is applied as a change, not an absolute value', () async {
    final s = await seedPhones();
    // Phone B sells 3 locally (not yet known to A).
    final riceOnB = (await phoneB.db.query('products', where: 'name = ?', whereArgs: ['Rice 5kg'])).single['id'] as int;
    await sell(phoneB, number: 'INV-0100', customerId: null, customerName: 'Walk-in Customer', productId: riceOnB, qty: 3);
    // Phone A receives 10 more bags.
    phoneA.activate();
    final riceA = Product.fromMap((await phoneA.db.query('products', where: 'id = ?', whereArgs: [s.rice])).single);
    await repo.adjustStock(riceA, 10, 'restock');
    await deliver(phoneB, await phoneA.takeOutgoing());
    expect(await stockOf(phoneB, 'Rice 5kg'), 57.0, reason: '50 - 3 sold on B + 10 restocked on A');
  });
}
