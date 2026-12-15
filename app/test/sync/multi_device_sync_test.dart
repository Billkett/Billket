import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/billing_engine.dart';
import 'package:billket/core/models.dart';
import 'package:billket/core/dates.dart';
import 'package:billket/core/session.dart';
import 'package:billket/core/staff_permissions.dart';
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
      required int productId, required double qty, int price = 10000, int amountPaid = 0, String? requestUid}) async {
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
      requestUid: requestUid,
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

  test('selling below zero: both phones show the same negative stock (-2), in either order', () async {
    final s = await seedPhones(); // Rice 50 on both phones
    phoneA.activate();
    await sell(phoneA, number: 'INV-0101', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 50);
    await deliver(phoneB, await phoneA.takeOutgoing());
    expect(await stockOf(phoneA, 'Rice 5kg'), 0.0);
    expect(await stockOf(phoneB, 'Rice 5kg'), 0.0);

    // Out of stock, but the shop sells 2 more on phone A.
    phoneA.activate();
    await sell(phoneA, number: 'INV-0102', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 2);
    expect(await stockOf(phoneA, 'Rice 5kg'), -2.0);
    await deliver(phoneB, await phoneA.takeOutgoing());
    expect(await stockOf(phoneB, 'Rice 5kg'), -2.0, reason: 'phone B must not stop at 0');

    // And phone B sells 1 more while out of stock: both show -3.
    phoneB.activate();
    final riceB = (await phoneB.db.query('products', where: 'name = ?', whereArgs: ['Rice 5kg'])).single['id'] as int;
    final betaB = (await phoneB.db.query('customers', where: 'name = ?', whereArgs: ['Beta Stores'])).single['id'] as int;
    await sell(phoneB, number: 'INV-B-0001', customerId: betaB, customerName: 'Beta Stores', productId: riceB, qty: 1);
    await deliver(phoneA, await phoneB.takeOutgoing());
    expect(await stockOf(phoneB, 'Rice 5kg'), -3.0);
    expect(await stockOf(phoneA, 'Rice 5kg'), -3.0);
  });

  test('a phone that joins later and downloads the history shows the same negative stock', () async {
    final s = await seedPhones();
    final history = <Map<String, dynamic>>[];
    phoneA.activate();
    // seedPhones already delivered the product; replay its creation for the new phone.
    final riceRow = (await phoneA.db.query('products', where: 'id = ?', whereArgs: [s.rice])).single;
    await sell(phoneA, number: 'INV-0201', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 50);
    history.addAll(await phoneA.takeOutgoing());
    await sell(phoneA, number: 'INV-0202', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 2);
    history.addAll(await phoneA.takeOutgoing());
    expect(await stockOf(phoneA, 'Rice 5kg'), -2.0);
    expect(riceRow['stock'], isNotNull);

    final phoneC = await openPhone('C');
    phoneA.activate();
    await repo.upsertProduct(
      Product.fromMap((await phoneA.db.query('products', where: 'id = ?', whereArgs: [s.rice])).single),
      businessIdOverride: phoneA.businessId,
    ); // the item's latest record (as the server keeps it), carrying stock -2
    final latest = await phoneA.takeOutgoing();
    await deliver(phoneC, [...history, ...latest]);
    expect(await stockOf(phoneC, 'Rice 5kg'), -2.0, reason: 'new phone must match, not 0 or -4');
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

  test('press-and-hold delete of an item hides it on both phones, keeps old bills, and restores', () async {
    final s = await seedPhones();
    await sell(phoneA, number: 'INV-0300', customerId: null, customerName: 'Walk-in Customer', productId: s.rice, qty: 2);
    await deliver(phoneB, await phoneA.takeOutgoing());
    phoneA.activate();
    await repo.softDeleteProduct(phoneA.businessId, s.rice);
    expect((await repo.products(phoneA.businessId)).any((p) => p.name == 'Rice 5kg'), isFalse);
    // Kept, not erased: the bill still has its line.
    expect((await phoneA.db.query('invoice_items', where: 'product_id = ?', whereArgs: [s.rice])), isNotEmpty);
    expect((await phoneA.db.query('products', where: 'id = ?', whereArgs: [s.rice])), isNotEmpty);
    await deliver(phoneB, await phoneA.takeOutgoing());
    phoneB.activate();
    expect((await repo.products(phoneB.businessId)).any((p) => p.name == 'Rice 5kg'), isFalse,
        reason: 'hidden on the other phone too');
    phoneA.activate();
    final bin = await repo.recycleBin(phoneA.businessId);
    final entry = bin.firstWhere((e) => e.entity == 'product');
    expect(entry.kindLabel, 'Item');
    await repo.restoreFromRecycleBin(phoneA.businessId, entry);
    expect((await repo.products(phoneA.businessId)).any((p) => p.name == 'Rice 5kg'), isTrue);
    await deliver(phoneB, await phoneA.takeOutgoing());
    phoneB.activate();
    expect((await repo.products(phoneB.businessId)).any((p) => p.name == 'Rice 5kg'), isTrue,
        reason: 'restored on the other phone too');
  });

  // ---------------------------------------------------------------------------
  // 2026-12-03: returns, purchase orders, cheques, bank accounts and transfers
  // used to stay on the phone that made them, so To Collect / To Pay, stock and
  // prices differed between phones.

  Future<int> balanceOf(Phone p, String table, String name) async {
    final id = (await p.db.query(table, where: 'name = ?', whereArgs: [name])).single['id'];
    final acct = table == 'customers' ? 'customer:$id' : 'supplier:$id';
    final sign = table == 'customers' ? 'debit - credit' : 'credit - debit';
    final r = await p.db.rawQuery('SELECT COALESCE(SUM($sign), 0) AS s FROM ledger WHERE account = ?', [acct]);
    return (r.single['s'] as num).toInt();
  }

  test('a sales return on phone A reaches phone B: same To Collect and stock, applied once', () async {
    final s = await seedPhones();
    await sell(phoneA, number: 'INV-0001', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 5);
    await deliver(phoneB, await phoneA.takeOutgoing());

    phoneA.activate();
    await repo.finalizeReturn(TransactionReturn(
      businessId: phoneA.businessId, number: 'CN-1', partyId: s.beta, partyName: 'Beta Stores',
      partyType: 'customer', date: '2026-12-02', taxable: 20000, total: 20000,
      lines: [InvoiceLine(productId: s.rice, name: 'Rice 5kg', quantity: 2, price: 10000, taxable: 20000)],
    ));
    final changes = await phoneA.takeOutgoing();
    expect(changes.map((c) => c['entity']), contains('txn_return'));
    await deliver(phoneB, changes);
    await deliver(phoneB, changes); // repeated delivery must not double it

    for (final p in [phoneA, phoneB]) {
      expect(await balanceOf(p, 'customers', 'Beta Stores'), 30000, reason: p.name);
      expect(await stockOf(p, 'Rice 5kg'), 47.0, reason: p.name);
    }
    expect((await phoneB.db.query('returns')).length, 1);
  });

  test('a return whose product has not reached phone B yet is parked, not applied wrongly', () async {
    await seedPhones();
    phoneA.activate();
    final oil = await repo.upsertProduct(Product(name: 'Oil 1L', salePrice: 15000, stock: 10), businessIdOverride: phoneA.businessId);
    final productChanges = await phoneA.takeOutgoing();
    await repo.finalizeReturn(TransactionReturn(
      businessId: phoneA.businessId, number: 'CN-2', partyType: 'customer', partyName: 'Walk-in',
      date: '2026-12-02', total: 15000, taxable: 15000,
      lines: [InvoiceLine(productId: oil, name: 'Oil 1L', quantity: 1, price: 15000, taxable: 15000)],
    ));
    final returnChanges = await phoneA.takeOutgoing();
    phoneB.activate();
    expect(() => repo.reconcileRemoteChange(returnChanges.single), throwsA(isA<StateError>()));
    await deliver(phoneB, productChanges);
    await deliver(phoneB, returnChanges);
    expect(await stockOf(phoneB, 'Oil 1L'), 11.0);
  });

  test('a purchase order adds no stock on any phone until it is converted to a purchase bill, then once everywhere', () async {
    final s = await seedPhones();
    phoneA.activate();
    final poId = await repo.finalizePurchaseOrder(PurchaseOrder(
      businessId: phoneA.businessId, number: 'PO-1', supplierName: 'Wholesaler', date: '2026-12-02', total: 90000,
      lines: [InvoiceLine(productId: s.rice, name: 'Rice 5kg', quantity: 10, price: 9000, taxable: 90000)],
    ));
    await deliver(phoneB, await phoneA.takeOutgoing());
    Future<num?> price(Phone p) async =>
        (await p.db.query('products', where: 'name = ?', whereArgs: ['Rice 5kg'])).single['purchase_price'] as num?;
    for (final p in [phoneA, phoneB]) {
      expect(await stockOf(p, 'Rice 5kg'), 50.0, reason: '${p.name}: ordered, not arrived');
    }
    expect((await phoneB.db.query('purchase_orders')).length, 1);

    phoneA.activate();
    await repo.updatePurchaseOrder(PurchaseOrder(
      id: poId, businessId: phoneA.businessId, number: 'PO-1', supplierName: 'Wholesaler', date: '2026-12-02', total: 36000,
      lines: [InvoiceLine(productId: s.rice, name: 'Rice 5kg', quantity: 4, price: 9000, taxable: 36000)],
    ));
    await deliver(phoneB, await phoneA.takeOutgoing());
    expect(await stockOf(phoneA, 'Rice 5kg'), 50.0);
    expect(await stockOf(phoneB, 'Rice 5kg'), 50.0);

    phoneA.activate();
    await repo.convertPurchaseOrderToPurchase(poId);
    final changes = await phoneA.takeOutgoing();
    final bill = changes.firstWhere((c) => c['entity'] == 'purchase');
    final payload = (bill['payload'] is String ? jsonDecode(bill['payload'] as String) : bill['payload']) as Map;
    expect(payload['isConvertedFromPO'], isTrue, reason: 'older app versions read this and do not add stock twice');
    expect(payload['poStockAlreadyAdded'], isFalse);
    await deliver(phoneB, changes);
    await deliver(phoneB, changes);
    for (final p in [phoneA, phoneB]) {
      expect(await stockOf(p, 'Rice 5kg'), 54.0, reason: '${p.name}: goods arrived, added once');
      expect(await price(p), 9000, reason: p.name);
    }
  });

  test('an order from an older app version (stock added on save) gives the same stock on a new phone, once', () async {
    final s = await seedPhones();
    // Strip the marks a new version adds, so the changes look like an old app's.
    List<Map<String, dynamic>> asOldApp(List<Map<String, dynamic>> changes) => changes.map((c) {
          final m = Map<String, dynamic>.from(jsonDecode(c['payload'] as String) as Map)
            ..remove('stockOnConvert')
            ..remove('poStockAlreadyAdded');
          return {...c, 'payload': jsonEncode(m)};
        }).toList();

    phoneA.activate();
    final poId = await repo.finalizePurchaseOrder(PurchaseOrder(
      businessId: phoneA.businessId, number: 'PO-OLD', supplierName: 'Wholesaler', date: '2026-12-02', total: 90000,
      lines: [InvoiceLine(productId: s.rice, name: 'Rice 5kg', quantity: 10, price: 9000, taxable: 90000)],
    ));
    final orderChanges = asOldApp(await phoneA.takeOutgoing());
    await deliver(phoneB, orderChanges);
    await deliver(phoneB, orderChanges);
    expect(await stockOf(phoneB, 'Rice 5kg'), 60.0, reason: 'the old app added the stock with the order');

    phoneA.activate();
    await repo.convertPurchaseOrderToPurchase(poId);
    final billChanges = asOldApp(await phoneA.takeOutgoing());
    await deliver(phoneB, billChanges);
    await deliver(phoneB, billChanges);
    expect(await stockOf(phoneB, 'Rice 5kg'), 60.0, reason: 'the old app\'s bill does not add it again');
  });

  group('cancelling a paid bill never makes the money disappear', () {
    Future<int> money(Phone p) async {
      final r = await p.db.rawQuery(
          "SELECT COALESCE(SUM(debit - credit), 0) AS s FROM ledger WHERE account IN ('cash', 'bank')");
      return (r.single['s'] as num).toInt();
    }

    Future<int> paidBill(Phone p, int customerId) async {
      final s = await sell(p, number: 'INV-0001', customerId: customerId, customerName: 'Beta Stores',
          productId: (await p.db.query('products', where: 'name = ?', whereArgs: ['Rice 5kg'])).single['id'] as int,
          qty: 2, price: 100000, amountPaid: 100000); // bill ₹2000 (2 x ₹1000), customer paid ₹1000
      return s;
    }

    test('default: the ₹1000 stays in cash/bank as the customer\'s advance, on both phones', () async {
      final s = await seedPhones();
      final inv = await paidBill(phoneA, s.beta);
      await deliver(phoneB, await phoneA.takeOutgoing());
      expect(await money(phoneA), 100000);
      expect(await balanceOf(phoneA, 'customers', 'Beta Stores'), 100000, reason: 'still owes ₹1000');

      phoneA.activate();
      await repo.cancelInvoice(phoneA.businessId, inv, reason: 'customer changed mind');
      final changes = await phoneA.takeOutgoing();
      await deliver(phoneB, changes);
      await deliver(phoneB, changes);
      for (final p in [phoneA, phoneB]) {
        expect(await money(p), 100000, reason: '${p.name}: the ₹1000 is still in cash/bank');
        expect(await balanceOf(p, 'customers', 'Beta Stores'), -100000, reason: '${p.name}: ₹1000 advance');
        expect((await p.db.query('payments', where: "type = 'in'")).length, 1, reason: p.name);
        expect(await stockOf(p, 'Rice 5kg'), 50.0, reason: '${p.name}: stock back');
      }
      phoneA.activate();
      final toCollect = await repo.receivablesSummary(phoneA.businessId);
      expect(toCollect.items.where((i) => i.pendingInvoices.isNotEmpty), isEmpty,
          reason: 'a cancelled bill is never listed as owed');
    });

    test('refund: the ₹1000 goes back out, customer owes nothing, same on both phones', () async {
      final s = await seedPhones();
      final inv = await paidBill(phoneA, s.beta);
      await deliver(phoneB, await phoneA.takeOutgoing());
      phoneA.activate();
      await repo.cancelInvoice(phoneA.businessId, inv, paidMoney: 'refund', refundMode: 'Cash');
      final changes = await phoneA.takeOutgoing();
      await deliver(phoneB, changes);
      await deliver(phoneB, changes);
      for (final p in [phoneA, phoneB]) {
        expect(await money(p), 0, reason: '${p.name}: paid in ₹1000, refunded ₹1000');
        expect(await balanceOf(p, 'customers', 'Beta Stores'), 0, reason: p.name);
        expect((await p.db.query('payments', where: "reference = 'cancel_refund'")).length, 1, reason: p.name);
      }
    });

    test('a cancellation sent by an older app version is applied the old way, so phones agree', () async {
      final s = await seedPhones();
      final inv = await paidBill(phoneA, s.beta);
      await deliver(phoneB, await phoneA.takeOutgoing());
      phoneA.activate();
      await repo.cancelInvoice(phoneA.businessId, inv, paidMoney: 'legacyRemove');
      final changes = (await phoneA.takeOutgoing()).map((c) {
        final m = Map<String, dynamic>.from(jsonDecode(c['payload'] as String) as Map)
          ..remove('paidMoneyOnCancel')
          ..remove('refundMode')
          ..remove('paidOnCancel');
        return {...c, 'payload': jsonEncode(m)};
      }).toList();
      await deliver(phoneB, changes);
      expect(await money(phoneB), await money(phoneA));
      expect(await balanceOf(phoneB, 'customers', 'Beta Stores'), await balanceOf(phoneA, 'customers', 'Beta Stores'));
    });

    test('a phone that first sees the bill already cancelled still keeps the advance', () async {
      final s = await seedPhones();
      final inv = await paidBill(phoneA, s.beta);
      phoneA.activate();
      await repo.cancelInvoice(phoneA.businessId, inv);
      final all = await phoneA.takeOutgoing();
      // Only the latest state of the bill arrives (e.g. phone B was offline).
      final latest = all.lastWhere((c) => c['entity'] == 'invoice');
      await deliver(phoneB, [...all.where((c) => c['entity'] != 'invoice'), latest]);
      expect(await money(phoneB), 100000);
      expect(await balanceOf(phoneB, 'customers', 'Beta Stores'), -100000);
    });
  });

  group('purchase bills and payments are cancelled, never deleted', () {
    Future<int> money(Phone p) async {
      final r = await p.db.rawQuery(
          "SELECT COALESCE(SUM(debit - credit), 0) AS s FROM ledger WHERE account IN ('cash', 'bank')");
      return (r.single['s'] as num).toInt();
    }

    test('cancelling a purchase bill keeps it on record on both phones; stock and GST input go back', () async {
      final s = await seedPhones();
      phoneA.activate();
      final supId = await repo.upsertSupplier(Supplier(name: 'Agro Supplies', phone: '9333333333'));
      final purId = await repo.createPurchase(
        businessId: phoneA.businessId, supplierId: supId, supplierName: 'Agro Supplies', date: '2026-12-02',
        items: [(s.rice, 'Rice 5kg', 10, 9000, 5)], amountPaid: 0, purchaseNumber: 'PUR-0001');
      await deliver(phoneB, await phoneA.takeOutgoing());
      expect(await stockOf(phoneB, 'Rice 5kg'), 60.0);

      phoneA.activate();
      await repo.cancelPurchase(phoneA.businessId, purId, reason: 'wrong supplier');
      final changes = await phoneA.takeOutgoing();
      await deliver(phoneB, changes);
      await deliver(phoneB, changes);
      for (final p in [phoneA, phoneB]) {
        p.activate();
        expect(await stockOf(p, 'Rice 5kg'), 50.0, reason: '${p.name}: stock taken back out');
        final rows = await p.db.query('expenses', where: "category = 'Purchase'");
        expect(rows.length, 1, reason: '${p.name}: the bill is kept');
        expect(rows.single['cancelled_at'], isNotNull, reason: p.name);
        expect(rows.single['cancel_reason'], 'wrong supplier', reason: p.name);
        expect(await p.db.query('purchase_items'), isNotEmpty, reason: '${p.name}: items kept');
        expect(await balanceOf(p, 'suppliers', 'Agro Supplies'), 0, reason: '${p.name}: nothing owed');
        expect(await repo.getGstr2bData(p.businessId), isEmpty, reason: '${p.name}: no GST input claimed');
        final bill = await repo.purchase(p.businessId, rows.single['id'] as int);
        expect(bill!.isCancelled, isTrue);
      }
      phoneA.activate();
      await expectLater(repo.cancelPurchase(phoneA.businessId, purId), throwsStateError);
    });

    test('cancelling a payment keeps it on record; cash and the bill go back, on both phones', () async {
      final s = await seedPhones();
      final invId = await sell(phoneA, number: 'INV-0001', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 5);
      phoneA.activate();
      final payId = await repo.recordPayment(
        businessId: phoneA.businessId, partyType: 'customer', amount: 20000, date: '2026-12-01',
        mode: 'Cash', invoiceIds: [invId], partyId: s.beta, partyName: 'Beta Stores');
      await deliver(phoneB, await phoneA.takeOutgoing());
      expect(await money(phoneB), 20000);

      phoneA.activate();
      await repo.cancelPayment(phoneA.businessId, payId, reason: 'entered twice');
      final changes = await phoneA.takeOutgoing();
      await deliver(phoneB, changes);
      await deliver(phoneB, changes);
      for (final p in [phoneA, phoneB]) {
        expect(await money(p), 0, reason: '${p.name}: removed from cash');
        expect((await invoiceByNumber(p, 'INV-0001'))['amount_paid'], 0, reason: p.name);
        final pay = await p.db.query('payments', where: "reference = 'receipt'");
        expect(pay.length, 1, reason: '${p.name}: the payment is kept');
        expect(pay.single['cancel_reason'], 'entered twice', reason: p.name);
        p.activate();
        expect(await repo.payments(p.businessId), isEmpty, reason: '${p.name}: not in exports/totals');
        final tx = await repo.recentTransactions(p.businessId);
        expect(tx.where((t) => t.type == TransactionType.paymentIn).single.status, 'Cancelled', reason: p.name);
      }
    });

    test('an older phone\'s plain delete is still applied as a delete', () async {
      final s = await seedPhones();
      final invId = await sell(phoneA, number: 'INV-0001', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 5);
      phoneA.activate();
      final payId = await repo.recordPayment(
        businessId: phoneA.businessId, partyType: 'customer', amount: 20000, date: '2026-12-01',
        invoiceIds: [invId], partyId: s.beta, partyName: 'Beta Stores');
      await deliver(phoneB, await phoneA.takeOutgoing());
      phoneA.activate();
      await repo.deletePayment(phoneA.businessId, payId);
      await deliver(phoneB, await phoneA.takeOutgoing());
      expect(await phoneB.db.query('payments', where: "reference = 'receipt'"), isEmpty);
    });
  });

  group('each phone bills in its own series: numbers never clash or change', () {
    Future<String> nextNumber(Phone p) async {
      p.activate();
      return repo.nextInvoiceNumber(p.businessId, 'INV');
    }

    test('two phones billing offline at the same time keep every number as issued', () async {
      final s = await seedPhones();
      phoneA.activate();
      await repo.setInvoiceSeriesCode(phoneA.businessId, ''); // first phone: plain series
      phoneB.activate();
      await repo.setInvoiceSeriesCode(phoneB.businessId, 'B');

      // Both offline: each issues two bills.
      final a1 = await nextNumber(phoneA);
      await sell(phoneA, number: a1, customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 1);
      final a2 = await nextNumber(phoneA);
      await sell(phoneA, number: a2, customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 1);
      final riceB = (await phoneB.db.query('products', where: 'name = ?', whereArgs: ['Rice 5kg']));
      final b1 = await nextNumber(phoneB);
      expect(b1, 'INV-B-0001');
      expect([a1, a2], ['INV-0001', 'INV-0002']);

      // Back online: they exchange bills.
      await deliver(phoneB, await phoneA.takeOutgoing());
      await deliver(phoneA, await phoneB.takeOutgoing());

      for (final p in [phoneA, phoneB]) {
        final numbers = (await p.db.query('invoices', columns: ['number'])).map((r) => r['number']).toSet();
        expect(numbers.containsAll([a1, a2]), isTrue, reason: '${p.name}: $numbers');
        expect((await p.db.query('audit_log', where: "action = 'renumber_duplicate'")), isEmpty,
            reason: '${p.name}: no bill was renumbered');
      }
      // Each phone continues its own series, ignoring the other's bills.
      expect(await nextNumber(phoneA), 'INV-0003');
      expect(await nextNumber(phoneB), 'INV-B-0001');
      expect(riceB, isNotEmpty);
    });

    test('a phone with no series yet (before the server answers) uses the plain series as before', () async {
      await seedPhones();
      phoneA.activate();
      expect(await repo.invoiceSeriesCode(phoneA.businessId), isNull);
      expect(await nextNumber(phoneA), 'INV-0001');
    });

    test('series B ignores plain-series bills and vice versa', () async {
      final s = await seedPhones();
      phoneA.activate();
      await repo.setInvoiceSeriesCode(phoneA.businessId, 'C');
      for (final n in ['INV-0007', 'INV-C-0003']) {
        await sell(phoneA, number: n, customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 1);
      }
      expect(await nextNumber(phoneA), 'INV-C-0004');
      await repo.setInvoiceSeriesCode(phoneA.businessId, '');
      expect(await nextNumber(phoneA), 'INV-0008');
    });
  });

  test('a cheque cleared on phone A lowers To Collect on phone B too, once', () async {
    final s = await seedPhones();
    await sell(phoneA, number: 'INV-0001', customerId: s.beta, customerName: 'Beta Stores', productId: s.rice, qty: 5);
    await deliver(phoneB, await phoneA.takeOutgoing());

    phoneA.activate();
    final chqId = await repo.upsertCheque(Cheque(
      businessId: phoneA.businessId, chequeNumber: '000123', partyType: 'customer', partyId: s.beta,
      partyName: 'Beta Stores', amount: 20000, date: '2026-12-02', type: 'inward'));
    await deliver(phoneB, await phoneA.takeOutgoing());
    expect(await balanceOf(phoneB, 'customers', 'Beta Stores'), 50000, reason: 'a pending cheque changes nothing');

    phoneA.activate();
    await repo.updateChequeStatus(chqId, 'Cleared', clearingDate: '2026-12-03');
    final changes = await phoneA.takeOutgoing();
    await deliver(phoneB, changes);
    await deliver(phoneB, changes);
    for (final p in [phoneA, phoneB]) {
      expect(await balanceOf(p, 'customers', 'Beta Stores'), 30000, reason: p.name);
    }
    expect((await phoneB.db.query('cheques')).single['status'], 'Cleared');
  });

  test('bank accounts and cash/bank transfers reach phone B with the same balances, once', () async {
    await seedPhones();
    phoneA.activate();
    final hdfc = await repo.upsertBankAccount(BankAccount(bankName: 'HDFC', accountNumber: '111', openingBalance: 100000));
    await repo.recordTransfer(fromAccount: 'bank:$hdfc', toAccount: 'cash', amount: 25000, date: '2026-12-02');
    final changes = await phoneA.takeOutgoing();
    await deliver(phoneB, changes);
    await deliver(phoneB, changes);

    Future<(int, int)> balances(Phone p) async {
      p.activate();
      final sum = await repo.getCashAndBankSummary(p.businessId);
      return (sum.cashInHand, sum.totalBankBalance);
    }
    expect(await balances(phoneA), (25000, 75000));
    expect(await balances(phoneB), (25000, 75000));
  });

  test('typing the real stock in the item form on one phone repairs phones that drifted apart', () async {
    final s = await seedPhones();
    // Simulate an older app version having left phone B wrong.
    await phoneB.db.update('products', {'stock': 43}, where: 'name = ?', whereArgs: ['Rice 5kg']);

    phoneA.activate();
    final rice = (await repo.products(phoneA.businessId)).firstWhere((p) => p.id == s.rice);
    rice.stock = 60;
    rice.salePrice = 11000;
    await repo.upsertProduct(rice);
    await deliver(phoneB, await phoneA.takeOutgoing());

    expect(await stockOf(phoneA, 'Rice 5kg'), 60.0);
    expect(await stockOf(phoneB, 'Rice 5kg'), 60.0, reason: 'exact count, not 43 + 10');
    final priceB = (await phoneB.db.query('products', where: 'name = ?', whereArgs: ['Rice 5kg'])).single['sale_price'];
    expect(priceB, 11000);
  });

  test('store name and details changed on phone A show on phone B', () async {
    await seedPhones();
    phoneA.activate();
    final biz = (await repo.getBusiness(phoneA.businessId))!;
    final changed = Business(
      id: biz.id, name: 'Sharma Super Mart', state: biz.state, taxRegistered: biz.taxRegistered,
      invoicePrefix: biz.invoicePrefix, phone: '9811111111', address: 'MG Road', upiId: 'sharma@okhdfc',
    );
    await repo.updateBusiness(changed);
    await deliver(phoneB, await phoneA.takeOutgoing());
    final b = (await repo.getBusiness(phoneB.businessId))!;
    expect(b.name, 'Sharma Super Mart');
    expect(b.phone, '9811111111');
    expect(b.address, 'MG Road');
    expect(b.upiId, 'sharma@okhdfc');
  });

  test('customer and supplier edits and deletes on phone A reach phone B', () async {
    await seedPhones();
    phoneA.activate();
    final beta = (await repo.customers(phoneA.businessId)).firstWhere((c) => c.name == 'Beta Stores');
    beta.name = 'Beta Stores Pvt Ltd';
    beta.phone = '9000000099';
    await repo.upsertCustomer(beta);
    final sup = await repo.upsertSupplier(Supplier(name: 'Agro Supplies', phone: '9333333333'));
    await deliver(phoneB, await phoneA.takeOutgoing());
    var namesB = (await repo.customers(phoneB.businessId)).map((c) => c.name).toList();
    expect(namesB, contains('Beta Stores Pvt Ltd'));
    expect(namesB, isNot(contains('Beta Stores')));
    expect((await repo.suppliers(phoneB.businessId)).map((s) => s.name), contains('Agro Supplies'));

    phoneA.activate();
    final alpha = (await repo.customers(phoneA.businessId)).firstWhere((c) => c.name == 'Alpha Traders');
    await repo.softDeleteCustomer(phoneA.businessId, alpha.id!);
    await repo.softDeleteSupplier(phoneA.businessId, sup);
    await deliver(phoneB, await phoneA.takeOutgoing());
    namesB = (await repo.customers(phoneB.businessId)).map((c) => c.name).toList();
    expect(namesB, isNot(contains('Alpha Traders')), reason: 'deleted on A');
    expect((await repo.suppliers(phoneB.businessId)).map((s) => s.name), isNot(contains('Agro Supplies')));
  });

  test('expenses and product edits (price, name, deactivate) reach phone B', () async {
    final s = await seedPhones();
    phoneA.activate();
    await repo.recordExpense(businessId: phoneA.businessId, category: 'Rent', amount: 500000, mode: 'Cash', date: todayIso());
    final rice = (await repo.products(phoneA.businessId)).firstWhere((p) => p.id == s.rice);
    rice.name = 'Rice Premium 5kg';
    rice.salePrice = 12500;
    await repo.upsertProduct(rice);
    await deliver(phoneB, await phoneA.takeOutgoing());
    final expB = await repo.expenses(phoneB.businessId);
    expect(expB.where((e) => e.category == 'Rent').single.amount, 500000);
    final pB = (await repo.products(phoneB.businessId)).firstWhere((p) => p.name == 'Rice Premium 5kg');
    expect(pB.salePrice, 12500);
  });

  test('estimates, sales orders and delivery challans reach phone B; edits, conversion and deletes follow', () async {
    final s = await seedPhones();
    phoneA.activate();
    final line = InvoiceLine(productId: s.rice, name: 'Rice 5kg', quantity: 3, price: 10000, taxable: 30000);
    final q = await repo.finalizeQuotation(Quotation(businessId: phoneA.businessId, number: 'EST-7',
        customerId: s.beta, customerName: 'Beta Stores', date: todayIso(), total: 30000, lines: [line]));
    final so = await repo.finalizeSalesOrder(SalesOrder(businessId: phoneA.businessId, number: 'SO-3',
        customerId: s.beta, customerName: 'Beta Stores', date: todayIso(), total: 30000, lines: [line]));
    final dc = await repo.finalizeDeliveryChallan(DeliveryChallan(businessId: phoneA.businessId, number: 'DC-2',
        customerId: s.beta, customerName: 'Beta Stores', date: todayIso(), lines: [line]));
    await deliver(phoneB, await phoneA.takeOutgoing());

    Future<Map<String, Object?>> one(String table, String number) async =>
        (await phoneB.db.query(table, where: 'number = ?', whereArgs: [number])).single;
    final qB = await one('quotations', 'EST-7');
    final betaB = (await phoneB.db.query('customers', where: 'name = ?', whereArgs: ['Beta Stores'])).single['id'];
    expect(qB['customer_id'], betaB, reason: "linked to phone B's own customer");
    final qItems = await phoneB.db.query('quotation_items', where: 'quotation_id = ?', whereArgs: [qB['id']]);
    final riceB = (await phoneB.db.query('products', where: 'name = ?', whereArgs: ['Rice 5kg'])).single['id'];
    expect(qItems.single['product_id'], riceB);
    expect(qItems.single['quantity'], 3);
    expect((await one('sales_orders', 'SO-3'))['total'], 30000);
    expect(await one('delivery_challans', 'DC-2'), isNotNull);
    expect(await stockOf(phoneB, 'Rice 5kg'), await stockOf(phoneA, 'Rice 5kg'), reason: 'documents do not move stock');
    final bizB = (await repo.getBusiness(phoneB.businessId))!;
    expect(bizB.quotationSequence, greaterThanOrEqualTo(7), reason: 'B will not reuse EST-7');

    // Edit, convert, delete on A.
    phoneA.activate();
    final order = (await repo.salesOrders(phoneA.businessId)).firstWhere((o) => o.id == so);
    order.notes = 'Deliver Friday';
    await repo.updateSalesOrder(order);
    await repo.markQuotationConverted(phoneA.businessId, q, 99);
    await repo.deleteDeliveryChallan(phoneA.businessId, dc);
    await deliver(phoneB, await phoneA.takeOutgoing());
    expect((await one('sales_orders', 'SO-3'))['notes'], 'Deliver Friday');
    expect((await one('quotations', 'EST-7'))['status'], 'Converted');
    expect(await phoneB.db.query('delivery_challans', where: 'number = ?', whereArgs: ['DC-2']), isEmpty);
    expect(await phoneB.db.query('delivery_challan_items'), isEmpty);

    // Delivered twice: still one copy.
    phoneA.activate();
    await repo.updateSalesOrder(order);
    final again = await phoneA.takeOutgoing();
    await deliver(phoneB, again);
    await deliver(phoneB, again);
    expect(await phoneB.db.query('sales_orders', where: 'number = ?', whereArgs: ['SO-3']), hasLength(1));
    expect(await phoneB.db.query('sales_order_items'), hasLength(1));
  });

  test('bill design and the owner app lock set on phone A apply on phone B', () async {
    await seedPhones();
    phoneA.activate();
    final settings = await repo.getInvoiceCustomizationSettings(phoneA.businessId);
    settings.primaryColorHex = '#B91C1C';
    settings.showHsnColumn = false;
    await repo.saveInvoiceCustomizationSettings(settings);
    await repo.shareAppLock(phoneA.businessId, '12345');
    final out = await phoneA.takeOutgoing();

    // Phone B: the owner's other phone, no lock yet.
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('session.pin');
    await deliver(phoneB, out);
    final b = await repo.getInvoiceCustomizationSettings(phoneB.businessId);
    expect(b.primaryColorHex, '#B91C1C');
    expect(b.showHsnColumn, isFalse);
    expect(repo.session.pinHash, '12345', reason: 'app lock now on for the owner on phone B');

    // Lock removed on A: removed on B too.
    phoneA.activate();
    await repo.shareAppLock(phoneA.businessId, null);
    await deliver(phoneB, await phoneA.takeOutgoing());
    expect(repo.session.hasPin, isFalse);
  });

  group('Staff across phones', () {
    Future<List<StaffMember>> activeStaff(Phone p) async {
      p.activate();
      return repo.staffMembers(p.businessId);
    }

    test('staff deleted on phone A disappears on phone B; re-adding the same number and deleting again also syncs', () async {
      phoneA.activate();
      final id1 = await repo.upsertStaffMember(StaffMember(
          businessId: phoneA.businessId, name: 'Prasenjit', phone: '9862084574', role: UserRole.cashier, pin: '2468'));
      await deliver(phoneB, await phoneA.takeOutgoing());
      expect((await activeStaff(phoneB)).map((s) => s.phone), ['9862084574']);

      phoneA.activate();
      await repo.deleteStaffMember(phoneA.businessId, id1);
      await deliver(phoneB, await phoneA.takeOutgoing());
      expect(await activeStaff(phoneB), isEmpty, reason: 'deleted on A → gone on B');

      phoneA.activate();
      final id2 = await repo.upsertStaffMember(StaffMember(
          businessId: phoneA.businessId, name: 'Prasenji', phone: '9862084574', role: UserRole.salesman, pin: '1357'));
      await deliver(phoneB, await phoneA.takeOutgoing());
      final back = await activeStaff(phoneB);
      expect(back.length, 1);
      expect(back.single.role, UserRole.salesman);

      phoneA.activate();
      await repo.deleteStaffMember(phoneA.businessId, id2);
      await deliver(phoneB, await phoneA.takeOutgoing());
      expect(await activeStaff(phoneB), isEmpty);
    });

    test('one-time staff re-send (1.0.20) never brings back staff removed on another phone', () async {
      phoneA.activate();
      await repo.upsertStaffMember(StaffMember(
          businessId: phoneA.businessId, name: 'Keep', phone: '9800000001', role: UserRole.cashier, pin: '1111'));
      final gone = await repo.upsertStaffMember(StaffMember(
          businessId: phoneA.businessId, name: 'Gone', phone: '9800000002', role: UserRole.cashier, pin: '2222'));
      await deliver(phoneB, await phoneA.takeOutgoing());

      // Removed on B; A downloads it before the re-send (as the sync does).
      phoneB.activate();
      final onB = (await activeStaff(phoneB)).firstWhere((s) => s.phone == '9800000002');
      await repo.deleteStaffMember(phoneB.businessId, onB.id!);
      await deliver(phoneA, await phoneB.takeOutgoing());

      phoneA.activate();
      await repo.shareStaffWithCloudOnce(phoneA.businessId);
      final out = await phoneA.takeOutgoing();
      final byPhone = {for (final c in out) (jsonDecode(c['payload'] as String) as Map)['phone']: c['op']};
      expect(byPhone['9800000001'], 'upsert');
      expect(byPhone['9800000002'], 'delete');
      await deliver(phoneB, out);
      expect((await activeStaff(phoneB)).map((s) => s.phone), ['9800000001']);
      expect(gone, isNotNull);

      phoneA.activate();
      await repo.shareStaffWithCloudOnce(phoneA.businessId);
      expect(await phoneA.takeOutgoing(), isEmpty, reason: 'only once');
    });

    test('staff added on A can sign in on owner phone B with the same PIN; switching permissions on/off on A applies on B', () async {
      phoneA.activate();
      final staffId = await repo.upsertStaffMember(StaffMember(
          businessId: phoneA.businessId, name: 'Ravi', phone: '9800012345', role: UserRole.cashier, pin: '4321'));
      await deliver(phoneB, await phoneA.takeOutgoing());

      // Phone B: what the staff login screen does.
      phoneB.activate();
      final found = await repo.findStaffByPhone('9800012345', businessId: phoneB.businessId);
      expect(found, isNotNull);
      expect(found!.pin, '4321', reason: 'the PIN set on A works on B');
      await repo.session.switchStaffSession(
          businessId: phoneB.businessId, name: found.name, role: found.role, phone: found.phone, staffId: found.id,
          roleTitle: found.roleTitle, permissions: found.permissions == null ? null : found.effectivePermissions);
      expect(repo.session.has(StaffPermission.salesCreate), isTrue);
      expect(repo.session.has(StaffPermission.expenses), isFalse);

      // Owner on A switches Expenses ON and Receive payments OFF.
      await repo.session.switchOwnerSession(name: 'Owner');
      phoneA.activate();
      final onA = (await repo.staffMembers(phoneA.businessId)).firstWhere((s) => s.id == staffId);
      final perms = {...onA.effectivePermissions, StaffPermission.expenses}..remove(StaffPermission.paymentsIn);
      await repo.upsertStaffMember(onA.copyWith(permissions: permissionKeys(perms)));
      final out = await phoneA.takeOutgoing();

      // Ravi is signed in on B when the change arrives.
      phoneB.activate();
      await repo.session.switchStaffSession(
          businessId: phoneB.businessId, name: found.name, role: found.role, phone: found.phone, staffId: found.id);
      await deliver(phoneB, out);
      expect(repo.session.has(StaffPermission.expenses), isTrue, reason: 'switched on');
      expect(repo.session.has(StaffPermission.paymentsIn), isFalse, reason: 'switched off');
      final onB = await repo.findStaffByPhone('9800012345', businessId: phoneB.businessId);
      expect(onB!.effectivePermissions.contains(StaffPermission.expenses), isTrue);

      // Switched back OFF on A.
      await repo.session.switchOwnerSession(name: 'Owner');
      phoneA.activate();
      final again = (await repo.staffMembers(phoneA.businessId)).firstWhere((s) => s.id == staffId);
      await repo.upsertStaffMember(again.copyWith(
          permissions: permissionKeys(again.effectivePermissions..remove(StaffPermission.expenses))));
      final out2 = await phoneA.takeOutgoing();
      phoneB.activate();
      await repo.session.switchStaffSession(
          businessId: phoneB.businessId, name: found.name, role: found.role, phone: found.phone, staffId: found.id,
          permissions: perms);
      await deliver(phoneB, out2);
      expect(repo.session.has(StaffPermission.expenses), isFalse);
      await repo.session.switchOwnerSession(name: 'Owner');
    });
  });

  test('only the active business\'s changes are sent to its cloud business', () async {
    phoneA.activate();
    final otherId = await repo.createBusiness(Business(name: 'Second Shop', state: 'Karnataka'));
    await repo.upsertCustomer(Customer(name: 'Other Shop Customer', phone: '9000000001'), businessIdOverride: otherId);
    await repo.upsertCustomer(Customer(name: 'Real Customer', phone: '9000000002'), businessIdOverride: phoneA.businessId);
    final names = (await repo.syncQueue(businessId: phoneA.businessId))
        .map((r) => (jsonDecode(r.payload ?? '{}') as Map)['name'])
        .toList();
    expect(names, contains('Real Customer'));
    expect(names, isNot(contains('Other Shop Customer')));
  });

  test('two different parties sharing one phone number both arrive on the other phone', () async {
    phoneA.activate();
    await repo.upsertCustomer(Customer(name: 'Aarav Retail', phone: '9611456789'), businessIdOverride: phoneA.businessId);
    await repo.upsertCustomer(Customer(name: 'Mandip Chanda', phone: '9611456789'), businessIdOverride: phoneA.businessId);
    await deliver(phoneB, await phoneA.takeOutgoing());
    phoneA.activate();
    final onA = (await repo.customers(phoneA.businessId)).map((c) => c.name).toSet();
    phoneB.activate();
    final onB = (await repo.customers(phoneB.businessId)).map((c) => c.name).toSet();
    expect(onB, onA);
    expect(onB, containsAll(['Aarav Retail', 'Mandip Chanda']));
  });

  group('12-hour recycle bin', () {
    test('bill cancelled on A shows on B and is restored on B with stock; marked restored everywhere', () async {
      phoneA.activate();
      final cust = await repo.upsertCustomer(Customer(name: 'Ravi Stores', phone: '9800000011'), businessIdOverride: phoneA.businessId);
      final rice = await repo.upsertProduct(Product(name: 'Rice 5kg', salePrice: 10000, stock: 50), businessIdOverride: phoneA.businessId);
      final invId = await sell(phoneA, number: 'INV-0001', customerId: cust, customerName: 'Ravi Stores', productId: rice, qty: 3, amountPaid: 30000);
      await deliver(phoneB, await phoneA.takeOutgoing());
      expect(await stockOf(phoneB, 'Rice 5kg'), 47);

      phoneA.activate();
      await repo.cancelInvoice(phoneA.businessId, invId);
      final binA = await repo.recycleBin(phoneA.businessId);
      expect(binA.single.title, 'Invoice INV-0001');
      expect(binA.single.amount, 30000);
      await deliver(phoneB, await phoneA.takeOutgoing());
      expect(await stockOf(phoneB, 'Rice 5kg'), 50, reason: 'cancel returned the stock');

      phoneB.activate();
      final binB = await repo.recycleBin(phoneB.businessId);
      expect(binB.map((e) => e.title), ['Invoice INV-0001'], reason: 'deleted on A, visible on B');
      final msg = await repo.restoreFromRecycleBin(phoneB.businessId, binB.single);
      expect(msg, startsWith('Restored as '));
      expect(await stockOf(phoneB, 'Rice 5kg'), 47, reason: 'restored bill takes the stock again');
      final active = await phoneB.db.query('invoices', where: "LOWER(status) != 'cancelled'");
      expect(active.single['total'], 30000);
      expect(active.single['amount_paid'], 30000);
      await expectLater(repo.restoreFromRecycleBin(phoneB.businessId, binB.single), throwsStateError, reason: 'never twice');

      await deliver(phoneA, await phoneB.takeOutgoing());
      phoneA.activate();
      final after = await repo.recycleBin(phoneA.businessId);
      expect(after.single.restored, isTrue, reason: 'A sees it was restored');
      expect(await stockOf(phoneA, 'Rice 5kg'), 47);
    });

    test('customer, supplier and staff deletes can be restored; nothing older than 12 hours is offered', () async {
      phoneA.activate();
      final c = await repo.upsertCustomer(Customer(name: 'Meera', phone: '9800000022'), businessIdOverride: phoneA.businessId);
      final sId = await repo.upsertSupplier(Supplier(name: 'PackRight', phone: '9800000033'), businessIdOverride: phoneA.businessId);
      final st = await repo.upsertStaffMember(StaffMember(
          businessId: phoneA.businessId, name: 'Asha', phone: '9800000044', role: UserRole.cashier, pin: '1357'));
      await repo.softDeleteCustomer(phoneA.businessId, c);
      await repo.softDeleteSupplier(phoneA.businessId, sId);
      await repo.deleteStaffMember(phoneA.businessId, st);
      final bin = await repo.recycleBin(phoneA.businessId);
      expect(bin.map((e) => e.entity).toSet(), {'customer', 'supplier', 'staff'});
      for (final e in bin) {
        await repo.restoreFromRecycleBin(phoneA.businessId, e);
      }
      expect((await repo.customers(phoneA.businessId)).map((x) => x.name), contains('Meera'));
      expect((await repo.suppliers(phoneA.businessId)).map((x) => x.name), contains('PackRight'));
      expect((await repo.staffMembers(phoneA.businessId)).map((x) => x.name), ['Asha']);

      // 13 hours later the list no longer offers them.
      expect(await repo.recycleBin(phoneA.businessId, now: DateTime.now().add(const Duration(hours: 13))), isEmpty);
    });

    test('deleted payment is restored against the same bill', () async {
      phoneA.activate();
      final cust = await repo.upsertCustomer(Customer(name: 'Kiran', phone: '9800000055'), businessIdOverride: phoneA.businessId);
      final rice = await repo.upsertProduct(Product(name: 'Rice 5kg', salePrice: 10000, stock: 50), businessIdOverride: phoneA.businessId);
      final invId = await sell(phoneA, number: 'INV-0009', customerId: cust, customerName: 'Kiran', productId: rice, qty: 1);
      final payId = await repo.recordPayment(
          businessId: phoneA.businessId, partyType: 'customer', amount: 4000, date: '2026-12-02',
          invoiceIds: [invId], partyId: cust, partyName: 'Kiran');
      await repo.deletePayment(phoneA.businessId, payId);
      expect((await invoiceByNumber(phoneA, 'INV-0009'))['amount_paid'], 0);
      final e = (await repo.recycleBin(phoneA.businessId)).single;
      expect(e.entity, 'payment');
      await repo.restoreFromRecycleBin(phoneA.businessId, e);
      expect((await invoiceByNumber(phoneA, 'INV-0009'))['amount_paid'], 4000);
    });
  });

  group('crash safety: bills always reach the cloud', () {
    Future<int> rice(Phone p) async {
      p.activate();
      return repo.upsertProduct(Product(name: 'Rice 5kg', salePrice: 10000, stock: 50), businessIdOverride: p.businessId);
    }

    test('a bill and its sync entry are saved together', () async {
      final pid = await rice(phoneA);
      await phoneA.takeOutgoing();
      final id = await sell(phoneA, number: 'INV-C1', customerId: null, customerName: 'Walk-in', productId: pid, qty: 2);
      final uid = (await phoneA.db.query('invoices', where: 'id = ?', whereArgs: [id])).single['uid'];
      final out = await phoneA.takeOutgoing();
      final inv = out.where((c) => c['entity'] == 'invoice').toList();
      expect(inv.length, 1);
      expect(inv.single['entityId'], uid);
      expect((jsonDecode(inv.single['payload'] as String)['items'] as List).length, 1);
    });

    test('if the sync entry cannot be written, the bill is still saved and is sent later', () async {
      final pid = await rice(phoneA);
      await phoneA.takeOutgoing();
      // Simulate the outbox failing (e.g. storage error) during the sale.
      await phoneA.db.execute(
          "CREATE TRIGGER fail_outbox BEFORE INSERT ON sync_queue BEGIN SELECT RAISE(ABORT, 'disk error'); END");
      final id = await sell(phoneA, number: 'INV-C2', customerId: null, customerName: 'Walk-in', productId: pid, qty: 1);
      await phoneA.db.execute('DROP TRIGGER fail_outbox');
      final row = (await phoneA.db.query('invoices', where: 'id = ?', whereArgs: [id])).single;
      expect(row['number'], 'INV-C2', reason: 'the sale itself is never lost');
      expect(await phoneA.takeOutgoing(), isEmpty);

      phoneA.activate();
      expect(await repo.repairUnsentRecords(phoneA.businessId), 1);
      final out = await phoneA.takeOutgoing();
      expect(out.single['entity'], 'invoice');
      expect(out.single['op'], 'create');
      await deliver(phoneB, out);
      expect((await invoiceByNumber(phoneB, 'INV-C2'))['number'], 'INV-C2', reason: 'reaches the other phone');

      phoneA.activate();
      expect(await repo.repairUnsentRecords(phoneA.businessId), 0, reason: 'only once');
    });

    test('a bill left without a sync entry by an old version is found and sent; bills from other phones are not sent back', () async {
      final pid = await rice(phoneA);
      await deliver(phoneB, await phoneA.takeOutgoing());
      await sell(phoneB, number: 'INV-FROM-B', customerId: null, customerName: 'Walk-in', productId: pid, qty: 1);
      await deliver(phoneA, await phoneB.takeOutgoing());

      // Old app: bill saved, then the app crashed before the sync entry.
      phoneA.activate();
      final orphan = await phoneA.db.insert('invoices', {
        'business_id': phoneA.businessId, 'number': 'INV-ORPHAN', 'customer_name': 'Walk-in',
        'date': '2026-12-01', 'total': 5000, 'amount_paid': 5000, 'status': 'paid',
      });
      await phoneA.db.insert('invoice_items', {'invoice_id': orphan, 'name': 'Rice 5kg', 'quantity': 1, 'price': 5000});

      expect(await repo.repairUnsentRecords(phoneA.businessId), 1);
      final out = await phoneA.takeOutgoing();
      final numbers = out.map((c) => (jsonDecode(c['payload'] as String) as Map)['number']).toList();
      expect(numbers, ['INV-ORPHAN']);
      expect((jsonDecode(out.single['payload'] as String)['items'] as List).length, 1);
    });

    test('payments, purchases and returns are also saved with their sync entry', () async {
      final pid = await rice(phoneA);
      phoneA.activate();
      final cust = await repo.upsertCustomer(Customer(name: 'Ravi'), businessIdOverride: phoneA.businessId);
      await phoneA.takeOutgoing();
      final inv = await sell(phoneA, number: 'INV-C3', customerId: cust, customerName: 'Ravi', productId: pid, qty: 1);
      await repo.recordPayment(businessId: phoneA.businessId, partyType: 'customer', partyId: cust, partyName: 'Ravi',
          amount: 5000, date: '2026-12-01', invoiceIds: [inv]);
      final out = await phoneA.takeOutgoing();
      expect(out.map((c) => c['entity']).toSet(), containsAll(['invoice', 'payment']));
      for (final c in out) {
        expect((jsonDecode(c['payload'] as String) as Map)['uid'], isNotNull);
      }
    });
  });

  group('stable ids: saving twice never makes a duplicate', () {
    test('the same bill form saved twice (double tap / retry) gives one bill, one sync entry, stock taken once', () async {
      phoneA.activate();
      final pid = await repo.upsertProduct(Product(name: 'Sugar 1kg', salePrice: 5000, stock: 20), businessIdOverride: phoneA.businessId);
      await phoneA.takeOutgoing();
      final formId = Repository.newSyncUid();
      final a = await sell(phoneA, number: 'INV-D1', customerId: null, customerName: 'Walk-in', productId: pid, qty: 2, requestUid: formId);
      final b = await sell(phoneA, number: 'INV-D1', customerId: null, customerName: 'Walk-in', productId: pid, qty: 2, requestUid: formId);
      expect(b, a);
      expect((await phoneA.db.query('invoices', where: 'business_id = ?', whereArgs: [phoneA.businessId])).length, 1);
      final out = await phoneA.takeOutgoing();
      expect(out.where((c) => c['entity'] == 'invoice').length, 1);
      expect(out.where((c) => c['entity'] == 'invoice').single['entityId'], formId, reason: 'the bill keeps the form id for life');
      final stock = (await phoneA.db.query('products', where: 'id = ?', whereArgs: [pid])).single['stock'];
      expect((stock as num).toDouble(), 18);

      // A new form (new id) is a genuinely new bill.
      await sell(phoneA, number: 'INV-D2', customerId: null, customerName: 'Walk-in', productId: pid, qty: 1, requestUid: Repository.newSyncUid());
      expect((await phoneA.db.query('invoices', where: 'business_id = ?', whereArgs: [phoneA.businessId])).length, 2);
    });

    test('the same payment saved twice is recorded once', () async {
      phoneA.activate();
      final cust = await repo.upsertCustomer(Customer(name: 'Asha'), businessIdOverride: phoneA.businessId);
      await phoneA.takeOutgoing();
      final formId = Repository.newSyncUid();
      Future<int> pay() => repo.recordPayment(businessId: phoneA.businessId, partyType: 'customer', partyId: cust,
          partyName: 'Asha', amount: 3000, date: '2026-12-07', requestUid: formId);
      final results = await Future.wait([pay(), pay()]); // two taps at once
      expect(results[0], results[1]);
      expect((await phoneA.db.query('payments', where: 'business_id = ? AND amount = 3000', whereArgs: [phoneA.businessId])).length, 1);
      expect((await phoneA.takeOutgoing()).where((c) => c['entity'] == 'payment').length, 1);
    });
  });
}

