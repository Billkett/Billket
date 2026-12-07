import 'package:billket/core/barcode_match.dart';
import 'package:billket/core/models.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('BarcodeMatch: one rule for every screen', () {
    test('case and spaces do not matter', () {
      expect(BarcodeMatch.same('abc-12', 'ABC-12'), isTrue);
      expect(BarcodeMatch.same('  SKU9 ', 'sku9'), isTrue);
    });

    test('UPC-A (12 digits) is the same code as EAN-13 with a leading 0', () {
      expect(BarcodeMatch.same('012345678905', '0012345678905'), isTrue);
      expect(BarcodeMatch.same('0012345678905', '012345678905'), isTrue);
      expect(BarcodeMatch.same('00012345678905', '012345678905'), isTrue, reason: 'GTIN-14 with leading 0');
    });

    test('different codes never match', () {
      expect(BarcodeMatch.same('8901234567890', '890123456789'), isFalse);
      expect(BarcodeMatch.same('1012345678905', '012345678905'), isFalse,
          reason: 'an EAN-13 not starting with 0 is not a UPC-A');
      expect(BarcodeMatch.same('', ''), isFalse);
      expect(BarcodeMatch.same(null, null), isFalse);
    });

    test('find: barcode beats another product\'s SKU; edited product can be skipped', () {
      final products = [
        Product(id: 1, name: 'Pen', sku: '012345678905', salePrice: 10),
        Product(id: 2, name: 'Rice', barcode: '0012345678905', salePrice: 50),
      ];
      expect(BarcodeMatch.find(products, '012345678905')?.name, 'Rice');
      expect(BarcodeMatch.find(products, '012345678905', excludeId: 2)?.name, 'Pen');
      expect(BarcodeMatch.find(products, 'nothing'), isNull);
    });
  });

  group('saving products uses the same rule', () {
    late Database db;
    late int biz;
    final repo = Repository.instance;

    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
          options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema));
      AppDatabase.instance.useDatabaseForTesting(db);
      biz = await repo.createBusiness(Business(name: 'Shop', state: 'Karnataka', taxRegistered: false, invoicePrefix: 'INV-'));
      repo.session.businessId = biz;
    });
    tearDown(() => db.close());

    test('a second product with the UPC/EAN or other-case form of a barcode is refused', () async {
      await repo.upsertProduct(Product(name: 'Rice', barcode: '012345678905', salePrice: 50));
      await expectLater(
          repo.upsertProduct(Product(name: 'Rice copy', barcode: '0012345678905', salePrice: 50)), throwsStateError);
      await repo.upsertProduct(Product(name: 'Soap', barcode: 'abc-1', salePrice: 20));
      await expectLater(repo.upsertProduct(Product(name: 'Soap copy', barcode: 'ABC-1', salePrice: 20)), throwsStateError);
      expect((await repo.products(biz)).length, 2);
    });

    test('productBySku finds a product by its other-format code', () async {
      await repo.upsertProduct(Product(name: 'Rice', barcode: '0012345678905', salePrice: 50));
      expect((await repo.productBySku(biz, '012345678905'))?.name, 'Rice');
    });
  });
}
