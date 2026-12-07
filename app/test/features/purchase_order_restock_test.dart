import 'package:billket/core/dates.dart';
import 'package:billket/core/models.dart';
import 'package:billket/core/restock_notification_service.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  final repo = Repository.instance;
  late Database db;
  late int businessId;
  late int supplierId;
  late int productId;

  setUpAll(sqfliteFfiInit);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: AppDatabase.instance.createSchema,
      ),
    );
    AppDatabase.instance.useDatabaseForTesting(db);

    businessId = await repo.createBusiness(Business(
      name: 'Restock Test Store',
      ownerName: 'Restock Owner',
      taxRegistered: false,
    ));
    repo.session.businessId = businessId;

    supplierId = await repo.upsertSupplier(
      Supplier(
        name: 'Prime Suppliers',
        phone: '9876501234',
        address: 'Wholesale Market',
      ),
      businessIdOverride: businessId,
    );

    productId = await repo.upsertProduct(
      Product(
        name: 'Organic Honey 500g',
        salePrice: 30000, // ₹300
        purchasePrice: 20000, // ₹200
        stock: 10,
        unit: 'jar',
        expiryDate: '2026-06-30',
      ),
      businessIdOverride: businessId,
    );
  });

  tearDown(() async {
    await db.close();
  });

  group('Purchase Order: stock comes in only when converted to a purchase bill', () {
    PurchaseOrder order(String number, double qty, int price, {int? id}) => PurchaseOrder(
          id: id,
          businessId: businessId,
          number: number,
          supplierId: supplierId,
          supplierName: 'Prime Suppliers',
          date: todayIso(),
          status: 'Draft',
          total: (qty * price).round(),
          lines: [InvoiceLine(productId: productId, name: 'Organic Honey 500g', quantity: qty, price: price, unit: 'jar')],
        );
    Future<Product> honey() async => (await repo.products(businessId)).firstWhere((p) => p.id == productId);

    test('saving an order does not add stock or change the purchase price', () async {
      final poId = await repo.finalizePurchaseOrder(order('PO-1001', 15, 25000));
      expect(poId, greaterThan(0));
      final p = await honey();
      expect(p.stock, 10, reason: 'ordered goods have not arrived, so they cannot be sold yet');
      expect(p.purchasePrice, 20000);
      expect(await db.query('stock_moves', where: 'product_id = ? AND ref_type = ?', whereArgs: [productId, 'purchase_order']),
          isEmpty);
    });

    test('editing or deleting an order that was not converted leaves stock alone', () async {
      final poId = await repo.finalizePurchaseOrder(order('PO-1002', 10, 22000));
      await repo.updatePurchaseOrder(order('PO-1002', 25, 26000, id: poId));
      expect((await honey()).stock, 10);
      await repo.deletePurchaseOrder(businessId, poId);
      expect((await honey()).stock, 10);
    });

    test('converting to a purchase bill adds the stock and price once; converting again is refused', () async {
      final poId = await repo.finalizePurchaseOrder(order('PO-1004', 8, 23000));
      expect((await honey()).stock, 10);

      final purchaseId = await repo.convertPurchaseOrderToPurchase(poId);
      expect(purchaseId, greaterThan(0));
      var p = await honey();
      expect(p.stock, 18, reason: 'goods arrived: 10 + 8');
      expect(p.purchasePrice, 23000);

      await expectLater(repo.convertPurchaseOrderToPurchase(poId), throwsStateError);
      p = await honey();
      expect(p.stock, 18, reason: 'never added twice');
      expect((await db.query('expenses', where: "category = 'Purchase'")).length, 1);

      // Deleting the converted order afterwards does not take the arrived goods away.
      await repo.deletePurchaseOrder(businessId, poId);
      expect((await honey()).stock, 18);
    });

    group('orders saved by an older app version (stock already added on save)', () {
      Future<int> legacyOrder(String number, double qty) async {
        final poId = await repo.finalizePurchaseOrder(order(number, qty, 23000));
        // What older versions did when saving the order.
        await db.rawUpdate('UPDATE products SET stock = stock + ? WHERE id = ?', [qty, productId]);
        await db.insert('stock_moves', {
          'business_id': businessId, 'product_id': productId, 'change_qty': qty, 'qty_after': 10 + qty,
          'move_type': 'purchase_order', 'ref_type': 'purchase_order', 'ref_id': poId, 'date': todayIso(),
        });
        return poId;
      }

      test('converting does not count the stock twice', () async {
        final poId = await legacyOrder('PO-OLD-1', 8);
        expect((await honey()).stock, 18);
        await repo.convertPurchaseOrderToPurchase(poId);
        expect((await honey()).stock, 18);
        await repo.deletePurchaseOrder(businessId, poId);
        expect((await honey()).stock, 18, reason: 'converted: the goods stay');
      });

      test('deleting one that was never converted takes its stock back', () async {
        final poId = await legacyOrder('PO-OLD-2', 12);
        expect((await honey()).stock, 22);
        await repo.deletePurchaseOrder(businessId, poId);
        expect((await honey()).stock, 10);
      });

      test('editing one keeps its stock in step with the new quantity', () async {
        final poId = await legacyOrder('PO-OLD-3', 10);
        await repo.updatePurchaseOrder(order('PO-OLD-3', 25, 26000, id: poId));
        expect((await honey()).stock, 35);
      });
    });
  });

  group('Restock Notification & Price/Expiry Update', () {
    test('Records restock review item and clears notification upon setting new price and expiry', () async {
      final restockService = RestockNotificationService.instance;

      // Ensure initially 0 pending notifications
      final initialCount = await restockService.getPendingCount(businessId);
      expect(initialCount, 0);

      // Record a restock event (like Purchase Order Builder does)
      await restockService.recordRestock(
        businessId: businessId,
        sourceRef: 'PO-1001',
        items: [
          RestockReviewItem(
            productId: productId,
            productName: 'Organic Honey 500g',
            restockedQty: 20,
            unit: 'jar',
            oldPurchasePrice: 20000,
            newPurchasePrice: 25000,
            currentSalePrice: 30000,
            hasBatch: true,
            currentExpiryDate: '2026-06-30',
            sourceRef: 'PO-1001',
            date: todayIso(),
          ),
        ],
      );

      // Verify pending notification count is 1
      final pendingCount = await restockService.getPendingCount(businessId);
      expect(pendingCount, 1);

      final pendingReviews = await restockService.getPendingReviews(businessId);
      expect(pendingReviews.length, 1);
      final item = pendingReviews.first;
      expect(item.productId, productId);
      expect(item.restockedQty, 20);
      expect(item.newPurchasePrice, 25000);

      // User sets new selling price ₹360 (36000 paise) and new expiry date '2027-12-31'
      await restockService.applyUpdates(
        businessId: businessId,
        updates: {
          productId: (
            salePrice: 36000,
            expiryDate: '2027-12-31',
            batchNumber: 'BATCH-2026-A',
          ),
        },
      );

      // Verify the product in database was updated with new selling price and expiry date
      final updatedProduct = (await repo.products(businessId)).firstWhere((p) => p.id == productId);
      expect(updatedProduct.salePrice, 36000);
      expect(updatedProduct.expiryDate, '2027-12-31');

      // Verify batch record was created
      final batches = await db.query('batches', where: 'product_id = ?', whereArgs: [productId]);
      expect(batches.any((b) => b['batch_number'] == 'BATCH-2026-A' && b['expiry_date'] == '2027-12-31'), isTrue);

      // Verify notification is GONE (pending count = 0)
      final finalCount = await restockService.getPendingCount(businessId);
      expect(finalCount, 0);
    });

    test('Dismissing item removes it from pending review notifications', () async {
      final restockService = RestockNotificationService.instance;

      await restockService.recordRestock(
        businessId: businessId,
        sourceRef: 'PUR-0001',
        items: [
          RestockReviewItem(
            productId: productId,
            productName: 'Organic Honey 500g',
            restockedQty: 5,
            unit: 'jar',
            oldPurchasePrice: 20000,
            newPurchasePrice: 21000,
            currentSalePrice: 30000,
            sourceRef: 'PUR-0001',
            date: todayIso(),
          ),
        ],
      );

      expect(await restockService.getPendingCount(businessId), 1);

      await restockService.dismissItem(businessId, productId);

      expect(await restockService.getPendingCount(businessId), 0);
    });
  });
}
