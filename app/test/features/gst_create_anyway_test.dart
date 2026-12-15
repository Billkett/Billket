import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/gst_reports_service.dart';
import 'package:billket/core/models.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';

/// GST exports with something missing: the owner can fix it first, or press
/// "Create anyway" and get the report as the data is now (GSTR-1, 2B and 3B).
void main() {
  setUpAll(sqfliteFfiInit);
  late Database db;
  late Business noGstin;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema, singleInstance: false));
    AppDatabase.instance.useDatabaseForTesting(db);
    await AppDatabase.instance.migrateForTesting(db);
    final template = Business(name: 'No GSTIN Mart', state: 'Karnataka', taxRegistered: true, invoicePrefix: 'INV-');
    final id = await Repository.instance.createBusiness(template);
    noGstin = (await Repository.instance.getBusiness(id))!;
  });
  tearDown(() => db.close());

  Future<bool?> runGuard(WidgetTester tester, GstReturnType type, {required String tap}) async {
    bool? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              result = await GstReportsService.instance
                  .runPreExportAuditGuard(context, business: noGstin, returnType: type);
            },
            child: const Text('export'),
          ),
        ),
      ),
    ));
    await tester.runAsync(() async {
      await tester.tap(find.text('export'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    expect(find.text('${type.title} check before export'), findsOneWidget);
    expect(find.text('Business GSTIN missing or invalid'), findsOneWidget);
    expect(find.byKey(const ValueKey('gst-audit-review')), findsOneWidget);
    expect(find.byKey(const ValueKey('gst-audit-create-anyway')), findsOneWidget,
        reason: 'Create anyway is offered even with a red error');
    await tester.tap(find.byKey(ValueKey(tap)));
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    return result;
  }

  for (final type in GstReturnType.values) {
    testWidgets('${type.title}: "Create anyway" goes ahead, "Review & Fix" stops', (tester) async {
      expect(await runGuard(tester, type, tap: 'gst-audit-create-anyway'), isTrue);
      expect(await runGuard(tester, type, tap: 'gst-audit-review'), isFalse);
    });
  }

  test('2B and 3B JSON are created without a GSTIN once the owner chose Create anyway', () async {
    await expectLater(GstReportsService.instance.generateGstr3bJson(business: noGstin), throwsA(isA<Exception>()));
    final j3b = await GstReportsService.instance.generateGstr3bJson(business: noGstin, ignoreIssues: true);
    expect(j3b, contains('"gstin"'));
    final j2b = await GstReportsService.instance.generateGstr2Json(business: noGstin, ignoreIssues: true);
    expect(j2b, isNotEmpty);
    final j1 = await GstReportsService.instance.generateGstr1Json(business: noGstin, ignoreIssues: true);
    expect(j1, isNotEmpty);
  });
}
