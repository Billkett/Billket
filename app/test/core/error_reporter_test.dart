import 'package:billket/core/error_reporter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ErrorReporter.instance.clear();
  });

  test('a failure is kept (newest first) and saved on the phone', () async {
    ErrorReporter.report(Exception('disk full'), where: 'Sync: upload');
    ErrorReporter.report(StateError('bad row'), where: 'Import: row 3');
    final list = ErrorReporter.instance.problems;
    expect(list.length, 2);
    expect(list.first.where, 'Import: row 3');
    expect(list.last.message, 'disk full');
    await Future<void>.delayed(Duration.zero);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('app.error_log'), contains('Sync: upload'));
  });

  test('expected database-upgrade results are not recorded, real failures are', () {
    ErrorReporter.migration(Exception('duplicate column name: uid'), where: 'Database upgrade');
    ErrorReporter.migration(Exception('table x already exists'), where: 'Database upgrade');
    expect(ErrorReporter.instance.problems, isEmpty);
    ErrorReporter.migration(Exception('database disk image is malformed'), where: 'Database upgrade');
    expect(ErrorReporter.instance.problems.single.message, contains('malformed'));
  });

  test('the list never grows past 200', () {
    for (var i = 0; i < 250; i++) {
      ErrorReporter.report(Exception('e$i'), where: 'x');
    }
    expect(ErrorReporter.instance.problems.length, 200);
    expect(ErrorReporter.instance.problems.first.message, 'e249');
  });
}
