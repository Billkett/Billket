import 'package:billket/data/app_database.dart';
import 'package:billket/sync/cloud_save_message.dart';
import 'package:billket/sync/sync_engine.dart';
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

  Future<int> queued({String status = 'pending', String? error}) => db.insert('sync_queue', {
        'business_id': 1,
        'entity': 'invoice',
        'entity_id': 7,
        'op': 'create',
        'payload': '{}',
        'idempotency_key': 'k-${DateTime.now().microsecondsSinceEpoch}',
        'status': status,
        'attempts': status == 'failed' ? 1 : 0,
        'last_error': error,
        'created_at': DateTime.now().toIso8601String(),
      });

  Future<CloudSaveResult> confirm({int ms = 300}) => SyncEngine.instance.confirmCloudSave(
        businessId: 1,
        entity: 'invoice',
        entityId: 7,
        timeout: Duration(milliseconds: ms),
        poll: const Duration(milliseconds: 20),
      );

  test('a bill the server already has is saved', () async {
    await queued(status: 'synced');
    expect((await confirm()).outcome, CloudSaveOutcome.saved);
  });

  test('the form waits until the upload finishes', () async {
    final id = await queued();
    Future<void>.delayed(const Duration(milliseconds: 80), () => db.update('sync_queue', {'status': 'synced'}, where: 'id = ?', whereArgs: [id]));
    expect((await confirm(ms: 2000)).outcome, CloudSaveOutcome.saved);
  });

  test('over the plan limit: refused at once, with an upgrade message', () async {
    await queued(status: 'failed', error: 'Exception: Your free plan limit for invoices has been reached.');
    final r = await confirm(ms: 5000);
    expect(r.outcome, CloudSaveOutcome.refused);
    expect(r.isPlanLimit, isTrue);
    expect(cloudSaveMessage(r, 'INV-0011'), contains("over your plan's limit"));
  });

  test('another refusal is reported with its reason', () async {
    await queued(status: 'failed', error: 'Exception: Product not found');
    final r = await confirm();
    expect(r.outcome, CloudSaveOutcome.refused);
    expect(r.message, 'Product not found');
    expect(cloudSaveMessage(r, 'INV-0011'), 'INV-0011 could not be saved to the cloud: Product not found');
  });

  test('a slow connection does not block the form', () async {
    await queued();
    final r = await confirm(ms: 120);
    expect(r.outcome, CloudSaveOutcome.slow);
    expect(cloudSaveMessage(r, 'INV-0011'), startsWith('INV-0011 is not confirmed yet'));
    expect(cloudSaveMessage(r, 'INV-0011'), isNot(contains('saved')));
    expect(cloudSaveMessage(const CloudSaveResult(CloudSaveOutcome.saved), 'Invoice INV-1', verb: 'updated'), 'Invoice INV-1 updated');
  });
}
