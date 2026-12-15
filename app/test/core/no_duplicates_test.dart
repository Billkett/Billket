import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/models.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('a second item or party with the same name (and phone) is refused, not doubled', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema, singleInstance: false));
    AppDatabase.instance.useDatabaseForTesting(db);
    await AppDatabase.instance.migrateForTesting(db);
    final repo = Repository.instance;
    final biz = await repo.createBusiness(Business(name: 'Twin Test', state: 'Karnataka'));
    repo.session.businessId = biz;

    await repo.upsertProduct(Product(name: 'Rice 5kg', salePrice: 10000, stock: 5), businessIdOverride: biz);
    await expectLater(
      repo.upsertProduct(Product(name: '  rice 5KG ', salePrice: 9000, stock: 2), businessIdOverride: biz),
      throwsA(isA<StateError>()),
    );
    expect((await repo.products(biz)).where((p) => p.name.toLowerCase().contains('rice')).length, 1);

    await repo.upsertCustomer(Customer(name: 'Asha Stores', phone: '9000000001'), businessIdOverride: biz);
    await expectLater(
      repo.upsertCustomer(Customer(name: 'asha stores', phone: '9000000001'), businessIdOverride: biz),
      throwsA(isA<StateError>()),
    );
    // Same number, different name: two parties may share a phone.
    await repo.upsertCustomer(Customer(name: 'Asha Traders', phone: '9000000001'), businessIdOverride: biz);
    await repo.upsertSupplier(Supplier(name: 'Mill Co', phone: '9000000002'), businessIdOverride: biz);
    await expectLater(
      repo.upsertSupplier(Supplier(name: 'Mill Co', phone: '9000000002'), businessIdOverride: biz),
      throwsA(isA<StateError>()),
    );
    final customers = await db.query('customers', where: 'business_id = ?', whereArgs: [biz]);
    expect(customers.length, 2);
  });
}
