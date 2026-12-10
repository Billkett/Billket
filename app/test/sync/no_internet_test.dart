import 'package:billket/core/connection_monitor.dart';
import 'package:billket/core/no_internet_screen.dart';
import 'package:billket/sync/sync_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  late ConnectionMonitor monitor;
  var cloudUp = true;
  var checks = 0;

  setUp(() {
    monitor = ConnectionMonitor.instance..resetForTest();
    cloudUp = true;
    checks = 0;
    monitor.reachCloud = () async {
      checks++;
      return cloudUp;
    };
  });
  tearDown(() => monitor.resetForTest());

  Widget app() => MultiProvider(
        providers: [
          ChangeNotifierProvider<ConnectionMonitor>.value(value: monitor),
          ChangeNotifierProvider<SyncEngine>.value(value: SyncEngine.instance),
        ],
        child: MaterialApp(
          builder: (context, child) => NoInternetGate(child: child!),
          home: const Scaffold(body: Text('Sales')),
        ),
      );

  testWidgets('says "No internet" only when the phone has no network', (tester) async {
    await tester.pumpWidget(app());
    monitor.noNetwork = true;
    cloudUp = false;
    await monitor.check();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('No internet connection'), findsOneWidget);
    expect(find.text('Can’t reach Billket'), findsNothing);
    cloudUp = true;
    await monitor.check();
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('covers the app while the cloud cannot be reached, and lets it back in', (tester) async {
    await tester.pumpWidget(app());
    expect(find.text('Can’t reach Billket'), findsNothing);

    cloudUp = false;
    await monitor.check();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Can’t reach Billket'), findsOneWidget);
    expect(find.text('Reconnecting automatically'), findsOneWidget);

    // Retries by itself every few seconds.
    final before = checks;
    await tester.pump(const Duration(seconds: 3));
    expect(checks, greaterThan(before));

    cloudUp = true;
    await tester.tap(find.text('Try again'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(monitor.online, isTrue);
    expect(find.text('Can’t reach Billket'), findsNothing);
    expect(find.text('Sales'), findsOneWidget);
  });

  testWidgets('one failed automatic check (network switch, app waking up) does not show the screen', (tester) async {
    monitor.confirmDelay = const Duration(seconds: 3);
    await tester.pumpWidget(app());
    // The first try fails, the confirming try a few seconds later works.
    var calls = 0;
    monitor.reachCloud = () async => ++calls > 1;
    final result = monitor.check(confirm: true);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Can’t reach Billket'), findsNothing);
    await tester.pump(const Duration(seconds: 3));
    expect(await result, isTrue);
    expect(calls, 2);
    expect(monitor.online, isTrue);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Can’t reach Billket'), findsNothing);
  });

  testWidgets('a real outage is still shown after the confirming check', (tester) async {
    monitor.confirmDelay = const Duration(seconds: 3);
    await tester.pumpWidget(app());
    cloudUp = false;
    final result = monitor.check(confirm: true);
    await tester.pump(const Duration(seconds: 4));
    expect(await result, isFalse);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Can’t reach Billket'), findsOneWidget);
    cloudUp = true;
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(milliseconds: 400));
    expect(monitor.online, isTrue);
  });
}
