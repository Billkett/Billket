import 'package:billket/core/rate_prompt.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 12, 8);
  test('not before 20 bills', () {
    expect(RatePrompt.isDue(bills: 19, done: false, asks: 0, nextAtBills: 20, now: now), isFalse);
    expect(RatePrompt.isDue(bills: 20, done: false, asks: 0, nextAtBills: 20, now: now), isTrue);
  });
  test('never again after rating or "No thanks", and at most 3 asks', () {
    expect(RatePrompt.isDue(bills: 500, done: true, asks: 1, nextAtBills: 70, now: now), isFalse);
    expect(RatePrompt.isDue(bills: 500, done: false, asks: 3, nextAtBills: 70, now: now), isFalse);
  });
  test('"Later" waits for 50 more bills and 7 days', () {
    final asked = now.subtract(const Duration(days: 3));
    expect(RatePrompt.isDue(bills: 69, done: false, asks: 1, nextAtBills: 70, lastAsked: asked, now: now), isFalse);
    expect(RatePrompt.isDue(bills: 70, done: false, asks: 1, nextAtBills: 70, lastAsked: asked, now: now), isFalse);
    expect(RatePrompt.isDue(bills: 70, done: false, asks: 1, nextAtBills: 70,
        lastAsked: now.subtract(const Duration(days: 8)), now: now), isTrue);
  });
}
