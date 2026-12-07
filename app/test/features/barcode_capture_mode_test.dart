import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:billket/core/physical_barcode_scanner.dart';
import 'package:billket/core/session.dart';
import 'package:billket/core/subscription_service.dart';
import 'package:billket/features/sales/barcode_scanner_screen.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SubscriptionService.instance.setSubscription(tier: SubscriptionTier.silver, expiresAt: DateTime(2099));
    PhysicalBarcodeScanner.instance.stop();
  });
  tearDown(() => PhysicalBarcodeScanner.instance.stop());

  testWidgets('Add product scan: the code comes straight back, never "Unrecognized barcode"', (tester) async {
    Object? result = 'not returned';
    await tester.pumpWidget(ChangeNotifierProvider(
      create: (_) => Session(),
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  result = await Navigator.push<String>(context,
                      MaterialPageRoute(builder: (_) => const BarcodeScannerScreen(mode: BarcodeScanMode.captureCode)));
                },
                child: const Text('scan'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('scan'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('Scan barcode for this product'), findsOneWidget);

    // A code no saved product has (the product being added is not saved yet).
    await tester.enterText(find.byType(TextField), '8901234567890');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    expect(find.text('Unrecognized Barcode'), findsNothing);
    expect(result, '8901234567890');
  });
}
