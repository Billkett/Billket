import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:billket/sync/sync_engine.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  late Database db;
  setUp(() async {
    SharedPreferences.setMockInitialValues({'session.businessId': 1});
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema),
    );
    AppDatabase.instance.useDatabaseForTesting(db);
  });
  tearDown(() => db.close());

  Future<void> row(int id, {String status = 'pending', int attempts = 0, String? error, int business = 1, String? at}) =>
      db.insert('sync_queue', {
        'id': id,
        'business_id': business,
        'entity': 'invoice',
        'entity_id': id,
        'op': 'upsert',
        'payload': '{}',
        'idempotency_key': 'k$id',
        'status': status,
        'attempts': attempts,
        'last_error': error,
        'created_at': at ?? '2026-12-08T10:0$id:00',
      });

  test('waiting and stuck changes are counted apart', () async {
    await row(1, at: '2026-12-08T09:30:00');
    await row(2, status: 'failed', attempts: 1, error: 'timeout'); // retried: still just waiting
    await row(3, status: 'failed', attempts: 3, error: 'Exception: Product not found');
    await row(4, status: 'synced');
    await row(5, business: 2); // another business on this phone

    final h = await Repository.instance.syncQueueHealth(businessId: 1, stuckAfterAttempts: SyncEngine.stuckAfterAttempts);
    expect(h.waiting, 2);
    expect(h.stuck, 1);
    expect(h.lastError, 'Product not found');
    expect(h.oldestWaitingAt, DateTime.parse('2026-12-08T09:30:00'));

    final all = await Repository.instance.syncQueueHealth(stuckAfterAttempts: 3);
    expect(all.waiting, 3);
  });

  test('nothing waiting', () async {
    await row(1, status: 'synced');
    final h = await Repository.instance.syncQueueHealth(businessId: 1);
    expect(h.waiting, 0);
    expect(h.stuck, 0);
    expect(h.lastError, isNull);
    expect(h.oldestWaitingAt, isNull);
  });

  test('a long error is shortened for the server', () async {
    await row(1, status: 'failed', attempts: 5, error: 'x' * 500);
    final h = await Repository.instance.syncQueueHealth(businessId: 1);
    expect(h.lastError!.length, 200);
  });
}
