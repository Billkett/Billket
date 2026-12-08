import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:billket/core/dates.dart';
import 'package:billket/core/models.dart';
import 'package:billket/core/session.dart';
import 'package:billket/data/app_database.dart';
import 'package:billket/data/repositories.dart';
import 'package:billket/features/reports/day_book_screen.dart';

void main() {
  final repo = Repository.instance;
  late Database db;
  late int bizId;

  setUpAll(() {
    sqfliteFfiInit();
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(version: 1, onCreate: AppDatabase.instance.createSchema));
    AppDatabase.instance.useDatabaseForTesting(db);
    bizId = await repo.createBusiness(Business(name: 'Day Shop', taxRegistered: false));
    repo.session.businessId = bizId;
  });

  tearDown(() async {
    AppDatabase.instance.resetConnection();
    await db.close();
  });

  testWidgets('Day Book lists today\'s expense once with day totals', (tester) async {
    await tester.runAsync(() async {
      await repo.recordExpense(businessId: bizId, category: 'Rent', amount: 50000, mode: 'Cash', date: isoDate(DateTime.now()), description: 'Shop rent');
    });
    await tester.pumpWidget(ChangeNotifierProvider<Session>.value(
      value: repo.session,
      child: const MaterialApp(home: DayBookScreen()),
    ));
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    expect(tester.takeException(), isNull);
    expect(find.text('Transactions (1)'), findsOneWidget);
    expect(find.textContaining('Expense'), findsWidgets);
    expect(find.text('Money out'), findsOneWidget);
  });
}
