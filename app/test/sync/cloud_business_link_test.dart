import 'package:billket/core/models.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:billket/sync/cloud_business_match.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  final cloud = [
    {'id': 'c1', 'name': 'Shop One', 'gstin': '29AAAAA0000A1Z5', 'phone': '9876543210'},
    {'id': 'c2', 'name': 'Shop Two', 'gstin': null, 'phone': '9876543210'},
  ];

  group('which cloud business a phone business syncs to', () {
    test('never the first business by default: no clear match means no sync', () {
      expect(
          pickCloudBusiness(localName: 'Shop Three', cloud: cloud, linkedToOtherLocal: {}, localBusinessCount: 2),
          isNull);
    });

    test('exact GSTIN, then name, decide; a shared owner phone does not', () {
      expect(pickCloudBusiness(localName: 'x', localGstin: '29aaaaa0000a1z5', cloud: cloud, linkedToOtherLocal: {}, localBusinessCount: 2),
          'c1');
      expect(pickCloudBusiness(localName: ' shop  two ', localPhone: '+91 98765 43210', cloud: cloud, linkedToOtherLocal: {}, localBusinessCount: 2),
          'c2', reason: 'both share the phone, so the name decides');
    });

    test('a cloud business already linked to another phone business is never reused', () {
      expect(pickCloudBusiness(localName: 'Shop One', cloud: cloud, linkedToOtherLocal: {'c1'}, localBusinessCount: 2), isNull);
    });

    test('one business on the phone keeps its previous link; one on each side is that one', () {
      expect(pickCloudBusiness(localName: 'Renamed', cloud: cloud, linkedToOtherLocal: {}, localBusinessCount: 1, previousLink: 'c2'), 'c2');
      expect(pickCloudBusiness(localName: 'Renamed', cloud: [cloud.first], linkedToOtherLocal: {}, localBusinessCount: 1), 'c1');
      expect(pickCloudBusiness(localName: 'Renamed', cloud: cloud, linkedToOtherLocal: {}, localBusinessCount: 1), isNull,
          reason: 'two cloud businesses and no match: do not guess');
    });
  });

  group('links are kept per business and never overwritten', () {
    late Database db;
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
    });
    tearDown(() => db.close());

    test('two businesses on one phone each keep their own cloud business', () async {
      final a = await repo.createBusiness(Business(name: 'Shop One', taxRegistered: false));
      final b = await repo.createBusiness(Business(name: 'Shop Two', taxRegistered: false));
      expect(await repo.linkCloudBusiness(a, 'c1'), isTrue);
      expect(await repo.linkCloudBusiness(b, 'c1'), isFalse, reason: 'c1 already belongs to Shop One');
      expect(await repo.linkCloudBusiness(b, 'c2'), isTrue);
      expect(await repo.linkCloudBusiness(a, 'c2'), isFalse, reason: 'an existing link is never replaced');
      expect(await repo.cloudBusinessIdFor(a), 'c1');
      expect(await repo.cloudBusinessIdFor(b), 'c2');
      expect(await repo.linkedCloudBusinesses(), {'c1': a, 'c2': b});
    });
  });
}
