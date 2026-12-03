import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/models.dart';
import 'package:billket/core/session.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:billket/features/auth/login_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(sqfliteFfiInit);
  final repo = Repository.instance;
  late Database db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema, singleInstance: false));
    AppDatabase.instance.useDatabaseForTesting(db);
    await AppDatabase.instance.migrateForTesting(db);
  });
  tearDown(() async => db.close());

  test('after sign-out, the test cashier number cannot open a real store', () async {
    final shop = await repo.createBusiness(Business(name: 'Sharma Kirana', phone: '9812345678', state: 'Karnataka'));
    expect(await resolveDemoCashier('9876500001', null), isNull);
    expect(await resolveDemoCashier('9999900001', null), isNull);
    expect(await db.query('staff_members'), isEmpty, reason: 'nothing created in the real store');

    // A test cashier an older version already put inside the real store is refused.
    final old = StaffMember(businessId: shop, name: 'Demo Cashier', phone: '9876500001', role: UserRole.cashier, pin: '1234');
    final oldId = await repo.upsertStaffMember(old);
    expect(await resolveDemoCashier('9876500001', old.copyWith(id: oldId)), isNull);
  });

  test('the Play Store reviewer cashier still works on a phone with no store', () async {
    final staff = await resolveDemoCashier('9999900001', null);
    expect(staff, isNotNull);
    final biz = (await repo.allBusinesses()).single;
    expect(biz.name, 'Billket Superstore');
    expect(staff!.businessId, biz.id);
    // Second login finds the same cashier, no duplicates.
    final again = await resolveDemoCashier('9999900001', null);
    expect(again!.id, staff.id);
  });

  test('real staff numbers are not affected', () async {
    final shop = await repo.createBusiness(Business(name: 'Sharma Kirana', state: 'Karnataka'));
    final s = StaffMember(businessId: shop, name: 'Ravi', phone: '9800000001', role: UserRole.cashier, pin: '4321');
    expect(await resolveDemoCashier('9800000001', s), same(s));
  });
}
