import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:billket/core/physical_barcode_scanner.dart';
import 'package:billket/core/subscription_service.dart';

/// One USB / Bluetooth scan must reach only the screen on top, never every
/// open screen (that added a known product to the bill twice).
void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SubscriptionService.instance.setSubscription(tier: SubscriptionTier.silver, expiresAt: DateTime(2099));
    PhysicalBarcodeScanner.instance.stop();
  });
  tearDown(() => PhysicalBarcodeScanner.instance.stop());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('a screen opened on top takes the scan; the bill underneath does not', (tester) async {
    final bill = <String>[];
    final form = <String>[];
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      home: Scaffold(
        body: PhysicalBarcodeScannerListener(onBarcodeScanned: bill.add, child: const Text('bill')),
      ),
    ));

    PhysicalBarcodeScanner.instance.dispatchManual('111');
    expect(bill, ['111']);

    navKey.currentState!.push(MaterialPageRoute(
      builder: (_) => Scaffold(
        body: PhysicalBarcodeScannerListener(onBarcodeScanned: form.add, child: const Text('form')),
      ),
    ));
    await settle(tester);
    PhysicalBarcodeScanner.instance.dispatchManual('222');
    expect(form, ['222']);
    expect(bill, ['111'], reason: 'the bill underneath must not add the product again');

    navKey.currentState!.pop();
    await settle(tester);
    PhysicalBarcodeScanner.instance.dispatchManual('333');
    expect(bill, ['111', '333'], reason: 'back on top: the bill takes scans again');
    expect(form, ['222']);
  });

  testWidgets('a bottom sheet (e.g. Add product) over the bill takes the scan alone', (tester) async {
    final bill = <String>[];
    final sheet = <String>[];
    late BuildContext ctx;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(builder: (c) {
          ctx = c;
          return PhysicalBarcodeScannerListener(onBarcodeScanned: bill.add, child: const Text('bill'));
        }),
      ),
    ));
    showModalBottomSheet<void>(
      context: ctx,
      builder: (_) => PhysicalBarcodeScannerListener(onBarcodeScanned: sheet.add, child: const Text('sheet')),
    );
    await settle(tester);
    PhysicalBarcodeScanner.instance.dispatchManual('8901234567890');
    expect(sheet, ['8901234567890']);
    expect(bill, isEmpty);
  });

  testWidgets('a covered screen with no listener on top: the scan is not added anywhere', (tester) async {
    final bill = <String>[];
    final navKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      home: Scaffold(body: PhysicalBarcodeScannerListener(onBarcodeScanned: bill.add, child: const Text('bill'))),
    ));
    navKey.currentState!.push(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('settings'))));
    await settle(tester);
    PhysicalBarcodeScanner.instance.dispatchManual('444');
    expect(bill, isEmpty);
  });
}
