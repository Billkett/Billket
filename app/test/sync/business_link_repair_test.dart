import 'package:billket/core/models.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Database db;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema),
    );
    AppDatabase.instance.useDatabaseForTesting(db);
  });
  tearDown(() => db.close());

  Future<int> business() => Repository.instance.createBusiness(Business(name: 'Billket Superstore', gstin: '29AABCU9603R1ZM'));
  Future<void> product(int biz) => db.insert('products', {'business_id': biz, 'name': 'Rice 5kg', 'sale_price': 100, 'stock': 1});

  test('the link moves from an empty copy to the business with the data, and the copy goes', () async {
    final real = await business();
    final copy = await business();
    await product(real);
    expect(await Repository.instance.linkCloudBusiness(copy, 'cloud-1'), isTrue);
    expect(await Repository.instance.linkCloudBusiness(real, 'cloud-1'), isFalse, reason: 'the copy holds the link');

    expect(await Repository.instance.takeCloudLinkFromEmptyCopy(real, 'cloud-1'), isTrue);
    expect(await Repository.instance.cloudBusinessIdFor(real), 'cloud-1');
    expect(await Repository.instance.cloudBusinessIdFor(copy), isNull);
    expect((await Repository.instance.allBusinesses()).map((b) => b.id), [real]);
  });

  test('a business that holds any data is never removed or unlinked', () async {
    final a = await business();
    final b = await business();
    await product(b);
    await Repository.instance.linkCloudBusiness(b, 'cloud-1');
    expect(await Repository.instance.takeCloudLinkFromEmptyCopy(a, 'cloud-1'), isFalse);
    expect(await Repository.instance.cloudBusinessIdFor(b), 'cloud-1');
    expect((await Repository.instance.allBusinesses()).length, 2);
  });
}
