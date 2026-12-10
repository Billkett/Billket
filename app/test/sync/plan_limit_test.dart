import 'package:billket/sync/other_devices_banner.dart';
import 'package:billket/sync/sync_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  group('Records refused for being over the plan limit', () {
    test('recognises the server refusal', () {
      expect(SyncEngine.isPlanLimitError('Exception: Your free plan limit for invoices has been reached.'), isTrue);
      expect(SyncEngine.isPlanLimitError('{"code":"SUBSCRIPTION_LIMIT_REACHED"}'), isTrue);
      expect(SyncEngine.isPlanLimitError('Product not found'), isFalse);
      expect(SyncEngine.isPlanLimitError(null), isFalse);
    });

    testWidgets('the home banner offers an upgrade instead of "try again"', (tester) async {
      final engine = SyncEngine.instance;
      final before = engine.queueHealth;
      engine.queueHealth = const SyncQueueHealth(
        stuck: 2,
        lastError: 'Your free plan limit for invoices has been reached.',
      );
      addTearDown(() => engine.queueHealth = before);
      await tester.pumpWidget(
        ChangeNotifierProvider<SyncEngine>.value(
          value: engine,
          child: const MaterialApp(home: Scaffold(body: ThisPhoneSyncBanner())),
        ),
      );
      expect(find.text("2 records are over your plan's limit"), findsOneWidget);
      expect(find.text('See plans'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
    });

    testWidgets('other refusals still offer "try again"', (tester) async {
      final engine = SyncEngine.instance;
      final before = engine.queueHealth;
      engine.queueHealth = const SyncQueueHealth(stuck: 1, lastError: 'Product not found');
      addTearDown(() => engine.queueHealth = before);
      await tester.pumpWidget(
        ChangeNotifierProvider<SyncEngine>.value(
          value: engine,
          child: const MaterialApp(home: Scaffold(body: ThisPhoneSyncBanner())),
        ),
      );
      expect(find.text('1 change could not be saved to the cloud'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });
  });
}
